import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../net/account.dart';
import 'theme.dart';
import 'widgets.dart';

/// The Holm account: sign in, create an account, recover/reset a password, or manage the signed-in session.
Future<void> showAccount(BuildContext context, AppState state) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, MediaQuery.of(context).viewInsets.bottom + 28),
        child: ListenableBuilder(
          listenable: state,
          builder: (context, _) => state.account == null ? _AuthSheet(state) : _SignedIn(state),
        ),
      ),
    );

class _AuthSheet extends StatefulWidget {
  final AppState state;
  const _AuthSheet(this.state);

  @override
  State<_AuthSheet> createState() => _AuthSheetState();
}

enum _AuthView { signIn, create, forgot }

enum _ResetMode { recovery, email }

class _AuthSheetState extends State<_AuthSheet> {
  static const int _minPassword = AccountKeys.minPassword;

  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _recoveryCode = TextEditingController();
  final _emailCode = TextEditingController();
  final _passwordFocus = FocusNode();
  final _confirmFocus = FocusNode();

  _AuthView _view = _AuthView.signIn;
  _ResetMode _resetMode = _ResetMode.recovery;
  bool _emailCodeSent = false;
  bool _hidePassword = true;
  bool _hideConfirm = true;
  bool _agreed = false;
  String? _error;
  String? _notice;
  bool _showSignInHint = false;

  bool get _createMode => _view == _AuthView.create;

  @override
  void initState() {
    super.initState();
    _password.addListener(_onDraftChanged);
    _confirm.addListener(_onDraftChanged);
  }

  void _onDraftChanged() {
    if ((_createMode || _view == _AuthView.forgot) && mounted) setState(() {});
  }

  void _switchView(_AuthView view) {
    if (_view == view) return;
    setState(() {
      _view = view;
      _error = null;
      _notice = null;
      _showSignInHint = false;
      if (view == _AuthView.signIn) {
        _confirm.clear();
        _password.clear();
      }
      if (view == _AuthView.forgot) {
        _emailCodeSent = false;
        _password.clear();
        _confirm.clear();
      }
    });
  }

  void _switchResetMode(_ResetMode mode) {
    if (_resetMode == mode) return;
    setState(() {
      _resetMode = mode;
      _error = null;
      _notice = null;
      _password.clear();
      _confirm.clear();
    });
  }

