using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Xml;
using System.Xml.Linq;

namespace WinNotch;

public sealed record LyricSyllable(TimeSpan Start, TimeSpan End, string Text);

public sealed record LyricLine(
    TimeSpan Time,
    string Text,
    TimeSpan End = default,
    IReadOnlyList<LyricSyllable>? Syllables = null);

public sealed record SyncedLyrics(
    string TrackKey,
    IReadOnlyList<LyricLine> Lines,
    bool HasWordSync = false,
    string Source = "");

/// <summary>
/// Fetches genuine time-synced lyrics via a 3-tier waterfall:
/// 1. LyricsPlus (word/syllable-synced primary)
/// 2. Better Lyrics TTML (word/syllable-synced secondary)
/// 3. LRCLIB (Enhanced LRC word-sync or line-synced fallback)
/// Never falls back to fake duration-based word interpolation when word timestamps are unavailable.
/// </summary>
public static class LyricsService
{
    const int MaxResponseBytes = 512 * 1024;
    const int MaxCacheEntries = 64;
    const int MaxLines = 2000;
    const int MaxSyllablesPerLine = 256;

    static readonly HttpClient Http = CreateClient();
    static readonly ConcurrentDictionary<string, SyncedLyrics?> Cache = new(StringComparer.OrdinalIgnoreCase);

    // Linear time (NonBacktracking) instead of a backtracking timeout, which a busy PC hit.
    static readonly Regex TimestampRegex = new(
        @"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]",
        RegexOptions.NonBacktracking);
    static readonly Regex WordTimestampRegex = new(
        @"<(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?>",
        RegexOptions.NonBacktracking);
    static readonly Regex SuffixNoiseRegex = new(
        @"\s*[\(\[](?:feat\.?|ft\.?|remaster(?:ed)?|live|deluxe|radio edit|bonus track|explicit|clean|version)[^\)\]]*[\)\]]|\s+-\s+(?:remaster(?:ed)?|live|single version|radio edit|feat\.?).*$",
        RegexOptions.IgnoreCase | RegexOptions.NonBacktracking);

    static HttpClient CreateClient()
    {
        var client = new HttpClient(SecurityGuards.CreateSafeHttpHandler(allowRedirects: false))
        {
            Timeout = TimeSpan.FromSeconds(8),
            MaxResponseContentBufferSize = MaxResponseBytes,
        };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("HolyNotch/2.10 (+https://holynotch.elifox.ch)");
        return client;
    }

    public static string MakeTrackKey(string title, string artist)
        => $"{title.Trim()}|{artist.Trim()}";

    public static string CleanTitle(string title)
    {
        string raw = title ?? "";
        string cleaned = SuffixNoiseRegex.Replace(raw, "").Trim();
        return cleaned.Length > 0 ? cleaned : raw.Trim();
    }

