using System;
using WinNotch;
using Xunit;

namespace Holm.Tests;

public sealed class LyricsServiceTests
{
    [Fact]
    public void ParseLrc_ParsesTimestampsAndMultiTagLines()
    {
        const string lrc = """
            [00:10.50]Let's catch a movie and get caught in the rain
            [00:15.20][01:02.00]Wherever you are is my favourite place
            [00:20.000]And it's a cruel world without you, baby
            """;

        var lines = LyricsService.ParseLrc(lrc);
        Assert.NotNull(lines);
        Assert.Equal(4, lines!.Count);
        Assert.Equal(TimeSpan.FromMilliseconds(10500), lines[0].Time);
        Assert.Equal("Let's catch a movie and get caught in the rain", lines[0].Text);
        Assert.Null(lines[0].Syllables);
        Assert.Equal(TimeSpan.FromMilliseconds(15200), lines[1].Time);
        Assert.Equal(TimeSpan.FromMilliseconds(20000), lines[2].Time);
        Assert.Equal(TimeSpan.FromMilliseconds(62000), lines[3].Time);
        Assert.Equal("Wherever you are is my favourite place", lines[3].Text);
        Assert.Null(lines[3].Syllables);
    }

    [Fact]
    public void ParseLrc_ParsesEnhancedLrcWordTimestamps()
    {
        const string enhanced = """
            [00:10.00]<00:10.00>I <00:10.30>had <00:10.60>e<00:10.90>nough
            [00:12.00]<00:12.00>Right <00:12.450>now
            """;

        var lines = LyricsService.ParseLrc(enhanced);
        Assert.NotNull(lines);
        Assert.Equal(2, lines!.Count);

        var line0 = lines[0];
        Assert.Equal("I had enough", line0.Text);
        Assert.NotNull(line0.Syllables);
        Assert.Equal(4, line0.Syllables!.Count);
        Assert.Equal("I ", line0.Syllables[0].Text);
        Assert.Equal(TimeSpan.FromMilliseconds(10000), line0.Syllables[0].Start);
        Assert.Equal(TimeSpan.FromMilliseconds(10300), line0.Syllables[0].End);
        Assert.Equal("had ", line0.Syllables[1].Text);
        Assert.Equal("e", line0.Syllables[2].Text);
        Assert.Equal("nough", line0.Syllables[3].Text);
        Assert.Equal(TimeSpan.FromMilliseconds(12000), line0.Syllables[3].End);

        var line1 = lines[1];
        Assert.Equal("Right now", line1.Text);
        Assert.Equal(TimeSpan.FromMilliseconds(12450), line1.Syllables![1].Start);
    }

    [Fact]
    public void ParseLrc_RejectsPlainUnsyncedLyrics()
    {
        const string plain = "Line one without timestamps\nLine two without timestamps\nLine three";
        Assert.Null(LyricsService.ParseLrc(plain));
        Assert.Null(LyricsService.ParseLrc("[00:10.00]Only one line"));
        Assert.Null(LyricsService.ParseLrc(""));
    }

    [Fact]
    public void ParseLyricsPlusResponse_ParsesWordAndMultiSyllableLines()
    {
        const string json = """
            {
                "type": "Word",
                "lyrics": [
                    {
                        "time": 27395,
                        "duration": 1565,
                        "text": "I had enough",
                        "syllabus": [
                            {"time": 27395, "duration": 154, "text": "I "},
                            {"time": 27549, "duration": 260, "text": "had "},
                            {"time": 27809, "duration": 400, "text": "e"},
                            {"time": 28209, "duration": 751, "text": "nough"}
                        ]
                    },
                    {
                        "time": 30000,
                        "duration": 1200,
                        "text": "Calling out",
                        "syllabus": [
                            {"time": 30000, "duration": 600, "text": "Calling "},
                            {"time": 30600, "duration": 600, "text": "out"}
                        ]
                    }
                ]
            }
            """;

        var parsed = LyricsService.ParseLyricsPlusResponse("Song|Artist", json);
        Assert.NotNull(parsed);
        Assert.True(parsed!.HasWordSync);
        Assert.Equal("LyricsPlus", parsed.Source);
        Assert.Equal(2, parsed.Lines.Count);
        Assert.Equal(TimeSpan.FromMilliseconds(27395), parsed.Lines[0].Time);
        Assert.Equal(TimeSpan.FromMilliseconds(28960), parsed.Lines[0].End);
        Assert.NotNull(parsed.Lines[0].Syllables);
        Assert.Equal(4, parsed.Lines[0].Syllables!.Count);
        Assert.Equal("I ", parsed.Lines[0].Syllables![0].Text);
        Assert.Equal("e", parsed.Lines[0].Syllables![2].Text);
        Assert.Equal("nough", parsed.Lines[0].Syllables![3].Text);
    }

