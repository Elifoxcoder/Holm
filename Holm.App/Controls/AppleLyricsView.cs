using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Media;
using Avalonia.Threading;
using WinNotch;

namespace Holm.App.Controls;

/// <summary>
/// Apple Music-style 60 FPS lyrics renderer:
/// - True word/syllable feathered gradient sweep + subtle vertical lift &amp; glow bloom when word timestamps exist
/// - Indivisible word-cluster wrapping so multi-syllable words never split across rows
/// - Smooth whole-line brightness fade for line-only lyrics (never fakes word timing)
/// - Critically-damped spring scroll, smooth scale/opacity transitions, pulsing intro/gap dots, click-to-seek
/// - Zero idle CPU: stops animating when hidden, detached, paused, and settled
/// </summary>
internal sealed class AppleLyricsView : Control
{
    public const double PreferredHeight = 164;

    const double BaseFontSize = 16.0;
    const double LineHeightFactor = 1.24;
    const double LineGap = 11.0;
    const double InactiveScale = 0.88;
    const double FocalRatio = 0.48;
    const double IntroMinSeconds = 1.2;
    const double InstrumentalGapSeconds = 3.5;
    const double SeekOverrideSeconds = 0.65;

    static readonly IBrush EdgeFadeMask = new LinearGradientBrush
    {
        StartPoint = new RelativePoint(0, 0, RelativeUnit.Relative),
        EndPoint = new RelativePoint(0, 1, RelativeUnit.Relative),
        GradientStops =
        {
            new GradientStop(Color.FromArgb(0x00, 0, 0, 0), 0.00),
            new GradientStop(Color.FromArgb(0xFF, 0, 0, 0), 0.08),
            new GradientStop(Color.FromArgb(0xFF, 0, 0, 0), 0.86),
            new GradientStop(Color.FromArgb(0x00, 0, 0, 0), 1.00),
        },
    }.ToImmutable();

    sealed class SyllableLayout
    {
        public TimeSpan Start;
        public TimeSpan End;
        public string DisplayText = "";
        public double X;
        public double Y;
        public double AdvanceWidth;
        public double VisibleWidth;
        public FormattedText Lit = null!;
        public FormattedText Dim = null!;
    }

    sealed class LineLayout
    {
        public int Index;
        public TimeSpan Start;
        public TimeSpan End;
        public bool HasSyllables;
        public List<SyllableLayout> Syllables = new();
        public List<FormattedText> PlainRowsLit = new();
        public List<double> PlainRowYs = new();
        public double TopY;
        public double Height;
        public double CenterY => TopY + Height * 0.5;
        public double Blend;
        public double HitTop;
        public double HitBottom;
    }

    readonly DispatcherTimer _frame = new(DispatcherPriority.Render) { Interval = TimeSpan.FromMilliseconds(16) };
    readonly List<LineLayout> _layouts = new();
    readonly Color _inkRgb;
    readonly IBrush _litBrush;
    readonly IBrush _dimBrush;
    readonly Typeface _typeface;

    SyncedLyrics? _lyrics;
    TimeSpan _trackDuration;
    double _layoutWidth;
    bool _layoutDirty = true;

    bool _viewActive;
    bool _isPlaying;
    bool _needsSnap = true;
    long _lastFrame;
    double _clockSec;

    double _scrollY;
    double _targetScrollY;
    int _hoveredLine = -1;

    TimeSpan? _seekOverridePos;
    long _seekOverrideAt;

    public Func<TimeSpan>? PositionProvider { get; set; }
    public bool CanSeek { get; set; }
    public event Action<TimeSpan>? SeekRequested;

    public AppleLyricsView()
    {
        ClipToBounds = true;
        OpacityMask = EdgeFadeMask;

        var rawInk = Color.FromUInt32(Look.Current.Ink);
        _inkRgb = Color.FromRgb(rawInk.R, rawInk.G, rawInk.B);
        _litBrush = new SolidColorBrush(Color.FromArgb(0xFF, _inkRgb.R, _inkRgb.G, _inkRgb.B)).ToImmutable();
        _dimBrush = new SolidColorBrush(Color.FromArgb(0x66, _inkRgb.R, _inkRgb.G, _inkRgb.B)).ToImmutable();
        _typeface = new Typeface(Look.Font, FontStyle.Normal, FontWeight.Bold);

        _frame.Tick += (_, _) => OnFrame();
    }