    /// <summary>
    /// Parses standard LRC and Enhanced LRC (inline &lt;mm:ss.xx&gt; word timestamps) into sorted lines.
    /// Supports multiple timestamps per line (e.g. [00:12.50][01:20.00]Chorus).
    /// Standard line-only LRC keeps <see cref="LyricLine.Syllables"/> null (never fakes word timing).
    /// Returns null if fewer than 2 valid timestamped lines exist.
    /// </summary>
    public static IReadOnlyList<LyricLine>? ParseLrc(string? lrc)
    {
        if (string.IsNullOrWhiteSpace(lrc)) return null;
        var lines = new List<LyricLine>();

        foreach (string raw in lrc.Split('\n'))
        {
            string line = raw.Trim();
            if (line.Length == 0) continue;
            var matches = TimestampRegex.Matches(line);
            if (matches.Count == 0) continue;

            string body = TimestampRegex.Replace(line, "");
            if (string.IsNullOrWhiteSpace(body)) continue;

            var wordMatches = WordTimestampRegex.Matches(body);
            string plainText = wordMatches.Count > 0
                ? WordTimestampRegex.Replace(body, "").Trim()
                : body.Trim();
            if (plainText.Length == 0) continue;

            List<LyricSyllable>? baseSyllables = null;
            TimeSpan baseLineTime = TimeSpan.Zero;
            bool parsedBaseTime = false;

            foreach (Match m in matches)
            {
                if (!TryParseClockGroups(m, out var lineTime)) continue;
                if (!parsedBaseTime)
                {
                    baseLineTime = lineTime;
                    parsedBaseTime = true;
                    if (wordMatches.Count > 0)
                        baseSyllables = ParseEnhancedLrcSyllables(body, wordMatches, lineTime);
                }

                IReadOnlyList<LyricSyllable>? lineSyllables = null;
                string lineText = plainText;
                if (baseSyllables is { Count: > 0 })
                {
                    var delta = lineTime - baseLineTime;
                    if (delta == TimeSpan.Zero)
                    {
                        lineSyllables = baseSyllables;
                    }
                    else
                    {
                        var shifted = new List<LyricSyllable>(baseSyllables.Count);
                        foreach (var s in baseSyllables)
                        {
                            var sStart = s.Start + delta;
                            var sEnd = s.End + delta;
                            if (sStart < TimeSpan.Zero) sStart = TimeSpan.Zero;
                            if (sEnd < sStart) sEnd = sStart;
                            shifted.Add(new LyricSyllable(sStart, sEnd, s.Text));
                        }
                        lineSyllables = shifted;
                    }
                    lineText = string.Concat(lineSyllables.Select(s => s.Text)).Trim();
                    if (lineText.Length == 0)
                    {
                        lineSyllables = null;
                        lineText = plainText;
                    }
                }

                lines.Add(new LyricLine(lineTime, lineText, TimeSpan.Zero, lineSyllables));
                if (lines.Count >= MaxLines) break;
            }
            if (lines.Count >= MaxLines) break;
        }

        if (lines.Count < 2) return null;
        lines.Sort((a, b) => a.Time.CompareTo(b.Time));

        // Finalize last syllable end times for Enhanced LRC using the next real line timestamp (capped at gaps).
        for (int i = 0; i < lines.Count; i++)
        {
            var line = lines[i];
            if (line.Syllables is not { Count: > 0 } syls) continue;

            var last = syls[^1];
            if (last.End > last.Start) continue;

            TimeSpan end;
            if (i + 1 < lines.Count && lines[i + 1].Time > last.Start)
            {
                var diff = lines[i + 1].Time - last.Start;
                end = diff <= TimeSpan.FromSeconds(3.5)
                    ? lines[i + 1].Time
                    : last.Start + TimeSpan.FromMilliseconds(800);
            }
            else
            {
                end = last.Start + TimeSpan.FromMilliseconds(800);
            }

            var updated = syls.ToArray();
            updated[^1] = last with { End = end };
            lines[i] = line with { End = end > line.Time ? end : line.End, Syllables = updated };
        }

        return lines;
    }

    static List<LyricSyllable>? ParseEnhancedLrcSyllables(string body, MatchCollection wordMatches, TimeSpan lineTime)
    {
        var rawTokens = new List<(TimeSpan Start, string Text)>(wordMatches.Count + 1);

        // Text before the first <tag> inherits the line timestamp.
        string prefix = body[..wordMatches[0].Index];
        if (!string.IsNullOrWhiteSpace(prefix))
            rawTokens.Add((lineTime, prefix));

        for (int i = 0; i < wordMatches.Count && rawTokens.Count < MaxSyllablesPerLine; i++)
        {
            var wm = wordMatches[i];
            if (!TryParseClockGroups(wm, out var start)) continue;
            int textStart = wm.Index + wm.Length;
            int textEnd = i + 1 < wordMatches.Count ? wordMatches[i + 1].Index : body.Length;
            string seg = textEnd > textStart ? body[textStart..textEnd] : "";
            if (seg.Length == 0) continue;

            if (string.IsNullOrWhiteSpace(seg))
            {
                AppendTrailingSpace(rawTokens);
                continue;
            }
            rawTokens.Add((start, seg));
        }

        if (rawTokens.Count == 0) return null;

        // Trim only outer edges of the line while preserving internal word-separation spaces.
        rawTokens[0] = (rawTokens[0].Start, rawTokens[0].Text.TrimStart());
        rawTokens[^1] = (rawTokens[^1].Start, rawTokens[^1].Text.TrimEnd());

        var result = new List<LyricSyllable>(rawTokens.Count);
        for (int i = 0; i < rawTokens.Count; i++)
        {
            var (start, text) = rawTokens[i];
            if (text.Length == 0) continue;
            TimeSpan end = i + 1 < rawTokens.Count && rawTokens[i + 1].Start > start
                ? rawTokens[i + 1].Start
                : start;
            result.Add(new LyricSyllable(start, end, text));
        }
        return result.Count > 0 ? result : null;
    }

    static void AppendTrailingSpace(List<(TimeSpan Start, string Text)> tokens)
    {
        if (tokens.Count == 0) return;
        var last = tokens[^1];
        if (last.Text.Length > 0 && !char.IsWhiteSpace(last.Text[^1]))
            tokens[^1] = (last.Start, last.Text + " ");
    }

    static void AppendTrailingSpace(List<LyricSyllable> syllables)
    {
        if (syllables.Count == 0) return;
        var last = syllables[^1];
        if (last.Text.Length > 0 && !char.IsWhiteSpace(last.Text[^1]))
            syllables[^1] = last with { Text = last.Text + " " };
    }