  Future<void> _go() async {
    final mail = _email.text.trim();
    final pass = _password.text;
    if (!mail.contains('@') || mail.length < 5) {
      setState(() {
        _error = 'Type your email address.';
        _showSignInHint = false;
      });
      return;
    }
    if (_createMode) {
      if (pass.length < _minPassword) {
        setState(() {
          _error = 'The password needs at least $_minPassword characters.';
          _showSignInHint = false;
        });
        return;
      }
      if (pass != _confirm.text) {
        setState(() {
          _error = "The two passwords aren't the same.";
          _showSignInHint = false;
        });
        return;
      }
      if (!_agreed) {
        setState(() {
          _error = "Tick the box once you've read what the account keeps.";
          _showSignInHint = false;
        });
        return;
      }
    } else if (pass.isEmpty) {
      setState(() {
        _error = 'Type the password of your HolyNotch account.';
        _showSignInHint = false;
      });
      return;
    }

    setState(() {
      _error = null;
      _notice = null;
      _showSignInHint = false;
    });

    final error = _createMode ? await widget.state.signUp(mail, pass) : await widget.state.signIn(mail, pass);
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _error = error;
        _showSignInHint = _createMode && widget.state.lastAccountErrorCode == 'EMAIL_EXISTS';
      });
    } else {
      _password.clear();
      _confirm.clear();
    }
  }

  Future<void> _sendEmailCode() async {
    final mail = _email.text.trim();
    if (!mail.contains('@') || mail.length < 5) {
      setState(() {
        _error = 'Type your email address.';
        _notice = null;
      });
      return;
    }
    setState(() {
      _error = null;
      _notice = null;
    });
    final error = await widget.state.sendPasswordReset(mail);
    if (!mounted) return;
    if (error != null) {
      setState(() => _error = error);
    } else {
      setState(() {
        _emailCodeSent = true;
        _notice = 'If an account exists for that email, a 6-digit code was sent. It expires in 15 minutes.';
      });
    }
  }

  Future<void> _submitReset() async {
    final mail = _email.text.trim();
    final pass = _password.text;
    if (!mail.contains('@') || mail.length < 5) {
      setState(() => _error = 'Type your email address.');
      return;
    }
    if (_resetMode == _ResetMode.recovery) {
      if (RecoveryCode.tryNormalize(_recoveryCode.text) == null) {
        setState(() => _error = 'Type a valid recovery code (HN-REC-…).');
        return;
      }
    } else if (!RegExp(r'^\d{6}$').hasMatch(_emailCode.text.trim())) {
      setState(() => _error = 'Type the 6-digit code from the email.');
      return;
    }
    if (pass.length < _minPassword) {
      setState(() => _error = 'The password needs at least $_minPassword characters.');
      return;
    }
    if (pass != _confirm.text) {
      setState(() => _error = "The two passwords aren't the same.");
      return;
    }
    setState(() {
      _error = null;
      _notice = null;
    });
    final error = _resetMode == _ResetMode.recovery
        ? await widget.state.resetWithRecovery(mail, _recoveryCode.text, pass)
        : await widget.state.resetWithEmailCode(mail, _emailCode.text, pass);
    if (!mounted) return;
    if (error != null) {
      setState(() => _error = error);
    } else {
      _password.clear();
      _confirm.clear();
      _recoveryCode.clear();
      _emailCode.clear();
    }
  }

  @override
  void dispose() {
    _password.removeListener(_onDraftChanged);
    _confirm.removeListener(_onDraftChanged);
    _email.dispose();
    _password.dispose();
    _confirm.dispose();
    _recoveryCode.dispose();
    _emailCode.dispose();
    _passwordFocus.dispose();
    _confirmFocus.dispose();
    super.dispose();
  }

  Widget _passwordLengthHint() => _LengthHint(_password.text.length, _minPassword);

  Widget? _confirmMatchHint() => _ConfirmHint(_password.text, _confirm.text, _minPassword);

  Widget _errorBox(String message) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: HolmColors.red.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(message, style: const TextStyle(color: HolmColors.red, fontSize: 13.5)),
      );

  Widget _noticeBox(String message) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: HolmColors.green.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(message, style: const TextStyle(color: HolmColors.green, fontSize: 13.5)),
      );

  Widget _buildForgot(bool busy) {
    final confirmHint = _confirmMatchHint();
    final isEmail = _resetMode == _ResetMode.email;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('Reset password', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      Text(
        isEmail
            ? 'Reset with a 6-digit email code. Because your password encrypts cloud data, cloud sync data resets.'
            : 'Reset with your recovery code. Your encrypted friends and cloud sync data stay intact.',
        style: const TextStyle(color: HolmColors.dim, height: 1.35),
      ),
      const SizedBox(height: 14),
      SizedBox(
        width: double.infinity,
        child: SegmentedButton<_ResetMode>(
          segments: const [
            ButtonSegment<_ResetMode>(value: _ResetMode.recovery, label: Text('Recovery code')),
            ButtonSegment<_ResetMode>(value: _ResetMode.email, label: Text('Email code')),
          ],
          selected: {_resetMode},
          onSelectionChanged: busy ? null : (sel) => _switchResetMode(sel.first),
        ),
      ),
      const SizedBox(height: 14),
      TextField(
        controller: _email,
        enabled: !busy,
        keyboardType: TextInputType.emailAddress,
        textInputAction: TextInputAction.next,
        autofillHints: const [AutofillHints.email],
        autocorrect: false,
        decoration: const InputDecoration(hintText: 'Email'),
      ),
      const SizedBox(height: 10),
      if (!isEmail) ...[
        TextField(
          controller: _recoveryCode,
          enabled: !busy,
          autocorrect: false,
          enableSuggestions: false,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(hintText: 'Recovery code (HN-REC-…)'),
        ),
        const SizedBox(height: 10),
      ] else if (_emailCodeSent) ...[
        TextField(
          controller: _emailCode,
          enabled: !busy,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
          decoration: const InputDecoration(hintText: '6-digit code'),
        ),
        const SizedBox(height: 10),
      ],
      if (!isEmail || _emailCodeSent) ...[
        TextField(
          controller: _password,
          enabled: !busy,
          obscureText: _hidePassword,
          textInputAction: TextInputAction.next,
          autofillHints: const [AutofillHints.newPassword],
          decoration: InputDecoration(
            hintText: 'New password (at least $_minPassword characters)',
            suffixIcon: IconButton(
              icon: Icon(_hidePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined, color: HolmColors.dim),
              onPressed: () => setState(() => _hidePassword = !_hidePassword),
            ),
          ),
        ),
        _passwordLengthHint(),
        const SizedBox(height: 10),
        TextField(
          controller: _confirm,
          enabled: !busy,
          obscureText: _hideConfirm,
          textInputAction: TextInputAction.done,
          autofillHints: const [AutofillHints.newPassword],
          onSubmitted: (_) => _submitReset(),
          decoration: InputDecoration(
            hintText: 'Confirm new password',
            suffixIcon: IconButton(
              icon: Icon(_hideConfirm ? Icons.visibility_outlined : Icons.visibility_off_outlined, color: HolmColors.dim),
              onPressed: () => setState(() => _hideConfirm = !_hideConfirm),
            ),
          ),
        ),
        ?confirmHint,
      ],
      if (isEmail) ...[
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: HolmColors.raised, borderRadius: BorderRadius.circular(14)),
          child: const Text(
            'Warning: resetting by email wipes encrypted cloud sync data. Any signed-in PC keeps its local data and re-syncs once signed back in.',
            style: TextStyle(color: HolmColors.dim, fontSize: 12.5, height: 1.35),
          ),
        ),
      ],
      if (_notice != null) ...[const SizedBox(height: 10), _noticeBox(_notice!)],
      if (_error != null) ...[const SizedBox(height: 10), _errorBox(_error!)],
      const SizedBox(height: 14),
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        if (isEmail && !_emailCodeSent)
          PillButton(
            busy ? 'Sending code…' : 'Send code',
            icon: Icons.mail_outline_rounded,
            onPressed: busy ? null : _sendEmailCode,
          )
        else
          PillButton(
            busy ? 'Resetting…' : 'Reset password',
            icon: Icons.lock_reset_rounded,
            onPressed: busy ? null : _submitReset,
          ),
        if (isEmail && _emailCodeSent)
          TextButton(
            onPressed: busy ? null : _sendEmailCode,
            child: const Text('Send new code'),
          ),
        TextButton(
          onPressed: busy ? null : () => _switchView(_AuthView.signIn),
          child: const Text('Back to sign in'),
        ),
        if (busy)
          const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: HolmColors.accent)),
      ]),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final busy = widget.state.accountBusy;
    if (_view == _AuthView.forgot) {
      return SingleChildScrollView(child: _buildForgot(busy));
    }
    final confirmHint = _createMode ? _confirmMatchHint() : null;
    return SingleChildScrollView(
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('HolyNotch account', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        const Text(
          'Sync your friends and reach your PCs on any network.',
          style: TextStyle(color: HolmColors.dim, height: 1.35),
        ),
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment<bool>(value: false, label: Text('Sign in')),
              ButtonSegment<bool>(value: true, label: Text('Create account')),
            ],
            selected: {_createMode},
            onSelectionChanged: busy ? null : (sel) => _switchView(sel.first ? _AuthView.create : _AuthView.signIn),
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _email,
          enabled: !busy,
          keyboardType: TextInputType.emailAddress,
          textInputAction: TextInputAction.next,
          autofillHints: const [AutofillHints.email],
          autocorrect: false,
          onSubmitted: (_) => _passwordFocus.requestFocus(),
          decoration: const InputDecoration(hintText: 'Email'),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _password,
          focusNode: _passwordFocus,
          enabled: !busy,
          obscureText: _hidePassword,
          textInputAction: _createMode ? TextInputAction.next : TextInputAction.done,
          autofillHints: [_createMode ? AutofillHints.newPassword : AutofillHints.password],
          onSubmitted: (_) {
            if (_createMode && _confirm.text.isEmpty) {
              _confirmFocus.requestFocus();
            } else {
              _go();
            }
          },
          decoration: InputDecoration(
            hintText: _createMode ? 'Password (at least $_minPassword characters)' : 'Password',
            suffixIcon: IconButton(
              icon: Icon(_hidePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined, color: HolmColors.dim),
              onPressed: () => setState(() => _hidePassword = !_hidePassword),
            ),
          ),
        ),
        if (_createMode) ...[
          _passwordLengthHint(),
          const SizedBox(height: 10),
          TextField(
            controller: _confirm,
            focusNode: _confirmFocus,
            enabled: !busy,
            obscureText: _hideConfirm,
            textInputAction: TextInputAction.done,
            autofillHints: const [AutofillHints.newPassword],
            onSubmitted: (_) => _go(),
            decoration: InputDecoration(
              hintText: 'Confirm password',
              suffixIcon: IconButton(
                icon: Icon(_hideConfirm ? Icons.visibility_outlined : Icons.visibility_off_outlined, color: HolmColors.dim),
                onPressed: () => setState(() => _hideConfirm = !_hideConfirm),
              ),
            ),
          ),
          ?confirmHint,
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: HolmColors.raised,
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Text(
              'Encrypted on this phone first: HolyNotch sends only a derived login key and keeps your friends and sync data sealed on HolyNotch’s server. Save your recovery code after creating the account so you can reset your password without losing data.',
              style: TextStyle(color: HolmColors.dim, fontSize: 12.5, height: 1.35),
            ),
          ),
          const SizedBox(height: 4),
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: busy ? null : () => setState(() => _agreed = !_agreed),
            child: Row(children: [
              Checkbox(
                value: _agreed,
                onChanged: busy ? null : (v) => setState(() => _agreed = v == true),
              ),
              const Expanded(
                child: Text(
                  'I have read what the account keeps and agree',
                  style: TextStyle(fontSize: 13.5),
                ),
              ),
            ]),
          ),
        ] else ...[
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: busy ? null : () => _switchView(_AuthView.forgot),
              child: const Text('Forgot password?'),
            ),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 10),
          _errorBox(_error!),
          if (_showSignInHint) ...[
            const SizedBox(height: 6),
            TextButton(
              onPressed: busy ? null : () => _switchView(_AuthView.signIn),
              child: const Text('Sign in with this email'),
            ),
          ],
        ],
        const SizedBox(height: 14),
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          PillButton(
            busy ? (_createMode ? 'Creating account…' : 'Signing in…') : (_createMode ? 'Create account' : 'Sign in'),
            icon: _createMode ? Icons.person_add_alt_1_rounded : Icons.login_rounded,
            onPressed: busy ? null : _go,
          ),
          TextButton(
            onPressed: busy ? null : () => _switchView(_createMode ? _AuthView.signIn : _AuthView.create),
            child: Text(_createMode ? 'Already have an account? Sign in' : 'New here? Create account'),
          ),
          if (busy)
            const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: HolmColors.accent)),
        ]),
        if (!_createMode) ...[
          const SizedBox(height: 12),
          const Text(
            'Your password stays on this phone: HolyNotch only sends a key made from it, and your data is encrypted.',
            style: TextStyle(color: HolmColors.faint, fontSize: 12.5),
          ),
        ],
      ]),
    );
  }
}