    public void SetLyrics(SyncedLyrics? lyrics, TimeSpan trackDuration)
    {
        _lyrics = lyrics;
        _trackDuration = trackDuration;
        _layoutDirty = true;
        _needsSnap = true;
        _hoveredLine = -1;
        _seekOverridePos = null;
        EnsureLayout(Bounds.Width);
        if (_viewActive) UpdateTimer(forceStart: true);
        InvalidateVisual();
    }

    public void SetPlaybackActive(bool viewActive, bool isPlaying)
    {
        bool wasActive = _viewActive;
        _viewActive = viewActive;
        _isPlaying = isPlaying;

        if (!viewActive)
        {
            _frame.Stop();
            _hoveredLine = -1;
            return;
        }

        if (!wasActive) _needsSnap = true;
        UpdateTimer(forceStart: isPlaying || _needsSnap);
        InvalidateVisual();
    }

    public void NotifyPositionChanged()
    {
        if (!_viewActive || _lyrics == null) return;
        UpdateTimer(forceStart: true);
        InvalidateVisual();
    }

    public void NotifySeek(TimeSpan target)
    {
        _seekOverridePos = target;
        _seekOverrideAt = Stopwatch.GetTimestamp();
        if (!_viewActive || _lyrics == null) return;
        UpdateTimer(forceStart: true);
        InvalidateVisual();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        if (_viewActive) UpdateTimer(forceStart: _isPlaying || _needsSnap);
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        _frame.Stop();
        base.OnDetachedFromVisualTree(e);
    }

    protected override Size MeasureOverride(Size availableSize)
    {
        double w = double.IsFinite(availableSize.Width) ? availableSize.Width : 0;
        double h = double.IsFinite(availableSize.Height) ? Math.Min(availableSize.Height, PreferredHeight) : PreferredHeight;
        return new Size(w, Math.Max(0, h));
    }

    protected override void OnPointerMoved(PointerEventArgs e)
    {
        base.OnPointerMoved(e);
        int idx = CanSeek ? HitTestLine(e.GetPosition(this).Y) : -1;
        if (idx != _hoveredLine)
        {
            _hoveredLine = idx;
            Cursor = idx >= 0 ? new Cursor(StandardCursorType.Hand) : Cursor.Default;
            InvalidateVisual();
        }
    }

    protected override void OnPointerExited(PointerEventArgs e)
    {
        base.OnPointerExited(e);
        if (_hoveredLine != -1)
        {
            _hoveredLine = -1;
            Cursor = Cursor.Default;
            InvalidateVisual();
        }
    }

    protected override void OnPointerPressed(PointerPressedEventArgs e)
    {
        base.OnPointerPressed(e);
        if (!CanSeek || _lyrics == null) return;
        if (!e.GetCurrentPoint(this).Properties.IsLeftButtonPressed) return;
        int idx = HitTestLine(e.GetPosition(this).Y);
        if (idx >= 0 && idx < _layouts.Count)
        {
            SeekRequested?.Invoke(_layouts[idx].Start);
            e.Handled = true;
        }
    }

    int HitTestLine(double y)
    {
        for (int i = 0; i < _layouts.Count; i++)
        {
            var line = _layouts[i];
            if (y >= line.HitTop && y <= line.HitBottom) return line.Index;
        }
        return -1;
    }

    TimeSpan CurrentPosition()
    {
        if (_seekOverridePos is { } target)
        {
            if (Stopwatch.GetElapsedTime(_seekOverrideAt).TotalSeconds < SeekOverrideSeconds)
                return target;
            _seekOverridePos = null;
        }
        return PositionProvider?.Invoke() ?? TimeSpan.Zero;
    }