    [Fact]
    public void ParseLyricsPlusResponse_LineTypeNeverFakesWordSync()
    {
        const string json = """
            {
                "type": "Line",
                "lyrics": [
                    {"time": 1000, "duration": 2000, "text": "First line"},
                    {"time": 3500, "duration": 2000, "text": "Second line"}
                ]
            }
            """;

        var parsed = LyricsService.ParseLyricsPlusResponse("Song|Artist", json);
        Assert.NotNull(parsed);
        Assert.False(parsed!.HasWordSync);
        Assert.Equal("LyricsPlus", parsed.Source);
        Assert.Null(parsed.Lines[0].Syllables);
        Assert.Null(parsed.Lines[1].Syllables);
    }

    [Fact]
    public void ParseBoiduTtmlResponse_PreservesSpacesMultiSyllablesAndSkipsBackgroundVocals()
    {
        const string json = """
            {
                "ttml": "<tt xmlns=\"http://www.w3.org/ns/ttml\" xmlns:ttm=\"http://www.w3.org/ns/ttml#metadata\"><body><div><p begin=\"27.395\" end=\"28.960\"><span begin=\"27.395\" end=\"27.549\">I</span> <span begin=\"27.549\" end=\"27.809\">had</span> <span begin=\"27.809\" end=\"28.209\">e</span><span begin=\"28.209\" end=\"28.960\">nough</span> <span ttm:role=\"x-bg\"><span begin=\"28.300\" end=\"28.900\">(oh)</span></span></p><p begin=\"00:30.000\" end=\"00:32.500\"><span begin=\"00:30.000\" end=\"00:31.000\">Stay</span> <span begin=\"00:31.000\" end=\"00:32.500\">here</span></p><p begin=\"00:01:05.250\" end=\"00:01:07.500\"><span begin=\"00:01:05.250\" end=\"00:01:07.500\">Forever</span></p><p ttm:role=\"x-bg\" begin=\"00:01:08.000\" end=\"00:01:09.000\">(echo)</p></div></body></tt>"
            }
            """;

        var parsed = LyricsService.ParseBoiduTtmlResponse("Song|Artist", json);
        Assert.NotNull(parsed);
        Assert.True(parsed!.HasWordSync);
        Assert.Equal("BetterLyrics", parsed.Source);
        Assert.Equal(3, parsed.Lines.Count);

        var l0 = parsed.Lines[0];
        Assert.Equal("I had enough", l0.Text);
        Assert.Equal(TimeSpan.FromMilliseconds(27395), l0.Time);
        Assert.Equal(TimeSpan.FromMilliseconds(28960), l0.End);
        Assert.NotNull(l0.Syllables);
        Assert.Equal(4, l0.Syllables!.Count);
        Assert.Equal("I ", l0.Syllables[0].Text);
        Assert.Equal("had ", l0.Syllables[1].Text);
        Assert.Equal("e", l0.Syllables[2].Text);
        Assert.Equal("nough", l0.Syllables[3].Text);

        var l1 = parsed.Lines[1];
        Assert.Equal(TimeSpan.FromSeconds(30), l1.Time);
        Assert.Equal("Stay here", l1.Text);
        Assert.Equal("Stay ", l1.Syllables![0].Text);
        Assert.Equal("here", l1.Syllables[1].Text);

        var l2 = parsed.Lines[2];
        Assert.Equal(TimeSpan.FromMilliseconds(65250), l2.Time);
        Assert.Equal(TimeSpan.FromMilliseconds(67500), l2.End);
        Assert.Equal("Forever", l2.Text);
    }

    [Fact]
    public void ParseTtml_RejectsDtdAndXxe()
    {
        const string xxe = """
            <!DOCTYPE tt [ <!ENTITY xxe SYSTEM "file:///etc/passwd"> ]>
            <tt><body><div><p begin="1.0" end="2.0">&xxe;</p><p begin="3.0" end="4.0">ok</p></div></body></tt>
            """;

        Assert.Null(LyricsService.ParseTtml("Song|Artist", xxe));
    }

    [Fact]
    public void FindActive_TracksExactLineAndWordProgress()
    {
        var lines = LyricsService.ParseLrc("[00:10.00]First line here\n[00:14.00]Second line here\n[00:18.00]Third line")!;

        // Before first line
        var before = LyricsService.FindActive(lines, TimeSpan.FromSeconds(5), TimeSpan.FromMinutes(3));
        Assert.Equal(-1, before.Index);

        // Middle of first line (12s into 10s..14s)
        var mid = LyricsService.FindActive(lines, TimeSpan.FromSeconds(12), TimeSpan.FromMinutes(3));
        Assert.Equal(0, mid.Index);
        Assert.InRange(mid.LineProgress, 0.45, 0.75);

        // Second line
        var second = LyricsService.FindActive(lines, TimeSpan.FromSeconds(14.5), TimeSpan.FromMinutes(3));
        Assert.Equal(1, second.Index);
    }