class _LengthHint extends StatelessWidget {
  final int length;
  final int minLength;
  const _LengthHint(this.length, this.minLength);

  @override
  Widget build(BuildContext context) {
    final String text;
    final Color color;
    if (length == 0) {
      text = 'At least $minLength characters';
      color = HolmColors.dim;
    } else if (length < minLength) {
      text = '$length of $minLength characters';
      color = HolmColors.gold;
    } else {
      text = 'Password length looks good';
      color = HolmColors.green;
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6, left: 4),
      child: Text(text, style: TextStyle(color: color, fontSize: 12)),
    );
  }
}

class _ConfirmHint extends StatelessWidget {
  final String password;
  final String confirm;
  final int minLength;
  const _ConfirmHint(this.password, this.confirm, this.minLength);

  @override
  Widget build(BuildContext context) {
    if (confirm.isEmpty) return const SizedBox.shrink();
    final match = confirm == password;
    if (match && password.length < minLength) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 6, left: 4),
      child: Text(
        match ? 'Passwords match' : 'Passwords do not match.',
        style: TextStyle(color: match ? HolmColors.green : HolmColors.red, fontSize: 12),
      ),
    );
  }
}

class _RecoveryCodeCard extends StatefulWidget {
  final String code;
  final VoidCallback onDismiss;
  const _RecoveryCodeCard({required this.code, required this.onDismiss});