    void UpdateTimer(bool forceStart)
    {
        if (!_viewActive || _lyrics == null || _lyrics.Lines.Count == 0)
        {
            _frame.Stop();
            return;
        }

        if (forceStart && !_frame.IsEnabled)
        {
            _lastFrame = Stopwatch.GetTimestamp();
            _frame.Start();
        }
    }

    void OnFrame()
    {
        if (!_viewActive || _lyrics == null || _lyrics.Lines.Count == 0)
        {
            _frame.Stop();
            return;
        }

        if (_layouts.Count == 0)
        {
            EnsureLayout(Bounds.Width);
            if (_layouts.Count == 0) return;
        }

        long now = Stopwatch.GetTimestamp();
        double dt = Math.Clamp(Stopwatch.GetElapsedTime(_lastFrame, now).TotalSeconds, 0.001, 0.05);
        _lastFrame = now;
        _clockSec += dt;

        var pos = CurrentPosition();
        var focus = ComputeFocusState(pos);
        UpdateTargets(focus, Bounds.Height > 0 ? Bounds.Height : PreferredHeight);

        bool moving = StepAnimations(dt, focus.ActiveIndex);
        InvalidateVisual();

        if (!_isPlaying && !moving && _seekOverridePos == null)
            _frame.Stop();
    }

    readonly record struct GapState(bool Active, int NextIndex, TimeSpan Start, TimeSpan End);
    readonly record struct FocusState(int ActiveIndex, GapState Gap);

    FocusState ComputeFocusState(TimeSpan pos)
    {
        if (_layouts.Count == 0) return new(-1, default);

        // Slight 60ms lookahead aligns gradient sweep with vocal attack.
        var effective = pos + TimeSpan.FromMilliseconds(60);
        var first = _layouts[0];

        if (effective < first.Start)
        {
            bool showIntroDots = first.Start.TotalSeconds >= IntroMinSeconds
                && (first.Start - pos).TotalSeconds > 0.15;
            return new(-1, new GapState(showIntroDots, 0, TimeSpan.Zero, first.Start));
        }

        int lo = 0, hi = _layouts.Count - 1, idx = 0;
        while (lo <= hi)
        {
            int mid = (lo + hi) >> 1;
            if (_layouts[mid].Start <= effective) { idx = mid; lo = mid + 1; }
            else hi = mid - 1;
        }

        var curr = _layouts[idx];
        if (idx + 1 < _layouts.Count)
        {
            var next = _layouts[idx + 1];
            TimeSpan currEnd = ResolveLineEnd(idx);
            double gapSeconds = (next.Start - currEnd).TotalSeconds;
            if (gapSeconds >= InstrumentalGapSeconds
                && pos > currEnd + TimeSpan.FromMilliseconds(350)
                && pos < next.Start - TimeSpan.FromMilliseconds(150))
            {
                return new(-1, new GapState(true, idx + 1, currEnd, next.Start));
            }
        }

        return new(idx, default);
    }

    TimeSpan ResolveLineEnd(int idx)
    {
        var line = _layouts[idx];
        if (line.End > line.Start) return line.End;
        if (line.HasSyllables && line.Syllables.Count > 0 && line.Syllables[^1].End > line.Start)
            return line.Syllables[^1].End;
        if (idx + 1 < _layouts.Count) return _layouts[idx + 1].Start;
        return _trackDuration > line.Start ? _trackDuration : line.Start + TimeSpan.FromSeconds(5);
    }

    void UpdateTargets(FocusState focus, double viewHeight)
    {
        double focalY = viewHeight * FocalRatio;
        if (focus.Gap.Active && focus.Gap.NextIndex < _layouts.Count)
        {
            // Place pulsing dots comfortably above the upcoming line.
            double dotCenterY = _layouts[focus.Gap.NextIndex].TopY - 22.0;
            _targetScrollY = dotCenterY - focalY;
        }
        else if (focus.ActiveIndex >= 0 && focus.ActiveIndex < _layouts.Count)
        {
            _targetScrollY = _layouts[focus.ActiveIndex].CenterY - focalY;
            _targetScrollY = Math.Min(_targetScrollY, _layouts[focus.ActiveIndex].TopY - 16.0);
        }
        else if (_layouts.Count > 0)
        {
            _targetScrollY = _layouts[0].CenterY - focalY;
        }
    }

