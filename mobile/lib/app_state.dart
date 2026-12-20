import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'net/account.dart';
import 'net/crypto.dart';
import 'net/errors.dart';
import 'net/extranet.dart';
import 'net/friends.dart';
import 'net/one_time_code.dart';
import 'net/nearby.dart';
import 'net/relay.dart';
import 'net/secure_channel.dart';
import 'net/totp.dart';
import 'net/transfer.dart';
import 'notch/link.dart';
import 'notch/settings.dart';
import 'update.dart';

enum ChatState { sending, sent, failed, received }

class ChatMessage {
  final String id;
  final bool mine;
  String text;
  final int sent;
  ChatState state;
  String? myReaction, theirReaction;
  final String? gif;
  bool edited;

  ChatMessage({required this.id, required this.mine, required this.text, required this.sent, required this.state,
      this.myReaction, this.theirReaction, this.gif, this.edited = false});

  Map<String, dynamic> toJson() => {
        'id': id,
        'mine': mine,
        'text': text,
        'sent': sent,
        'state': state.name,
        'my': myReaction,
        'their': theirReaction,
        if (gif != null) 'gif': gif,
        if (edited) 'edited': true,
      };
  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
      id: j['id'] as String,
      mine: j['mine'] as bool,
      text: j['text'] as String,
      sent: j['sent'] as int,
      state: ChatState.values.byName(j['state'] as String),
      myReaction: j['my'] as String?,
      theirReaction: j['their'] as String?,
      gif: j['gif'] as String?,
      edited: j['edited'] == true);
}

class ClipItem {
  final String text;
  final DateTime time;
  final String? from; // the device it came from; null: copied here
  ClipItem(this.text, this.time, [this.from]);
  Map<String, dynamic> toJson() => {'text': text, 'time': time.millisecondsSinceEpoch, 'from': from};
  factory ClipItem.fromJson(Map<String, dynamic> j) =>
      ClipItem(j['text'] as String, DateTime.fromMillisecondsSinceEpoch(j['time'] as int), j['from'] as String?);
}

class FriendRequest {
  final String requestId;
  final Friend card;
  final int sent;
  FriendRequest(this.requestId, this.card, this.sent);
  Map<String, dynamic> toJson() => {'id': requestId, 'card': card.toJson(), 'sent': sent};
  factory FriendRequest.fromJson(Map<String, dynamic> j) =>
      FriendRequest(j['id'] as String, Friend.fromJson(j['card'] as Map<String, dynamic>), j['sent'] as int);
}

class ReceivedFile {
  final String path;
  final String from;
  final DateTime time;
  ReceivedFile(this.path, this.from, this.time);
  String get name => p.basename(path);
  Map<String, dynamic> toJson() => {'path': path, 'from': from, 'time': time.millisecondsSinceEpoch};
  factory ReceivedFile.fromJson(Map<String, dynamic> j) =>
      ReceivedFile(j['path'] as String, j['from'] as String, DateTime.fromMillisecondsSinceEpoch(j['time'] as int));
}

/// Another device of the same Holm account (a PC or a phone) that said lately that it runs. It shares our identity,
/// so it reads our inbox (Holm.Core/Sharing/OwnDevices.cs).
class OwnDevice {
  final String id;
  final String name;
  final DateTime seen;
  const OwnDevice(this.id, this.name, this.seen);

  static bool isId(Object? id) => id is String && RegExp(r'^[0-9a-f]{32}$').hasMatch(id);
}

/// Where something can be sent: a Holm on this Wi-Fi, or a device of the account anywhere.
class SendTarget {
  final NearbyPeer? peer;
  final OwnDevice? device;
  const SendTarget.nearby(NearbyPeer this.peer) : device = null;
  const SendTarget.device(OwnDevice this.device) : peer = null;

  String get name => peer?.name ?? device!.name;
  bool get overInternet => device != null;
  bool get authenticated => device != null;
  String? get deviceId => device?.id;
}

/// The Holm account the phone is signed in to.
class AccountInfo {
  final String email;
  final String uid;
  final String refreshToken;
  final Uint8List dataKey;
  const AccountInfo(this.email, this.uid, this.refreshToken, this.dataKey);

  Map<String, dynamic> toJson() => {'email': email, 'uid': uid, 'refresh': refreshToken, 'key': base64Encode(dataKey)};
  static AccountInfo? fromJson(Object? j) {
    if (j is! Map<String, dynamic>) return null;
    try {
      return AccountInfo(j['email'] as String, j['uid'] as String, j['refresh'] as String, base64Decode(j['key'] as String));
    } catch (_) {
      return null;
    }
  }
}

/// What a transfer is doing, for the banner on the Devices page.
class TransferStatus {
  final String title;
  final String detail;
  final double? progress;
  final bool failed;
  final bool done;
  const TransferStatus(this.title, this.detail, {this.progress, this.failed = false, this.done = false});
}

/// Everything the app knows and does. The screens only read it and call its methods.
class AppState extends ChangeNotifier {
  static const keepMessages = 300;
  static const maxChatBytes = 1500;

  late final File _file;
  late final String receivedFolder;
  late Identity me;
  late final NearbyService nearby;

  String deviceName = 'HolyNotch phone';
  /// This phone among the account's devices: made once, so its own notes are skipped when they come back.
  String deviceId = newGuidN();
  AccountInfo? account;
  /// The Dynamic Notch's settings (lib/notch), kept here and handed to the notch.
  NotchSettings notch = const NotchSettings();
  /// The app is open in front; otherwise Holm's events and questions go to the notch.
  bool foreground = true;
  bool accountBusy = false;
  String? accountError;
  String? lastAccountErrorCode;
  /// Freshly generated recovery code shown once in-memory; never persisted to disk.
  String? pendingRecoveryCode;
  final Map<String, OwnDevice> _devices = {};
  DateTime? _announced;
  bool clipboardSync = false; // send what's copied here when the app opens, copy texts that arrive
  String? syncTarget; // display name; the id below is what makes a sender authenticated for automatic sync
  String? syncTargetId;
  /// The device something was last sent to (by name): where a screenshot from the notch goes.
  String? lastTarget;
  String _devicesTold = '';
  final List<String> addresses = []; // laptops added by address, asked again at every start

  final List<Friend> friends = [];
  final Map<String, List<ChatMessage>> chats = {};
  final Map<String, int> unread = {};
  final Map<String, DateTime> lastSeen = {};
  final List<FriendRequest> outgoing = [];
  final List<FriendRequest> incoming = [];
  final List<ClipItem> clipboard = [];
  /// The note, as Holm's notepad on the desktop: one text, at most [maxNote] characters.
  String note = '';
  static const maxNote = 4000;
  /// TOTP authenticator entries (replaces Notes in mobile UI), synced E2E with Desktop.
  final Map<String, TotpEntry> _totp = {};

  // Per-device Extranet (extranet.bbcag.ch) state — never synced via Account.
  bool extranetEnabled = false;
  int extranetTargetMinutes = 492; // 8h 12m default
  int extranetLunchMinutes = 30; // 30m – 90m (1h 30m)
  String? extranetRefreshToken;
  String? extranetEmail;
  String? _extranetPassword;
  String? extranetUserName;
  String? _extranetNotifiedDate;
  String? _extranetAccessToken;
  DateTime? _extranetTokenExpires;
  DateTime? _extranetAutoReloginBlockedUntil;
  ExtranetSnapshot? extranetSnapshot;
  bool _extranetFetching = false;
  Timer? _extranetPoll, _extranetTick;
  final List<ReceivedFile> received = [];
  /// Transport ids plus authenticated note ids (or sealed-text hashes for old notes), persisted and hard-bounded.
  final BoundedIds _seen = BoundedIds(limit: BoundedIds.defaultLimit);
  final BoundedIds _usedInvites = BoundedIds(limit: 128, maxLength: 64);
  int? _since;

  TransferStatus? transfer;
  String? inboxError;
  String? _lastClip;

  /// Asks the person whether to take an offer (set by the UI).
  Future<bool> Function(ShareOffer offer)? askOffer;
  /// Shows every outgoing file name and size. No file send is allowed without this explicit confirmation.
  Future<bool> Function(String title, List<String> paths)? confirmFiles;

  /// A short message for the person (set by the UI).
  void Function(String message)? toast;

  WebSocket? _ws;
  Timer? _reconnect, _poll, _save;
  bool _following = false;
  final Map<String, DateTime> _pinged = {};

