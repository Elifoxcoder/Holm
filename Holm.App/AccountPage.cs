using System;
using System.Globalization;
using System.Threading;
using System.Threading.Tasks;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Input.Platform;
using Avalonia.Layout;
using Avalonia.Media;
using WinNotch;
using WinNotch.Account;

namespace Holm.App;

/// <summary>
/// The Holm account in the Holm window: what it keeps and how (the privacy statement), a two-mode sign-in or
/// account-creation flow, and once signed in the sync's state, Sync now, Sign out and Delete account.
/// </summary>
internal sealed class AccountPage : HubView
{
    /// <summary>The page it's on: the profile page (SettingsWindow's ProfileKey), under the profile.</summary>
    public const string Key = "profile";
    public const int MinPassword = AccountKeys.MinPassword;

    /// <summary>Shown before anyone signs up: what the account keeps, where, and who can read it.</summary>
    public const string Privacy =
        "A HolyNotch account is optional. It keeps your settings, profile, achievements and friends the same on every computer you sign in on.\n\n" +
        "What goes into it: the settings that mean the same everywhere (switches, clock, quiet hours, quick reactions), your profile " +
        "(name, status, color, picture), your achievements, your friends list, and your friends key and inbox, so friends reach you " +
        "with one friend code on every computer.\n\n" +
        "Encrypted here first: your password never leaves this computer. HolyNotch makes two keys of it; the HolyNotch server gets one to " +
        "check your sign-in, the other opens your data and stays on your computers. The account service stores your email address, " +
        "when you sync, and sealed data it can't read. The server sees your IP address, as any web service does.\n\n" +
        "Stays on this computer: notes, reminders, the shelf, chats, files, where the notch sits and on which display, the weather " +
        "place and your AI app.\n\n" +
        "Where: HolyNotch's own server (" + HolyNotchServer.Host + "), not Google and not Holm's servers.\n\n" +
        "You can delete the account and everything in it here at any time. You get a recovery code to reset a forgotten password " +
        "without losing your encrypted data. If you lose both, an email reset code lets you set a new password (cloud data resets " +
        "while each computer keeps its own copy).";

    enum ResetMode { None, Recovery, Email }

    readonly AccountService? _account;
    readonly AppSettings _settings;
    readonly Action? _notNow;
    readonly Border _host = new();
    CancellationTokenSource? _busy;
    bool _createMode;
    ResetMode _resetMode;
    bool _resetEmailSent;
    bool _changePwOpen;
    string _draftEmail = "";
    string? _signedInNotice;

    /// <param name="account">Null when this build has no account service.</param>
    /// <param name="settings">Remembers whether the sign-in card was closed with its cross.</param>
    /// <param name="notNow">Shown on the first-start offer: the person would rather not.</param>
    public AccountPage(AccountService? account, AppSettings settings, Action? notNow = null)
    {
        _account = account;
        _settings = settings;
        _notNow = notNow;
        Child = _host; // the profile page scrolls
        if (_account != null) _account.Changed += Render;
        Render();
    }

    public override void Detach()
    {
        if (_account != null) _account.Changed -= Render;
        _busy?.Cancel();
    }

    void Render()
    {
        var content = new StackPanel { Spacing = 14 };
        if (_account == null)
        {
            content.Children.Add(Card(Words(L10n.T("The HolyNotch account isn't part of this build."), dim: true)));
        }
        else if (_account.SignedIn)
        {
            _draftEmail = "";
            _resetMode = ResetMode.None;
            _resetEmailSent = false;
            SignedIn(content, _account);
        }
        // The first-start offer always shows the whole form; its cross is "Not now".
        else if (_settings.AccountHidden && _notNow == null) Hidden(content);
        else if (_resetMode != ResetMode.None) PasswordReset(content, _account);
        else SignedOut(content, _account);
        _host.Child = content;
    }

    void SetHidden(bool hidden)
    {
        _settings.AccountHidden = hidden;
        _settings.Save();
        Render();
    }

    void SwitchMode(bool createMode)
    {
        if (_createMode == createMode) return;
        _createMode = createMode;
        Render();
    }

    /// <summary>The sign-in card after its cross: one line and a way back.</summary>
    void Hidden(StackPanel content)
    {
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        var words = Words(L10n.T("HolyNotch account: keep your settings and friends on every computer."), dim: true);
        words.VerticalAlignment = VerticalAlignment.Center;
        row.Children.Add(words);
        var show = HubTheme.Action(L10n.T("Sign in…"));
        show.Margin = new Thickness(12, 0, 0, 0);
        show.Click += (_, _) => SetHidden(false);
        Grid.SetColumn(show, 1);
        row.Children.Add(show);
        content.Children.Add(Card(row));
    }

