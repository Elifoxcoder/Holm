import 'dart:async';
// Holm.Core/Sharing/FileTransfer.cs in Dart: offer (names and sizes) → answer → data frames → done → received.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'secure_channel.dart';

const _offer = 1, _answer = 2, _data = 3, _done = 4, _received = 5, _cancelled = 6;
const _chunk = 64 * 1024;
const maxFiles = 1000;
const maxTotalBytes = 100 * 1024 * 1024 * 1024;
const maxTextBytes = 1024 * 1024;
const initialOfferTimeout = Duration(seconds: 20);
const offerDecisionTimeout = Duration(seconds: 60);
const idleFrameTimeout = Duration(seconds: 45);
const transferAnswerTimeout = Duration(seconds: 75);
const transferConfirmationTimeout = Duration(seconds: 30);
const _frameWriteTimeout = Duration(seconds: 15);

class ShareFile {
  final String name;
  final int size;
  const ShareFile(this.name, this.size);
}

class ShareOffer {
  final String sender;
  final List<ShareFile> files;
  final bool isText;
  /// True only for an offer that arrived through a note sealed by our own account identity. Nearby ECDH encrypts the
  /// connection but has no account authentication; [verificationCode] gives the 6-digit LAN SAS to verify out-of-band.
  final bool authenticated;
  final String? senderDeviceId;
  final String? verificationCode;
  const ShareOffer(this.sender, this.files, this.isText,
      {this.authenticated = false, this.senderDeviceId, this.verificationCode});
  int get totalBytes => files.fold(0, (s, f) => s + f.size);
}

String formatTransferBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value = (value ~/ 1024).toDouble();
    unit++;
  }
  return '${value.toStringAsFixed(value >= 10 || unit == 0 ? 0 : 1)} ${units[unit]}';
}

String offerSummary(ShareOffer offer) {
  if (offer.isText) return 'Text';
  if (offer.files.length <= 3) {
    return offer.files.map((f) => '${f.name} · ${formatTransferBytes(f.size)}').join('\n');
  }
  final first = offer.files.take(3).map((f) => '${f.name} · ${formatTransferBytes(f.size)}').join('\n');
  return '$first\n+ ${offer.files.length - 3} more · ${formatTransferBytes(offer.totalBytes)} total';
}

/// Something to send: a file on disk, or bytes in memory (a beamed text).
class Outgoing {
  final String name;
  final String? path;
  final Uint8List? bytes;
  Outgoing.file(this.path) : name = p.basename(path!), bytes = null;
  Outgoing.memory(this.name, this.bytes) : path = null;
  int get size => bytes?.length ?? File(path!).lengthSync();
}

class SenderCancelled implements Exception {
  @override
  String toString() => 'The sender cancelled the transfer.';
}

String _trim(String? text, int max) {
  final t = (text ?? '').runes.where((r) => r >= 0x20 && r != 0x7f).map(String.fromCharCode).join().trim();
  return t.length > max ? t.substring(0, max) : t;
}

const _reservedDeviceNames = {
  'CON', 'PRN', 'AUX', 'NUL', r'CONIN$', r'CONOUT$',
  'COM0', 'COM1', 'COM2', 'COM3', 'COM4', 'COM5', 'COM6', 'COM7', 'COM8', 'COM9',
  'LPT0', 'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5', 'LPT6', 'LPT7', 'LPT8', 'LPT9',
};

bool _isReservedDeviceName(String name) {
  final dot = name.indexOf('.');
  final first = (dot >= 0 ? name.substring(0, dot) : name).replaceFirst(RegExp(r'[. ]+$'), '').toUpperCase();
  return _reservedDeviceNames.contains(first);
}

bool _isUnsafeFileNameRune(int r) {
  if (r < 0x20 || r == 0x7f) return true;
  if (r == 0x200e || r == 0x200f || r == 0x061c || (r >= 0x202a && r <= 0x202e) || (r >= 0x2066 && r <= 0x2069)) {
    return true;
  }
  if (r == 0x200b || r == 0x200c || r == 0x200d || r == 0x00ad || r == 0x034f || r == 0x180e ||
      r == 0x2028 || r == 0x2029 || r == 0xfeff || (r >= 0x2060 && r <= 0x2064) || (r >= 0xfff9 && r <= 0xfffb)) {
    return true;
  }
  return r >= 0xe0000 && r <= 0xe007f;
}

String _normalizeFileName(String name) {
  var n = name.trim().replaceFirst(RegExp(r'[. ]+$'), '');
  if (n.isEmpty || RegExp(r'^\.+$').hasMatch(n)) return 'file';
  if (n.startsWith('.')) {
    final stripped = n.replaceFirst(RegExp(r'^\.+'), '').trim();
    if (stripped.isEmpty) return 'file';
    n = '_$stripped';
  }
  if (_isReservedDeviceName(n)) n = '_$n';
  return n;
}

