import 'dart:math' as math;
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../net/extranet.dart';
import '../notch/activities.dart';
import '../notch/cover.dart';
import '../notch/designs.dart';
import '../notch/link.dart';
import '../notch/notch_view.dart';
import '../notch/settings.dart';
import 'theme.dart';
import 'widgets.dart';

/// The Dynamic Notch: switching it on, fitting it to the phone's camera with a live preview, and what it shows.
class NotchPage extends StatefulWidget {
  final AppState state;
  const NotchPage(this.state, {super.key});

  @override
  State<NotchPage> createState() => _NotchPageState();
}

class _NotchPageState extends State<NotchPage> with WidgetsBindingObserver {
  final _preview = NotchController();
  bool _editOpen = false, _onScreen = false;
  Map<String, Object?> _status = {};
  bool _bluetooth = true;
  String _shizuku = 'missing';
  bool _images = true, _calendar = true, _calls = true;
  Timer? _poll;

  AppState get s => widget.state;
  NotchSettings get n => s.notch;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _preview.setSettings(n);
    _preview.media = const MediaInfo(
      package: 'preview',
      app: 'Music',
      title: 'HolyNotch',
      artist: 'Your music here',
      playing: true,
      position: 42000,
      duration: 200000,
      updated: 0,
      speed: 1,
      canSeek: false,
    );
    _preview.handle({'type': 'preview', 'on': true});
    _sampleCover();
    _refresh();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  /// A made-up cover for the preview, so the open player shows its colours.
  Future<void> _sampleCover() async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    const rect = Rect.fromLTWH(0, 0, 96, 96);
    canvas.drawRect(rect, Paint()..shader = const LinearGradient(colors: [Color(0xFFFF5E62), Color(0xFF7B4DFF)]).createShader(rect));
    canvas.drawCircle(const Offset(66, 34), 22, Paint()..color = const Color(0xFFFFC43D));
    final image = await recorder.endRecording().toImage(96, 96);
    final png = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
    _preview.art = png;
    _preview.cover = await CoverColors.of(png);
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _rev.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    if (_onScreen) NotchLink.preview(false);
    _preview.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    if (lifecycle == AppLifecycleState.resumed) _refresh();
    if (lifecycle == AppLifecycleState.paused && _onScreen) {
      _onScreen = false;
      NotchLink.preview(false);
    }
  }

  Future<void> _refresh() async {
    final status = await NotchLink.status();
    final bt = await NotchLink.bluetoothAllowed();
    final shizuku = status['popupsAllowed'] == true ? _shizuku : await NotchLink.shizuku();
    final images = await NotchLink.hasPermission('images');
    final calendar = await NotchLink.hasPermission('calendar');
    final calls = await NotchLink.hasPermission('calls');
    if (!mounted) return;
    setState(() {
      _status = status;
      _bluetooth = bt;
      _shizuku = shizuku;
      _images = images;
      _calendar = calendar;
      _calls = calls;
    });
  }

  Future<void> _unlockWithShizuku() async {
    final answer = await NotchLink.unlockWithShizuku();
    if (!mounted) return;
    final text = switch (answer) {
      'granted' => 'Unlocked. Android’s pop-ups can be hidden now.',
      'denied' => 'Shizuku didn’t allow HolyNotch.',
      'missing' => 'Install Shizuku first.',
      'stopped' => 'Start Shizuku first (in the Shizuku app).',
      _ => 'That didn’t work. Try the command from a computer.',
    };
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    if (answer == 'granted') await NotchLink.hidePopups(true);
    _refresh();
  }

  void _set(NotchSettings next) {
    s.setNotch(next);
    _preview.setSettings(next);
    setState(() {});
  }

  /// Puts the closed notch right over the camera's cut-out, as Android reports it, a little taller than the camera.
  void _fitToCamera() {
    final cam = Map<String, Object?>.from(_status['camera'] as Map);
    double v(String k) => (cam[k] as num).toDouble();
    final h = (v('h') + 8).clamp(24.0, 80.0);
    final closed = n.closed.copyWith(
      height: h,
      radius: h / 2,
      width: math.max(n.closed.width < 200 ? n.closed.width : 124.0, v('w') + h * 2),
      x: v('x').roundToDouble(),
      y: (v('y') - h / 2).clamp(0.0, 80.0).roundToDouble(),
    );
    _set(n.copyWith(closed: closed, open: n.open.copyWith(x: closed.x)));
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('The closed notch now sits over the camera')));
  }

  final Map<String, String> _appNames = {};

  Future<void> _pickApp() async {
    final apps = await NotchLink.apps();
    if (!mounted) return;
    for (final a in apps) {
      _appNames[a.package] = a.name;
    }
    final picked = await showModalBottomSheet<({String package, String name, Uint8List? icon})>(
      context: context,
      isScrollControlled: true,
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (context, scroll) => ListView(
          controller: scroll,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Text('Which app?', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
            ),
            for (final a in apps)
              ListTile(
                leading: a.icon == null ? const Icon(Icons.apps_rounded) : Image.memory(a.icon!, width: 32, height: 32),
                title: Text(a.name),
                onTap: () => Navigator.pop(context, a),
              ),
          ],
        ),
      ),
    );
    if (picked != null) await _pickColor(picked.package, picked.name);
  }

  static const _swatches = [
    0xFF0A84FF, 0xFF30D158, 0xFFFF9F0A, 0xFFFF453A, 0xFFFF375F, 0xFFBF5AF2,
    0xFF7B4DFF, 0xFF64D2FF, 0xFFFFD60A, 0xFFAC8E68, 0xFFEBEBF0, 0xFF1ED760,
  ];

  Future<void> _pickColor(String package, String name) async {
    final color = await showModalBottomSheet<int>(
      context: context,
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(name, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            const Text('Its colour in the notch', style: TextStyle(color: HolmColors.dim)),
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final c in _swatches)
                  GestureDetector(
                    onTap: () => Navigator.pop(context, c),
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: Color(c),
                        shape: BoxShape.circle,
                        border: Border.all(color: n.colors[package] == c ? Colors.white : Colors.transparent, width: 3),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    if (color == null) return;
    _appNames[package] = name;
    _set(n.copyWith(colors: {...n.colors, package: color}));
  }

  void _geometry(NotchGeometry g) => _set(_editOpen ? n.copyWith(open: g) : n.copyWith(closed: g));

  void _showOpen(bool open) {
    setState(() => _editOpen = open);
    open ? _preview.expand() : _preview.collapse();
    if (_onScreen) NotchLink.preview(true, open: open);
  }

  /// Every change here also reaches an open sub-page, which rebuilds from this state.
  final _rev = ValueNotifier(0);

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _rev.value++;
  }

  /// One group of settings on its own page, rebuilt whenever the settings or this page change.
  void _open(String title, String subtitle, List<Widget> Function() children) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        backgroundColor: HolmColors.panel,
        appBar: AppBar(backgroundColor: HolmColors.panel, title: Text(title)),
        body: ListenableBuilder(
          listenable: Listenable.merge([s, _rev]),
          builder: (context, _) => ListView(
            padding: const EdgeInsets.only(bottom: 28),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(subtitle, style: const TextStyle(color: HolmColors.dim)),
              ),
              ...children(),
            ],
          ),
        ),
      ),
    ));
  }

  bool get _overlay => _status['overlay'] == true;

  List<Widget> _previewPart() {
    final overlay = _overlay;
    return [
        SectionLabel(
          'Preview',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('On screen', style: TextStyle(color: HolmColors.dim, fontSize: 13)),
              Switch(
                value: _onScreen,
                onChanged: overlay
                    ? (v) {
                        setState(() => _onScreen = v);
                        NotchLink.preview(v, open: _editOpen);
                      }
                    : null,
              ),
            ],
          ),
        ),
        _PhoneTop(controller: _preview, settings: n),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Closed'), icon: Icon(Icons.horizontal_rule_rounded)),
              ButtonSegment(value: true, label: Text('Open'), icon: Icon(Icons.crop_landscape_rounded)),
            ],
            selected: {_editOpen},
            onSelectionChanged: (v) => _showOpen(v.first),
          ),
        ),
    ];
  }

  List<Widget> _shapePage() {
    final g = _editOpen ? n.open : n.closed;
    return [
      ..._previewPart(),
        _Slider('Width', g.width, 40, 420, (v) => _geometry(g.copyWith(width: v))),
        // Open, the notch is as tall as what it shows needs, up to this.
        _Slider(_editOpen ? 'Max height' : 'Height', g.height, 20, _editOpen ? 320 : 80, (v) => _geometry(g.copyWith(height: v))),
        if (!_editOpen || g.corners == null)
          _Slider('Corner radius', g.radius, 0, 80, (v) => _geometry(g.copyWith(radius: v))),
        if (_editOpen)
          SwitchListTile(
            contentPadding: const EdgeInsets.fromLTRB(20, 0, 12, 0),
            dense: true,
            title: const Text('Each corner on its own', style: TextStyle(color: HolmColors.dim, fontSize: 14)),
            value: g.corners != null,
            onChanged: (on) => _geometry(g.copyWith(corners: on ? List<double>.filled(4, g.radius) : null)),
          ),
        if (_editOpen && g.corners != null)
          for (final (i, label) in const ['Top left', 'Top right', 'Bottom right', 'Bottom left'].indexed)
            _Slider(label, g.corners![i], 0, 80, (v) => _geometry(g.copyWith(corners: [...g.corners!]..[i] = v))),
        _Slider('Left and right', g.x, -160, 160, (v) => _geometry(g.copyWith(x: v))),
        _Slider('From the top', g.y, 0, 80, (v) => _geometry(g.copyWith(y: v))),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (_status['camera'] is Map)
                  PillButton('Fit to camera', icon: Icons.center_focus_strong_outlined, onPressed: _fitToCamera),
                PillButton(
                  'Reset the shape',
                  icon: Icons.restart_alt_rounded,
                  primary: false,
                  onPressed: () {
                    const d = NotchSettings();
                    _set(n.copyWith(closed: d.closed, open: d.open));
                  },
                ),
              ],
            ),
          ),
        ),
    ];
  }

  List<Widget> _lookPage() => [
        ..._previewPart(),
        _Choice<NotchOutline>(
          title: 'Edge',
          detail: 'While the notch is black: nothing, a thin grey line or a soft glow, so it shows against dark screens',
          value: n.outline,
          options: {for (final o in NotchOutline.values) o: o.label},
          onChanged: (v) => _set(n.copyWith(outline: v)),
        ),
        _Choice<int>(
          title: 'Activities at once',
          detail: 'Two puts the second in a bubble beside the notch',
          value: n.maxActivities,
          options: const {1: 'One', 2: 'Two'},
          onChanged: (v) => _set(n.copyWith(maxActivities: v)),
        ),
        _Choice<NotchLook>(
          title: 'Open look',
          detail: 'Closed, the notch is always black like the camera',
          value: n.look,
          options: const {NotchLook.holm: 'HolyNotch', NotchLook.nothing: 'Nothing'},
          onChanged: (v) => _set(n.copyWith(look: v)),
        ),
        if (n.look == NotchLook.holm) _Designs(selected: n.design, onChanged: (id) => _set(n.copyWith(design: id))),
      ];

  List<Widget> _notificationsPage() => [
        HolmCard(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            children: [
              SwitchListTile(
                dense: true,
                title: const Text('Also on your PC', style: TextStyle(fontSize: 15)),
                subtitle: const Text(
                  'PCs signed in to your HolyNotch account show notifications, calls, songs and timers from here, end-to-end encrypted',
                  style: TextStyle(color: HolmColors.dim, fontSize: 12.5),
                ),
                value: n.toPc,
                onChanged: (v) => _set(n.copyWith(toPc: v)),
              ),
              SwitchListTile(
                dense: true,
                title: const Text('Codes to your PC', style: TextStyle(fontSize: 15)),
                subtitle: const Text(
                  'A login or verification code in a notification goes to your PCs, which offer to copy it. Only the code, '
                  'end-to-end encrypted, also while the phone is locked',
                  style: TextStyle(color: HolmColors.dim, fontSize: 12.5),
                ),
                value: n.codesToPc,
                onChanged: (v) => _set(n.copyWith(codesToPc: v)),
              ),
              Builder(builder: (context) {
                final de = Localizations.localeOf(context).languageCode == 'de';
                const colors = {
                  'porcelain': Color(0xFFE9E6DF),
                  'hazel': Color(0xFF5B5E58),
                  'wintergreen': Color(0xFFB9D3B4),
                  'peony': Color(0xFFE5677F),
                };
                return ListTile(
                  dense: true,
                  title: Text(de ? 'Farbe deiner Pixel Buds' : 'Your Pixel Buds’ colour', style: const TextStyle(fontSize: 15)),
                  subtitle: Text(
                    de ? 'Für ihr 3D-Bild in der Notch' : 'For their 3D picture in the notch',
                    style: const TextStyle(color: HolmColors.dim, fontSize: 12.5),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final e in colors.entries)
                        GestureDetector(
                          onTap: () => _set(n.copyWith(budsColor: e.key)),
                          child: Container(
                            width: 24,
                            height: 24,
                            margin: const EdgeInsets.only(left: 8),
                            decoration: BoxDecoration(
                              color: e.value,
                              shape: BoxShape.circle,
                              border: Border.all(color: n.budsColor == e.key ? Colors.white : Colors.white24, width: n.budsColor == e.key ? 2.5 : 1),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              }),
              Builder(builder: (context) {
                final de = Localizations.localeOf(context).languageCode == 'de';
                return SwitchListTile(
                  dense: true,
                  title: Text(de ? 'Kompakte Benachrichtigungen' : 'Compact notifications', style: const TextStyle(fontSize: 15)),
                  subtitle: Text(
                    de
                        ? 'Nur so hoch wie die geschlossene Notch: Absender links der Kamera, Nachricht rechts'
                        : 'Only as tall as the closed notch: who wrote left of the camera, the message right of it',
                    style: const TextStyle(color: HolmColors.dim, fontSize: 12.5),
                  ),
                  value: n.compactBanners,
                  onChanged: (v) {
                    _set(n.copyWith(compactBanners: v));
                    _preview.handle({...{'type': 'notification', 'key': 'preview-compact', 'package': 'com.whatsapp', 'app': 'WhatsApp'},
                        'title': 'Lena', 'text': de ? 'Kommst du heute Abend?' : 'Coming tonight?', 'importance': 3});
                  },
                );
              }),
              SwitchListTile(
                dense: true,
                title: const Text('Android’s own notices', style: TextStyle(fontSize: 15)),
                subtitle: const Text(
                  'Battery saver, USB, system updates and the like',
                  style: TextStyle(color: HolmColors.dim, fontSize: 12.5),
                ),
                value: n.systemNotices,
                onChanged: (v) => _set(n.copyWith(systemNotices: v)),
              ),
              Builder(builder: (context) {
                final de = Localizations.localeOf(context).languageCode == 'de';
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        de ? 'Bluetooth-Benachrichtigungen' : 'Bluetooth alerts',
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        de
                            ? 'Nur anzeigen, wenn du aktiv ein Gerät (Kopfhörer, Lautsprecher, Auto) verbindest – filtert Android- & Hintergrund-Bluetooth-Spam'
                            : 'Only show when you actively connect a device (headphones, speaker, car) — filters out Android & background Bluetooth spam',
                        style: const TextStyle(color: HolmColors.dim, fontSize: 12.5),
                      ),
                      const SizedBox(height: 10),
                      SegmentedButton<BluetoothNoticeMode>(
                        showSelectedIcon: false,
                        segments: [
                          ButtonSegment(value: BluetoothNoticeMode.active, label: Text(de ? 'Nur aktiv' : 'Active')),
                          ButtonSegment(value: BluetoothNoticeMode.paired, label: Text(de ? 'Gekoppelt' : 'Paired')),
                          ButtonSegment(value: BluetoothNoticeMode.all, label: Text(de ? 'Alle' : 'All')),
                        ],
                        selected: {n.bluetoothNotices},
                        onSelectionChanged: (v) => _set(n.copyWith(bluetoothNotices: v.first)),
                      ),
                    ],
                  ),
                );
              }),
              if (n.muted.isEmpty)
                const ListTile(
                  dense: true,
                  title: Text('No apps switched off', style: TextStyle(fontSize: 15)),
                  subtitle: Text(
                    'Tap the bell in an open notification to stop an app showing in the notch.',
                    style: TextStyle(color: HolmColors.dim, fontSize: 12.5),
                  ),
                ),
              for (final e in n.muted.entries)
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.notifications_off_outlined, color: HolmColors.dim),
                  title: Text(e.value, style: const TextStyle(fontSize: 15)),
                  subtitle: const Text('Not shown in the notch', style: TextStyle(color: HolmColors.dim, fontSize: 12.5)),
                  trailing: TextButton(
                    onPressed: () => _set(n.copyWith(muted: Map.of(n.muted)..remove(e.key))),
                    child: const Text('Show again'),
                  ),
                ),
            ],
          ),
        ),
        const SectionLabel('App colours'),
        HolmCard(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            children: [
              for (final e in n.colors.entries)
                ListTile(
                  dense: true,
                  leading: CircleAvatar(radius: 10, backgroundColor: Color(e.value)),
                  title: Text(n.muted[e.key] ?? _appNames[e.key] ?? e.key, style: const TextStyle(fontSize: 15)),
                  trailing: IconButton(
                    icon: const Icon(Icons.close_rounded, color: HolmColors.dim),
                    tooltip: 'Back to its own colour',
                    onPressed: () => _set(n.copyWith(colors: Map.of(n.colors)..remove(e.key))),
                  ),
                  onTap: () => _pickColor(e.key, _appNames[e.key] ?? e.key),
                ),
              ListTile(
                dense: true,
                leading: const Icon(Icons.add_rounded, color: HolmColors.accent),
                title: const Text('Choose an app’s colour', style: TextStyle(fontSize: 15)),
                onTap: _pickApp,
              ),
            ],
          ),
        ),
      ];

  List<Widget> _quietPage() => [
        const SectionLabel('Quiet'),
        HolmCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Keep quiet', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              const Text(
                'Then only calls, timers and alarms show up. What’s already running stays.',
                style: TextStyle(color: HolmColors.dim, fontSize: 12.5),
              ),
              const SizedBox(height: 10),
              SegmentedButton<QuietMode>(
                showSelectedIcon: false,
                segments: [
                  for (final q in QuietMode.values)
                    ButtonSegment(value: q, label: Text(q == QuietMode.dnd ? 'With DND' : q == QuietMode.hours ? 'At times' : 'Never')),
                ],
                selected: {n.quiet},
                onSelectionChanged: (v) => _set(n.copyWith(quiet: v.first)),
              ),
              if (n.quiet == QuietMode.hours) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    _TimeButton('From', n.quietFrom, (m) => _set(n.copyWith(quietFrom: m))),
                    const SizedBox(width: 8),
                    _TimeButton('To', n.quietTo, (m) => _set(n.copyWith(quietTo: m))),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SectionLabel('Gestures'),
        HolmCard(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            children: [
              _GestureRow('Double tap', n.doubleTap, (g) => _set(n.copyWith(doubleTap: g))),
              _GestureRow('Long press', n.longPress, (g) => _set(n.copyWith(longPress: g))),
            ],
          ),
        ),
      ];

  List<Widget> _activitiesPage() => [
        HolmCard(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            children: [
              for (final kind in ActivityKind.values)
                SwitchListTile(
                  key: ValueKey(kind),
                  dense: true,
                  title: Text(kind.label, style: const TextStyle(fontSize: 15)),
                  subtitle: Text(kind.detail, style: const TextStyle(color: HolmColors.dim, fontSize: 12.5)),
                  value: n.shows(kind),
                  onChanged: (on) => _set(n.copyWith(off: on ? ({...n.off}..remove(kind)) : {...n.off, kind})),
                ),
            ],
          ),
        ),
      ];

  Widget _group(IconData icon, String title, String subtitle, List<Widget> Function() page) => HolmCard(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        onTap: () => _open(title, subtitle, page),
        child: Row(children: [
          Icon(icon, color: HolmColors.accent),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text(subtitle, style: const TextStyle(color: HolmColors.dim, fontSize: 12.5)),
            ]),
          ),
          const Icon(Icons.chevron_right_rounded, color: HolmColors.dim),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final overlay = _overlay, notifications = _status['notifications'] == true;
    final off = ActivityKind.values.where((k) => !n.shows(k)).length;
    return ListView(
      padding: const EdgeInsets.only(bottom: 28),
      children: [
        const PageHeader('Notch', 'Live activities around the camera'),
        _Permission(
          icon: Icons.layers_outlined,
          title: 'Dynamic Notch',
          detail: overlay ? 'On. It shows over every app.' : 'Turn on “HolyNotch Dynamic Notch” under Accessibility › Installed apps.',
          on: overlay,
          onTap: NotchLink.openAccessibility,
        ),
        _Permission(
          icon: Icons.notifications_none_rounded,
          title: 'Notifications and music',
          detail: notifications
              ? 'On. Music, timers, downloads and new notifications.'
              : 'Let HolyNotch read notifications to show them and the music.',
          on: notifications,
          onTap: NotchLink.openNotificationAccess,
        ),
        _Popups(
          allowed: _status['popupsAllowed'] == true,
          hidden: _status['popupsHidden'] == true,
          samsung: _status['samsung'] == true,
          samsungBriefPopups: _status['samsungBriefPopups'] == true,
          shizuku: _shizuku,
          onChanged: (v) async {
            await NotchLink.hidePopups(v);
            _refresh();
          },
          onShizuku: _unlockWithShizuku,
        ),
        if (!_images && n.shows(ActivityKind.screenshot))
          _Permission(
            icon: Icons.screenshot_outlined,
            title: 'Screenshots to your PC',
            detail: 'Let HolyNotch see new screenshots, to offer sending them.',
            on: false,
            onTap: () async {
              await NotchLink.askPermission('images');
              _refresh();
            },
          ),
        if (!_calls && n.shows(ActivityKind.call))
          _Permission(
            icon: Icons.call_outlined,
            title: 'Answer calls in the notch',
            detail: 'Let HolyNotch answer, decline and hang up when you tap there.',
            on: false,
            onTap: () async {
              await NotchLink.askPermission('calls');
              _refresh();
            },
          ),
        if (!_calendar && n.shows(ActivityKind.home))
          _Permission(
            icon: Icons.event_outlined,
            title: 'Next event in the overview',
            detail: 'Let HolyNotch read your calendar to show what’s next.',
            on: false,
            onTap: () async {
              await NotchLink.askPermission('calendar');
              _refresh();
            },
          ),
        if (!_bluetooth)
          _Permission(
            icon: Icons.bluetooth_rounded,
            title: 'Bluetooth names',
            detail: 'Show which headphones connect.',
            on: false,
            onTap: NotchLink.askBluetooth,
          ),
        const SectionLabel('Settings'),
        _group(Icons.crop_free_rounded, 'Shape and position', 'Size, corners, where it sits; fit it to the camera', _shapePage),
        _group(Icons.palette_outlined, 'Look', 'Edge, open look and design, one or two activities', _lookPage),
        _group(Icons.widgets_outlined, 'Activities',
            off == 0 ? 'Everything shows' : '$off of ${ActivityKind.values.length} switched off', _activitiesPage),
        _group(Icons.notifications_none_rounded, 'Notifications', 'On your PC, compact, app colours, muted apps', _notificationsPage),
        _group(Icons.do_not_disturb_on_outlined, 'Quiet and gestures', 'When it keeps quiet; double tap and long press', _quietPage),
        _group(
          Icons.schedule_rounded,
          'Extranet',
          widget.state.extranetEnabled
              ? (widget.state.extranetUserName != null ? 'Aktiv · ${widget.state.extranetUserName}' : 'Aktiv · Nicht angemeldet')
              : 'Aus · Arbeitszeit-Übersicht (bbcag.ch)',
          _extranetPage,
        ),
      ],
    );
  }

  List<Widget> _extranetPage() {
    final s = widget.state;
    final h = s.extranetTargetMinutes ~/ 60;
    final m = s.extranetTargetMinutes % 60;
    final snap = s.extranetSnapshot;
    String? summary;
    if (snap != null && snap.intervals.isNotEmpty) {
      final now = DateTime.now();
      final live = ExtranetSnapshot(
        fetchedAt: snap.fetchedAt,
        intervals: snap.intervals,
        targetMinutes: s.extranetTargetMinutes,
        lunchMinutes: s.extranetLunchMinutes,
        signedIn: true,
      );
      final worked = live.workedAt(now);
      final rem = live.remainingAt(now);
      final fin = live.finishAt(now);
      summary = rem <= Duration.zero
          ? 'Gearbeitet: ${ExtranetSnapshot.formatDuration(worked)} · Ausbadgen möglich!'
          : 'Gearbeitet: ${ExtranetSnapshot.formatDuration(worked)} · Noch ${ExtranetSnapshot.formatDuration(rem)} (bis ${ExtranetSnapshot.formatHm(fin!)})';
    }
    return [
      HolmCard(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: SwitchListTile(
          title: const Text('Extranet-Übersicht aktivieren', style: TextStyle(fontSize: 15)),
          subtitle: const Text('Zeigt verbleibende Arbeitszeit & Ausbadge-Zeit in der leeren Notch (nur dieses Gerät).',
              style: TextStyle(color: HolmColors.dim, fontSize: 12.5)),
          value: s.extranetEnabled,
          onChanged: (on) {
            s.setExtranetEnabled(on);
            setState(() {});
          },
        ),
      ),
      const SectionLabel('Tagessoll'),
      HolmCard(
        child: Row(
          children: [
            Expanded(
              child: Text(
                '${h}h ${m.toString().padLeft(2, '0')}m',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.remove_circle_outline_rounded),
              onPressed: () {
                s.setExtranetTargetMinutes(s.extranetTargetMinutes - 5);
                setState(() {});
              },
            ),
            IconButton(
              icon: const Icon(Icons.add_circle_outline_rounded),
              onPressed: () {
                s.setExtranetTargetMinutes(s.extranetTargetMinutes + 5);
                setState(() {});
              },
            ),
            TextButton(
              onPressed: () {
                s.setExtranetTargetMinutes(492);
                setState(() {});
              },
              child: const Text('8h 12m'),
            ),
          ],
        ),
      ),
      const SectionLabel('Mittagspause (30m – 1h 30m)'),
      HolmCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    ExtranetSnapshot.formatDuration(Duration(minutes: s.extranetLunchMinutes)),
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.remove_circle_outline_rounded),
                  onPressed: s.extranetLunchMinutes <= ExtranetSnapshot.minLunchMinutes
                      ? null
                      : () {
                          s.setExtranetLunchMinutes(s.extranetLunchMinutes - 5);
                          setState(() {});
                        },
                ),
                IconButton(
                  icon: const Icon(Icons.add_circle_outline_rounded),
                  onPressed: s.extranetLunchMinutes >= ExtranetSnapshot.maxLunchMinutes
                      ? null
                      : () {
                          s.setExtranetLunchMinutes(s.extranetLunchMinutes + 5);
                          setState(() {});
                        },
                ),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              children: [
                for (final preset in const [30, 45, 60, 90])
                  ChoiceChip(
                    label: Text(ExtranetSnapshot.formatDuration(Duration(minutes: preset))),
                    selected: s.extranetLunchMinutes == preset,
                    onSelected: (_) {
                      s.setExtranetLunchMinutes(preset);
                      setState(() {});
                    },
                  ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Start fix 11:30 oder ab tatsächlicher Ausbadge-Zeit.',
              style: TextStyle(color: HolmColors.dim, fontSize: 12),
            ),
          ],
        ),
      ),
      const SectionLabel('Anmeldung (nur dieses Gerät)'),
      HolmCard(
        child: s.extranetRefreshToken != null
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Angemeldet als ${s.extranetUserName ?? 'Extranet-Benutzer'}',
                      style: const TextStyle(fontWeight: FontWeight.w600, color: Color(0xFF30D158))),
                  if (summary != null) ...[
                    const SizedBox(height: 6),
                    Text(summary, style: const TextStyle(color: HolmColors.dim, fontSize: 13)),
                  ] else if (snap?.error != null) ...[
                    const SizedBox(height: 6),
                    Text(snap!.error!, style: const TextStyle(color: Color(0xFFFF453A), fontSize: 12.5)),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      PillButton('Aktualisieren', icon: Icons.refresh_rounded, onPressed: () async {
                        await s.refreshExtranet();
                        if (mounted) setState(() {});
                      }),
                      const SizedBox(width: 8),
                      PillButton('Abmelden', primary: false, onPressed: () {
                        s.signOutExtranet();
                        setState(() {});
                      }),
                    ],
                  ),
                ],
              )
            : _ExtranetSignInForm(
                onSignedIn: () {
                  if (mounted) setState(() {});
                },
                signIn: s.signInExtranet,
              ),
      ),
    ];
  }
}