  Future<void> load() async {
    final support = await getApplicationSupportDirectory();
    final docs = await getApplicationDocumentsDirectory();
    _file = File(p.join(support.path, 'holm.json'));
    receivedFolder = p.join(docs.path, 'Received');
    Map<String, dynamic> j = {};
    if (await _file.exists()) {
      try {
        j = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      } catch (_) {}
    }
    deviceName = j['deviceName'] as String? ?? deviceName;
    clipboardSync = j['clipboardSync'] as bool? ?? false;
    syncTarget = j['syncTarget'] as String?;
    syncTargetId = OwnDevice.isId(j['syncTargetId']) ? j['syncTargetId'] as String : null;
    lastTarget = j['lastTarget'] as String?;
    addresses.addAll([for (final x in (j['addresses'] as List? ?? [])) x as String]);
    me = j['identity'] != null ? Identity.fromJson(j['identity'] as Map<String, dynamic>) : Identity.create(deviceName);
    if (OwnDevice.isId(j['deviceId'])) deviceId = j['deviceId'] as String;
    account = AccountInfo.fromJson(j['account']);
    notch = NotchSettings.fromJsonString(j['notch'] as String?);
    NotchLink.init();
    Updater.instance.beta = notch.betaUpdates;
    Updater.instance.start();
    NotchLink.onMute = (pkg, name) => setNotch(notch.copyWith(muted: {...notch.muted, pkg: name}));
    NotchLink.onClipboardText = (text) => unawaited(sendClipboardText(text));
    NotchLink.onBeamFile = _beamFromNotch;
    NotchLink.onPhoneStatus = _phoneStatus;
    addListener(_tellNotchDevices);
    NotchLink.settings(notch);
    for (final f in (j['friends'] as List? ?? [])) {
      friends.add(Friend.fromJson(f as Map<String, dynamic>));
    }
    (j['chats'] as Map<String, dynamic>? ?? {}).forEach((k, v) {
      chats[k] = [for (final m in v as List) ChatMessage.fromJson(m as Map<String, dynamic>)];
    });
    (j['unread'] as Map<String, dynamic>? ?? {}).forEach((k, v) => unread[k] = v as int);
    for (final r in (j['outgoing'] as List? ?? [])) {
      outgoing.add(FriendRequest.fromJson(r as Map<String, dynamic>));
    }
    for (final r in (j['incoming'] as List? ?? [])) {
      incoming.add(FriendRequest.fromJson(r as Map<String, dynamic>));
    }
    for (final c in (j['clipboard'] as List? ?? [])) {
      clipboard.add(ClipItem.fromJson(c as Map<String, dynamic>));
    }
    note = j['note'] as String? ?? '';
    for (final raw in (j['totp'] as List? ?? [])) {
      final e = TotpEntry.fromJson(raw);
      if (e != null) _totp[e.id] = e;
    }
    extranetEnabled = j['extranetEnabled'] as bool? ?? false;
    extranetTargetMinutes = ((j['extranetTargetMinutes'] as num?)?.toInt() ?? 492).clamp(60, 16 * 60);
    extranetLunchMinutes = ((j['extranetLunchMinutes'] as num?)?.toInt() ?? 30).clamp(ExtranetSnapshot.minLunchMinutes, ExtranetSnapshot.maxLunchMinutes);
    extranetRefreshToken = j['extranetRefreshToken'] as String?;
    extranetEmail = j['extranetEmail'] as String?;
    _extranetPassword = j['extranetPassword'] as String?;
    extranetUserName = j['extranetUserName'] as String?;
    _extranetNotifiedDate = j['extranetNotifiedDate'] as String?;
    if (extranetEnabled) _startExtranet();
    for (final r in (j['received'] as List? ?? [])) {
      final file = ReceivedFile.fromJson(r as Map<String, dynamic>);
      if (File(file.path).existsSync()) received.add(file);
    }
    _seen.restore(
      [for (final s in (j['seen'] as List? ?? const [])) if (s is String) s],
      times: [for (final t in (j['seenTimes'] as List? ?? const [])) if (t is int) t],
    );
    _usedInvites.restore(
      [for (final s in (j['usedInvites'] as List? ?? const [])) if (s is String) s],
      times: [for (final t in (j['usedInviteTimes'] as List? ?? const [])) if (t is int) t],
    );
    _since = j['since'] as int?;
    _lastClip = j['lastClip'] as String?;

    nearby = NearbyService(deviceName)..incoming = _onIncoming;
    nearby.changes.listen((_) => notifyListeners());
    try {
      await nearby.start();
      for (final host in addresses) {
        await nearby.addAddress(host);
      }
    } catch (e) {
      toast?.call("Couldn't start nearby sharing: $e");
    }
    _saveNow();
    startInbox();
    if (account != null) unawaited(refreshAccount());
  }

  void _changed() {
    notifyListeners();
    _save?.cancel();
    _save = Timer(const Duration(milliseconds: 400), _saveNow);
  }

  void _saveNow() {
    final now = unixNow();
    final j = {
      'deviceName': deviceName,
      'deviceId': deviceId,
      'account': account?.toJson(),
      'notch': notch.toJsonString(),
      'clipboardSync': clipboardSync,
      'syncTarget': syncTarget,
      'syncTargetId': syncTargetId,
      'lastTarget': lastTarget,
      'addresses': addresses,
      'identity': me.toJson(),
      'friends': [for (final f in friends) f.toJson()],
      'chats': {for (final e in chats.entries) e.key: [for (final m in e.value) m.toJson()]},
      'unread': unread,
      'outgoing': [for (final r in outgoing) r.toJson()],
      'incoming': [for (final r in incoming) r.toJson()],
      'clipboard': [for (final c in clipboard) c.toJson()],
      'note': note,
      'totp': [for (final e in _totp.values) e.toJson()],
      'extranetEnabled': extranetEnabled,
      'extranetTargetMinutes': extranetTargetMinutes,
      'extranetLunchMinutes': extranetLunchMinutes,
      'extranetRefreshToken': extranetRefreshToken,
      'extranetEmail': extranetEmail,
      'extranetPassword': _extranetPassword,
      'extranetUserName': extranetUserName,
      'extranetNotifiedDate': _extranetNotifiedDate,
      'received': [for (final r in received) r.toJson()],
      'seen': _seen.toJson(now: now),
      'seenTimes': _seen.timesToJson(now: now),
      'usedInvites': _usedInvites.toJson(now: now),
      'usedInviteTimes': _usedInvites.timesToJson(now: now),
      'since': _since,
      'lastClip': _lastClip,
    };
    try {
      final temp = File('${_file.path}.tmp');
      temp.writeAsStringSync(jsonEncode(j));
      temp.renameSync(_file.path);
    } catch (_) {}
  }

  // ───────────── settings ─────────────

  void setDeviceName(String name) {
    name = name.trim();
    if (name.isEmpty || name == deviceName) return;
    deviceName = name.length > 40 ? name.substring(0, 40) : name;
    nearby.name = deviceName;
    if (account == null) me = me.withName(deviceName); // signed in, friends see the account's profile name
    nearby.refresh();
    announceDevice(force: true);
    _changed();
  }

  void setNotch(NotchSettings next) {
    if (next.betaUpdates != notch.betaUpdates) {
      Updater.instance.beta = next.betaUpdates;
      unawaited(Updater.instance.check());
    }
    notch = next;
    NotchLink.settings(next);
    _changed();
  }

  // ───────────── Extranet (extranet.bbcag.ch, per-device, read-only) ─────────────

  void setExtranetEnabled(bool on) {
    if (extranetEnabled == on) return;
    extranetEnabled = on;
    if (on) {
      _startExtranet();
    } else {
      _stopExtranet();
    }
    _changed();
  }

  void setExtranetTargetMinutes(int minutes) {
    extranetTargetMinutes = minutes.clamp(60, 16 * 60);
    _pushExtranetToNotch(notifyIfReady: false);
    _changed();
  }

  void setExtranetLunchMinutes(int minutes) {
    extranetLunchMinutes = minutes.clamp(ExtranetSnapshot.minLunchMinutes, ExtranetSnapshot.maxLunchMinutes);
    _pushExtranetToNotch(notifyIfReady: false);
    _changed();
  }

  Future<void> signInExtranet(String email, String password) async {
    final auth = await ExtranetClient.signIn(email, password);
    _extranetAccessToken = auth.accessToken;
    _extranetTokenExpires = DateTime.now().add(Duration(seconds: (auth.expiresInSeconds - 20).clamp(30, 3600)));
    _extranetAutoReloginBlockedUntil = null;
    extranetRefreshToken = auth.refreshToken;
    extranetEmail = email.trim();
    _extranetPassword = password;
    extranetUserName = auth.userName ?? email.trim();
    extranetEnabled = true;
    _startExtranet();
    _changed();
    await refreshExtranet();
  }

  void signOutExtranet() {
    _extranetAccessToken = null;
    _extranetTokenExpires = null;
    _extranetAutoReloginBlockedUntil = null;
    extranetRefreshToken = null;
    extranetEmail = null;
    _extranetPassword = null;
    extranetUserName = null;
    extranetSnapshot = null;
    _pushExtranetToNotch(notifyIfReady: false);
    _changed();
  }

  void _startExtranet() {
    _extranetPoll?.cancel();
    _extranetTick?.cancel();
    _extranetPoll = Timer.periodic(const Duration(minutes: 3), (_) => unawaited(refreshExtranet()));
    _extranetTick = Timer.periodic(const Duration(seconds: 20), (_) => _pushExtranetToNotch(notifyIfReady: true));
    _pushExtranetToNotch(notifyIfReady: false);
    if (extranetRefreshToken != null || (extranetEmail != null && _extranetPassword != null)) {
      unawaited(refreshExtranet());
    }
  }

  void _stopExtranet() {
    _extranetPoll?.cancel();
    _extranetTick?.cancel();
    _extranetPoll = null;
    _extranetTick = null;
    NotchLink.send({'type': 'extranet', 'enabled': false});
  }

  Future<bool> _tryAutoReloginExtranet() async {
    final blocked = _extranetAutoReloginBlockedUntil;
    if (blocked != null && DateTime.now().isBefore(blocked)) return false;
    final email = extranetEmail;
    final password = _extranetPassword;
    if (email == null || email.isEmpty || password == null || password.isEmpty) return false;
    try {
      final auth = await ExtranetClient.signIn(email, password);
      _extranetAccessToken = auth.accessToken;
      _extranetTokenExpires = DateTime.now().add(Duration(seconds: (auth.expiresInSeconds - 20).clamp(30, 3600)));
      extranetRefreshToken = auth.refreshToken;
      extranetUserName = auth.userName ?? email;
      _extranetAutoReloginBlockedUntil = null;
      _changed();
      return true;
    } catch (_) {
      _extranetAutoReloginBlockedUntil = DateTime.now().add(const Duration(minutes: 30));
      throw const ExtranetAuthExpiredException('Extranet-Sitzung abgelaufen – automatische Neuanmeldung fehlgeschlagen. Bitte neu anmelden.');
    }
  }

  Future<void> refreshExtranet() async {
    if (!extranetEnabled || _extranetFetching) return;
    final refreshToken = extranetRefreshToken;
    final hasCreds = extranetEmail != null && extranetEmail!.isNotEmpty && _extranetPassword != null && _extranetPassword!.isNotEmpty;
    if ((refreshToken == null || refreshToken.isEmpty) && !hasCreds) {
      extranetSnapshot = ExtranetSnapshot(
        fetchedAt: DateTime.now(),
        intervals: const [],
        targetMinutes: extranetTargetMinutes,
        signedIn: false,
      );
      _pushExtranetToNotch(notifyIfReady: false);
      notifyListeners();
      return;
    }
    _extranetFetching = true;
    try {
      List<ExtranetInterval> intervals;
      try {
        if (_extranetAccessToken == null || _extranetTokenExpires == null || DateTime.now().isAfter(_extranetTokenExpires!)) {
          if (refreshToken == null || refreshToken.isEmpty) {
            throw const ExtranetAuthExpiredException('Kein Refresh-Token vorhanden.');
          }
          final auth = await ExtranetClient.refresh(refreshToken);
          _extranetAccessToken = auth.accessToken;
          _extranetTokenExpires = DateTime.now().add(Duration(seconds: (auth.expiresInSeconds - 20).clamp(30, 3600)));
          if (auth.refreshToken.isNotEmpty && auth.refreshToken != extranetRefreshToken) {
            extranetRefreshToken = auth.refreshToken;
            _changed();
          }
        }
        intervals = await ExtranetClient.fetchToday(_extranetAccessToken!);
      } on ExtranetAuthExpiredException {
        _extranetAccessToken = null;
        if (!await _tryAutoReloginExtranet()) rethrow;
        intervals = await ExtranetClient.fetchToday(_extranetAccessToken!);
      }
      extranetSnapshot = ExtranetSnapshot(
        fetchedAt: DateTime.now(),
        intervals: intervals,
        targetMinutes: extranetTargetMinutes,
        lunchMinutes: extranetLunchMinutes,
        signedIn: true,
      );
    } catch (e) {
      _extranetAccessToken = null;
      final authExpired = e is ExtranetAuthExpiredException;
      extranetSnapshot = ExtranetSnapshot(
        fetchedAt: DateTime.now(),
        intervals: authExpired ? const [] : (extranetSnapshot?.intervals ?? const []),
        targetMinutes: extranetTargetMinutes,
        lunchMinutes: extranetLunchMinutes,
        signedIn: extranetRefreshToken != null,
        error: e.toString().replaceFirst('Exception: ', ''),
        authExpired: authExpired,
      );
    } finally {
      _extranetFetching = false;
      _pushExtranetToNotch(notifyIfReady: true);
      notifyListeners();
    }
  }