    bool StepAnimations(double dt, int activeIndex)
    {
        if (_needsSnap)
        {
            _scrollY = _targetScrollY;
            for (int i = 0; i < _layouts.Count; i++)
                _layouts[i].Blend = i == activeIndex ? 1.0 : 0.0;
            _needsSnap = false;
            return false;
        }

        double scrollFactor = 1.0 - Math.Exp(-9.5 * dt);
        double blendFactor = 1.0 - Math.Exp(-11.0 * dt);

        _scrollY += (_targetScrollY - _scrollY) * scrollFactor;
        bool moving = Math.Abs(_targetScrollY - _scrollY) > 0.35;
        if (!moving) _scrollY = _targetScrollY;

        for (int i = 0; i < _layouts.Count; i++)
        {
            double target = i == activeIndex ? 1.0 : 0.0;
            double b = _layouts[i].Blend + (target - _layouts[i].Blend) * blendFactor;
            if (Math.Abs(target - b) > 0.005)
            {
                _layouts[i].Blend = b;
                moving = true;
            }
            else
            {
                _layouts[i].Blend = target;
            }
        }
        return moving;
    }

    void EnsureLayout(double width)
    {
        if (width <= 20) return;
        if (!_layoutDirty && Math.Abs(width - _layoutWidth) <= 1.0) return;

        _layoutDirty = false;
        _layoutWidth = width;
        _layouts.Clear();

        var lyrics = _lyrics;
        if (lyrics == null || lyrics.Lines.Count == 0) return;

        var culture = CultureInfo.CurrentCulture;
        double maxWidth = Math.Max(40, width - 6);
        double spaceWidth = MeasureSpaceWidth(culture);
        double rowHeight = Math.Ceiling(BaseFontSize * LineHeightFactor);
        double y = 0;

        for (int i = 0; i < lyrics.Lines.Count; i++)
        {
            var src = lyrics.Lines[i];
            var line = new LineLayout
            {
                Index = i,
                Start = src.Time,
                End = src.End,
                TopY = y,
            };

            if (lyrics.HasWordSync && src.Syllables is { Count: > 0 } syls)
            {
                line.HasSyllables = true;
                LayoutSyllableLine(line, syls, maxWidth, spaceWidth, rowHeight, culture);
            }
            else
            {
                line.HasSyllables = false;
                LayoutPlainLine(line, src.Text, maxWidth, rowHeight, culture);
            }

            _layouts.Add(line);
            y += line.Height + LineGap;
        }
        _needsSnap = true;
    }

    double MeasureSpaceWidth(CultureInfo culture)
    {
        var a = new FormattedText("a a", culture, FlowDirection.LeftToRight, _typeface, BaseFontSize, _litBrush);
        var b = new FormattedText("aa", culture, FlowDirection.LeftToRight, _typeface, BaseFontSize, _litBrush);
        double diff = a.Width - b.Width;
        return diff > 1.0 ? diff : BaseFontSize * 0.28;
    }