    /// <summary>A small round cross at the card's top right.</summary>
    static Border CloseCross(string tip, Action close)
    {
        var cross = new Border
        {
            Width = 26, Height = 26, CornerRadius = new CornerRadius(13), Background = HubTheme.Raised,
            Cursor = new Cursor(StandardCursorType.Hand), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top,
            Child = HubTheme.Glyph("", 10, HubTheme.Dim),
        };
        ToolTip.SetTip(cross, tip);
        cross.PointerEntered += (_, _) => cross.Background = HubTheme.Edge;
        cross.PointerExited += (_, _) => cross.Background = HubTheme.Raised;
        cross.PointerPressed += (_, e) => e.Handled = true;
        cross.PointerReleased += (_, _) => close();
        return cross;
    }

    // ───────────── Signed out: two-mode Sign in / Create account form ─────────────

    void SignedOut(StackPanel content, AccountService account)
    {
        var form = new StackPanel { Spacing = 10 };
        var heading = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        heading.Children.Add(new TextBlock { Text = L10n.T("Your HolyNotch, on every computer"), FontSize = 17, FontWeight = FontWeight.SemiBold });
        var cross = _notNow is { } notNow ? CloseCross(L10n.T("Not now"), notNow) : CloseCross(L10n.T("Close"), () => SetHidden(true));
        Grid.SetColumn(cross, 1);
        heading.Children.Add(cross);
        form.Children.Add(heading);
        form.Children.Add(Words(L10n.T("Sign in to sync settings, profile, friends and achievements."), dim: true));
        form.Children.Add(ModeSwitcher(_createMode, SwitchMode));

        var email = HubTheme.Field(L10n.T("Email"));
        email.Text = _draftEmail;
        email.TextChanged += (_, _) => _draftEmail = email.Text ?? "";

        var (passwordWrap, password) = PasswordField(L10n.T(_createMode ? "Password (at least 8 characters)" : "Password"));
        form.Children.Add(email);
        form.Children.Add(passwordWrap);

        TextBox? repeat = null;
        CheckBox? agree = null;

        if (_createMode)
        {
            var lengthHint = new TextBlock { Text = L10n.T("At least 8 characters"), FontSize = 11.5, Foreground = HubTheme.Dim, Margin = new Thickness(4, -4, 0, 0) };
            form.Children.Add(lengthHint);

            var (repeatWrap, repeatBox) = PasswordField(L10n.T("Confirm password"));
            repeat = repeatBox;
            form.Children.Add(repeatWrap);

            var mismatchHint = new TextBlock { FontSize = 11.5, IsVisible = false, Margin = new Thickness(4, -4, 0, 0) };
            form.Children.Add(mismatchHint);

            agree = new CheckBox { Content = L10n.T("I have read what the account keeps (below) and agree"), Foreground = Look.Ink };
            form.Children.Add(agree);

            void UpdateCreateHints() => UpdatePasswordHints(password.Text ?? "", repeat.Text ?? "", lengthHint, mismatchHint);
            password.TextChanged += (_, _) => UpdateCreateHints();
            repeat.TextChanged += (_, _) => UpdateCreateHints();
        }

        var message = Words("", dim: true);
        message.IsVisible = false;
        form.Children.Add(message);

        var switchToSignIn = HubTheme.Action(L10n.T("Sign in with this email"));
        switchToSignIn.HorizontalAlignment = HorizontalAlignment.Left;
        switchToSignIn.IsVisible = false;
        switchToSignIn.Click += (_, _) => SwitchMode(false);
        form.Children.Add(switchToSignIn);

        var actions = new WrapPanel { Orientation = Orientation.Horizontal };
        var submit = HubTheme.Action(L10n.T(_createMode ? "Create account" : "Sign in"), primary: true);
        submit.Margin = new Thickness(0, 0, 10, 6);
        actions.Children.Add(submit);

        var quickSwitch = HubTheme.Action(L10n.T(_createMode ? "Already have an account? Sign in" : "New here? Create account"));
        quickSwitch.Margin = new Thickness(0, 0, 10, 6);
        quickSwitch.Click += (_, _) => SwitchMode(!_createMode);
        actions.Children.Add(quickSwitch);

        if (!_createMode)
        {
            var forgot = HubTheme.Action(L10n.T("Forgot password?"));
            forgot.Margin = new Thickness(0, 0, 10, 6);
            forgot.Click += (_, _) => { _resetMode = ResetMode.Recovery; _resetEmailSent = false; Render(); };
            actions.Children.Add(forgot);
        }

        if (_notNow != null)
        {
            var later = HubTheme.Action(L10n.T("Not now"));
            later.Margin = new Thickness(0, 0, 0, 6);
            later.Click += (_, _) => _notNow();
            actions.Children.Add(later);
        }
        form.Children.Add(actions);
        content.Children.Add(Card(form));

        // The privacy statement in five lines; the whole of it one click away.
        var about = new StackPanel { Spacing = 4 };
        about.Children.Add(PrivacyHeading());
        foreach (string line in new[]
                 {
                     L10n.T("Settings, profile, achievements and friends, the same on every computer"),
                     L10n.T("Encrypted on this computer first: the server can't read it"),
                     L10n.T("Stored on HolyNotch's own server; it sees your email address"),
                     L10n.T("Notes, reminders, chats and files stay on each computer"),
                     L10n.T("Reset a forgotten password with your recovery code or email"),
                 })
            about.Children.Add(Words("•  " + line, dim: false));
        var whole = Words(L10n.T(Privacy), dim: false);
        whole.IsVisible = false;
        whole.Margin = new Thickness(0, 8, 0, 0);
        var more = HubTheme.Action(L10n.T("Read all"));
        more.Margin = new Thickness(0, 8, 0, 0);
        more.HorizontalAlignment = HorizontalAlignment.Left;
        more.Click += (_, _) => { whole.IsVisible = !whole.IsVisible; more.Content = whole.IsVisible ? L10n.T("Show less") : L10n.T("Read all"); };
        about.Children.Add(more);
        about.Children.Add(whole);
        content.Children.Add(Card(about));

        void Say(string text, bool problem, bool showSignInHint = false)
        {
            message.Text = text;
            message.Foreground = problem ? HubTheme.Red : HubTheme.Dim;
            message.IsVisible = text.Length > 0;
            switchToSignIn.IsVisible = showSignInHint;
        }

        async Task Run()
        {
            string mail = email.Text?.Trim() ?? "", pass = password.Text ?? "";
            if (!mail.Contains('@') || mail.Length < 5) { Say(L10n.T("Type your email address."), true); return; }
            if (pass.Length < MinPassword) { Say(L10n.Format("The password needs at least {0} characters.", MinPassword), true); return; }
            if (_createMode)
            {
                if (pass != (repeat?.Text ?? "")) { Say(L10n.T("The two passwords aren't the same."), true); return; }
                if (agree?.IsChecked != true) { Say(L10n.T("Tick the box once you've read what the account keeps."), true); return; }
            }
            _busy?.Cancel();
            var cts = _busy = new CancellationTokenSource();
            submit.IsEnabled = quickSwitch.IsEnabled = false;
            Say(_createMode ? L10n.T("Creating your account…") : L10n.T("Signing in…"), false);
            try
            {
                if (_createMode) await account.SignUpAsync(mail, pass, cts.Token);
                else await account.SignInAsync(mail, pass, cts.Token);
                // Changed has drawn the signed-in page already.
            }
            catch (AccountException ex)
            {
                Say(ex.Message, true, showSignInHint: _createMode && ex.Code == "EMAIL_EXISTS");
            }
            catch (OperationCanceledException) { }
            finally { submit.IsEnabled = quickSwitch.IsEnabled = true; }
        }

        submit.Click += async (_, _) => await Run();
        email.KeyDown += (_, e) =>
        {
            if (e.Key != Avalonia.Input.Key.Enter) return;
            e.Handled = true;
            if (!string.IsNullOrEmpty(password.Text) && (!_createMode || !string.IsNullOrEmpty(repeat?.Text)))
                _ = Run();
            else
                password.Focus();
        };
        password.KeyDown += (_, e) =>
        {
            if (e.Key != Avalonia.Input.Key.Enter) return;
            e.Handled = true;
            if (_createMode && repeat != null && string.IsNullOrEmpty(repeat.Text)) repeat.Focus();
            else _ = Run();
        };
        if (repeat != null)
        {
            repeat.KeyDown += (_, e) =>
            {
                if (e.Key != Avalonia.Input.Key.Enter) return;
                e.Handled = true;
                _ = Run();
            };
        }
    }