  @override
  State<_RecoveryCodeCard> createState() => _RecoveryCodeCardState();
}

class _RecoveryCodeCardState extends State<_RecoveryCodeCard> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (!mounted) return;
    setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: HolmColors.gold.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: HolmColors.gold.withValues(alpha: 0.45)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Row(children: [
            Icon(Icons.key_rounded, color: HolmColors.gold, size: 18),
            SizedBox(width: 8),
            Text('Save your recovery code', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
          ]),
          const SizedBox(height: 6),
          const Text(
            'Store this code somewhere safe. It is only shown once and lets you reset your password without losing encrypted data.',
            style: TextStyle(color: HolmColors.dim, fontSize: 12.5, height: 1.35),
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: HolmColors.raised,
              borderRadius: BorderRadius.circular(10),
            ),
            child: SelectableText(
              widget.code,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 14, fontWeight: FontWeight.w600, letterSpacing: 0.5),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            PillButton(_copied ? 'Copied' : 'Copy', icon: _copied ? Icons.check_rounded : Icons.copy_rounded, onPressed: _copy),
            PillButton('I saved it', primary: false, onPressed: widget.onDismiss),
          ]),
        ]),
      );
}

class _SignedIn extends StatefulWidget {
  final AppState state;
  const _SignedIn(this.state);