  void _pushExtranetToNotch({required bool notifyIfReady}) {
    if (!extranetEnabled) {
      NotchLink.send({'type': 'extranet', 'enabled': false});
      return;
    }
    final now = DateTime.now();
    if ((extranetRefreshToken == null || extranetRefreshToken!.isEmpty) &&
        (extranetEmail == null || _extranetPassword == null)) {
      NotchLink.send({'type': 'extranet', 'enabled': true, 'title': 'Extranet', 'detail': 'Nicht angemeldet', 'ready': false});
      return;
    }
    final snap = extranetSnapshot;
    if (snap == null) {
      NotchLink.send({'type': 'extranet', 'enabled': true, 'title': 'Extranet', 'detail': 'Lade…', 'ready': false});
      return;
    }
    if (snap.authExpired) {
      NotchLink.send({'type': 'extranet', 'enabled': true, 'title': 'Extranet', 'detail': 'Sitzung abgelaufen · neu anmelden', 'ready': false});
      return;
    }
    if (snap.intervals.isEmpty) {
      NotchLink.send({
        'type': 'extranet',
        'enabled': true,
        'title': 'Extranet',
        'detail': snap.error ?? 'Noch nicht gebadgt',
        'ready': false,
      });
      return;
    }
    final live = ExtranetSnapshot(
      fetchedAt: snap.fetchedAt,
      intervals: snap.intervals,
      targetMinutes: extranetTargetMinutes,
      lunchMinutes: extranetLunchMinutes,
      signedIn: true,
    );
    final rem = live.remainingAt(now);
    final worked = live.workedAt(now);
    if (rem <= Duration.zero) {
      final over = live.overtimeAt(now);
      final overStr = over.inMinutes >= 1 ? ' (+${ExtranetSnapshot.formatDuration(over)})' : '';
      NotchLink.send({
        'type': 'extranet',
        'enabled': true,
        'title': 'Ausbadgen möglich!$overStr',
        'detail': '${ExtranetSnapshot.formatDuration(worked)} gearbeitet',
        'ready': true,
      });
      if (notifyIfReady) {
        final todayKey = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
        if (_extranetNotifiedDate != todayKey) {
          _extranetNotifiedDate = todayKey;
          _changed();
          NotchLink.send({
            'type': 'holm.extranet',
            'title': 'Ausbadgen möglich!',
            'text': 'Tagessoll (${ExtranetSnapshot.formatDuration(live.target)}) erreicht',
          });
        }
      }
    } else {
      final fin = live.finishAt(now);
      final until = fin != null ? 'bis ${ExtranetSnapshot.formatHm(fin)}' : '';
      final stateStr = live.isClockedIn ? until : '$until (Pause)';
      NotchLink.send({
        'type': 'extranet',
        'enabled': true,
        'title': 'Noch ${ExtranetSnapshot.formatDuration(rem)}',
        'detail': stateStr,
        'ready': false,
      });
    }
  }

  /// The app went to the background or came back: a running transfer moves to the notch, and back.
  void setForeground(bool front) {
    if (foreground == front) return;
    foreground = front;
    if (front) unawaited(refreshAccount()); // the PC may have changed the account's identity meanwhile
    final t = transfer;
    if (!front && t != null && !t.done) _toNotch(t);
    if (front) _clearNotchTransfer();
  }

  /// The notch's overview shows which of Holm's devices are there.
  void _tellNotchDevices() {
    final names = [for (final t in targets) t.name];
    final key = names.join('\n');
    if (key == _devicesTold) return;
    _devicesTold = key;
    NotchLink.send({'type': 'holm.devices', 'devices': names});
  }

  /// What happens on the phone, for the notch of the account's PCs: a note in our own inbox, live only (a PC that
  /// isn't running doesn't need yesterday's call). Holm.Core: FriendNoteKind.Phone.
  String? _lastCodeSent;
  DateTime _lastCodeAt = DateTime(0);

  void _phoneStatus(Map<String, Object?> status) {
    if (account == null) return;
    // A login or verification code: the PCs offer to copy it. Only the code goes, never the message; while the phone is
    // locked the service passes the notification only for this (lockedCodeOnly), and nothing else of it leaves.
    if (notch.codesToPc && status['kind'] == 'notification' && status['on'] != false) {
      final code = findCodeInNotification(status['title'] as String?, status['detail'] as String?);
      final now = DateTime.now();
      if (code != null && (code != _lastCodeSent || now.difference(_lastCodeAt) > const Duration(minutes: 2))) {
        _lastCodeSent = code;
        _lastCodeAt = now;
        final from = '${status['title'] ?? ''}'.trim();
        unawaited(Inbox.post(
          _ownCard,
          Notes.seal(me, _ownCard, 'phone', {'D': deviceId, 'Y': 'code', 'V': from.isEmpty ? 'Your phone' : from, 'W': code, 'Z': unixNow()},
              from: deviceName),
          keep: false,
        ).catchError((_) {}));
      }
    }
    if (status['lockedCodeOnly'] == true || !notch.toPc) return;
    final on = status['on'] != false;
    unawaited(Inbox.post(
      _ownCard,
      Notes.seal(me, _ownCard, 'phone', {
        'D': deviceId,
        'Y': status['kind'],
        'V': status['title'],
        'W': status['detail'],
        'Z': status['since'],
        'A': on ? null : false,
        // The notification's key: the PC can close it here (Holm.Core PhoneStatus.Key).
        'I': status['key'],
        // More of the phone's state, as JSON (connections, Do Not Disturb): Holm.Core PhoneStatus.Extra.
        'M': status['extra'] is Map ? Notes.chatText(jsonEncode(status['extra'])) : null,
      }, from: deviceName),
      keep: false,
    ).catchError((_) {}));
  }

  /// "Send" on a screenshot in the notch: to the device something last went to, else the first one there.
  Future<void> _beamFromNotch(String uri) async {
    final target = _targetNamed(lastTarget) ?? (targets.isEmpty ? null : targets.first);
    if (target == null) {
      _status(TransferStatus('No PC to send to', 'Open HolyNotch on your PC, or sign in to your HolyNotch account', failed: true, done: true));
      return;
    }
    final path = await NotchLink.copyUri(uri);
    if (path == null) {
      _status(TransferStatus("Couldn't send", 'The screenshot could not be read', failed: true, done: true));
      return;
    }
    await sendFiles(target, [path]);
  }

  /// The notch shows a running transfer (it went there while the app was in the background).
  bool _transferInNotch = false;

  void _toNotch(TransferStatus t) {
    _transferInNotch = !t.done;
    NotchLink.send({
      'type': 'holm.transfer',
      'title': t.title,
      'detail': t.detail,
      'progress': t.progress,
      'done': t.done,
      'failed': t.failed,
    });
  }

  /// The app shows the transfer again: the notch's "Sending…" goes, or it would stay there after the end.
  void _clearNotchTransfer() {
    if (!_transferInNotch) return;
    _transferInNotch = false;
    NotchLink.send({'type': 'holm.transfer', 'clear': true});
  }

  void setClipboardSync(bool on, [SendTarget? target]) {
    if (on && target?.device == null) {
      // Automatic clipboard movement is account-only. A nearby name is not proof of identity.
      clipboardSync = false;
      _changed();
      return;
    }
    clipboardSync = on;
    if (on) {
      final device = target!.device!;
      syncTarget = device.name;
      syncTargetId = device.id;
    }
    _changed();
    if (on) syncClipboardNow();
  }

  OwnDevice? get _syncDevice {
    if (account == null || !clipboardSync) return null;
    final devices = ownDevices;
    if (syncTargetId case final id?) {
      for (final device in devices) {
        if (device.id == id) return device;
      }
      return null;
    }
    // Migration from the old name-only setting: resolve only against authenticated account devices, and only when
    // the name is unique. It can never select an unauthenticated nearby peer.
    final matches = devices.where((d) => d.name == syncTarget).toList();
    return matches.length == 1 ? matches.first : null;
  }

  bool _isSyncSender(String? deviceId, String name) {
    if (deviceId == null || account == null || !clipboardSync) return false;
    if (syncTargetId != null) return deviceId == syncTargetId;
    final matches = ownDevices.where((d) => d.name == syncTarget).toList();
    return matches.length == 1 && matches.first.id == deviceId;
  }

  /// Asks one address directly and remembers it (a network that drops broadcasts).
  Future<void> addAddress(String host) async {
    await nearby.addAddress(host);
    final clean = host.trim();
    if (!addresses.contains(clean)) addresses.add(clean);
    _changed();
  }

  // ───────────── nearby: sending ─────────────

  /// Everywhere something can go: unauthenticated nearby Holms first, then authenticated account devices. A nearby
  // name collision is hidden rather than allowed to shadow the account device: LAN discovery proves no identity.
  List<SendTarget> get targets {
    final devices = ownDevices;
    final accountNames = {for (final device in devices) device.name.toLowerCase()};
    final list = [
      for (final peer in nearby.peers)
        if (!accountNames.contains(peer.name.toLowerCase())) SendTarget.nearby(peer),
    ];
    list.addAll([for (final device in devices) SendTarget.device(device)]);
    return list;
  }

  SendTarget? _targetNamed(String? name) {
    for (final t in targets) {
      if (t.name == name) return t;
    }
    return null;
  }

  Future<bool> sendFiles(SendTarget target, List<String> paths) async {
    final confirm = confirmFiles;
    if (confirm == null || !await confirm('Send ${paths.length} file(s)?', List.unmodifiable(paths))) return false;
    return _send(target, [for (final path in paths) Outgoing.file(path)], text: false);
  }