    static Border ModeSwitcher(bool createMode, Action<bool> onSelect)
    {
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions("*,*"), ColumnSpacing = 4 };
        var signInBtn = SegmentButton(L10n.T("Sign in"), !createMode, () => onSelect(false));
        var createBtn = SegmentButton(L10n.T("Create account"), createMode, () => onSelect(true));
        Grid.SetColumn(createBtn, 1);
        grid.Children.Add(signInBtn);
        grid.Children.Add(createBtn);
        return new Border
        {
            Background = Look.Aero ? HubTheme.Line : Look.InkA(0x14),
            CornerRadius = new CornerRadius(Look.Prism ? 16 : HubTheme.Round(9)),
            Padding = new Thickness(3),
            Child = grid,
        };
    }

    static Button SegmentButton(string label, bool active, Action onClick)
    {
        IBrush bg = active ? HubTheme.ActionFill : Brushes.Transparent;
        IBrush fg = active ? HubTheme.OnAccent : HubTheme.Dim;
        var button = new Button
        {
            Content = label,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Center,
            VerticalContentAlignment = VerticalAlignment.Center,
            MinHeight = 30,
            Padding = new Thickness(10, 5),
            FontSize = 12.5,
            FontWeight = active ? FontWeight.SemiBold : FontWeight.Medium,
            CornerRadius = new CornerRadius(Look.Prism ? 14 : HubTheme.Round(7)),
            BorderThickness = new Thickness(0),
            Background = bg,
            Foreground = fg,
            Cursor = new Cursor(StandardCursorType.Hand),
        };
        foreach (string state in new[] { "PointerOver", "Pressed", "Disabled" })
        {
            button.Resources["ButtonBackground" + state] = active ? bg : Look.InkA(0x0E);
            button.Resources["ButtonForeground" + state] = fg;
            button.Resources["ButtonBorderBrush" + state] = Brushes.Transparent;
        }
        button.Click += (_, _) => onClick();
        return button;
    }

    static (Control Wrapper, TextBox Box) PasswordField(string hint)
    {
        var box = HubTheme.Field(hint);
        box.PasswordChar = '•';
        box.Padding = new Thickness(10, 7, 36, 7);

        var glyph = HubTheme.Glyph("", 13, HubTheme.Dim);
        var toggle = new Button
        {
            Width = 26,
            Height = 26,
            Padding = new Thickness(0),
            Margin = new Thickness(0, 0, 5, 0),
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalContentAlignment = HorizontalAlignment.Center,
            VerticalContentAlignment = VerticalAlignment.Center,
            Background = Brushes.Transparent,
            BorderThickness = new Thickness(0),
            CornerRadius = new CornerRadius(HubTheme.Round(6)),
            Focusable = false,
            Cursor = new Cursor(StandardCursorType.Hand),
            Content = glyph,
        };
        foreach (string state in new[] { "PointerOver", "Pressed", "Disabled" })
        {
            toggle.Resources["ButtonBackground" + state] = Look.InkA(0x14);
            toggle.Resources["ButtonBorderBrush" + state] = Brushes.Transparent;
        }
        ToolTip.SetTip(toggle, L10n.T("Show password"));

        bool revealed = false;
        toggle.Click += (_, _) =>
        {
            revealed = !revealed;
            box.PasswordChar = revealed ? '\0' : '•';
            glyph.Text = revealed ? "" : "";
            glyph.Foreground = revealed ? Look.Ink : HubTheme.Dim;
            ToolTip.SetTip(toggle, L10n.T(revealed ? "Hide password" : "Show password"));
        };

        var panel = new Panel();
        panel.Children.Add(box);
        panel.Children.Add(toggle);
        return (panel, box);
    }

    // ───────────── Password reset (Recovery code / Email code) ─────────────

    void PasswordReset(StackPanel content, AccountService account)
    {
        var form = new StackPanel { Spacing = 10 };
        var heading = new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto") };
        heading.Children.Add(new TextBlock { Text = L10n.T("Reset password"), FontSize = 17, FontWeight = FontWeight.SemiBold });
        var back = HubTheme.Action(L10n.T("Back"));
        back.Click += (_, _) => { _resetMode = ResetMode.None; _resetEmailSent = false; Render(); };
        Grid.SetColumn(back, 1);
        heading.Children.Add(back);
        form.Children.Add(heading);

        var switcher = new Grid { ColumnDefinitions = new ColumnDefinitions("*,*"), ColumnSpacing = 4 };
        var recBtn = SegmentButton(L10n.T("Recovery code"), _resetMode == ResetMode.Recovery, () =>
        {
            if (_resetMode == ResetMode.Recovery) return;
            _resetMode = ResetMode.Recovery;
            Render();
        });
        var emailBtn = SegmentButton(L10n.T("Email code"), _resetMode == ResetMode.Email, () =>
        {
            if (_resetMode == ResetMode.Email) return;
            _resetMode = ResetMode.Email;
            Render();
        });
        Grid.SetColumn(emailBtn, 1);
        switcher.Children.Add(recBtn);
        switcher.Children.Add(emailBtn);
        form.Children.Add(new Border
        {
            Background = Look.Aero ? HubTheme.Line : Look.InkA(0x14),
            CornerRadius = new CornerRadius(Look.Prism ? 16 : HubTheme.Round(9)),
            Padding = new Thickness(3),
            Child = switcher,
        });

        var email = HubTheme.Field(L10n.T("Email"));
        email.Text = _draftEmail;
        email.TextChanged += (_, _) => _draftEmail = email.Text ?? "";
        form.Children.Add(email);

        var message = Words("", dim: true);
        message.IsVisible = false;
        void Say(string text, bool problem)
        {
            message.Text = text;
            message.Foreground = problem ? HubTheme.Red : HubTheme.Dim;
            message.IsVisible = text.Length > 0;
        }

        if (_resetMode == ResetMode.Recovery)
        {
            form.Children.Add(Words(L10n.T("Enter your recovery code to set a new password and keep all your synced data."), dim: true));
            var recField = HubTheme.Field("HN-REC-XXXX-XXXX-XXXX-XXXX-XXXX");
            form.Children.Add(recField);

            var (newPwWrap, newPw) = PasswordField(L10n.T("New password (at least 8 characters)"));
            var lengthHint = new TextBlock { Text = L10n.T("At least 8 characters"), FontSize = 11.5, Foreground = HubTheme.Dim, Margin = new Thickness(4, -4, 0, 0) };
            var (confirmWrap, confirmPw) = PasswordField(L10n.T("Confirm new password"));
            var mismatchHint = new TextBlock { FontSize = 11.5, IsVisible = false, Margin = new Thickness(4, -4, 0, 0) };
            void UpdateHints() => UpdatePasswordHints(newPw.Text ?? "", confirmPw.Text ?? "", lengthHint, mismatchHint);
            newPw.TextChanged += (_, _) => UpdateHints();
            confirmPw.TextChanged += (_, _) => UpdateHints();

            form.Children.Add(newPwWrap);
            form.Children.Add(lengthHint);
            form.Children.Add(confirmWrap);
            form.Children.Add(mismatchHint);
            form.Children.Add(message);

            var submit = HubTheme.Action(L10n.T("Reset password"), primary: true);
            submit.HorizontalAlignment = HorizontalAlignment.Left;
            submit.Click += async (_, _) =>
            {
                string mail = email.Text?.Trim() ?? "", code = recField.Text?.Trim() ?? "", pass = newPw.Text ?? "";
                if (!mail.Contains('@') || mail.Length < 5) { Say(L10n.T("Type your email address."), true); return; }
                if (!RecoveryCode.TryNormalize(code, out _)) { Say(L10n.T("That recovery code isn't valid."), true); return; }
                if (pass.Length < MinPassword) { Say(L10n.Format("The password needs at least {0} characters.", MinPassword), true); return; }
                if (pass != (confirmPw.Text ?? "")) { Say(L10n.T("The two passwords aren't the same."), true); return; }
                _busy?.Cancel();
                var cts = _busy = new CancellationTokenSource();
                submit.IsEnabled = false;
                Say(L10n.T("Resetting your password…"), false);
                try
                {
                    await account.ResetWithRecoveryAsync(mail, code, pass, cts.Token);
                }
                catch (AccountException ex) { Say(ex.Message, true); }
                catch (OperationCanceledException) { }
                finally { submit.IsEnabled = true; }
            };
            form.Children.Add(submit);
        }
        else
        {
            var note = Words(L10n.T("Email reset sets a new password and clears cloud-synced data. Local data on this computer stays and re-syncs."), dim: false);
            note.Foreground = HubTheme.Gold;
            form.Children.Add(note);

            if (!_resetEmailSent)
            {
                form.Children.Add(message);
                var sendBtn = HubTheme.Action(L10n.T("Send reset code"), primary: true);
                sendBtn.HorizontalAlignment = HorizontalAlignment.Left;
                sendBtn.Click += async (_, _) =>
                {
                    string mail = email.Text?.Trim() ?? "";
                    if (!mail.Contains('@') || mail.Length < 5) { Say(L10n.T("Type your email address."), true); return; }
                    _busy?.Cancel();
                    var cts = _busy = new CancellationTokenSource();
                    sendBtn.IsEnabled = false;
                    Say(L10n.T("Sending reset code…"), false);
                    try
                    {
                        await account.SendPasswordResetAsync(mail, cts.Token);
                        _resetEmailSent = true;
                        Render();
                    }
                    catch (AccountException ex) { Say(ex.Message, true); }
                    catch (OperationCanceledException) { }
                    finally { sendBtn.IsEnabled = true; }
                };
                form.Children.Add(sendBtn);
            }
            else
            {
                form.Children.Add(Words(L10n.T("If an account exists for this email, a 6-digit code was sent."), dim: true));
                var codeField = HubTheme.Field(L10n.T("6-digit code"));
                codeField.MaxLength = 6;
                var (newPwWrap, newPw) = PasswordField(L10n.T("New password (at least 8 characters)"));
                var lengthHint = new TextBlock { Text = L10n.T("At least 8 characters"), FontSize = 11.5, Foreground = HubTheme.Dim, Margin = new Thickness(4, -4, 0, 0) };
                var (confirmWrap, confirmPw) = PasswordField(L10n.T("Confirm new password"));
                var mismatchHint = new TextBlock { FontSize = 11.5, IsVisible = false, Margin = new Thickness(4, -4, 0, 0) };
                void UpdateHints() => UpdatePasswordHints(newPw.Text ?? "", confirmPw.Text ?? "", lengthHint, mismatchHint);
                newPw.TextChanged += (_, _) => UpdateHints();
                confirmPw.TextChanged += (_, _) => UpdateHints();

                form.Children.Add(codeField);
                form.Children.Add(newPwWrap);
                form.Children.Add(lengthHint);
                form.Children.Add(confirmWrap);
                form.Children.Add(mismatchHint);
                form.Children.Add(message);

                var actions = new WrapPanel { Orientation = Orientation.Horizontal };
                var submit = HubTheme.Action(L10n.T("Reset password"), primary: true);
                submit.Margin = new Thickness(0, 0, 10, 4);
                var resend = HubTheme.Action(L10n.T("Send another code"));
                resend.Margin = new Thickness(0, 0, 0, 4);
                resend.Click += (_, _) => { _resetEmailSent = false; Render(); };
                submit.Click += async (_, _) =>
                {
                    string mail = email.Text?.Trim() ?? "", code = codeField.Text?.Trim() ?? "", pass = newPw.Text ?? "";
                    if (!mail.Contains('@') || mail.Length < 5) { Say(L10n.T("Type your email address."), true); return; }
                    if (code.Length != 6) { Say(L10n.T("Enter the 6-digit code from your email."), true); return; }
                    if (pass.Length < MinPassword) { Say(L10n.Format("The password needs at least {0} characters.", MinPassword), true); return; }
                    if (pass != (confirmPw.Text ?? "")) { Say(L10n.T("The two passwords aren't the same."), true); return; }
                    _busy?.Cancel();
                    var cts = _busy = new CancellationTokenSource();
                    submit.IsEnabled = resend.IsEnabled = false;
                    Say(L10n.T("Resetting your password…"), false);
                    try
                    {
                        await account.ResetWithEmailCodeAsync(mail, code, pass, cts.Token);
                    }
                    catch (AccountException ex) { Say(ex.Message, true); }
                    catch (OperationCanceledException) { }
                    finally { submit.IsEnabled = resend.IsEnabled = true; }
                };
                actions.Children.Add(submit);
                actions.Children.Add(resend);
                form.Children.Add(actions);
            }
        }

        content.Children.Add(Card(form));
    }

    static void UpdatePasswordHints(string pass, string conf, TextBlock lengthHint, TextBlock mismatchHint)
    {
        if (pass.Length == 0)
        {
            lengthHint.Text = L10n.T("At least 8 characters");
            lengthHint.Foreground = HubTheme.Dim;
        }
        else if (pass.Length < MinPassword)
        {
            lengthHint.Text = L10n.Format("{0} of {1} characters", pass.Length, MinPassword);
            lengthHint.Foreground = HubTheme.Gold;
        }
        else
        {
            lengthHint.Text = L10n.T("Password length looks good");
            lengthHint.Foreground = HubTheme.Green;
        }

        if (conf.Length == 0)
        {
            mismatchHint.IsVisible = false;
        }
        else if (conf != pass)
        {
            mismatchHint.Text = L10n.T("Passwords do not match.");
            mismatchHint.Foreground = HubTheme.Red;
            mismatchHint.IsVisible = true;
        }
        else if (pass.Length >= MinPassword)
        {
            mismatchHint.Text = L10n.T("Passwords match");
            mismatchHint.Foreground = HubTheme.Green;
            mismatchHint.IsVisible = true;
        }
        else
        {
            mismatchHint.IsVisible = false;
        }
    }

    // ───────────── Signed in ─────────────

    void SignedIn(StackPanel content, AccountService account)
    {
        if (account.PendingRecoveryCode is { } recCode)
            content.Children.Add(RecoveryCodeBanner(account, recCode));

        var top = new StackPanel { Spacing = 6 };
        top.Children.Add(new TextBlock { Text = account.Email ?? L10n.T("Signed in"), FontSize = 17, FontWeight = FontWeight.SemiBold });
        string state = account.Syncing ? L10n.T("Syncing…")
            : account.Problem is { } problem ? problem
            : account.LastSync is { } at ? L10n.T("Synced ") + at.LocalDateTime.ToString("d MMM, HH:mm", CultureInfo.CurrentCulture)
            : L10n.T("Not synced yet");
        var status = Words(state, dim: account.Problem == null);
        if (account.Problem != null) status.Foreground = HubTheme.Red;
        top.Children.Add(status);
        if (_signedInNotice != null)
        {
            var notice = Words(_signedInNotice, dim: false);
            notice.Foreground = HubTheme.Green;
            top.Children.Add(notice);
        }
        top.Children.Add(Words(L10n.T("Syncs settings, profile, friends and achievements. Data is encrypted before upload."), dim: true));

        var actions = new WrapPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 8, 0, 0) };
        var sync = HubTheme.Action(L10n.T(account.Problem != null ? "Retry sync" : "Sync now"), primary: true);
        sync.Margin = new Thickness(0, 0, 10, 4);
        sync.IsEnabled = !account.Syncing;
        sync.Click += async (_, _) => await account.SyncAsync(CancellationToken.None);
        var changePw = HubTheme.Action(L10n.T("Change password"));
        changePw.Margin = new Thickness(0, 0, 10, 4);
        changePw.Click += (_, _) => { _signedInNotice = null; _changePwOpen = !_changePwOpen; Render(); };
        var newRec = HubTheme.Action(L10n.T("New recovery code"));
        newRec.Margin = new Thickness(0, 0, 10, 4);
        newRec.Click += (_, _) => Ask(L10n.T("Create a new recovery code?"),
            L10n.T("Replaces your previous recovery code. Save the new one somewhere safe."),
            (L10n.T("Cancel"), () => { }), (L10n.T("Generate"), () => _ = NewRecoveryAsync(account)));
        var signOut = HubTheme.Action(L10n.T("Sign out"));
        signOut.Margin = new Thickness(0, 0, 10, 4);
        signOut.Click += (_, _) => Ask(L10n.T("Sign out?"),
            L10n.T("Sync stops here. Local and account data stay saved."),
            (L10n.T("Cancel"), () => { }), (L10n.T("Sign out"), account.SignOut));
        var delete = HubTheme.Action(L10n.T("Delete account…"));
        delete.Margin = new Thickness(0, 0, 0, 4);
        delete.Foreground = HubTheme.Red;
        delete.Click += (_, _) => Ask(L10n.T("Delete your HolyNotch account?"),
            L10n.T("Permanently deletes the account. Each device keeps its local data."),
            (L10n.T("Cancel"), () => { }), (L10n.T("Delete"), () => _ = DeleteAsync(account)));
        actions.Children.Add(sync);
        actions.Children.Add(changePw);
        actions.Children.Add(newRec);
        actions.Children.Add(signOut);
        actions.Children.Add(delete);
        top.Children.Add(actions);
        content.Children.Add(Card(top));

        if (_changePwOpen)
            content.Children.Add(ChangePasswordCard(account));

        var what = new StackPanel { Spacing = 4 };
        what.Children.Add(PrivacyHeading());
        foreach (string line in new[]
                 {
                     L10n.T("Settings that mean the same on every computer"),
                     L10n.T("Your profile: name, status, color and picture"),
                     L10n.T("Your achievements"),
                     L10n.T("Your friends and your friends key"),
                 })
            what.Children.Add(Words("•  " + line, dim: false));
        what.Children.Add(Words(L10n.T("Notes, reminders, the shelf, chats and files stay on each computer."), dim: false));
        content.Children.Add(Card(what));
    }

    Border RecoveryCodeBanner(AccountService account, string recCode)
    {
        var panel = new StackPanel { Spacing = 8 };
        var title = new TextBlock { Text = L10n.T("Save your recovery code"), FontSize = 15, FontWeight = FontWeight.SemiBold, Foreground = HubTheme.Gold };
        panel.Children.Add(title);
        panel.Children.Add(Words(L10n.T("Keep this code somewhere safe. It lets you reset a forgotten password without losing your synced data. It won't be shown again."), dim: false));

        var codeBox = new TextBox
        {
            Text = recCode,
            IsReadOnly = true,
            FontFamily = new FontFamily("Consolas, Cascadia Mono, monospace"),
            FontSize = 14,
            FontWeight = FontWeight.SemiBold,
            Padding = new Thickness(12, 8),
            CornerRadius = new CornerRadius(HubTheme.Round(8)),
            Background = HubTheme.Raised,
            BorderBrush = HubTheme.Gold,
            BorderThickness = new Thickness(1),
            Foreground = Look.Ink,
        };
        panel.Children.Add(codeBox);

        var buttons = new WrapPanel { Orientation = Orientation.Horizontal };
        var copy = HubTheme.Action(L10n.T("Copy"), primary: true);
        copy.Margin = new Thickness(0, 0, 10, 4);
        copy.Click += async (_, _) =>
        {
            try
            {
                if (TopLevel.GetTopLevel(this)?.Clipboard is { } clipboard)
                {
                    await clipboard.SetTextAsync(recCode);
                    copy.Content = L10n.T("Copied");
                }
            }
            catch { }
        };
        var dismiss = HubTheme.Action(L10n.T("I saved it"));
        dismiss.Margin = new Thickness(0, 0, 0, 4);
        dismiss.Click += (_, _) => account.ClearPendingRecoveryCode();
        buttons.Children.Add(copy);
        buttons.Children.Add(dismiss);
        panel.Children.Add(buttons);

        var card = Card(panel);
        card.BorderBrush = HubTheme.Gold;
        card.BorderThickness = new Thickness(1.5);
        return card;
    }

    Border ChangePasswordCard(AccountService account)
    {
        var panel = new StackPanel { Spacing = 10 };
        panel.Children.Add(new TextBlock { Text = L10n.T("Change password"), FontSize = 15, FontWeight = FontWeight.SemiBold });

        var (curWrap, curPw) = PasswordField(L10n.T("Current password"));
        var (newWrap, newPw) = PasswordField(L10n.T("New password (at least 8 characters)"));
        var lengthHint = new TextBlock { Text = L10n.T("At least 8 characters"), FontSize = 11.5, Foreground = HubTheme.Dim, Margin = new Thickness(4, -4, 0, 0) };
        var (confWrap, confPw) = PasswordField(L10n.T("Confirm new password"));
        var mismatchHint = new TextBlock { FontSize = 11.5, IsVisible = false, Margin = new Thickness(4, -4, 0, 0) };
        void UpdateHints() => UpdatePasswordHints(newPw.Text ?? "", confPw.Text ?? "", lengthHint, mismatchHint);
        newPw.TextChanged += (_, _) => UpdateHints();
        confPw.TextChanged += (_, _) => UpdateHints();

        var message = Words("", dim: true);
        message.IsVisible = false;
        void Say(string text, bool problem)
        {
            message.Text = text;
            message.Foreground = problem ? HubTheme.Red : HubTheme.Dim;
            message.IsVisible = text.Length > 0;
        }

        var buttons = new WrapPanel { Orientation = Orientation.Horizontal };
        var save = HubTheme.Action(L10n.T("Save password"), primary: true);
        save.Margin = new Thickness(0, 0, 10, 4);
        var cancel = HubTheme.Action(L10n.T("Cancel"));
        cancel.Margin = new Thickness(0, 0, 0, 4);
        cancel.Click += (_, _) => { _changePwOpen = false; Render(); };

        save.Click += async (_, _) =>
        {
            string cur = curPw.Text ?? "", pass = newPw.Text ?? "";
            if (cur.Length == 0) { Say(L10n.T("Type your current password."), true); return; }
            if (pass.Length < MinPassword) { Say(L10n.Format("The password needs at least {0} characters.", MinPassword), true); return; }
            if (pass != (confPw.Text ?? "")) { Say(L10n.T("The two passwords aren't the same."), true); return; }
            _busy?.Cancel();
            var cts = _busy = new CancellationTokenSource();
            save.IsEnabled = cancel.IsEnabled = false;
            Say(L10n.T("Changing password…"), false);
            try
            {
                await account.ChangePasswordAsync(cur, pass, cts.Token);
                _changePwOpen = false;
                _signedInNotice = L10n.T("Password updated.");
                Render();
            }
            catch (AccountException ex) { Say(ex.Message, true); }
            catch (OperationCanceledException) { }
            finally { save.IsEnabled = cancel.IsEnabled = true; }
        };

        buttons.Children.Add(save);
        buttons.Children.Add(cancel);

        panel.Children.Add(curWrap);
        panel.Children.Add(newWrap);
        panel.Children.Add(lengthHint);
        panel.Children.Add(confWrap);
        panel.Children.Add(mismatchHint);
        panel.Children.Add(message);
        panel.Children.Add(buttons);
        return Card(panel);
    }

    async Task NewRecoveryAsync(AccountService account)
    {
        try
        {
            _signedInNotice = null;
            await account.GenerateRecoveryCodeAsync(CancellationToken.None);
        }
        catch (AccountException ex) { Ask(L10n.T("Couldn't create recovery code"), ex.Message, ("OK", () => { })); }
    }

    async Task DeleteAsync(AccountService account)
    {
        try { await account.DeleteAsync(CancellationToken.None); }
        catch (AccountException ex) { Ask(L10n.T("Couldn't delete the account"), ex.Message, ("OK", () => { })); }
    }

    /// <summary>Asks in the Holm window's own dialog.</summary>
    void Ask(string title, string message, params (string Label, Action Run)[] choices)
    {
        if (TopLevel.GetTopLevel(this) is SettingsWindow window) window.ShowDialog(title, message, choices);
    }

    static Border Card(Control child) => new()
    {
        // Light desktops can wash out white text through a dark glass card.
        Background = Look.Current.Glass && Look.Current.IsDark ? HubTheme.Raised : HubTheme.Card,
        CornerRadius = new CornerRadius(12), Padding = new Thickness(18), Child = child,
    };

    static TextBlock PrivacyHeading()
    {
        var heading = HubTheme.Caption(L10n.T("What the account keeps"));
        heading.Foreground = Look.Ink;
        return heading;
    }

    static TextBlock Words(string text, bool dim) => new()
    {
        Text = text, TextWrapping = TextWrapping.Wrap, FontSize = 13, Foreground = dim ? HubTheme.Dim : Look.Ink,
    };
}
