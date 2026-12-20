import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import 'theme.dart';
import 'widgets.dart';

/// The Holm account: sign in or create an account with email and password, or view/manage the signed-in session.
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

class _AuthSheetState extends State<_AuthSheet> {
  static const int _minPassword = 10;

  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _passwordFocus = FocusNode();
  final _confirmFocus = FocusNode();

  bool _createMode = false;
  bool _hidePassword = true;
  bool _hideConfirm = true;
  bool _agreed = false;
  String? _error;
  bool _showSignInHint = false;

  @override
  void initState() {
    super.initState();
    _password.addListener(_onDraftChanged);
    _confirm.addListener(_onDraftChanged);
  }

  void _onDraftChanged() {
    if (_createMode && mounted) setState(() {});
  }

  void _switchMode(bool createMode) {
    if (_createMode == createMode) return;
    setState(() {
      _createMode = createMode;
      _error = null;
      _showSignInHint = false;
      if (!createMode) _confirm.clear();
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
      _showSignInHint = false;
    });

    final error = _createMode
        ? await widget.state.signUp(mail, pass)
        : await widget.state.signIn(mail, pass);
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

  @override
  void dispose() {
    _password.removeListener(_onDraftChanged);
    _confirm.removeListener(_onDraftChanged);
    _email.dispose();
    _password.dispose();
    _confirm.dispose();
    _passwordFocus.dispose();
    _confirmFocus.dispose();
    super.dispose();
  }

  Widget _passwordLengthHint() {
    final len = _password.text.length;
    final String text;
    final Color color;
    if (len == 0) {
      text = 'At least $_minPassword characters';
      color = HolmColors.dim;
    } else if (len < _minPassword) {
      text = '$len of $_minPassword characters';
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

  Widget? _confirmMatchHint() {
    final conf = _confirm.text;
    final pass = _password.text;
    if (conf.isEmpty) return null;
    final bool match = conf == pass;
    if (match && pass.length < _minPassword) return null;
    return Padding(
      padding: const EdgeInsets.only(top: 6, left: 4),
      child: Text(
        match ? 'Passwords match' : 'Passwords do not match.',
        style: TextStyle(color: match ? HolmColors.green : HolmColors.red, fontSize: 12),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final busy = widget.state.accountBusy;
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
            onSelectionChanged: busy ? null : (sel) => _switchMode(sel.first),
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
              'Encrypted on this phone first: HolyNotch sends only a derived login key and keeps your friends and sync data sealed on HolyNotch’s server. A forgotten password cannot be reset.',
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
        ],
        if (_error != null) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: HolmColors.red.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(_error!, style: const TextStyle(color: HolmColors.red, fontSize: 13.5)),
          ),
          if (_showSignInHint) ...[
            const SizedBox(height: 6),
            TextButton(
              onPressed: busy ? null : () => _switchMode(false),
              child: const Text('Sign in with this email'),
            ),
          ],
        ],
        const SizedBox(height: 14),
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          PillButton(
            busy
                ? (_createMode ? 'Creating account…' : 'Signing in…')
                : (_createMode ? 'Create account' : 'Sign in'),
            icon: _createMode ? Icons.person_add_alt_1_rounded : Icons.login_rounded,
            onPressed: busy ? null : _go,
          ),
          TextButton(
            onPressed: busy ? null : () => _switchMode(!_createMode),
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

class _SignedIn extends StatelessWidget {
  final AppState state;
  const _SignedIn(this.state);

  Future<void> _signOut(BuildContext context) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text(
            'Your friends and chats from the account leave this phone, and your PCs no longer reach it. They stay in the account.',
            style: TextStyle(color: HolmColors.dim)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Sign out')),
        ],
      ),
    );
    if (sure == true) state.signOut();
  }

  @override
  Widget build(BuildContext context) {
    final devices = state.ownDevices;
    final hasError = state.accountError != null;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('HolyNotch account', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w600)),
      const SizedBox(height: 14),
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
      const SizedBox(height: 16),
      Wrap(spacing: 8, runSpacing: 8, children: [
        PillButton(hasError ? 'Retry' : 'Update', icon: Icons.sync_rounded, primary: false, onPressed: () {
          state.refreshAccount();
          state.announceDevice(force: true);
        }),
        PillButton('Sign out', icon: Icons.logout_rounded, primary: false, onPressed: () => _signOut(context)),
      ]),
    ]);
  }
}