    [Fact]
    public void CleanTitle_StripsRemasterAndFeatSuffixes()
    {
        Assert.Equal("Blinding Lights", LyricsService.CleanTitle("Blinding Lights - Remastered 2020"));
        Assert.Equal("Stay", LyricsService.CleanTitle("Stay (feat. Justin Bieber)"));
        Assert.Equal("Midnight", LyricsService.CleanTitle("Midnight [Deluxe Edition]"));
    }

    [Fact]
    public void ParseExactResponse_RequiresSyncedLyricsAndDetectsWordSync()
    {
        const string synced = """{"syncedLyrics":"[00:05.00]Line A\n[00:10.00]Line B"}""";
        var parsed = LyricsService.ParseExactResponse("Song|Artist", synced);
        Assert.NotNull(parsed);
        Assert.Equal("Song|Artist", parsed!.TrackKey);
        Assert.False(parsed.HasWordSync);
        Assert.Equal("LRCLIB", parsed.Source);
        Assert.Equal(2, parsed.Lines.Count);
        Assert.Null(parsed.Lines[0].Syllables);

        const string enhanced = """{"syncedLyrics":"[00:05.00]<00:05.00>Line <00:06.00>A\n[00:10.00]<00:10.00>Line <00:11.00>B"}""";
        var parsedWord = LyricsService.ParseExactResponse("Song|Artist", enhanced);
        Assert.NotNull(parsedWord);
        Assert.True(parsedWord!.HasWordSync);
        Assert.Equal("LRCLIB", parsedWord.Source);

        const string plainOnly = """{"plainLyrics":"Line A\nLine B","syncedLyrics":null}""";
        Assert.Null(LyricsService.ParseExactResponse("Song|Artist", plainOnly));
        Assert.Null(LyricsService.ParseExactResponse("Song|Artist", "{not json"));
    }

    [Fact]
    public void ParseSearchResponse_PicksClosestDurationWithinTolerance()
    {
        const string results = """
            [
                {"duration": 180.0, "plainLyrics": "Plain only"},
                {"duration": 220.0, "syncedLyrics": "[00:05.00]Wrong version\n[00:10.00]Too long"},
                {"duration": 184.0, "syncedLyrics": "[00:05.00]Close match\n[00:10.00]Second line"}
            ]
            """;

        var matched = LyricsService.ParseSearchResponse("Song|Artist", results, TimeSpan.FromSeconds(180));
        Assert.NotNull(matched);
        Assert.Equal("Close match", matched!.Lines[0].Text);
        Assert.False(matched.HasWordSync);

        // Reject when all candidates are more than 12 seconds away from known track duration
        var tooFar = LyricsService.ParseSearchResponse("Song|Artist", results, TimeSpan.FromSeconds(120));
        Assert.Null(tooFar);

        // Unknown track duration (< 5s) still accepts valid synced lyrics
        var unknownDuration = LyricsService.ParseSearchResponse("Song|Artist", results, TimeSpan.Zero);
        Assert.NotNull(unknownDuration);
    }

    [Fact]
    public void BuildUrls_UseHttpsEndpointsAndPrimaryArtist()
    {
        string plusUrl = LyricsService.BuildLyricsPlusUrl("Song Name", "Artist A", "Album", TimeSpan.FromSeconds(200.4));
        Assert.StartsWith("https://lyricsplus.binimum.org/v2/lyrics/get?", plusUrl);
        Assert.Contains("title=Song%20Name", plusUrl);
        Assert.Contains("artist=Artist%20A", plusUrl);
        Assert.Contains("album=Album", plusUrl);
        Assert.Contains("duration=200", plusUrl);
        Assert.Contains("source=apple,lyricsplus,musixmatch,spotify", plusUrl);

        string boiduUrl = LyricsService.BuildBoiduUrl("Song Name", "Artist A", "Album", TimeSpan.FromSeconds(200.4));
        Assert.StartsWith("https://lyrics-api.boidu.dev/getLyrics?", boiduUrl);
        Assert.Contains("s=Song%20Name", boiduUrl);
        Assert.Contains("a=Artist%20A", boiduUrl);
        Assert.Contains("al=Album", boiduUrl);
        Assert.Contains("d=200", boiduUrl);

        string getUrl = LyricsService.BuildGetUrl("Song Name", "Artist A", "Album", TimeSpan.FromSeconds(200.4));
        Assert.StartsWith("https://lrclib.net/api/get?", getUrl);
        Assert.Contains("track_name=Song%20Name", getUrl);
        Assert.Contains("artist_name=Artist%20A", getUrl);
        Assert.Contains("album_name=Album", getUrl);
        Assert.Contains("duration=200", getUrl);

        string searchUrl = LyricsService.BuildSearchUrl("Stay", "The Kid LAROI, Justin Bieber");
        Assert.StartsWith("https://lrclib.net/api/search?", searchUrl);
        Assert.Contains("artist_name=The%20Kid%20LAROI", searchUrl);
        Assert.DoesNotContain("Justin", searchUrl);
    }
}