    void LayoutSyllableLine(
        LineLayout line,
        IReadOnlyList<LyricSyllable> syls,
        double maxWidth,
        double spaceWidth,
        double rowHeight,
        CultureInfo culture)
    {
        // Group contiguous syllables without whitespace into indivisible word clusters
        // so wrapping NEVER splits a multi-syllable word ("e" + "nough") across lines.
        var clusters = new List<List<SyllableLayout>>();
        var current = new List<SyllableLayout>();

        for (int i = 0; i < syls.Count; i++)
        {
            var s = syls[i];
            string raw = s.Text ?? "";
            if (raw.Length == 0) continue;

            bool hasLeadingSpace = char.IsWhiteSpace(raw[0]);
            bool hasTrailingSpace = char.IsWhiteSpace(raw[^1]);

            if (hasLeadingSpace && current.Count > 0)
            {
                // Keep the word boundary advance on the preceding syllable.
                var prev = current[^1];
                if (prev.AdvanceWidth <= prev.VisibleWidth + 0.5)
                    prev.AdvanceWidth += spaceWidth;
                clusters.Add(current);
                current = new List<SyllableLayout>();
            }

            string display = raw.Trim();
            if (display.Length == 0)
            {
                if (current.Count > 0)
                {
                    var prev = current[^1];
                    if (prev.AdvanceWidth <= prev.VisibleWidth + 0.5)
                        prev.AdvanceWidth += spaceWidth;
                    clusters.Add(current);
                    current = new List<SyllableLayout>();
                }
                continue;
            }

            var lit = new FormattedText(display, culture, FlowDirection.LeftToRight, _typeface, BaseFontSize, _litBrush);
            var dim = new FormattedText(display, culture, FlowDirection.LeftToRight, _typeface, BaseFontSize, _dimBrush);
            double visW = lit.Width;
            double advW = visW;
            if (hasTrailingSpace)
            {
                var full = new FormattedText(display + " ", culture, FlowDirection.LeftToRight, _typeface, BaseFontSize, _litBrush);
                advW = Math.Max(full.WidthIncludingTrailingWhitespace, visW + spaceWidth);
            }

            current.Add(new SyllableLayout
            {
                Start = s.Start,
                End = s.End,
                DisplayText = display,
                VisibleWidth = visW,
                AdvanceWidth = advW,
                Lit = lit,
                Dim = dim,
            });

            if (hasTrailingSpace)
            {
                clusters.Add(current);
                current = new List<SyllableLayout>();
            }
        }
        if (current.Count > 0) clusters.Add(current);

        double cursorX = 0;
        double cursorY = 0;
        foreach (var cluster in clusters)
        {
            double clusterVisW = 0;
            for (int i = 0; i < cluster.Count; i++)
                clusterVisW += i + 1 < cluster.Count ? cluster[i].AdvanceWidth : cluster[i].VisibleWidth;

            if (cursorX > 0 && cursorX + clusterVisW > maxWidth)
            {
                cursorX = 0;
                cursorY += rowHeight;
            }

            foreach (var sl in cluster)
            {
                sl.X = cursorX;
                sl.Y = cursorY;
                line.Syllables.Add(sl);
                cursorX += sl.AdvanceWidth;
            }
        }

        line.Height = Math.Max(rowHeight, cursorY + rowHeight);
    }

    void LayoutPlainLine(
        LineLayout line,
        string text,
        double maxWidth,
        double rowHeight,
        CultureInfo culture)
    {
        string[] words = text.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (words.Length == 0)
        {
            line.Height = rowHeight;
            return;
        }

        double cursorY = 0;
        string row = words[0];
        double rowW = new FormattedText(row, culture, FlowDirection.LeftToRight, _typeface, BaseFontSize, _litBrush).Width;

        for (int i = 1; i < words.Length; i++)
        {
            string candidate = row + " " + words[i];
            double candW = new FormattedText(candidate, culture, FlowDirection.LeftToRight, _typeface, BaseFontSize, _litBrush).Width;
            if (candW > maxWidth && rowW > 0)
            {
                line.PlainRowsLit.Add(new FormattedText(row, culture, FlowDirection.LeftToRight, _typeface, BaseFontSize, _litBrush));
                line.PlainRowYs.Add(cursorY);
                cursorY += rowHeight;
                row = words[i];
                rowW = new FormattedText(row, culture, FlowDirection.LeftToRight, _typeface, BaseFontSize, _litBrush).Width;
            }
            else
            {
                row = candidate;
                rowW = candW;
            }
        }

        line.PlainRowsLit.Add(new FormattedText(row, culture, FlowDirection.LeftToRight, _typeface, BaseFontSize, _litBrush));
        line.PlainRowYs.Add(cursorY);
        line.Height = Math.Max(rowHeight, cursorY + rowHeight);
    }