  @override
  State<_SignedIn> createState() => _SignedInState();
}

class _SignedInState extends State<_SignedIn> {
  static const int _minPassword = AccountKeys.minPassword;

  final _current = TextEditingController();
  final _next = TextEditingController();
  final _confirm = TextEditingController();
  bool _changingPassword = false;
  bool _hideCurrent = true;
  bool _hideNext = true;
  bool _hideConfirm = true;
  String? _statusMessage;
  bool _statusIsError = false;

  @override
  void initState() {
    super.initState();
    _next.addListener(_onDraftChanged);
    _confirm.addListener(_onDraftChanged);
  }

  void _onDraftChanged() {
    if (_changingPassword && mounted) setState(() {});
  }

  @override
  void dispose() {
    _next.removeListener(_onDraftChanged);
    _confirm.removeListener(_onDraftChanged);
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _signOut() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text(
          'Your friends and chats from the account leave this phone, and your PCs no longer reach it. They stay in the account.',
          style: TextStyle(color: HolmColors.dim),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Sign out')),
        ],
      ),
    );
    if (sure == true) widget.state.signOut();
  }

  Future<void> _newRecoveryCode() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Generate a new recovery code?'),
        content: const Text(
          'Your previous recovery code will stop working as soon as the new one is saved.',
          style: TextStyle(color: HolmColors.dim),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Generate')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => _statusMessage = null);
    final err = await widget.state.generateRecoveryCode();
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _statusMessage = err;
        _statusIsError = true;
      });
    }
  }

  Future<void> _savePassword() async {
    final cur = _current.text;
    final nxt = _next.text;
    if (cur.isEmpty) {
      setState(() {
        _statusMessage = 'Type your current password.';
        _statusIsError = true;
      });
      return;
    }
    if (nxt.length < _minPassword) {
      setState(() {
        _statusMessage = 'The password needs at least $_minPassword characters.';
        _statusIsError = true;
      });
      return;
    }
    if (nxt != _confirm.text) {
      setState(() {
        _statusMessage = "The two passwords aren't the same.";
        _statusIsError = true;
      });
      return;
    }
    setState(() => _statusMessage = null);
    final err = await widget.state.changePassword(cur, nxt);
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _statusMessage = err;
        _statusIsError = true;
      });
    } else {
      _current.clear();
      _next.clear();
      _confirm.clear();
      setState(() {
        _changingPassword = false;
        _statusMessage = 'Password changed.';
        _statusIsError = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final devices = state.ownDevices;
    final hasError = state.accountError != null;
    final busy = state.accountBusy;
    final pendingCode = state.pendingRecoveryCode;
    return SingleChildScrollView(
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('HolyNotch account', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w600)),
        const SizedBox(height: 14),
        if (pendingCode != null) ...[
          _RecoveryCodeCard(code: pendingCode, onDismiss: state.clearPendingRecoveryCode),
          const SizedBox(height: 14),
        ],
        HolmCard(
          margin: EdgeInsets.zero,
          child: Row(children: [
            Avatar(state.me.name, size: 44),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(state.me.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                Text(state.account!.email, style: const TextStyle(color: HolmColors.dim, fontSize: 13)),
              ]),
            ),
          ]),
        ),
        const SizedBox(height: 14),
        Text(
          state.accountError ??
              (devices.isEmpty
                  ? 'No other device of yours is online right now.'
                  : 'Online now: ${devices.map((d) => d.name).join(', ')}'),
          style: TextStyle(color: hasError ? HolmColors.red : HolmColors.dim),
        ),
        if (_statusMessage != null) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: (_statusIsError ? HolmColors.red : HolmColors.green).withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(_statusMessage!, style: TextStyle(color: _statusIsError ? HolmColors.red : HolmColors.green, fontSize: 13.5)),
          ),
        ],
        if (_changingPassword) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: HolmColors.raised, borderRadius: BorderRadius.circular(14)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Change password', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
              const SizedBox(height: 10),
              TextField(
                controller: _current,
                enabled: !busy,
                obscureText: _hideCurrent,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  hintText: 'Current password',
                  suffixIcon: IconButton(
                    icon: Icon(_hideCurrent ? Icons.visibility_outlined : Icons.visibility_off_outlined, color: HolmColors.dim),
                    onPressed: () => setState(() => _hideCurrent = !_hideCurrent),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _next,
                enabled: !busy,
                obscureText: _hideNext,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  hintText: 'New password (at least $_minPassword characters)',
                  suffixIcon: IconButton(
                    icon: Icon(_hideNext ? Icons.visibility_outlined : Icons.visibility_off_outlined, color: HolmColors.dim),
                    onPressed: () => setState(() => _hideNext = !_hideNext),
                  ),
                ),
              ),
              _LengthHint(_next.text.length, _minPassword),
              const SizedBox(height: 10),
              TextField(
                controller: _confirm,
                enabled: !busy,
                obscureText: _hideConfirm,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _savePassword(),
                decoration: InputDecoration(
                  hintText: 'Confirm new password',
                  suffixIcon: IconButton(
                    icon: Icon(_hideConfirm ? Icons.visibility_outlined : Icons.visibility_off_outlined, color: HolmColors.dim),
                    onPressed: () => setState(() => _hideConfirm = !_hideConfirm),
                  ),
                ),
              ),
              _ConfirmHint(_next.text, _confirm.text, _minPassword),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                PillButton(busy ? 'Saving…' : 'Save password', icon: Icons.check_rounded, onPressed: busy ? null : _savePassword),
                PillButton(
                  'Cancel',
                  primary: false,
                  onPressed: busy
                      ? null
                      : () {
                          _current.clear();
                          _next.clear();
                          _confirm.clear();
                          setState(() {
                            _changingPassword = false;
                            _statusMessage = null;
                          });
                        },
                ),
              ]),
            ]),
          ),
        ],
        const SizedBox(height: 16),
        Wrap(spacing: 8, runSpacing: 8, children: [
          PillButton(hasError ? 'Retry' : 'Update', icon: Icons.sync_rounded, primary: false, onPressed: busy ? null : () {
            state.refreshAccount();
            state.announceDevice(force: true);
          }),
          if (!_changingPassword)
            PillButton(
              'Change password',
              icon: Icons.password_rounded,
              primary: false,
              onPressed: busy ? null : () => setState(() {
                _changingPassword = true;
                _statusMessage = null;
              }),
            ),
          PillButton('New recovery code', icon: Icons.key_rounded, primary: false, onPressed: busy ? null : _newRecoveryCode),
          PillButton('Sign out', icon: Icons.logout_rounded, primary: false, onPressed: busy ? null : _signOut),
        ]),
      ]),
    );
  }
}
