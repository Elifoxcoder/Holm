using System;
using Avalonia.Threading;
using Holm.Platform;
using WinNotch;

namespace Holm.App;

/// <summary>
/// The keyboard shortcut (Ctrl+H unless chosen in Settings › General) opens the notch from anywhere, and closes it again
/// (the WPF app's MainWindow.HotKey.cs). The system hands the combination to Holm alone while it is registered.
/// With "Hide the notch" on, the notch is out of sight entirely (pop-outs too) and the mouse doesn't open it: the
/// shortcut shows it open, and closing it (the shortcut, Esc, a click elsewhere) hides it again.
/// </summary>
public sealed partial class NotchWindow
{
    IHotKeyPlatform _hotKey = null!;
    /// <summary>Hidden notch: shown now because the shortcut opened it.</summary>
    bool _shownByShortcut;
    /// <summary>The shortcut couldn't be registered: a hidden notch stays visible, or nothing could ever open it.</summary>
    bool _hotKeyFailed;

    HotKeyCombo Shortcut => HotKeyCombo.Parse(_settings.HotKeyCombo);

    /// <summary>The notch is hidden on purpose right now (not for a fullscreen app).</summary>
    bool HiddenByChoice => _settings.HideNotch && !_shownByShortcut && !_hotKeyFailed;

    void InitHotKey(IPlatformServices platform)
    {
        _hotKey = platform.HotKey;
        _hotKey.Pressed += () => Dispatcher.UIThread.Post(ToggleFromKeyboard);
    }

    void StartHotKey()
    {
        _hotKey.Stop();
        _hotKeyFailed = false;
        // With the notch hidden, the shortcut is the only way in: on whatever the switch says.
        if (!_settings.HotKey && !_settings.HideNotch) return;
        if (_hotKey.Start(Shortcut)) return;
        Diag.Log($"{Shortcut} is taken by another app");
        _hotKeyFailed = true;
        if (_settings.HideNotch) ShowPeek("", $"{Shortcut} is taken by another app", "The notch stays visible · choose another shortcut in Settings", null, seconds: 8);
    }

    /// <summary>The shortcut: open the notch, or close it if it's open.</summary>
    void ToggleFromKeyboard()
    {
        _expandDelay.Stop();
        _collapseDelay.Stop();
        if (_settings.HideNotch && !_hovered)
        {
            if (_hiddenForFullscreen) return;
            _shownByShortcut = true;
            ShowNotchWindow();
            SetExpanded(true);
            return;
        }
        if (_hovered)
        {
            EndTyping();
            SetExpanded(false); // hidden mode: hides the window again once it has closed (AfterCollapse)
        }
        else SetExpanded(true); // stays open until the shortcut again or the mouse comes and goes
    }

    /// <summary>Called when the notch has just closed: a hidden notch goes out of sight again after its closing motion.</summary>
    void HideAgainAfterCollapse()
    {
        if (!_settings.HideNotch || !_shownByShortcut) return;
        _shownByShortcut = false;
        DispatcherTimer.RunOnce(() => { if (HiddenByChoice && !_hovered) Hide(); }, TimeSpan.FromMilliseconds(380));
    }

    void ShowNotchWindow()
    {
        if (IsVisible) return;
        Show();
        PositionWindow();
        if (TryGetPlatformHandle() is { } handle) _platform.MakeOverlay(handle.Handle);
        UpdateHitRegion(_shapeW, _shapeH, _shapeScale);
    }

    /// <summary>Shows or hides the notch as "Hide the notch" says (at start, and when the switch or the shortcut changes).</summary>
    void ApplyHideNotch()
    {
        if (_hiddenForFullscreen) return;
        if (HiddenByChoice)
        {
            if (_hovered) SetExpanded(false);
            _peekActive = false;
            Hide();
        }
        else ShowNotchWindow();
    }

    void SetHotKey(bool on)
    {
        _settings.HotKey = on;
        _settings.Save();
        StartHotKey();
    }

    void SetHideNotch(bool on)
    {
        _settings.HideNotch = on;
        _settings.Save();
        _shownByShortcut = false;
        StartHotKey();
        ApplyHideNotch();
        Diag.Log(on ? $"Notch hidden; {Shortcut} shows it" : "Notch visible again");
    }

    /// <summary>Settings › General › Change: records a new shortcut, registers it, and keeps the old one if it is taken.</summary>
    async void ChangeShortcut()
    {
        var old = Shortcut;
        _hotKey.Stop(); // pressing the old one in the dialog must not toggle the notch
        var picked = await ShortcutWindow.AskAsync(_settingsWindow, old);
        if (picked == null || picked == old) { StartHotKey(); return; }
        _settings.HotKeyCombo = picked.ToString();
        StartHotKey();
        if (_hotKeyFailed)
        {
            _settings.HotKeyCombo = old.ToString();
            StartHotKey();
            ShowPeek("", $"{picked} is taken by another app", $"The shortcut stays {old}", null, seconds: 6);
            return;
        }
        _settings.Save();
        Diag.Log($"Shortcut is now {picked}");
        if (!HiddenByChoice) ShowPeek("", $"Shortcut: {picked}", "Opens and closes the notch from anywhere", null, seconds: 4);
    }
}