class _ExtranetSignInForm extends StatefulWidget {
  final Future<void> Function(String email, String password) signIn;
  final VoidCallback onSignedIn;
  const _ExtranetSignInForm({required this.signIn, required this.onSignedIn});

  @override
  State<_ExtranetSignInForm> createState() => _ExtranetSignInFormState();
}

class _ExtranetSignInFormState extends State<_ExtranetSignInForm> {
  final _email = TextEditingController();
  final _pass = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.signIn(_email.text, _pass.text);
      widget.onSignedIn();
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString().replaceFirst('Exception: ', '');
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Extranet (extranet.bbcag.ch)', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          TextField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(hintText: 'name@bbcag.ch'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _pass,
            obscureText: true,
            decoration: const InputDecoration(hintText: 'Passwort'),
            onSubmitted: (_) => _busy ? null : _submit(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: const TextStyle(color: Color(0xFFFF453A), fontSize: 12.5)),
          ],
          const SizedBox(height: 12),
          PillButton(_busy ? 'Melde an…' : 'Anmelden', icon: Icons.login_rounded, onPressed: _busy ? null : _submit),
        ],
      );
}

/// The top of a phone at the real size (scaled to fit): a status bar, a camera where the closed notch sits, the notch.
class _PhoneTop extends StatelessWidget {
  final NotchController controller;
  final NotchSettings settings;
  const _PhoneTop({required this.controller, required this.settings});