  /// Sends files to a friend over the internet via HolyNotch's transit relay.
  Future<bool> sendFilesToFriend(Friend friend, List<String> paths) async {
    final confirm = confirmFiles;
    if (confirm == null || !await confirm('Send ${paths.length} file(s) to ${friend.name}?', List.unmodifiable(paths))) return false;
    final items = [for (final path in paths) Outgoing.file(path)];
    final what = items.length == 1 ? items.first.name : '${items.length} files';
    SecureChannel? channel;
    try {
      _status(TransferStatus('Asking ${friend.name}…', 'Over the internet'));
      final secret = ShareSecret.create();
      await Inbox.post(friend, Notes.seal(me, friend, 'files', {'S': base64Encode(secret)}));
      _status(TransferStatus('Waiting for ${friend.name}', 'They choose whether to accept $what'));
      channel = await RelayLink.connectWithRetry(secret, initiator: true, patience: const Duration(seconds: 40));
      final accepted = await sendTransfer(channel, me.name, items, text: false, progress: (v) {
        _status(TransferStatus('Sending to ${friend.name}', what, progress: v));
      });
      _status(accepted
          ? TransferStatus('Sent', 'To ${friend.name} · $what', done: true)
          : TransferStatus('Declined', '${friend.name} said no', failed: true, done: true));
      toast?.call(accepted ? 'Sent $what to ${friend.name}' : '${friend.name} declined');
      return accepted;
    } catch (e) {
      final detail = e is TimeoutException ? "${friend.name} isn't online right now · ${errorCode(e)}" : _why(e);
      _status(TransferStatus("Couldn't send", detail, failed: true, done: true));
      toast?.call("Couldn't send to ${friend.name}: $detail");
      return false;
    } finally {
      await channel?.close();
    }
  }

  Future<bool> sendText(SendTarget target, String text, {bool quiet = false}) async {
    final bytes = Uint8List.fromList(utf8.encode(text));
    if (target.device != null && account != null && bytes.length <= maxChatBytes) {
      try {
        await Inbox.post(
          _ownCard,
          Notes.seal(me, _ownCard, 'clipboard', {'D': deviceId, 'M': Notes.chatText(text)}, from: deviceName),
          keep: false,
        );
        if (!quiet) _status(TransferStatus('Sent to ${target.name}', 'Copied to their clipboard', done: true));
        return true;
      } catch (_) {
        // Fall through to relay transfer if the live clipboard note couldn't be posted.
      }
    }
    if (bytes.length > maxTextBytes) {
      return _send(target, [Outgoing.memory('Text.txt', bytes)], text: false, quiet: quiet);
    }
    return _send(target, [Outgoing.memory('Text.txt', bytes)], text: true, quiet: quiet);
  }

  Future<bool> _send(SendTarget target, List<Outgoing> items, {required bool text, bool quiet = false}) async {
    final what = text ? 'text' : (items.length == 1 ? items.first.name : '${items.length} files');
    final peerName = target.name;
    final waiting = TransferStatus('Waiting for $peerName', text ? 'They choose whether to copy it' : 'They choose whether to accept $what');
    SecureChannel? channel;
    try {
      if (target.device case final device?) {
        // Anywhere: a note in our inbox for that device, then both meet on the relay (as Holm sends to friends).
        _status(TransferStatus('Asking $peerName…', 'Over the internet'));
        final secret = ShareSecret.create();
        final sealed = Notes.seal(me, _ownCard, 'files', {'S': base64Encode(secret), 'D': deviceId, 'N': device.id}, from: deviceName);
        await Inbox.post(_ownCard, sealed);
        _status(waiting);
        // Re-post the same secret once after 10s if still waiting (covers a brief SSE reconnect on the receiver;
        // both sides deduplicate by secret).
        final retryTimer = Timer(const Duration(seconds: 10), () {
          Inbox.post(_ownCard, sealed).catchError((_) {});
        });
        try {
          channel = await RelayLink.connectWithRetry(secret, initiator: true, patience: const Duration(seconds: 45));
        } finally {
          retryTimer.cancel();
        }
      } else {
        _status(waiting);
        channel = await NearbyService.connect(target.peer!);
        if (channel.verificationCode case final code?) {
          _status(TransferStatus(
              'Waiting for $peerName', 'Check code $code · ${text ? 'waiting to copy' : 'waiting to accept $what'}'));
        }
      }
      final accepted = await sendTransfer(channel, deviceName, items, text: text, progress: (v) {
        _status(TransferStatus('Sending to $peerName', what, progress: v));
      });
      if (accepted && lastTarget != peerName) {
        lastTarget = peerName;
        _changed();
      }
      _status(accepted
          ? TransferStatus(text ? 'Text sent' : 'Sent', 'To $peerName · $what', done: true)
          : TransferStatus('Declined', '$peerName said no', failed: true, done: true));
      return accepted;
    } catch (e) {
      final device = target.device;
      if (device != null && e is TimeoutException) {
        // Keep the device in the list and re-query instead of dropping it on a transient timeout.
        announceDevice(force: true, query: true);
        _status(TransferStatus("$peerName isn't available", "HolyNotch isn't open there right now", failed: true, done: true));
      } else {
        _status(TransferStatus("Couldn't send", _why(e), failed: true, done: true));
      }
      return false;
    } finally {
      await channel?.close();
    }
  }

  /// Why a transfer failed, with the error code (net/errors.dart, the same codes as on the desktop).
  String _why(Object e) {
    if (e is SenderCancelled) return 'The sender cancelled';
    debugPrint('Transfer failed: $e');
    if (e is SocketException || e is TimeoutException) return 'The other device could not be reached · ${errorCode(e)}';
    return errorCode(e);
  }

  Timer? _clearStatus;
  DateTime _lastProgress = DateTime(0);
  void _status(TransferStatus s) {
    if (s.progress != null && !s.done && s.progress! < 1) {
      final now = DateTime.now();
      if (now.difference(_lastProgress) < const Duration(milliseconds: 125) && transfer?.title == s.title) return;
      _lastProgress = now;
    }
    transfer = s;
    if (!foreground) {
      _toNotch(s);
    } else {
      _clearNotchTransfer();
    }
    _clearStatus?.cancel();
    if (s.done) {
      _clearStatus = Timer(const Duration(seconds: 6), () {
        transfer = null;
        notifyListeners();
      });
    }
    notifyListeners();
  }

  void dismissTransfer() {
    transfer = null;
    notifyListeners();
  }

  // ───────────── nearby: receiving ─────────────

  Future<void> _onIncoming(SecureChannel channel, {String? knownSender, String? knownSenderId, bool ownAccountDevice = false}) async {
    String sender = knownSender ?? '';
    try {
      final got = await receiveTransfer(channel, (offer) async {
        // Over the relay the note proved which account device it is: show the name we know it by. A nearby ECDH
        // connection is encrypted but unauthenticated, and must always ask before touching the clipboard.
        if (knownSender != null) {
          offer = ShareOffer(knownSender, offer.files, offer.isText, authenticated: true, senderDeviceId: knownSenderId);
        }
        sender = offer.sender;
        if (ownAccountDevice) return true;
        if (offer.isText && _isSyncSender(knownSenderId, sender)) return true;
        final ask = askOffer;
        if (ask == null || !foreground) {
          // The app isn't open: the notch asks, with the same authentication warning as the in-app dialog.
          final summary = !offer.authenticated && offer.verificationCode != null
              ? 'Code ${offer.verificationCode} · ${offerSummary(offer)}'
              : offerSummary(offer);
          return NotchLink.ask(offer.sender, summary, offer.isText, authenticated: offer.authenticated);
        }
        return ask(offer).timeout(const Duration(seconds: 60), onTimeout: () => false);
      }, receivedFolder, progress: (offer, v) {
        if (!offer.isText) _status(TransferStatus('Receiving from ${offer.sender}', '${offer.files.length} file(s)', progress: v));
      });
      if (got == null) {
        _status(TransferStatus('Declined', 'Nothing was saved from $sender', done: true, failed: true));
        return;
      }
      if (got.text != null) {
        await Clipboard.setData(ClipboardData(text: got.text!));
        _lastClip = got.text;
        _addClip(ClipItem(got.text!, DateTime.now(), sender));
        if (foreground) {
          _status(TransferStatus('Text from $sender', 'Copied to your clipboard', done: true));
        } else {
          // In the notch: what was copied, and a button to copy it again. In the app: done, not "Connecting…".
          NotchLink.send({'type': 'holm.clipboard', 'text': got.text, 'from': sender});
          transfer = TransferStatus('Text from $sender', 'Copied to your clipboard', done: true);
          notifyListeners();
          _clearStatus?.cancel();
          _clearStatus = Timer(const Duration(seconds: 6), () {
            transfer = null;
            notifyListeners();
          });
        }
        return;
      }
      for (final path in got.paths) {
        received.insert(0, ReceivedFile(path, sender, DateTime.now()));
        unawaited(NotchLink.saveToDownloads(path));
      }
      _status(TransferStatus(
          got.paths.length == 1 ? 'Saved ${p.basename(got.paths.first)}' : 'Saved ${got.paths.length} files',
          'From $sender',
          done: true));
      _changed();
    } catch (e) {
      _status(TransferStatus("Couldn't receive", _why(e), failed: true, done: true));
    }
  }

  void deleteReceived(ReceivedFile file) {
    received.remove(file);
    try {
      File(file.path).deleteSync();
    } catch (_) {}
    _changed();
  }

  // ───────────── clipboard ─────────────

  void _addClip(ClipItem item) {
    clipboard.removeWhere((c) => c.text == item.text);
    clipboard.insert(0, item);
    if (clipboard.length > 50) clipboard.removeRange(50, clipboard.length);
    _changed();
  }

  void removeClip(ClipItem item) {
    clipboard.remove(item);
    _changed();
  }

  void clearClipboardHistory() {
    clipboard.clear();
    _changed();
  }

