using System;
using System.Threading;
using System.Threading.Tasks;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using Avalonia.Threading;
using Holm.App.Controls;
using WinNotch;

namespace Holm.App;

/// <summary>
/// Optional time-synced lyrics panel inside the expanded music player.
/// Powered by real word/syllable-synced APIs (LyricsPlus, Better Lyrics TTML, LRCLIB)
/// rendered with Apple Music-style 60 FPS animations inside a fixed-height card.
/// </summary>
public sealed partial class NotchWindow
{
    Border _lyricsCard = null!;
    AppleLyricsView _lyricsView = null!;
    CancellationTokenSource? _lyricsFetchCts;
    string? _lyricsTrackKey;
    SyncedLyrics? _currentLyrics;
    Color? _lyricsTint;

    static readonly IBrush LyricsStaticBackground = Look.Aero || Look.Prism
        ? HubTheme.ActionSurface
        : Look.Pick<IBrush>(Brushes.Transparent, Look.InkA(0x14));
    static readonly IBrush LyricsBorderBrush = Look.Aero ? HubTheme.Edge
        : Look.Instrument ? HubTheme.Line
        : Look.InkA(0x1C);

    void BuildLyrics()
    {
        _lyricsView = new AppleLyricsView
        {
            PositionProvider = () => _info?.CurrentPosition ?? TimeSpan.Zero,
        };
        _lyricsView.SeekRequested += target =>
        {
            if (_info is { CanSeek: true })
            {
                _media.Seek(target);
                _lyricsView.NotifySeek(target);
            }
        };

        _lyricsCard = new Border
        {
            Margin = new Thickness(0, 12, 0, 0),
            Padding = Look.Pick(new Thickness(12, 0), new Thickness(14, 0)),
            Height = AppleLyricsView.PreferredHeight,
            CornerRadius = new CornerRadius(Look.Pick(4, HubTheme.Round(14))),
            Background = LyricsStaticBackground,
            BorderBrush = LyricsBorderBrush,
            BorderThickness = new Thickness(1),
            ClipToBounds = true,
            IsVisible = false,
            Child = _lyricsView,
        };
        _mediaPanel.Children.Add(_lyricsCard);
    }

    void RefreshLyricsSurface(MediaInfo? info)
    {
        if (_lyricsCard == null) return;
        if (!Look.Current.Wash || info == null)
        {
            if (_lyricsTint.HasValue || !ReferenceEquals(_lyricsCard.Background, LyricsStaticBackground))
            {
                _lyricsTint = null;
                _lyricsCard.Background = LyricsStaticBackground;
                _lyricsCard.BorderBrush = LyricsBorderBrush;
            }
            return;
        }

        bool icy = _shownWinter.HasFlag(WinterFeature.MediaColors);
        Color c = icy
            ? (info.Art == null ? ((ISolidColorBrush)WinterArt.Ice).Color : WinterArt.IcyAccent(info.Accent))
            : info.Accent;
        if (_lyricsTint == c) return;
        _lyricsTint = c;
        _lyricsCard.Background = new LinearGradientBrush
        {
            StartPoint = new RelativePoint(0, 0, RelativeUnit.Relative),
            EndPoint = new RelativePoint(1, 1, RelativeUnit.Relative),
            GradientStops =
            {
                new GradientStop(Color.FromArgb(0x46, c.R, c.G, c.B), 0),
                new GradientStop(Color.FromArgb(0x22, (byte)(c.R / 2), (byte)(c.G / 2), (byte)(c.B / 2)), 1),
            },
        }.ToImmutable();
        _lyricsCard.BorderBrush = Look.InkA(0x18);
    }

    void SetLyrics(bool on)
    {
        _settings.Lyrics = on;
        _settings.Save();
        if (!on)
        {
            StopLyrics();
            if (_lyricsCard.IsVisible)
            {
                _lyricsCard.IsVisible = false;
                if (_state == NotchState.Expanded) ApplyState(animate: true);
            }
        }
        else
        {
            _lyricsTrackKey = null;
            RefreshLyricsForTrack();
        }
    }