    static bool TryParseClockGroups(Match m, out TimeSpan result)
    {
        result = TimeSpan.Zero;
        if (!int.TryParse(m.Groups[1].Value, NumberStyles.Integer, CultureInfo.InvariantCulture, out int mins)) return false;
        if (!int.TryParse(m.Groups[2].Value, NumberStyles.Integer, CultureInfo.InvariantCulture, out int secs)) return false;
        int ms = 0;
        if (m.Groups[3].Success)
        {
            string frac = m.Groups[3].Value;
            if (frac.Length == 1) ms = int.Parse(frac, CultureInfo.InvariantCulture) * 100;
            else if (frac.Length == 2) ms = int.Parse(frac, CultureInfo.InvariantCulture) * 10;
            else ms = int.Parse(frac[..3], CultureInfo.InvariantCulture);
        }
        result = new TimeSpan(0, 0, mins, secs, ms);
        return true;
    }

    /// <summary>
    /// Finds the active lyric line index and normalized progress [0..1] within that line at <paramref name="position"/>.
    /// Uses a 120 ms lookahead so transitions feel crisp on the beat.
    /// </summary>
    public static (int Index, double LineProgress) FindActive(IReadOnlyList<LyricLine> lines, TimeSpan position, TimeSpan trackDuration)
    {
        if (lines.Count == 0) return (-1, 0);
        var effective = position + TimeSpan.FromMilliseconds(120);
        if (effective < lines[0].Time) return (-1, 0);

        int lo = 0, hi = lines.Count - 1, idx = 0;
        while (lo <= hi)
        {
            int mid = (lo + hi) >> 1;
            if (lines[mid].Time <= effective) { idx = mid; lo = mid + 1; }
            else hi = mid - 1;
        }

        var line = lines[idx];
        TimeSpan start = line.Time;
        double progress;
        if (line.End > start)
        {
            double spanMs = Math.Max(1, (line.End - start).TotalMilliseconds);
            progress = Math.Clamp((effective - start).TotalMilliseconds / spanMs, 0, 1);
        }
        else
        {
            TimeSpan end = idx + 1 < lines.Count
                ? lines[idx + 1].Time
                : (trackDuration > start ? trackDuration : start + TimeSpan.FromSeconds(5));
            double spanMs = Math.Max(400, (end - start).TotalMilliseconds);
            progress = Math.Clamp((effective - start).TotalMilliseconds / (spanMs * 0.88), 0, 1);
        }
        return (idx, progress);
    }

    public static async Task<SyncedLyrics?> FetchAsync(string title, string artist, string? album, TimeSpan duration, CancellationToken ct)
    {
        if (string.IsNullOrWhiteSpace(title) || string.IsNullOrWhiteSpace(artist)) return null;
        string cleanT = title.Trim();
        string cleanA = artist.Trim();
        string? cleanAl = string.IsNullOrWhiteSpace(album) ? null : album.Trim();
        string key = MakeTrackKey(cleanT, cleanA);
        if (Cache.TryGetValue(key, out var cached)) return cached;

        SyncedLyrics? lineFallback = null;
        bool sawTransientError = false;

        try
        {
            // 1. Primary: LyricsPlus (word/syllable-synced)
            var (plus, plusErr) = await TryLyricsPlusAsync(key, cleanT, cleanA, cleanAl, duration, ct).ConfigureAwait(false);
            sawTransientError |= plusErr;
            if (plus != null)
            {
                if (plus.HasWordSync) return StoreCache(key, plus);
                lineFallback ??= plus;
            }

            // 2. Secondary: Better Lyrics TTML (word/syllable-synced)
            var (boidu, boiduErr) = await TryBoiduAsync(key, cleanT, cleanA, cleanAl, duration, ct).ConfigureAwait(false);
            sawTransientError |= boiduErr;
            if (boidu != null)
            {
                if (boidu.HasWordSync) return StoreCache(key, boidu);
                lineFallback ??= boidu;
            }

            // 3. Tertiary: LRCLIB (/api/get then /api/search with cleaned title)
            var (exact, exactErr) = await TryGetExactAsync(key, cleanT, cleanA, cleanAl, duration, ct).ConfigureAwait(false);
            sawTransientError |= exactErr;
            if (exact != null)
            {
                if (exact.HasWordSync) return StoreCache(key, exact);
                lineFallback ??= exact;
            }

            string cleaned = CleanTitle(cleanT);
            var (search, searchErr) = await TrySearchAsync(key, cleaned, cleanA, duration, ct).ConfigureAwait(false);
            sawTransientError |= searchErr;
            if (search != null)
            {
                if (search.HasWordSync) return StoreCache(key, search);
                lineFallback ??= search;
            }
        }
        catch (OperationCanceledException) { throw; }

        if (lineFallback != null) return StoreCache(key, lineFallback);
        if (!sawTransientError) return StoreCache(key, null);
        return null;
    }