    public override void Render(DrawingContext dc)
    {
        double width = Bounds.Width;
        double height = Bounds.Height;
        if (width <= 10 || height <= 10 || _lyrics == null || _layouts.Count == 0) return;

        EnsureLayout(width);
        if (_layouts.Count == 0) return;
        if (_viewActive && _isPlaying && !_frame.IsEnabled)
            UpdateTimer(forceStart: true);

        var pos = CurrentPosition();
        var focus = ComputeFocusState(pos);
        UpdateTargets(focus, height);
        if (_needsSnap) StepAnimations(0.016, focus.ActiveIndex);

        using var clip = dc.PushClip(new Rect(0, 0, width, height));

        // Draw pulsing dots for intro or >3.5s instrumental gap.
        if (focus.Gap.Active && focus.Gap.NextIndex < _layouts.Count)
            DrawPulsingDots(dc, focus.Gap, pos);

        double focalY = height * FocalRatio;
        double halfBand = Math.Max(1, height * 0.58);

        for (int i = 0; i < _layouts.Count; i++)
        {
            var line = _layouts[i];
            double screenTop = line.TopY - _scrollY;
            double screenBottom = screenTop + line.Height;
            if (screenBottom < -24 || screenTop > height + 24)
            {
                line.HitTop = -1;
                line.HitBottom = -1;
                continue;
            }
            line.HitTop = screenTop - LineGap * 0.4;
            line.HitBottom = screenBottom + LineGap * 0.4;

            double blend = line.Blend;
            double scale = InactiveScale + (1.0 - InactiveScale) * blend;
            double distRatio = Math.Clamp(Math.Abs((screenTop + line.Height * 0.5) - focalY) / halfBand, 0, 1);

            // Base line opacity smoothly tapers off with distance from focal center.
            double inactiveOpacity = Math.Max(0.14, 0.44 * (1.0 - distRatio * 0.72));
            double lineOpacity = inactiveOpacity + (1.0 - inactiveOpacity) * blend;
            if (line.Index == _hoveredLine && blend < 0.5)
                lineOpacity = Math.Min(0.85, lineOpacity + 0.24);
            if (blend < 0.8)
            {
                double topFade = Math.Clamp((screenTop + 4.0) / 14.0, 0.0, 1.0);
                lineOpacity *= topFade;
            }

            double pivotY = line.Height * 0.5;
            var transform = Matrix.CreateTranslation(0, -pivotY)
                * Matrix.CreateScale(scale, scale)
                * Matrix.CreateTranslation(0, screenTop + pivotY);

            using var tx = dc.PushTransform(transform);
            using var op = dc.PushOpacity(lineOpacity);

            if (line.HasSyllables)
                DrawSyllableLine(dc, line, pos, blend);
            else
                DrawPlainLine(dc, line, blend);
        }
    }