/// The same rules as FileTransfer.SafeFileName: a plain name that can only land in the target folder.
String safeFileName(String? name) {
  var n = (name ?? '').replaceAll('\\', '/');
  n = n.substring(n.lastIndexOf('/') + 1);
  const invalid = '"<>|:*?\\/';
  final sb = StringBuffer();
  var prevSpace = false;
  for (final r in n.runes) {
    final c = String.fromCharCode(r);
    if (_isUnsafeFileNameRune(r) || invalid.contains(c)) {
      sb.write('_');
      prevSpace = false;
    } else if (r == 0x20 || r == 0x09 || r == 0xa0) {
      if (!prevSpace) sb.write(' ');
      prevSpace = true;
    } else {
      sb.write(c);
      prevSpace = false;
    }
  }
  n = _normalizeFileName(sb.toString());
  if (n.length > 150) {
    var ext = p.extension(n);
    if (ext.length > 20) ext = '';
    n = _normalizeFileName(n.substring(0, 150 - ext.length) + ext);
    if (n.length > 150) {
      var postExt = p.extension(n);
      if (postExt.length > 20) postExt = '';
      n = n.substring(0, 150 - postExt.length) + postExt;
    }
  }
  return n;
}

String uniquePath(String folder, String name) {
  var path = p.join(folder, name);
  if (!File(path).existsSync() && !Directory(path).existsSync()) return path;
  final stem = p.basenameWithoutExtension(name), ext = p.extension(name);
  for (var i = 1;; i++) {
    path = p.join(folder, '$stem ($i)$ext');
    if (!File(path).existsSync() && !Directory(path).existsSync()) return path;
  }
}

/// Offers the items and sends them if the receiver accepts. True when accepted and confirmed.
Future<bool> sendTransfer(SecureChannel channel, String sender, List<Outgoing> items,
    {bool text = false,
    void Function(double)? progress,
    Duration answerTimeout = transferAnswerTimeout,
    Duration confirmationTimeout = transferConfirmationTimeout}) async {
  if (items.isEmpty || items.length > maxFiles) throw ArgumentError('Send between 1 and 1000 files.');
  final sizes = [for (final i in items) i.size];
  var total = 0;
  for (final size in sizes) {
    if (size < 0 || size > maxTotalBytes - total) throw const FileSystemException("That's more than 100 GB.");
    total += size; // check the headroom first: never add a hostile size and hope it does not wrap
  }
  final offer = <String, Object>{
    'Sender': _trim(sender, 64),
    'Files': [for (var i = 0; i < items.length; i++) {'Name': items[i].name, 'Size': sizes[i]}],
    if (text) 'Text': true,
  };
  await channel.send([_offer, ...utf8.encode(jsonEncode(offer))]);

  final List<int> answer;
  try {
    answer = await channel.receive().timeout(answerTimeout);
  } on TimeoutException {
    throw const FormatException("The receiver didn't answer.");
  }
  if (answer.length != 2 || answer[0] != _answer) throw const FormatException('Unexpected answer.');
  if (answer[1] != 1) return false;

  var sent = 0;
  progress?.call(0);
  for (var i = 0; i < items.length; i++) {
    final item = items[i];
    if (item.bytes != null) {
      for (var at = 0; at < item.bytes!.length; at += _chunk) {
        final end = (at + _chunk).clamp(0, item.bytes!.length);
        await channel.send([_data, ...item.bytes!.sublist(at, end)]);
        sent += end - at;
        progress?.call(total == 0 ? 1 : sent / total);
      }
      continue;
    }
    var remaining = sizes[i];
    final file = await File(item.path!).open();
    try {
      final buffer = Uint8List(1 + _chunk)..[0] = _data;
      while (remaining > 0) {
        final read = await file.readInto(buffer, 1, 1 + (remaining < _chunk ? remaining : _chunk));
        if (read == 0) throw FileSystemException('${item.name} got shorter while sending.');
        await channel.send(Uint8List.sublistView(buffer, 0, 1 + read));
        remaining -= read;
        sent += read;
        progress?.call(total == 0 ? 1 : sent / total);
      }
    } finally {
      await file.close();
    }
  }
  await channel.send([_done]);
  // Never "Sending…" forever: a confirmation lost on the way (or a receiver gone) ends it after half a minute.
  final List<int> confirmation;
  try {
    confirmation = await channel.receive().timeout(confirmationTimeout);
  } on TimeoutException {
    throw const FormatException("The receiver didn't confirm.");
  }
  if (confirmation.length != 1 || confirmation[0] != _received) throw const FormatException("The receiver didn't confirm.");
  progress?.call(1);
  return true;
}