    static SyncedLyrics? StoreCache(string key, SyncedLyrics? value)
    {
        if (Cache.Count >= MaxCacheEntries) Cache.Clear();
        Cache[key] = value;
        return value;
    }

    internal static string BuildLyricsPlusUrl(string title, string artist, string? album, TimeSpan duration)
    {
        var query = $"title={Uri.EscapeDataString(title)}&artist={Uri.EscapeDataString(artist)}";
        if (!string.IsNullOrWhiteSpace(album)) query += $"&album={Uri.EscapeDataString(album)}";
        if (duration.TotalSeconds >= 5) query += $"&duration={(int)Math.Round(duration.TotalSeconds)}";
        query += "&source=apple,lyricsplus,musixmatch,spotify";
        return "https://lyricsplus.binimum.org/v2/lyrics/get?" + query;
    }

    internal static string BuildBoiduUrl(string title, string artist, string? album, TimeSpan duration)
    {
        var query = $"s={Uri.EscapeDataString(title)}&a={Uri.EscapeDataString(artist)}";
        if (!string.IsNullOrWhiteSpace(album)) query += $"&al={Uri.EscapeDataString(album)}";
        if (duration.TotalSeconds >= 5) query += $"&d={(int)Math.Round(duration.TotalSeconds)}";
        return "https://lyrics-api.boidu.dev/getLyrics?" + query;
    }

    internal static string BuildGetUrl(string title, string artist, string? album, TimeSpan duration)
    {
        var query = $"track_name={Uri.EscapeDataString(title)}&artist_name={Uri.EscapeDataString(artist)}";
        if (!string.IsNullOrWhiteSpace(album)) query += $"&album_name={Uri.EscapeDataString(album)}";
        if (duration.TotalSeconds >= 5) query += $"&duration={(int)Math.Round(duration.TotalSeconds)}";
        return "https://lrclib.net/api/get?" + query;
    }

    internal static string BuildSearchUrl(string title, string artist)
    {
        string primaryArtist = artist.Split(new[] { ',', ';', '&' }, StringSplitOptions.RemoveEmptyEntries).FirstOrDefault()?.Trim() ?? artist;
        var query = $"track_name={Uri.EscapeDataString(title)}&artist_name={Uri.EscapeDataString(primaryArtist)}";
        return "https://lrclib.net/api/search?" + query;
    }

    internal static SyncedLyrics? ParseLyricsPlusResponse(string key, string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;
            if (!root.TryGetProperty("lyrics", out var lyricsEl) || lyricsEl.ValueKind != JsonValueKind.Array) return null;

            string syncType = root.TryGetProperty("type", out var typeEl) && typeEl.ValueKind == JsonValueKind.String
                ? typeEl.GetString() ?? ""
                : "";
            bool wantsWordSync = string.Equals(syncType, "Word", StringComparison.OrdinalIgnoreCase)
                || string.Equals(syncType, "Syllable", StringComparison.OrdinalIgnoreCase);

            var lines = new List<LyricLine>();
            bool hasWordSync = false;

            foreach (var item in lyricsEl.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object) continue;
                if (!item.TryGetProperty("time", out var timeEl) || !timeEl.TryGetDouble(out double timeMs) || timeMs < 0) continue;

                double durMs = item.TryGetProperty("duration", out var durEl) && durEl.TryGetDouble(out double d) && d > 0 ? d : 0;
                TimeSpan start = TimeSpan.FromMilliseconds(timeMs);
                TimeSpan end = durMs > 0 ? start + TimeSpan.FromMilliseconds(durMs) : TimeSpan.Zero;

                List<LyricSyllable>? syllables = null;
                if (wantsWordSync && item.TryGetProperty("syllabus", out var sylArr) && sylArr.ValueKind == JsonValueKind.Array)
                {
                    var parsed = new List<LyricSyllable>();
                    foreach (var sItem in sylArr.EnumerateArray())
                    {
                        if (sItem.ValueKind != JsonValueKind.Object) continue;
                        if (!sItem.TryGetProperty("time", out var sTimeEl) || !sTimeEl.TryGetDouble(out double sTimeMs) || sTimeMs < 0) continue;
                        if (!sItem.TryGetProperty("text", out var sTextEl) || sTextEl.ValueKind != JsonValueKind.String) continue;
                        string sText = sTextEl.GetString() ?? "";
                        if (sText.Length == 0) continue;
                        if (string.IsNullOrWhiteSpace(sText))
                        {
                            AppendTrailingSpace(parsed);
                            continue;
                        }
                        double sDurMs = sItem.TryGetProperty("duration", out var sDurEl) && sDurEl.TryGetDouble(out double sd) && sd > 0 ? sd : 0;
                        TimeSpan sStart = TimeSpan.FromMilliseconds(sTimeMs);
                        TimeSpan sEnd = sDurMs > 0 ? sStart + TimeSpan.FromMilliseconds(sDurMs) : sStart;
                        // Keep exact trailing/leading spaces so multi-syllable words ("e" + "nough") stay joined.
                        parsed.Add(new LyricSyllable(sStart, sEnd, sText));
                        if (parsed.Count >= MaxSyllablesPerLine) break;
                    }

                    if (parsed.Count > 0)
                    {
                        for (int i = 0; i < parsed.Count; i++)
                        {
                            if (parsed[i].End > parsed[i].Start) continue;
                            TimeSpan fillEnd = i + 1 < parsed.Count && parsed[i + 1].Start > parsed[i].Start
                                ? parsed[i + 1].Start
                                : (end > parsed[i].Start ? end : parsed[i].Start);
                            parsed[i] = parsed[i] with { End = fillEnd };
                        }
                        syllables = parsed;
                        hasWordSync = true;
                    }
                }

                string text = item.TryGetProperty("text", out var textEl) && textEl.ValueKind == JsonValueKind.String
                    ? (textEl.GetString() ?? "").Trim()
                    : "";
                if (text.Length == 0 && syllables != null)
                    text = string.Concat(syllables.Select(s => s.Text)).Trim();
                if (text.Length == 0) continue;

                lines.Add(new LyricLine(start, text, end, syllables));
                if (lines.Count >= MaxLines) break;
            }