    void DrawSyllableLine(DrawingContext dc, LineLayout line, TimeSpan pos, double blend)
    {
        var effective = pos + TimeSpan.FromMilliseconds(50);
        bool isActiveLine = blend > 0.15;

        for (int i = 0; i < line.Syllables.Count; i++)
        {
            var sl = line.Syllables[i];

            if (!isActiveLine)
            {
                dc.DrawText(sl.Lit, new Point(sl.X, sl.Y));
                continue;
            }

            double p;
            if (sl.End > sl.Start)
                p = Math.Clamp((effective - sl.Start).TotalMilliseconds / (sl.End - sl.Start).TotalMilliseconds, 0, 1);
            else
                p = effective >= sl.Start ? 1 : 0;

            if (p <= 0)
            {
                dc.DrawText(sl.Dim, new Point(sl.X, sl.Y));
            }
            else if (p >= 1)
            {
                double sinceEnd = sl.End > sl.Start ? (effective - sl.End).TotalSeconds : 1.0;
                double settleLift = sinceEnd is >= 0 and < 0.22
                    ? -0.55 * (1.0 - sinceEnd / 0.22) * blend
                    : 0;
                dc.DrawText(sl.Lit, new Point(sl.X, sl.Y + settleLift));
            }
            else
            {
                double lift = -1.6 * Math.Sin(p * Math.PI) * blend;
                double drawY = sl.Y + lift;

                // Subtle luminous bloom halo while the syllable is actively singing.
                double haloAlpha = 0.18 * Math.Sin(p * Math.PI) * blend;
                if (haloAlpha > 0.01)
                {
                    double cx = sl.X + sl.VisibleWidth * 0.5;
                    double cy = drawY + BaseFontSize * 0.55;
                    using var haloTx = dc.PushTransform(
                        Matrix.CreateTranslation(-cx, -cy)
                        * Matrix.CreateScale(1.03, 1.03)
                        * Matrix.CreateTranslation(cx, cy));
                    using var haloOp = dc.PushOpacity(haloAlpha);
                    dc.DrawText(sl.Lit, new Point(sl.X, drawY));
                }

                // Feathered left-to-right sweep brush spanning strictly the visible glyph box.
                const double feather = 0.22;
                double lead = p * (1.0 + feather);
                double solidStop = Math.Clamp(lead - feather, 0, 1);
                double fadeStop = Math.Clamp(lead, 0, 1);
                var sweep = new LinearGradientBrush
                {
                    StartPoint = new RelativePoint(0, 0, RelativeUnit.Relative),
                    EndPoint = new RelativePoint(1, 0, RelativeUnit.Relative),
                    GradientStops =
                    {
                        new GradientStop(Color.FromArgb(0xFF, _inkRgb.R, _inkRgb.G, _inkRgb.B), 0),
                        new GradientStop(Color.FromArgb(0xFF, _inkRgb.R, _inkRgb.G, _inkRgb.B), solidStop),
                        new GradientStop(Color.FromArgb(0x66, _inkRgb.R, _inkRgb.G, _inkRgb.B), fadeStop),
                        new GradientStop(Color.FromArgb(0x66, _inkRgb.R, _inkRgb.G, _inkRgb.B), 1),
                    },
                };
                var ft = new FormattedText(sl.DisplayText, CultureInfo.CurrentCulture, FlowDirection.LeftToRight, _typeface, BaseFontSize, sweep);
                dc.DrawText(ft, new Point(sl.X, drawY));
            }
        }
    }

    static void DrawPlainLine(DrawingContext dc, LineLayout line, double blend)
    {
        // Line-only lyrics: smoothly brighten as a whole (never fake word-by-word interpolation).
        double activeBoost = 0.72 + 0.28 * blend;
        using var boost = dc.PushOpacity(activeBoost);
        for (int i = 0; i < line.PlainRowsLit.Count; i++)
            dc.DrawText(line.PlainRowsLit[i], new Point(0, line.PlainRowYs[i]));
    }

    void DrawPulsingDots(DrawingContext dc, GapState gap, TimeSpan pos)
    {
        double totalMs = Math.Max(1, (gap.End - gap.Start).TotalMilliseconds);
        double elapsedMs = Math.Clamp((pos - gap.Start).TotalMilliseconds, 0, totalMs);
        double gapP = elapsedMs / totalMs;
        double remainingSec = Math.Max(0, (gap.End - pos).TotalSeconds);
        double fadeOut = remainingSec < 0.45 ? remainingSec / 0.45 : 1.0;
        double fadeIn = elapsedMs < 350 ? elapsedMs / 350.0 : 1.0;
        double baseOpacity = Math.Clamp(fadeIn * fadeOut, 0, 1);
        if (baseOpacity <= 0.01) return;

        double y = (_layouts[gap.NextIndex].TopY - 22.0) - _scrollY;
        const double radius = 3.8;
        const double spacing = 14.0;
        double startX = 10.0;

        for (int i = 0; i < 3; i++)
        {
            double dotP = Math.Clamp(gapP * 3.0 - i, 0, 1);
            double breathe = 1.0 + 0.16 * Math.Sin(_clockSec * 3.8 + i * 0.75);
            double r = radius * (0.9 + 0.15 * dotP) * breathe;
            double alpha = (0.28 + 0.68 * dotP) * baseOpacity;
            var brush = new SolidColorBrush(Color.FromArgb((byte)Math.Clamp(alpha * 255, 0, 255), _inkRgb.R, _inkRgb.G, _inkRgb.B));
            dc.DrawEllipse(brush, null, new Point(startX + i * spacing, y), r, r);
        }
    }
}