  @override
  Widget build(BuildContext context) {
    final screenW = MediaQuery.sizeOf(context).width;
    final height = settings.open.y + settings.open.height + 30;
    final cam = settings.closed;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      height: (height * (screenW - 32) / screenW).clamp(120.0, 420.0),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF2B2D42), Color(0xFF1A1B26)],
        ),
        border: Border.all(color: HolmColors.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: FittedBox(
        fit: BoxFit.fitWidth,
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: screenW,
          height: height,
          child: Stack(
            children: [
              Positioned(
                left: 24,
                top: cam.y + cam.height / 2 - 9,
                child: const Text('12:30', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              ),
              Positioned(
                right: 24,
                top: cam.y + cam.height / 2 - 9,
                child: const Row(
                  children: [Icon(Icons.wifi_rounded, size: 16), SizedBox(width: 4), Icon(Icons.battery_5_bar_rounded, size: 16)],
                ),
              ),
              // The camera, where the closed notch should cover it.
              Positioned(
                left: screenW / 2 + cam.x - 6,
                top: cam.y + cam.height / 2 - 6,
                child: Container(
                  width: 12,
                  height: 12,
                  decoration: const BoxDecoration(color: Color(0xFF05060A), shape: BoxShape.circle),
                ),
              ),
              Positioned.fill(child: NotchStage(controller)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Android's own pop-ups, hidden while the notch shows notifications. Switching that setting needs a permission an app
/// can't ask for: it is given once with a command on a computer.
class _Popups extends StatelessWidget {
  static const command = 'adb shell pm grant ch.holmnotch.holm_mobile android.permission.WRITE_SECURE_SETTINGS';
  static const samsungCommand = 'adb shell settings put system edge_lighting 0';
  final bool allowed, hidden, samsung, samsungBriefPopups;
  final String shizuku;
  final ValueChanged<bool> onChanged;
  final VoidCallback onShizuku;
  const _Popups({
    required this.allowed,
    required this.hidden,
    this.samsung = false,
    this.samsungBriefPopups = false,
    required this.shizuku,
    required this.onChanged,
    required this.onShizuku,
  });

  @override
  Widget build(BuildContext context) {
    final de = Localizations.localeOf(context).languageCode == 'de';
    return HolmCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.web_asset_off_outlined, color: allowed && hidden ? HolmColors.green : HolmColors.dim),
            const SizedBox(width: 14),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Hide Android’s pop-ups', style: TextStyle(fontWeight: FontWeight.w600)),
                  SizedBox(height: 2),
                  Text(
                    'Notifications show in the notch only. They stay in the notification shade.',
                    style: TextStyle(color: HolmColors.dim, fontSize: 13),
                  ),
                ],
              ),
            ),
            Switch(value: allowed && hidden, onChanged: allowed ? onChanged : null),
          ],
        ),
        if (allowed && hidden && samsung) ...[
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: HolmColors.background,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: samsungBriefPopups ? const Color(0x66FF9F0A) : HolmColors.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      samsungBriefPopups ? Icons.warning_amber_rounded : Icons.info_outline_rounded,
                      size: 18,
                      color: samsungBriefPopups ? const Color(0xFFFF9F0A) : HolmColors.dim,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        de
                            ? (samsungBriefPopups ? 'Samsung One UI „Kurz“-Pop-ups aktiv' : 'Hinweis für Samsung One UI')
                            : (samsungBriefPopups ? 'Samsung One UI “Brief” pop-ups active' : 'Samsung One UI tip'),
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  de
                      ? 'One UI ignoriert Androids heads_up-Flag bei „Kurz“-Pop-ups (Edge Lighting) für Apps wie WhatsApp oder Snapchat. '
                        'Stelle unter Einstellungen › Benachrichtigungen › Stil für Benachrichtigungs-Pop-up auf „Detailliert“ um (oder deaktiviere „Als Pop-up anzeigen“ pro App-Kategorie).'
                      : 'One UI ignores Android’s heads_up flag for “Brief” pop-ups (Edge Lighting) on apps like WhatsApp or Snapchat. '
                        'Switch Settings › Notifications › Notification pop-up style to “Detailed” (or turn off “Show as pop-up” per app category).',
                  style: const TextStyle(color: HolmColors.dim, fontSize: 12.5),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    PillButton(
                      de ? 'Benachrichtigungen öffnen' : 'Open notifications',
                      icon: Icons.notifications_outlined,
                      primary: false,
                      onPressed: NotchLink.openNotificationSettings,
                    ),
                    if (samsungBriefPopups)
                      PillButton(
                        de ? 'ADB-Befehl kopieren' : 'Copy ADB command',
                        icon: Icons.copy_rounded,
                        primary: false,
                        onPressed: () {
                          Clipboard.setData(const ClipboardData(text: samsungCommand));
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(de ? 'Samsung-ADB-Befehl kopiert' : 'Samsung ADB command copied')),
                          );
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
        if (!allowed) ...[
          const SizedBox(height: 12),
          Text(
            switch (shizuku) {
              'missing' => 'Android lets an app do this only with Shizuku, or one command from a computer.',
              'stopped' => 'Start Shizuku in its app, then unlock here.',
              _ => 'Shizuku is running: one tap gives HolyNotch the permission.',
            },
            style: const TextStyle(color: HolmColors.dim, fontSize: 13),
          ),
          const SizedBox(height: 8),
          PillButton('Unlock with Shizuku', icon: Icons.lock_open_rounded, onPressed: shizuku == 'missing' ? null : onShizuku),
          const SizedBox(height: 12),
          const Text(
            'Or from a computer, with USB debugging on:',
            style: TextStyle(color: HolmColors.dim, fontSize: 13),
          ),
          const SizedBox(height: 8),
          GestureDetector(
            onTap: () {
              Clipboard.setData(const ClipboardData(text: command));
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Command copied')));
            },
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: HolmColors.background, borderRadius: BorderRadius.circular(10)),
              child: const Text(command, style: TextStyle(fontFamily: 'monospace', fontSize: 12)),
            ),
          ),
        ],
      ],
    ),
  );
  }
}