    void StopLyrics()
    {
        _lyricsView?.SetPlaybackActive(viewActive: false, isPlaying: false);
        _lyricsView?.SetLyrics(null, TimeSpan.Zero);
        _lyricsFetchCts?.Cancel();
        _lyricsFetchCts?.Dispose();
        _lyricsFetchCts = null;
        _currentLyrics = null;
        _lyricsTrackKey = null;
    }

    void RefreshLyricsForTrack()
    {
        if (_lyricsCard == null) return;
        var info = _info;
        if (!_settings.Lyrics || !_settings.MediaControls || info == null
            || string.IsNullOrWhiteSpace(info.Title) || string.IsNullOrWhiteSpace(info.Artist))
        {
            _lyricsView.SetPlaybackActive(viewActive: false, isPlaying: false);
            if (_lyricsCard.IsVisible)
            {
                _lyricsCard.IsVisible = false;
                if (_state == NotchState.Expanded) ApplyState(animate: true);
            }
            return;
        }

        RefreshLyricsSurface(info);
        _lyricsView.CanSeek = info.CanSeek;

        string key = LyricsService.MakeTrackKey(info.Title, info.Artist);
        if (key == _lyricsTrackKey)
        {
            if (_state == NotchState.Expanded) _lyricsView.NotifyPositionChanged();
            UpdateLyricsTimerState();
            return;
        }

        _lyricsTrackKey = key;
        _currentLyrics = null;
        _lyricsView.SetPlaybackActive(viewActive: false, isPlaying: false);
        _lyricsView.SetLyrics(null, TimeSpan.Zero);
        if (_lyricsCard.IsVisible)
        {
            _lyricsCard.IsVisible = false;
            if (_state == NotchState.Expanded) ApplyState(animate: true);
        }

        if (SelfTestFolder != null) return;

        _lyricsFetchCts?.Cancel();
        _lyricsFetchCts?.Dispose();
        var cts = _lyricsFetchCts = new CancellationTokenSource();
        string title = info.Title, artist = info.Artist, album = info.Album;
        var duration = info.Duration;

        _ = Task.Run(async () =>
        {
            try
            {
                var lyrics = await LyricsService.FetchAsync(title, artist, album, duration, cts.Token).ConfigureAwait(false);
                if (cts.IsCancellationRequested) return;
                Dispatcher.UIThread.Post(() =>
                {
                    if (cts.IsCancellationRequested || _lyricsTrackKey != key || !_settings.Lyrics || !_settings.MediaControls) return;
                    _currentLyrics = lyrics;
                    bool show = lyrics != null && lyrics.Lines.Count > 0;
                    _lyricsCard.IsVisible = show;
                    _lyricsView.SetLyrics(show ? lyrics : null, _info?.Duration ?? duration);
                    UpdateLyricsTimerState();
                    if (_state == NotchState.Expanded) ApplyState(animate: true);
                });
            }
            catch { }
        });
    }

    void UpdateLyricsTimerState()
    {
        if (_lyricsView == null) return;
        bool active = _opened && !_hiddenForFullscreen && _state == NotchState.Expanded
            && _mediaPanel.IsVisible && _mainSection.IsVisible && !_clockFullView.IsVisible
            && _settings.Lyrics && _lyricsCard.IsVisible && _currentLyrics != null;
        _lyricsView.CanSeek = _info?.CanSeek == true;
        _lyricsView.SetPlaybackActive(active, _info?.IsPlaying == true);
    }

    void TickLyrics(bool resize = false)
    {
        if (!_settings.Lyrics || !_settings.MediaControls || _currentLyrics == null || _info == null || !_lyricsCard.IsVisible) return;
        _lyricsView.CanSeek = _info.CanSeek;
        _lyricsView.NotifyPositionChanged();
    }
}