  /// Reads the clipboard into the history; with sync on, sends it to the sync device when it's new.
  /// Android lets an app read the clipboard only while it is in front, so this runs when the app opens (and the
  /// notch's "To PC" button reads it while the notch holds the focus, see [sendClipboardText]).
  Future<void> syncClipboardNow() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.trim().isEmpty) return;
    final isNew = text != _lastClip;
    _lastClip = text;
    _addClip(ClipItem(text, DateTime.now()));
    if (!isNew || !clipboardSync || account == null) return;
    await _sendClipToPcs(text);
  }

  /// "To PC" in the notch's overview: the text the notch just read goes to the account's PCs, asked for explicitly,
  /// so also with sync off. The notch says whether it went.
  Future<void> sendClipboardText(String text) async {
    if (text.trim().isEmpty) return;
    _lastClip = text;
    _addClip(ClipItem(text, DateTime.now()));
    if (account == null) {
      NotchLink.send({'type': 'holm.clipboardSent', 'ok': false, 'message': 'Sign in to send to your PC'});
      return;
    }
    try {
      await _sendClipToPcs(text);
      NotchLink.send({'type': 'holm.clipboardSent', 'ok': true, 'message': 'Clipboard sent to your PC'});
    } catch (e) {
      NotchLink.send({'type': 'holm.clipboardSent', 'ok': false, 'message': "Couldn't send · ${errorCode(e)}"});
    }
  }

  Future<void> _sendClipToPcs(String text) async {
    final bytes = utf8.encode(text);
    if (bytes.length <= maxChatBytes) {
      await Inbox.post(
        _ownCard,
        Notes.seal(me, _ownCard, 'clipboard', {'D': deviceId, 'M': Notes.chatText(text)}, from: deviceName),
        keep: false,
      );
      return;
    }
    // Larger texts go over the relay to the chosen sync device (or the first online account device).
    final device = _syncDevice ?? (ownDevices.isNotEmpty ? ownDevices.first : null);
    if (device != null) await sendText(SendTarget.device(device), text, quiet: true);
  }

  Future<void> copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    _lastClip = text;
    _addClip(ClipItem(text, DateTime.now()));
  }

  // ───────────── note ─────────────

  void setNote(String text) {
    text = text.characters.take(maxNote).toString();
    if (text == note) return;
    note = text;
    _changed();
  }

  // ───────────── the Holm account and its devices ─────────────

  /// Our own inbox as a card: notes to the account's other devices are sealed for it and posted to it.
  Friend get _ownCard => Friend(name: deviceName, topic: me.topic, key: me.publicKey, server: relayServer);

  /// The account's other devices that spoke within thirty minutes.
  List<OwnDevice> get ownDevices {
    final now = DateTime.now();
    return _devices.values.where((d) => now.difference(d.seen) < const Duration(minutes: 30)).toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  void clearPendingRecoveryCode() {
    if (pendingRecoveryCode == null) return;
    pendingRecoveryCode = null;
    notifyListeners();
  }

  /// Creates a new HolyNotch account, wraps a fresh data key in its vault, generates a recovery code, and signs in.
  Future<String?> signUp(String email, String password) async {
    final normalizedEmail = AccountKeys.normalizeEmail(email);
    if (!normalizedEmail.contains('@') || normalizedEmail.length < 5) {
      lastAccountErrorCode = 'INVALID_EMAIL';
      return 'Type your email address.';
    }
    if (password.length < AccountKeys.minPassword) {
      lastAccountErrorCode = 'WEAK_PASSWORD';
      return 'The password needs at least ${AccountKeys.minPassword} characters.';
    }
    accountBusy = true;
    accountError = null;
    lastAccountErrorCode = null;
    notifyListeners();
    try {
      final keys = await AccountKeys.derive(normalizedEmail, password);
      final session = await Firebase.signUp(normalizedEmail, keys.signInSecret);
      final dataKey = AccountVault.newDataKey();
      final wrapped = AccountVault.wrapDataKey(keys, session.uid, dataKey);
      if (!await Firebase.put('users/${session.uid}', {'vault': wrapped}, session.idToken)) {
        throw const AccountException('The account vault could not be initialized. Try signing in.');
      }
      try {
        final code = RecoveryCode.generate();
        final recKeys = await RecoveryKeys.derive(normalizedEmail, code);
        final recVault = AccountVault.wrapRecoveryKey(recKeys, session.uid, dataKey);
        await Firebase.setRecovery(session.idToken, recKeys.recoveryAuth, recVault);
        pendingRecoveryCode = code;
      } catch (_) {}
      account = AccountInfo(normalizedEmail, session.uid, session.refreshToken, dataKey);
      announceDevice(force: true);
      unawaited(refreshAccount());
      return null;
    } on AccountException catch (e) {
      lastAccountErrorCode = e.code;
      return e.message;
    } catch (e) {
      return "Couldn't create account: $e";
    } finally {
      accountBusy = false;
      _changed();
    }
  }

  /// Generates and uploads a new recovery code for the signed-in account, replacing the previous one.
  Future<String?> generateRecoveryCode() async {
    final info = account;
    if (info == null) return 'Sign in first.';
    accountBusy = true;
    lastAccountErrorCode = null;
    notifyListeners();
    try {
      final session = await Firebase.refresh(info.refreshToken);
      final code = RecoveryCode.generate();
      final recKeys = await RecoveryKeys.derive(info.email, code);
      final recVault = AccountVault.wrapRecoveryKey(recKeys, info.uid, info.dataKey);
      await Firebase.setRecovery(session.idToken, recKeys.recoveryAuth, recVault);
      account = AccountInfo(info.email, info.uid, session.refreshToken, info.dataKey);
      pendingRecoveryCode = code;
      return null;
    } on AccountException catch (e) {
      lastAccountErrorCode = e.code;
      return e.message;
    } catch (e) {
      return "Couldn't generate recovery code: $e";
    } finally {
      accountBusy = false;
      _changed();
    }
  }

  /// Changes the password for the signed-in account, re-wrapping the existing data key and keeping cloud data intact.
  Future<String?> changePassword(String currentPassword, String newPassword) async {
    final info = account;
    if (info == null) return 'Sign in first.';
    if (currentPassword.isEmpty) {
      lastAccountErrorCode = 'INVALID_PASSWORD';
      return 'Type your current password.';
    }
    if (newPassword.length < AccountKeys.minPassword) {
      lastAccountErrorCode = 'WEAK_PASSWORD';
      return 'The password needs at least ${AccountKeys.minPassword} characters.';
    }
    accountBusy = true;
    lastAccountErrorCode = null;
    notifyListeners();
    try {
      final session = await Firebase.refresh(info.refreshToken);
      final oldKeys = await AccountKeys.derive(info.email, currentPassword);
      final newKeys = await AccountKeys.derive(info.email, newPassword);
      final newVault = AccountVault.wrapDataKey(newKeys, info.uid, info.dataKey);
      final next = await Firebase.changePassword(session.idToken, oldKeys.signInSecret, newKeys.signInSecret, newVault);
      account = AccountInfo(info.email, info.uid, next.refreshToken, info.dataKey);
      return null;
    } on AccountException catch (e) {
      lastAccountErrorCode = e.code;
      return e.message;
    } catch (e) {
      return "Couldn't change password: $e";
    } finally {
      accountBusy = false;
      _changed();
    }
  }

  /// Resets the password using a recovery code, rotating to a fresh recovery code and preserving all cloud sync data.
  Future<String?> resetWithRecovery(String email, String code, String newPassword) async {
    final normalizedEmail = AccountKeys.normalizeEmail(email);
    if (!normalizedEmail.contains('@') || normalizedEmail.length < 5) {
      lastAccountErrorCode = 'INVALID_EMAIL';
      return 'Type your email address.';
    }
    final normalizedCode = RecoveryCode.tryNormalize(code);
    if (normalizedCode == null) {
      lastAccountErrorCode = 'INVALID_RECOVERY_CODE';
      return 'Type a valid recovery code (HN-REC-…).';
    }
    if (newPassword.length < AccountKeys.minPassword) {
      lastAccountErrorCode = 'WEAK_PASSWORD';
      return 'The password needs at least ${AccountKeys.minPassword} characters.';
    }
    accountBusy = true;
    accountError = null;
    lastAccountErrorCode = null;
    notifyListeners();
    try {
      final oldRec = await RecoveryKeys.derive(normalizedEmail, normalizedCode);
      final lookedUp = await Firebase.getRecoveryVault(normalizedEmail, oldRec.recoveryAuth);
      final dataKey = AccountVault.unwrapRecoveryKey(oldRec, lookedUp.uid, lookedUp.recoveryVault);
      final newKeys = await AccountKeys.derive(normalizedEmail, newPassword);
      final newVault = AccountVault.wrapDataKey(newKeys, lookedUp.uid, dataKey);
      final nextCode = RecoveryCode.generate();
      final nextRec = await RecoveryKeys.derive(normalizedEmail, nextCode);
      final nextRecVault = AccountVault.wrapRecoveryKey(nextRec, lookedUp.uid, dataKey);
      final session = await Firebase.resetWithRecovery(
        normalizedEmail,
        oldRec.recoveryAuth,
        newKeys.signInSecret,
        newVault,
        newRecoveryAuth: nextRec.recoveryAuth,
        newRecoveryVault: nextRecVault,
      );
      final data = await AccountData.fetch(session.uid, session.idToken, dataKey);
      account = AccountInfo(normalizedEmail, session.uid, session.refreshToken, dataKey);
      pendingRecoveryCode = nextCode;
      _apply(data);
      return null;
    } on AccountException catch (e) {
      lastAccountErrorCode = e.code;
      return e.message;
    } catch (e) {
      return "Couldn't reset password: $e";
    } finally {
      accountBusy = false;
      _changed();
    }
  }

  /// Requests a 6-digit password reset code via SMTP email fallback.
  Future<String?> sendPasswordReset(String email) async {
    final normalizedEmail = AccountKeys.normalizeEmail(email);
    if (!normalizedEmail.contains('@') || normalizedEmail.length < 5) {
      lastAccountErrorCode = 'INVALID_EMAIL';
      return 'Type your email address.';
    }
    accountBusy = true;
    lastAccountErrorCode = null;
    notifyListeners();
    try {
      await Firebase.sendPasswordReset(normalizedEmail);
      return null;
    } on AccountException catch (e) {
      lastAccountErrorCode = e.code;
      return e.message;
    } catch (e) {
      return "Couldn't send reset code: $e";
    } finally {
      accountBusy = false;
      notifyListeners();
    }
  }

  /// Resets the password using a 6-digit email code (resets cloud sync data, creates a new vault & recovery code).
  Future<String?> resetWithEmailCode(String email, String code, String newPassword) async {
    final normalizedEmail = AccountKeys.normalizeEmail(email);
    if (!normalizedEmail.contains('@') || normalizedEmail.length < 5) {
      lastAccountErrorCode = 'INVALID_EMAIL';
      return 'Type your email address.';
    }
    final cleanCode = code.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(cleanCode)) {
      lastAccountErrorCode = 'INVALID_RESET_CODE';
      return 'Type the 6-digit code from the email.';
    }
    if (newPassword.length < AccountKeys.minPassword) {
      lastAccountErrorCode = 'WEAK_PASSWORD';
      return 'The password needs at least ${AccountKeys.minPassword} characters.';
    }
    accountBusy = true;
    accountError = null;
    lastAccountErrorCode = null;
    notifyListeners();
    try {
      final newKeys = await AccountKeys.derive(normalizedEmail, newPassword);
      // Omit vault & recovery fields in the unauthenticated reset call; bind both to returned uid immediately after.
      final session = await Firebase.resetWithEmailCode(normalizedEmail, cleanCode, newKeys.signInSecret);
      final dataKey = AccountVault.newDataKey();
      final newVault = AccountVault.wrapDataKey(newKeys, session.uid, dataKey);
      final doc = await Firebase.getDocument('users/${session.uid}', session.idToken);
      if (!await Firebase.put('users/${session.uid}', {'vault': newVault}, session.idToken, updateTime: doc?.updateTime)) {
        throw const AccountException('The account vault could not be initialized. Try signing in.');
      }
      try {
        final nextCode = RecoveryCode.generate();
        final nextRec = await RecoveryKeys.derive(normalizedEmail, nextCode);
        final nextRecVault = AccountVault.wrapRecoveryKey(nextRec, session.uid, dataKey);
        await Firebase.setRecovery(session.idToken, nextRec.recoveryAuth, nextRecVault);
        pendingRecoveryCode = nextCode;
      } catch (_) {}
      account = AccountInfo(normalizedEmail, session.uid, session.refreshToken, dataKey);
      announceDevice(force: true);
      unawaited(refreshAccount());
      return null;
    } on AccountException catch (e) {
      lastAccountErrorCode = e.code;
      return e.message;
    } catch (e) {
      return "Couldn't reset password: $e";
    } finally {
      accountBusy = false;
      _changed();
    }
  }

  /// Signs in, opens (or initializes) the vault, and takes the account's identity and friends. Null when it worked.
  Future<String?> signIn(String email, String password) async {
    final normalizedEmail = AccountKeys.normalizeEmail(email);
    accountBusy = true;
    accountError = null;
    lastAccountErrorCode = null;
    notifyListeners();
    try {
      final keys = await AccountKeys.derive(normalizedEmail, password);
      final session = await Firebase.signIn(normalizedEmail, keys.signInSecret);
      final userDoc = await Firebase.getDocument('users/${session.uid}', session.idToken);
      final Uint8List dataKey;
      final existingVault = userDoc?.fields['vault'];
      if (existingVault != null) {
        dataKey = AccountVault.unwrapDataKey(keys, session.uid, existingVault);
      } else {
        // Signed up, but the key never reached the account (e.g. dropped connection): initialize it now.
        dataKey = AccountVault.newDataKey();
        final wrapped = AccountVault.wrapDataKey(keys, session.uid, dataKey);
        if (!await Firebase.put('users/${session.uid}', {'vault': wrapped}, session.idToken,
            updateTime: userDoc?.updateTime)) {
          throw const AccountException('The account changed while signing in. Try again.');
        }
      }
      final data = await AccountData.fetch(session.uid, session.idToken, dataKey);
      account = AccountInfo(normalizedEmail, session.uid, session.refreshToken, dataKey);
      _apply(data);
      return null;
    } on AccountException catch (e) {
      lastAccountErrorCode = e.code;
      return e.message;
    } catch (e) {
      return "Couldn't sign in: $e";
    } finally {
      accountBusy = false;
      _changed();
    }
  }

  /// Takes the account's newest identity, friends and name (at every start: another PC may have changed them).
  Future<void> refreshAccount() async {
    final info = account;
    if (info == null) return;
    try {
      final session = await Firebase.refresh(info.refreshToken);
      account = AccountInfo(info.email, info.uid, session.refreshToken, info.dataKey);
      _apply(await AccountData.fetch(info.uid, session.idToken, info.dataKey));
      accountError = null;
    } on AccountException catch (e) {
      if (e.code != null) accountError = e.message;
    } catch (_) {}
    _changed();
  }

  void _apply(AccountData data) {
    final name = (data.profileName?.isNotEmpty ?? false) ? data.profileName! : deviceName;
    if (data.hasIdentity) {
      final key = EcKey.fromPrivate(data.key!);
      if (data.topic != me.topic || base64Url(key.spki()) != me.publicKey) {
        // Another inbox: read it from now on, as Holm does when it takes the account's identity.
        me = Identity(name, data.topic!, key);
        _devices.clear();
        clipboardSync = false;
        syncTargetId = null;
        _since = unixNow();
        _seen.clear();
        incoming.clear();
        stopInbox();
        startInbox();
      } else if (me.name != name) {
        me = me.withName(name);
      }
    }
    for (final f in data.friends) {
      final key = f['Key'], topic = f['Topic'];
      if (key is! String || topic is! String || data.removed.contains(key) || key == me.publicKey) continue;
      final existing = friendByKey(key);
      if (existing != null) {
        if (f['Name'] is String) existing.name = f['Name'] as String;
        continue;
      }
      final code = base64Url(utf8.encode(jsonEncode({'n': f['Name'], 't': topic, 'k': key, 's': f['Server']})));
      final card = parseFriendCode('WNF1.$code');
      if (card != null) friends.add(card);
    }
    friends.removeWhere((f) => data.removed.contains(f.key));
    // A "friend" with our own key is one of our own devices, from before the account linked them: not a friend.
    final self = friends.where((f) => f.key == me.publicKey).map((f) => f.key).toSet();
    if (self.isNotEmpty) {
      friends.removeWhere((f) => self.contains(f.key));
      for (final key in self) {
        chats.remove(key);
        unread.remove(key);
      }
    }
    announceDevice(force: true);
  }

  /// Signs out: the account's key leaves the phone, and so do the friends and chats that came with it.
  void signOut() {
    account = null;
    accountError = null;
    lastAccountErrorCode = null;
    pendingRecoveryCode = null;
    _devices.clear();
    clipboardSync = false;
    syncTargetId = null;
    me = Identity.create(deviceName);
    friends.clear();
    chats.clear();
    unread.clear();
    incoming.clear();
    outgoing.clear();
    _since = unixNow();
    _seen.clear();
    stopInbox();
    startInbox();
    _changed();
  }

  /// Says in our inbox that this phone runs and, with [query], asks the account's other devices to say so too.
  void announceDevice({bool force = false, bool query = true}) {
    if (account == null) return;
    final last = _announced;
    if (!force && query && last != null && DateTime.now().difference(last) < const Duration(seconds: 30)) return;
    if (query) _announced = DateTime.now();
    Inbox.post(_ownCard,
            Notes.seal(me, _ownCard, 'device', {'D': deviceId, 'H': query ? true : null, 'Y': 'phone'}, from: deviceName),
            keep: false)
        .catchError((_) {});
    unawaited(_pushBatteryNow());
  }

  Future<void> _pushBatteryNow() async {
    if (account == null || !notch.toPc) return;
    final b = await NotchLink.batteryStatus();
    final level = b['level'];
    if (level is int) {
      _phoneStatus({'kind': 'status', 'title': '$level%', 'on': b['plugged'] == true});
    }
  }

  void _handleOwn(Note note, int age, [int arrived = 0]) {
    final id = note.fields['D'];
    if (account == null || !OwnDevice.isId(id) || id == deviceId) return; // ours, back from the inbox
    final from = note.from.isEmpty ? 'HolyNotch' : note.from;
    switch (note.kind) {
      // A PC closed one of our notifications in its phone tool: gone here too.
      case 'phone' when note.fields['Y'] == 'dismiss' && note.fields['N'] == deviceId && note.fields['I'] is String && age <= 60:
        NotchLink.dismissNotification(note.fields['I'] as String);
        return;
      // A PC cleared all notifications in its phone tool: gone here too.
      case 'phone' when note.fields['Y'] == 'dismiss-all' && note.fields['N'] == deviceId && age <= 60:
        NotchLink.dismissAllNotifications();
        return;
      // A PC plays, pauses or skips our music from its phone tool.
      case 'phone' when note.fields['Y'] == 'control' && note.fields['N'] == deviceId && age <= 30:
        final what = note.fields['V'];
        if (what is String && const {'play', 'pause', 'toggle', 'next', 'previous'}.contains(what)) NotchLink.mediaControl(what);
        return;
      case 'device' when age <= 30:
        _devices[id as String] = OwnDevice(id, from, DateTime.now());
        if (note.fields['H'] == true) announceDevice(query: false);
      case 'files' when note.fields['N'] == deviceId && age <= 60:
        final secret = note.fields['S'];
        if (secret is! String) return;
        final bytes = base64Decode(secret);
        if (bytes.length != ShareSecret.length) return;
        // The same send can come over both servers (sealed apart): taken once, else a second wait sits on "Connecting…".
        if (_takenSecrets.contains(secret)) return;
        _takenSecrets.add(secret);
        if (_takenSecrets.length > 50) _takenSecrets.removeAt(0);
        final name = _devices[id]?.name ?? from;
        _devices[id as String] = OwnDevice(id, name, DateTime.now());
        unawaited(_receiveOverRelay(bytes, name, id, ownAccountDevice: true));
      case 'clipboard' when age <= 30:
        final text = note.text;
        if (text == null || text == _lastClip) return;
        _lastClip = text;
        final name = _devices[id]?.name ?? from;
        _devices[id as String] = OwnDevice(id, name, DateTime.now());
        _addClip(ClipItem(text, DateTime.now(), name));
        unawaited(Clipboard.setData(ClipboardData(text: text)).catchError((_) {}));
        if (!foreground) NotchLink.send({'type': 'holm.clipboard', 'text': text, 'from': name});
        return;
      case 'chat':
        final peerKey = note.code;
        final msgId = note.messageId;
        final text = note.text;
        if (peerKey != null && friendByKey(peerKey) != null && msgId != null && text != null) {
          final sent = arrived > 0 && note.sent > arrived ? arrived : note.sent;
          _addMessage(peerKey,
              ChatMessage(
                  id: msgId,
                  mine: true,
                  text: text,
                  sent: sent,
                  state: ChatState.sent,
                  gif: note.isGif ? cleanGifUrl(text) : null),
              unreadToo: false);
        }
        return;
      case 'chat-edit':
        final peerKey = note.code;
        final msgId = note.messageId;
        final text = note.text;
        if (peerKey != null && friendByKey(peerKey) != null && msgId != null && text != null) {
          _applyEdit(peerKey, msgId, text);
        }
        return;
      case 'totp-sync':
        final list = <TotpEntry>[];
        if (note.text != null && note.text!.isNotEmpty) {
          try {
            final decoded = jsonDecode(note.text!);
            if (decoded is List) {
              for (final raw in decoded) {
                final e = TotpEntry.fromJson(raw);
                if (e != null) list.add(e);
              }
            }
          } catch (_) {}
        }
        if (list.isNotEmpty) _mergeTotp(list);
        if (note.fields['H'] == true && _totp.isNotEmpty) {
          syncTotpToOwnDevices(_totp.values.toList(), query: false);
        }
        return;
      case 'react':
        final peerKey = note.code;
        final msgId = note.messageId;
        if (peerKey != null && friendByKey(peerKey) != null && msgId != null) {
          final list = chats[peerKey];
          if (list != null) {
            for (final m in list) {
              if (m.id == msgId) {
                m.myReaction = note.text;
                _changed();
                break;
              }
            }
          }
        }
        return;
      default:
        break;
    }
  }

  final List<String> _takenSecrets = [];

  Future<void> _receiveOverRelay(List<int> secret, String from, String deviceId, {bool ownAccountDevice = false}) async {
    final connecting = TransferStatus('$from is sending you something', 'Connecting…');
    _status(connecting);
    try {
      final channel = await RelayLink.connectWithRetry(secret, initiator: false, patience: const Duration(minutes: 2));
      try {
        await _onIncoming(channel, knownSender: from, knownSenderId: deviceId, ownAccountDevice: ownAccountDevice);
      } finally {
        await channel.close();
        // A text that went quietly to the clipboard (in the background) says nothing more: don't stay on "Connecting…".
        if (identical(transfer, connecting)) {
          transfer = null;
          notifyListeners();
          NotchLink.send({'type': 'holm.transfer', 'clear': true}); // and off the notch
        }
      }
    } catch (e) {
      _status(TransferStatus("Couldn't receive", e is TimeoutException ? '$from cancelled or went offline' : _why(e),
          failed: true, done: true));
    }
  }

  // ───────────── friends and chat ─────────────

  Friend? friendByKey(String key) {
    for (final f in friends) {
      if (f.key == key) return f;
    }
    return null;
  }

  bool isOnline(Friend f) {
    final seen = lastSeen[f.key];
    return seen != null && DateTime.now().difference(seen) < const Duration(minutes: 3);
  }

  List<ChatMessage> chatWith(Friend f) => chats[f.key] ?? const [];
  int get unreadTotal => unread.values.fold(0, (a, b) => a + b);

  void markRead(Friend f) {
    if (unread.remove(f.key) != null) _changed();
  }

  /// Adds a friend from a long friend code or a short invite code: sends them a friend request.
  Future<String> addFriend(String text) async {
    final invite = parseFriendCode(text) == null ? Invite.find(text) : null;
    Friend? card;
    String? proof;
    if (invite != null) {
      if (_usedInvites.contains(invite)) return 'That invite code has already been used';
      card = await Inbox.fetchInvite(invite);
      if (card == null) return 'That invite code has expired or is mistyped';
      proof = Invite.proof(invite);
    } else {
      card = parseFriendCode(text);
    }
    if (card == null) return 'Paste a HolyNotch friend code (WNF1.…) or an invite code (HN-XXXX-XXXX)';
    if (card.key == me.publicKey) return "That's your own code";
    if (friendByKey(card.key) != null) return '${card.name} is already your friend';
    final requestId = newGuidN();
    outgoing.removeWhere((r) => r.card.key == card!.key);
    outgoing.add(FriendRequest(requestId, card, unixNow()));
    _changed();
    try {
      await Inbox.post(card, Notes.seal(me, card, 'request', {'C': me.friendCode, 'R': requestId, 'X': proof}));
    } catch (e) {
      return "Couldn't send the request: $e";
    }
    if (invite != null) _usedInvites.remember(invite); // local single-use; server-side revocation belongs to the issuer
    _changed();
    return proof != null ? 'Request sent. ${card.name} is added as soon as their HolyNotch sees it' : 'Request sent to ${card.name}';
  }

  Future<void> answerRequest(FriendRequest request, bool accept) async {
    incoming.remove(request);
    if (accept) _addFriend(request.card);
    _changed();
    try {
      await Inbox.post(request.card, Notes.seal(me, request.card, 'response', {'R': request.requestId, 'A': accept}));
    } catch (e) {
      toast?.call("Couldn't answer: $e");
    }
  }

  Future<void> cancelRequest(FriendRequest request) async {
    outgoing.remove(request);
    _changed();
    try {
      await Inbox.post(request.card, Notes.seal(me, request.card, 'cancel-request', {'C': me.friendCode, 'R': request.requestId}));
    } catch (_) {}
  }

  Future<void> removeFriend(Friend f) async {
    friends.removeWhere((x) => x.key == f.key);
    chats.remove(f.key);
    unread.remove(f.key);
    _changed();
    try {
      await Inbox.post(f, Notes.seal(me, f, 'removed', {}));
    } catch (_) {}
  }

  void _addFriend(Friend card) {
    final existing = friendByKey(card.key);
    if (existing != null) friends.remove(existing);
    friends.add(card);
  }

  /// Splits a long text into messages of at most [maxChatBytes] UTF-8 bytes.
  static List<String> splitMessage(String text) {
    final parts = <String>[];
    var rest = text.trim();
    while (rest.isNotEmpty) {
      if (utf8.encode(rest).length <= maxChatBytes) {
        parts.add(rest);
        break;
      }
      var bytes = 0, cut = 0, lastSpace = -1;
      for (final rune in rest.runes) {
        final size = utf8.encode(String.fromCharCode(rune)).length;
        if (bytes + size > maxChatBytes) break;
        bytes += size;
        cut += rune > 0xffff ? 2 : 1;
        if (rune == 0x20 || rune == 0x0a) lastSpace = cut;
      }
      if (lastSpace > cut ~/ 2) cut = lastSpace;
      parts.add(rest.substring(0, cut).trim());
      rest = rest.substring(cut).trim();
    }
    return parts.where((p) => p.isNotEmpty).toList();
  }

  Future<void> sendChat(Friend f, String text) async {
    for (final part in splitMessage(text)) {
      final message = ChatMessage(id: newGuidN(), mine: true, text: part, sent: unixNow(), state: ChatState.sending);
      _addMessage(f.key, message, unreadToo: false);
      await _deliver(f, message);
    }
  }

  Future<void> sendGif(Friend f, String url) async {
    final clean = cleanGifUrl(url);
    if (clean == null) return;
    final message = ChatMessage(id: newGuidN(), mine: true, text: clean, gif: clean, sent: unixNow(), state: ChatState.sending);
    _addMessage(f.key, message, unreadToo: false);
    await _deliver(f, message);
  }

  Future<void> editChat(Friend f, ChatMessage m, String newText) async {
    final clean = newText.trim();
    if (clean.isEmpty || m.gif != null || !m.mine) return;
    _applyEdit(f.key, m.id, clean);
    try {
      await Inbox.post(f, Notes.seal(me, f, 'chat-edit', {'M': Notes.chatText(clean), 'I': m.id}));
      if (account != null && f.key != me.publicKey) {
        unawaited(Inbox.post(
          _ownCard,
          Notes.seal(me, _ownCard, 'chat-edit', {'D': deviceId, 'C': f.key, 'M': Notes.chatText(clean), 'I': m.id}, from: deviceName),
        ).catchError((_) {}));
      }
    } catch (_) {}
  }

  void _applyEdit(String key, String id, String newText) {
    final list = chats[key];
    if (list == null) return;
    for (final m in list) {
      if (m.id == id && m.gif == null) {
        m.text = newText;
        m.edited = true;
        _changed();
        return;
      }
    }
  }

  // ───────────── TOTP authenticator (synced E2E with Desktop) ─────────────

  List<TotpEntry> get activeTotp {
    final list = _totp.values.where((e) => !e.deleted).toList();
    list.sort((a, b) => a.displayTitle.toLowerCase().compareTo(b.displayTitle.toLowerCase()));
    return list;
  }

  TotpEntry? addTotp(TotpEntry entry) {
    final norm = TotpCode.normalizeSecret(entry.secret);
    if (norm.length < 8 || TotpCode.decodeBase32(norm) == null) return null;
    final now = unixNow();
    for (final existing in _totp.values) {
      if (!existing.deleted && existing.secret.toUpperCase() == norm) {
        existing.title = entry.displayTitle;
        existing.account = entry.account ?? existing.account;
        existing.updatedAt = now;
        _changed();
        syncTotpToOwnDevices([existing]);
        return existing;
      }
    }
    final clean = TotpEntry(
      id: entry.id,
      title: entry.displayTitle,
      account: entry.account,
      secret: norm,
      digits: entry.digits,
      period: entry.period,
      algorithm: entry.algorithm,
      updatedAt: now,
    );
    _totp[clean.id] = clean;
    _changed();
    syncTotpToOwnDevices([clean]);
    return clean;
  }

  int addTotpMany(List<TotpEntry> incoming) {
    final added = <TotpEntry>[];
    final now = unixNow();
    for (final raw in incoming) {
      final norm = TotpCode.normalizeSecret(raw.secret);
      if (norm.length < 8 || TotpCode.decodeBase32(norm) == null) continue;
      if (_totp.values.any((e) => !e.deleted && e.secret.toUpperCase() == norm)) continue;
      final clean = TotpEntry(
        title: raw.displayTitle,
        account: raw.account,
        secret: norm,
        digits: raw.digits,
        period: raw.period,
        algorithm: raw.algorithm,
        updatedAt: now,
      );
      _totp[clean.id] = clean;
      added.add(clean);
    }
    if (added.isNotEmpty) {
      _changed();
      syncTotpToOwnDevices(added);
    }
    return added.length;
  }

  void deleteTotp(String id) {
    final existing = _totp[id];
    if (existing == null || existing.deleted) return;
    existing.deleted = true;
    final now = unixNow();
    existing.updatedAt = now > existing.updatedAt ? now : existing.updatedAt + 1;
    _changed();
    syncTotpToOwnDevices([existing]);
  }

  void _mergeTotp(List<TotpEntry> remote) {
    var changed = false;
    for (final raw in remote) {
      final local = _totp[raw.id];
      if (local != null) {
        if (raw.updatedAt > local.updatedAt || (raw.updatedAt == local.updatedAt && raw.deleted && !local.deleted)) {
          _totp[raw.id] = raw;
          changed = true;
        }
      } else {
        if (!raw.deleted && _totp.values.any((e) => !e.deleted && e.secret.toUpperCase() == raw.secret.toUpperCase())) {
          continue;
        }
        _totp[raw.id] = raw;
        changed = true;
      }
    }
    if (changed) _changed();
  }

  void syncTotpToOwnDevices(List<TotpEntry> entries, {bool query = false}) {
    if (account == null) return;
    final chunks = <String?>[];
    if (entries.isEmpty && query) {
      chunks.add(null);
    } else {
      const batch = 5;
      for (var i = 0; i < entries.length; i += batch) {
        final slice = entries.skip(i).take(batch).map((e) => e.toJson()).toList();
        chunks.add(jsonEncode(slice));
      }
    }
    for (var i = 0; i < chunks.length; i++) {
      final fields = <String, dynamic>{
        'D': deviceId,
        if (chunks[i] != null) 'M': Notes.chatText(chunks[i]!),
        if (query && i == 0) 'H': true,
      };
      unawaited(Inbox.post(_ownCard, Notes.seal(me, _ownCard, 'totp-sync', fields, from: deviceName)).catchError((_) {}));
    }
  }

  Future<void> retry(Friend f, ChatMessage m) async {
    m.state = ChatState.sending;
    _changed();
    await _deliver(f, m);
  }

  Future<void> _deliver(Friend f, ChatMessage m) async {
    try {
      await Inbox.post(f, Notes.seal(me, f, 'chat', {'M': Notes.chatText(m.text), 'I': m.id, if (m.gif != null) 'G': true}));
      m.state = ChatState.sent;
      if (account != null && f.key != me.publicKey) {
        unawaited(Inbox.post(
          _ownCard,
          Notes.seal(me, _ownCard, 'chat', {'D': deviceId, 'C': f.key, 'M': Notes.chatText(m.text), 'I': m.id, if (m.gif != null) 'G': true}, from: deviceName),
        ).catchError((_) {}));
      }
    } catch (_) {
      m.state = ChatState.failed;
    }
    _changed();
  }

  Future<void> react(Friend f, ChatMessage m, String? emoji) async {
    m.myReaction = m.myReaction == emoji ? null : emoji;
    _changed();
    try {
      await Inbox.post(f, Notes.seal(me, f, 'react', {'I': m.id, 'M': m.myReaction == null ? null : Notes.chatText(m.myReaction!)}));
      if (account != null && f.key != me.publicKey) {
        unawaited(Inbox.post(
          _ownCard,
          Notes.seal(me, _ownCard, 'react', {'D': deviceId, 'C': f.key, 'I': m.id, 'M': m.myReaction == null ? null : Notes.chatText(m.myReaction!)}, from: deviceName),
        ).catchError((_) {}));
      }
    } catch (_) {}
  }

  Future<void> wave(Friend f) async {
    try {
      await Inbox.post(f, Notes.seal(me, f, 'wave', {}), keep: false);
      toast?.call('You waved at ${f.name}');
    } catch (e) {
      toast?.call("Couldn't wave: $e");
    }
  }

  /// "Is your Holm running?" At most once a minute per friend.
  void askIfHere(Friend f) {
    final last = _pinged[f.key];
    if (last != null && DateTime.now().difference(last) < const Duration(minutes: 1)) return;
    _pinged[f.key] = DateTime.now();
    Inbox.post(f, Notes.seal(me, f, 'ping', {}), keep: false).catchError((_) {});
  }

  void _addMessage(String key, ChatMessage message, {required bool unreadToo}) {
    final list = chats.putIfAbsent(key, () => []);
    if (list.any((m) => m.id == message.id)) return;
    list.add(message);
    list.sort((a, b) => a.sent.compareTo(b.sent));
    if (list.length > keepMessages) list.removeRange(0, list.length - keepMessages);
    if (unreadToo) {
      unread[key] = (unread[key] ?? 0) + 1;
      if (!foreground) NotchLink.send({'type': 'holm.chat', 'name': friendByKey(key)?.name ?? 'HolyNotch', 'text': message.text});
    }
    _changed();
  }

  // ───────────── our inbox ─────────────

  Timer? _accountCheck;
  Timer? _deviceKeepAlive;

  void startInbox() {
    // The account's identity can change on a PC ("Which friend code?"): look again every ten minutes, also while
    // the app is in the background (the notch keeps it running).
    _accountCheck ??= Timer.periodic(const Duration(minutes: 10), (_) => refreshAccount());
    _deviceKeepAlive ??= Timer.periodic(const Duration(minutes: 4), (_) => announceDevice(query: false));
    if (_following) return;
    _following = true;
    _connect(const Duration(seconds: 2));
  }

  void stopInbox() {
    _following = false;
    _reconnect?.cancel();
    _poll?.cancel();
    _deviceKeepAlive?.cancel();
    _deviceKeepAlive = null;
    _ws?.close();
    _ws = null;
  }

  Future<void> _connect(Duration backoff) async {
    if (!_following) return;
    try {
      final ws = await Inbox.follow(me.topic, _since, readToken: me.relayReadToken);
      _ws = ws;
      inboxError = null;
      notifyListeners();
      for (final f in friends) {
        askIfHere(f);
      }
      announceDevice(force: true);
      syncTotpToOwnDevices(_totp.values.toList(), query: true);
      await for (final line in ws) {
        if (line is String) _handleLine(line);
      }
      backoff = const Duration(seconds: 2);
    } catch (e) {
      inboxError = 'Chat is offline';
      notifyListeners();
    }
    _ws = null;
    if (!_following) return;
    _reconnect = Timer(backoff, () => _connect(Duration(seconds: (backoff.inSeconds * 2).clamp(2, 120))));
  }

  void _handleLine(String line) {
    final e = InboxEvent.tryParse(line);
    if (e != null) _handleEvent(e);
  }

  void _handleEvent(InboxEvent e) {
    if (!e.isMessage || e.id == null) return;
    final transportFresh = _seen.remember(e.id);
    if (!transportFresh) return;
    final text = e.text;
    if (text == null || !text.startsWith(Notes.prefix)) {
      if (transportFresh) _changed();
      return;
    }
    final opened = Notes.open(me, text);
    if (opened == null) {
      if (transportFresh) _changed();
      return;
    }
    final (note, sender) = opened;
    // A mirrored note has another transport id. Its authenticated id, or the sealed-text hash for old senders,
    // catches that replay across servers and restarts. Retention is bounded; the time check rejects stale notes.
    final noteFresh = _seen.remember(Notes.replayId(text, note));
    final now = unixNow();
    if (!Notes.isSentTimePlausible(note.sent, now)) {
      if (transportFresh || noteFresh) _changed();
      return;
    }
    if (e.time > (_since ?? 0) && e.time <= now + 300) _since = e.time;
    if (!noteFresh) {
      if (transportFresh) _changed();
      return;
    }
    final age = liveNoteAge(note, now, e.time);
    _handleNote(note, sender, age, now, e.time);
    _changed();
  }

  void _handleNote(Note note, String sender, int age, int now, [int arrived = 0]) {
    if (sender == me.publicKey) {
      if (isFreshOwnDeviceNote(note, now, arrived: arrived)) _handleOwn(note, age, arrived); // sealed by our own identity: another account device
      return;
    }
    final friend = friendByKey(sender);
    void sawOnline() {
      if (friend != null && age < 180) lastSeen[friend.key] = DateTime.now();
    }

    switch (note.kind) {
      case 'chat' when friend != null:
        final text = note.text;
        final id = note.messageId;
        if (text == null || id == null) return;
        sawOnline();
        final sent = arrived > 0 && note.sent > arrived ? arrived : note.sent;
        _addMessage(friend.key,
            ChatMessage(
                id: id,
                mine: false,
                text: text,
                sent: sent,
                state: ChatState.received,
                gif: note.isGif ? cleanGifUrl(text) : null),
            unreadToo: true);
      case 'chat-edit' when friend != null:
        final text = note.text;
        final id = note.messageId;
        if (text == null || id == null) return;
        sawOnline();
        _applyEdit(friend.key, id, text);
      case 'react' when friend != null:
        final list = chats[friend.key] ?? [];
        for (final m in list) {
          if (m.id == note.messageId) m.theirReaction = note.text;
        }
      case 'request':
        final card = parseFriendCode(note.code);
        final id = note.requestId;
        if (card == null || card.key != sender || id == null) return;
        if (friend != null) {
          // Already friends (a one-sided friendship after a reinstall): say yes again.
          Inbox.post(card, Notes.seal(me, card, 'response', {'R': id, 'A': true})).catchError((_) {});
        } else if (!incoming.any((r) => r.requestId == id)) {
          incoming.add(FriendRequest(id, card, unixNow() - age));
          toast?.call('${card.name} would like to be friends');
          if (!foreground) NotchLink.send({'type': 'holm.chat', 'name': card.name, 'text': 'Would like to be friends · open HolyNotch to answer'});
        }
      case 'response':
        final match = outgoing.where((r) => r.requestId == note.requestId && r.card.key == sender).toList();
        if (match.isEmpty) return;
        outgoing.remove(match.first);
        if (note.accepted == true) {
          _addFriend(match.first.card);
          lastSeen[sender] = DateTime.now();
          toast?.call('${match.first.card.name} accepted your friend request');
        } else {
          toast?.call('${match.first.card.name} declined your friend request');
        }
      case 'cancel-request':
        incoming.removeWhere((r) => r.requestId == note.requestId && r.card.key == sender);
      case 'added':
        // Holm before friend requests: they added us. Treat it as a request to answer.
        final card = parseFriendCode(note.code);
        if (card != null && card.key == sender && friend == null) {
          incoming.add(FriendRequest(newGuidN(), card, unixNow() - age));
        }
      case 'removed' when friend != null:
        friends.remove(friend);
      case 'ping' when friend != null && age < 180:
        sawOnline();
        Inbox.post(friend, Notes.seal(me, friend, 'here', {}), keep: false).catchError((_) {});
      case 'waiting' when friend != null:
        sawOnline();
        Inbox.post(friend, Notes.seal(me, friend, 'here', {}), keep: false).catchError((_) {});
      case 'here' when friend != null:
        sawOnline();
      case 'wave' when friend != null && age < 600:
        sawOnline();
        toast?.call('${friend.name} waved 👋');
      case 'files' when friend != null && age <= 60:
        final secret = note.fields['S'];
        if (secret is! String) return;
        final bytes = base64Decode(secret);
        if (bytes.length != ShareSecret.length) return;
        if (_takenSecrets.contains(secret)) return;
        _takenSecrets.add(secret);
        if (_takenSecrets.length > 50) _takenSecrets.removeAt(0);
        sawOnline();
        unawaited(_receiveOverRelay(bytes, friend.name, friend.key));
      default:
        break; // a kind this app doesn't handle, or from a stranger
    }
  }

  @override
  void dispose() {
    stopInbox();
    nearby.stop();
    super.dispose();
  }
}