class _Permission extends StatelessWidget {
  final IconData icon;
  final String title, detail;
  final bool on;
  final VoidCallback onTap;
  const _Permission({required this.icon, required this.title, required this.detail, required this.on, required this.onTap});

  @override
  Widget build(BuildContext context) => HolmCard(
    onTap: onTap,
    child: Row(
      children: [
        Icon(icon, color: on ? HolmColors.green : HolmColors.dim),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text(detail, style: const TextStyle(color: HolmColors.dim, fontSize: 13)),
            ],
          ),
        ),
        const SizedBox(width: 8),
        on
            ? const Icon(Icons.check_circle_rounded, color: HolmColors.green)
            : const Text(
                'Turn on',
                style: TextStyle(color: HolmColors.accent, fontWeight: FontWeight.w600),
              ),
      ],
    ),
  );
}

class _Slider extends StatelessWidget {
  final String label;
  final double value, min, max;
  final ValueChanged<double> onChanged;
  const _Slider(this.label, this.value, this.min, this.max, this.onChanged);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 4, 12, 0),
    child: Row(
      children: [
        SizedBox(
          width: 112,
          child: Text(label, style: const TextStyle(color: HolmColors.dim, fontSize: 14)),
        ),
        Expanded(
          child: Slider(value: value.clamp(min, max), min: min, max: max, onChanged: (v) => onChanged(v.roundToDouble())),
        ),
        SizedBox(
          width: 40,
          child: Text('${value.round()}', textAlign: TextAlign.right, style: const TextStyle(fontSize: 13)),
        ),
      ],
    ),
  );
}