            if (lines.Count < 2) return null;
            lines.Sort((a, b) => a.Time.CompareTo(b.Time));
            return new SyncedLyrics(key, lines, hasWordSync, "LyricsPlus");
        }
        catch (JsonException) { }
        return null;
    }

    internal static SyncedLyrics? ParseBoiduTtmlResponse(string key, string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind == JsonValueKind.Object
                && doc.RootElement.TryGetProperty("ttml", out var ttmlEl)
                && ttmlEl.ValueKind == JsonValueKind.String)
            {
                return ParseTtml(key, ttmlEl.GetString());
            }
        }
        catch (JsonException) { }
        return null;
    }

    internal static SyncedLyrics? ParseTtml(string key, string? ttml)
    {
        if (string.IsNullOrWhiteSpace(ttml)) return null;
        try
        {
            var settings = new XmlReaderSettings
            {
                DtdProcessing = DtdProcessing.Prohibit,
                XmlResolver = null,
                IgnoreWhitespace = false,
                IgnoreComments = true,
                IgnoreProcessingInstructions = true,
                MaxCharactersInDocument = MaxResponseBytes,
                MaxCharactersFromEntities = 1024,
            };
            using var sr = new StringReader(ttml);
            using var reader = XmlReader.Create(sr, settings);
            var doc = XDocument.Load(reader, LoadOptions.PreserveWhitespace);

            var lines = new List<LyricLine>();
            bool hasWordSync = false;

            foreach (var p in doc.Descendants())
            {
                if (p.Name.LocalName != "p") continue;
                if (IsBackgroundVocal(p)) continue;

                bool hasPBegin = TryGetTtmlTime(p, "begin", out var pBegin);
                bool hasPEnd = TryGetTtmlTime(p, "end", out var pEnd);
                if (!hasPEnd && hasPBegin && TryGetTtmlTime(p, "dur", out var pDur) && pDur > TimeSpan.Zero)
                {
                    pEnd = pBegin + pDur;
                    hasPEnd = true;
                }

                var syllables = new List<LyricSyllable>();
                var plainBuilder = new StringBuilder();
                bool pendingSpace = false;

                CollectTtmlNodes(p.Nodes(), syllables, plainBuilder, ref pendingSpace);

                if (syllables.Count > 0)
                {
                    // Trim only trailing whitespace on the final syllable of the line.
                    var last = syllables[^1];
                    string trimmedLast = last.Text.TrimEnd();
                    if (trimmedLast.Length == 0) syllables.RemoveAt(syllables.Count - 1);
                    else if (trimmedLast.Length != last.Text.Length) syllables[^1] = last with { Text = trimmedLast };
                }

                TimeSpan start = hasPBegin ? pBegin : (syllables.Count > 0 ? syllables[0].Start : TimeSpan.MinValue);
                if (start < TimeSpan.Zero) continue;

                TimeSpan end = hasPEnd && pEnd > start
                    ? pEnd
                    : (syllables.Count > 0 && syllables[^1].End > start ? syllables[^1].End : TimeSpan.Zero);

                IReadOnlyList<LyricSyllable>? lineSyllables = null;
                string lineText;
                if (syllables.Count > 0)
                {
                    lineText = string.Concat(syllables.Select(s => s.Text)).Trim();
                    if (lineText.Length == 0) continue;
                    lineSyllables = syllables;
                    hasWordSync = true;
                }
                else
                {
                    lineText = CollapseWhitespace(plainBuilder.ToString());
                    if (lineText.Length == 0) continue;
                }

                lines.Add(new LyricLine(start, lineText, end, lineSyllables));
                if (lines.Count >= MaxLines) break;
            }

            if (lines.Count < 2) return null;
            lines.Sort((a, b) => a.Time.CompareTo(b.Time));
            return new SyncedLyrics(key, lines, hasWordSync, "BetterLyrics");
        }
        catch (XmlException) { }
        return null;
    }

    static void CollectTtmlNodes(
        IEnumerable<XNode> nodes,
        List<LyricSyllable> syllables,
        StringBuilder plainBuilder,
        ref bool pendingSpace)
    {
        foreach (var node in nodes)
        {
            if (syllables.Count >= MaxSyllablesPerLine) return;

            if (node is XText textNode)
            {
                string val = textNode.Value;
                plainBuilder.Append(val);
                if (syllables.Count > 0 && val.Any(char.IsWhiteSpace))
                    pendingSpace = true;
                continue;
            }

            if (node is not XElement el) continue;
            if (el.Name.LocalName == "br")
            {
                plainBuilder.Append(' ');
                if (syllables.Count > 0) pendingSpace = true;
                continue;
            }
            if (el.Name.LocalName != "span") continue;
            if (IsBackgroundVocal(el)) continue;

            // If this span wraps nested timed non-background spans, flatten recursively.
            if (HasTimedNonBgChildSpan(el))
            {
                CollectTtmlNodes(el.Nodes(), syllables, plainBuilder, ref pendingSpace);
                continue;
            }

            if (TryGetTtmlTime(el, "begin", out var sStart))
            {
                bool hasEnd = TryGetTtmlTime(el, "end", out var sEnd);
                if (!hasEnd && TryGetTtmlTime(el, "dur", out var sDur) && sDur > TimeSpan.Zero)
                {
                    sEnd = sStart + sDur;
                    hasEnd = true;
                }
                if (!hasEnd || sEnd < sStart) sEnd = sStart;

                string raw = ExtractSpanText(el);
                if (raw.Length == 0) continue;
                plainBuilder.Append(raw);

                if (string.IsNullOrWhiteSpace(raw))
                {
                    if (syllables.Count > 0) pendingSpace = true;
                    continue;
                }

                if (pendingSpace && syllables.Count > 0 && !char.IsWhiteSpace(raw[0]))
                    AppendTrailingSpace(syllables);
                pendingSpace = false;

                syllables.Add(new LyricSyllable(sStart, sEnd, raw));
            }
            else
            {
                CollectTtmlNodes(el.Nodes(), syllables, plainBuilder, ref pendingSpace);
            }
        }
    }

    static bool HasTimedNonBgChildSpan(XElement el)
    {
        foreach (var child in el.Elements())
        {
            if (child.Name.LocalName != "span" || IsBackgroundVocal(child)) continue;
            if (TryGetTtmlTime(child, "begin", out _) || HasTimedNonBgChildSpan(child))
                return true;
        }
        return false;
    }

    static string ExtractSpanText(XElement span)
    {
        var sb = new StringBuilder();
        foreach (var node in span.Nodes())
        {
            if (node is XText t) sb.Append(t.Value);
            else if (node is XElement child && child.Name.LocalName == "span" && !IsBackgroundVocal(child))
                sb.Append(ExtractSpanText(child));
        }
        return sb.ToString();
    }

    static bool IsBackgroundVocal(XElement el)
    {
        foreach (var attr in el.Attributes())
        {
            if (attr.Name.LocalName == "role"
                && string.Equals(attr.Value.Trim(), "x-bg", StringComparison.OrdinalIgnoreCase))
                return true;
        }
        return false;
    }

    static bool TryGetTtmlTime(XElement el, string localName, out TimeSpan result)
    {
        result = TimeSpan.Zero;
        var attr = el.Attributes().FirstOrDefault(a => a.Name.LocalName == localName);
        return attr != null && TryParseTtmlTime(attr.Value, out result);
    }

    internal static bool TryParseTtmlTime(string? value, out TimeSpan result)
    {
        result = TimeSpan.Zero;
        if (string.IsNullOrWhiteSpace(value)) return false;
        string s = value.Trim();

        if (s.EndsWith("ms", StringComparison.OrdinalIgnoreCase))
        {
            if (double.TryParse(s[..^2], NumberStyles.Float, CultureInfo.InvariantCulture, out double ms)
                && double.IsFinite(ms) && ms >= 0)
            {
                result = TimeSpan.FromMilliseconds(ms);
                return true;
            }
            return false;
        }

        if (s.EndsWith('s'))
        {
            if (double.TryParse(s[..^1], NumberStyles.Float, CultureInfo.InvariantCulture, out double sec)
                && double.IsFinite(sec) && sec >= 0)
            {
                result = TimeSpan.FromSeconds(sec);
                return true;
            }
            return false;
        }

        string[] parts = s.Split(':');
        if (parts.Length == 1)
        {
            if (double.TryParse(parts[0], NumberStyles.Float, CultureInfo.InvariantCulture, out double sec)
                && double.IsFinite(sec) && sec >= 0)
            {
                result = TimeSpan.FromSeconds(sec);
                return true;
            }
            return false;
        }

        if (parts.Length == 2)
        {
            if (int.TryParse(parts[0], NumberStyles.Integer, CultureInfo.InvariantCulture, out int mins) && mins >= 0
                && double.TryParse(parts[1], NumberStyles.Float, CultureInfo.InvariantCulture, out double sec)
                && double.IsFinite(sec) && sec >= 0)
            {
                result = TimeSpan.FromMinutes(mins) + TimeSpan.FromSeconds(sec);
                return true;
            }
            return false;
        }

        if (parts.Length == 3)
        {
            if (int.TryParse(parts[0], NumberStyles.Integer, CultureInfo.InvariantCulture, out int hours) && hours >= 0
                && int.TryParse(parts[1], NumberStyles.Integer, CultureInfo.InvariantCulture, out int mins) && mins >= 0
                && double.TryParse(parts[2], NumberStyles.Float, CultureInfo.InvariantCulture, out double sec)
                && double.IsFinite(sec) && sec >= 0)
            {
                result = TimeSpan.FromHours(hours) + TimeSpan.FromMinutes(mins) + TimeSpan.FromSeconds(sec);
                return true;
            }
            return false;
        }

        return false;
    }

    static string CollapseWhitespace(string input)
    {
        if (string.IsNullOrWhiteSpace(input)) return "";
        var sb = new StringBuilder(input.Length);
        bool inSpace = false;
        foreach (char c in input.Trim())
        {
            if (char.IsWhiteSpace(c))
            {
                if (!inSpace) { sb.Append(' '); inSpace = true; }
            }
            else
            {
                sb.Append(c);
                inSpace = false;
            }
        }
        return sb.ToString();
    }

    internal static SyncedLyrics? ParseExactResponse(string key, string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind == JsonValueKind.Object
                && doc.RootElement.TryGetProperty("syncedLyrics", out var syncedEl)
                && syncedEl.ValueKind == JsonValueKind.String)
            {
                var parsed = ParseLrc(syncedEl.GetString());
                if (parsed != null)
                {
                    bool hasWordSync = parsed.Any(l => l.Syllables is { Count: > 0 });
                    return new SyncedLyrics(key, parsed, hasWordSync, "LRCLIB");
                }
            }
        }
        catch (JsonException) { }
        return null;
    }

    internal static SyncedLyrics? ParseSearchResponse(string key, string json, TimeSpan duration)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Array) return null;

            IReadOnlyList<LyricLine>? bestWordLines = null;
            double bestWordDiff = double.MaxValue;
            IReadOnlyList<LyricLine>? bestLineOnly = null;
            double bestLineDiff = double.MaxValue;
            double targetSec = duration.TotalSeconds;

            foreach (var item in doc.RootElement.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object) continue;
                if (!item.TryGetProperty("syncedLyrics", out var syncedEl) || syncedEl.ValueKind != JsonValueKind.String) continue;
                var parsed = ParseLrc(syncedEl.GetString());
                if (parsed == null) continue;

                double diff = 0;
                if (targetSec >= 5 && item.TryGetProperty("duration", out var durEl) && durEl.TryGetDouble(out double d))
                    diff = Math.Abs(d - targetSec);
                if (targetSec >= 5 && diff > 12) continue;

                bool hasWords = parsed.Any(l => l.Syllables is { Count: > 0 });
                if (hasWords && diff < bestWordDiff)
                {
                    bestWordDiff = diff;
                    bestWordLines = parsed;
                    if (diff <= 1.5) break;
                }
                else if (!hasWords && diff < bestLineDiff)
                {
                    bestLineDiff = diff;
                    bestLineOnly = parsed;
                }
            }

            if (bestWordLines != null)
                return new SyncedLyrics(key, bestWordLines, HasWordSync: true, Source: "LRCLIB");
            if (bestLineOnly != null)
                return new SyncedLyrics(key, bestLineOnly, HasWordSync: false, Source: "LRCLIB");
        }
        catch (JsonException) { }
        return null;
    }

    static async Task<(SyncedLyrics? Result, bool TransientError)> TryLyricsPlusAsync(
        string key, string title, string artist, string? album, TimeSpan duration, CancellationToken ct)
    {
        try
        {
            using var res = await Http.GetAsync(BuildLyricsPlusUrl(title, artist, album, duration), HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
            if (res.StatusCode == HttpStatusCode.NotFound) return (null, false);
            if (!res.IsSuccessStatusCode)
            {
                Diag.Log($"LyricsPlus returned {(int)res.StatusCode}.");
                return (null, true);
            }
            string? json = await ReadBoundedStringAsync(res, ct).ConfigureAwait(false);
            return (json == null ? null : ParseLyricsPlusResponse(key, json), false);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
        catch (Exception ex) { Diag.Log("LyricsPlus fetch: " + ex.Message); return (null, true); }
    }

    static async Task<(SyncedLyrics? Result, bool TransientError)> TryBoiduAsync(
        string key, string title, string artist, string? album, TimeSpan duration, CancellationToken ct)
    {
        try
        {
            using var res = await Http.GetAsync(BuildBoiduUrl(title, artist, album, duration), HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
            if (res.StatusCode == HttpStatusCode.NotFound) return (null, false);
            if (!res.IsSuccessStatusCode)
            {
                Diag.Log($"BetterLyrics returned {(int)res.StatusCode}.");
                return (null, true);
            }
            string? json = await ReadBoundedStringAsync(res, ct).ConfigureAwait(false);
            return (json == null ? null : ParseBoiduTtmlResponse(key, json), false);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
        catch (Exception ex) { Diag.Log("BetterLyrics fetch: " + ex.Message); return (null, true); }
    }

    static async Task<(SyncedLyrics? Result, bool TransientError)> TryGetExactAsync(
        string key, string title, string artist, string? album, TimeSpan duration, CancellationToken ct)
    {
        try
        {
            using var res = await Http.GetAsync(BuildGetUrl(title, artist, album, duration), HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
            if (res.StatusCode == HttpStatusCode.NotFound) return (null, false);
            if (!res.IsSuccessStatusCode)
            {
                Diag.Log($"LRCLIB returned {(int)res.StatusCode}.");
                return (null, true);
            }
            string? json = await ReadBoundedStringAsync(res, ct).ConfigureAwait(false);
            return (json == null ? null : ParseExactResponse(key, json), false);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
        catch (Exception ex) { Diag.Log("LRCLIB get fetch: " + ex.Message); return (null, true); }
    }

    static async Task<(SyncedLyrics? Result, bool TransientError)> TrySearchAsync(
        string key, string title, string artist, TimeSpan duration, CancellationToken ct)
    {
        try
        {
            using var res = await Http.GetAsync(BuildSearchUrl(title, artist), HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
            if (res.StatusCode == HttpStatusCode.NotFound) return (null, false);
            if (!res.IsSuccessStatusCode)
            {
                Diag.Log($"LRCLIB search returned {(int)res.StatusCode}.");
                return (null, true);
            }
            string? json = await ReadBoundedStringAsync(res, ct).ConfigureAwait(false);
            return (json == null ? null : ParseSearchResponse(key, json, duration), false);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
        catch (Exception ex) { Diag.Log("LRCLIB search fetch: " + ex.Message); return (null, true); }
    }

    static async Task<string?> ReadBoundedStringAsync(HttpResponseMessage res, CancellationToken ct)
    {
        if (res.Content.Headers.ContentLength > MaxResponseBytes) return null;
        await using var input = await res.Content.ReadAsStreamAsync(ct).ConfigureAwait(false);
        using var copy = new MemoryStream();
        var buffer = new byte[16 * 1024];
        int total = 0;
        int read;
        while ((read = await input.ReadAsync(buffer, ct).ConfigureAwait(false)) > 0)
        {
            total += read;
            if (total > MaxResponseBytes) return null;
            copy.Write(buffer, 0, read);
        }
        return total == 0 ? null : Encoding.UTF8.GetString(copy.GetBuffer(), 0, (int)copy.Length);
    }
}