ShareOffer _parseOffer(List<int> json, {String? verificationCode}) {
  final Object? dto;
  try {
    dto = jsonDecode(utf8.decode(json));
  } catch (_) {
    throw const FormatException('Unreadable offer.');
  }
  if (dto is! Map || dto['Files'] is! List) throw const FormatException('Bad file list.');
  final list = dto['Files'] as List;
  if (list.isEmpty || list.length > maxFiles) throw const FormatException('Bad file list.');
  final files = <ShareFile>[];
  var total = 0;
  for (final f in list) {
    if (f is! Map || f['Size'] is! int || (f['Size'] as int) < 0) throw const FormatException('Bad file size.');
    final size = f['Size'] as int;
    if (size > maxTotalBytes - total) throw const FormatException('Offer too large.');
    total += size;
    files.add(ShareFile(safeFileName(f['Name'] as String?), size));
  }
  final sender = _trim(dto['Sender'] as String?, 64);
  final text = dto['Text'] == true && files.length == 1 && total <= maxTextBytes;
  return ShareOffer(sender.isEmpty ? 'Someone' : sender, files, text, verificationCode: verificationCode);
}

/// What arrived: the saved paths, or the text of a beamed text.
class Received {
  final ShareOffer offer;
  final List<String> paths;
  final String? text;
  Received(this.offer, this.paths, this.text);
}

/// Reads the offer, asks [decide], and on a yes saves the files into [folder] (a text stays in memory).
/// Null when declined. The nearby socket's 10-second ECDH handshake plus the 20-second initial-offer limit bounds the
/// wait for an offer to 30 seconds; the decision then has at most 60 seconds, and every data frame has an idle deadline.
Future<Received?> receiveTransfer(SecureChannel channel, Future<bool> Function(ShareOffer) decide, String folder,
    {void Function(ShareOffer, double)? progress,
    Duration offerTimeout = initialOfferTimeout,
    Duration decisionTimeout = offerDecisionTimeout,
    Duration idleTimeout = idleFrameTimeout}) async {
  Future<Uint8List> frame() => channel.receive().timeout(idleTimeout);
  final first = await channel.receive().timeout(offerTimeout);
  if (first.length < 2 || first[0] != _offer) throw const FormatException('Expected an offer.');
  final offer = _parseOffer(first.sublist(1), verificationCode: channel.verificationCode);

  final bool accept;
  try {
    accept = await decide(offer).timeout(decisionTimeout);
  } on TimeoutException {
    try {
      await channel.send([_answer, 0]).timeout(_frameWriteTimeout);
    } catch (_) {
      // The peer may already be gone; either way this receive is over and the nearby slot can be released.
    }
    return null;
  }
  await channel.send([_answer, accept ? 1 : 0]).timeout(_frameWriteTimeout);
  if (!accept) return null;

  final saved = <String>[];
  final total = offer.totalBytes;
  var received = 0;
  String? current;
  final textBytes = BytesBuilder(copy: false);
  progress?.call(offer, 0);
  try {
    if (!offer.isText) await Directory(folder).create(recursive: true);
    for (final file in offer.files) {
      var remaining = file.size;
      IOSink? out;
      if (!offer.isText) {
        current = uniquePath(folder, file.name);
        out = File(current).openWrite();
      }
      try {
        while (remaining > 0) {
          final data = await frame();
          if (data.length == 1 && data[0] == _cancelled) throw SenderCancelled();
          if (data.length < 2 || data[0] != _data) throw const FormatException('Expected file data.');
          final length = data.length - 1;
          if (length > remaining) throw const FormatException('More data than offered.');
          final chunk = Uint8List.sublistView(data, 1);
          if (out != null) {
            out.add(chunk);
          } else {
            textBytes.add(chunk);
          }
          remaining -= length;
          received += length;
          progress?.call(offer, total == 0 ? 1 : received / total);
        }
      } finally {
        await out?.close();
      }
      if (current != null) saved.add(current);
      current = null;
    }
    final done = await frame();
    if (done.length == 1 && done[0] == _cancelled) throw SenderCancelled();
    if (done.length != 1 || done[0] != _done) throw const FormatException('Expected the end of the transfer.');
    await channel.send([_received]).timeout(_frameWriteTimeout);
    progress?.call(offer, 1);
    return Received(offer, saved, offer.isText ? utf8.decode(textBytes.takeBytes(), allowMalformed: true) : null);
  } catch (_) {
    // Delete any partial or already-written batch files on failure, matching FileTransfer.cs.
    if (current != null) {
      try {
        File(current).deleteSync();
      } catch (_) {}
    }
    for (final written in saved) {
      try {
        File(written).deleteSync();
      } catch (_) {}
    }
    rethrow;
  }
}