class _Choice<T> extends StatelessWidget {
  final String title, detail;
  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;
  const _Choice({required this.title, required this.detail, required this.value, required this.options, required this.onChanged});

  @override
  Widget build(BuildContext context) => HolmCard(
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text(detail, style: const TextStyle(color: HolmColors.dim, fontSize: 12.5)),
            ],
          ),
        ),
        const SizedBox(width: 10),
        SegmentedButton<T>(
          showSelectedIcon: false,
          segments: [for (final e in options.entries) ButtonSegment(value: e.key, label: Text(e.value))],
          selected: {value},
          onSelectionChanged: (v) => onChanged(v.first),
        ),
      ],
    ),
  );
}

/// The designs of the open notch: Holm's own, then the desktop's, each as a small swatch of its colours.
class _Designs extends StatelessWidget {
  final String? selected;
  final ValueChanged<String?> onChanged;
  const _Designs({required this.selected, required this.onChanged});

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 92,
    child: ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      children: [
        _swatch(null, 'HolyNotch', Colors.black, Colors.white, const Color(0xFF0A84FF)),
        for (final d in NotchDesign.all) _swatch(d.id, d.name, d.background, d.ink, d.accent),
      ],
    ),
  );

  Widget _swatch(String? id, String name, Color bg, Color ink, Color accent) {
    final on = selected == id;
    return GestureDetector(
      onTap: () => onChanged(id),
      child: Padding(
        padding: const EdgeInsets.only(right: 10),
        child: Column(
          children: [
            Container(
              width: 64,
              height: 48,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: on ? HolmColors.accent : HolmColors.line, width: on ? 2.5 : 1),
              ),
              padding: const EdgeInsets.all(8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(width: 30, height: 5, decoration: BoxDecoration(color: ink, borderRadius: BorderRadius.circular(3))),
                  const SizedBox(height: 5),
                  Container(width: 20, height: 5, decoration: BoxDecoration(color: ink.withAlpha(0x88), borderRadius: BorderRadius.circular(3))),
                  const Spacer(),
                  Container(width: 14, height: 6, decoration: BoxDecoration(color: accent, borderRadius: BorderRadius.circular(3))),
                ],
              ),
            ),
            const SizedBox(height: 4),
            SizedBox(
              width: 68,
              child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: const TextStyle(fontSize: 11.5, color: HolmColors.dim)),
            ),
          ],
        ),
      ),
    );
  }
}

class _TimeButton extends StatelessWidget {
  final String label;
  final int minutes;
  final ValueChanged<int> onChanged;
  const _TimeButton(this.label, this.minutes, this.onChanged);

  @override
  Widget build(BuildContext context) => PillButton(
    '$label ${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}',
    primary: false,
    icon: Icons.schedule_rounded,
    onPressed: () async {
      final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60));
      if (t != null) onChanged(t.hour * 60 + t.minute);
    },
  );
}

class _GestureRow extends StatelessWidget {
  final String label;
  final NotchGesture value;
  final ValueChanged<NotchGesture> onChanged;
  const _GestureRow(this.label, this.value, this.onChanged);

  @override
  Widget build(BuildContext context) => ListTile(
    dense: true,
    title: Text(label, style: const TextStyle(fontSize: 15)),
    trailing: DropdownButton<NotchGesture>(
      value: value,
      underline: const SizedBox.shrink(),
      items: [for (final g in NotchGesture.values) DropdownMenuItem(value: g, child: Text(g.label))],
      onChanged: (g) {
        if (g != null) onChanged(g);
      },
    ),
  );
}
