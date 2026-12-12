import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

final Random _secureRandom = Random.secure();

String randomHex(int bytes) =>
    List<int>.generate(bytes, (_) => _secureRandom.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();

Uint8List randomBytes(int bytes) => Uint8List.fromList(
    List<int>.generate(bytes, (_) => _secureRandom.nextInt(256)));

String sha256Hex(List<int> data) => crypto.sha256.convert(data).toString();

List<int> sha256Bytes(List<int> data) => crypto.sha256.convert(data).bytes;

String hmacSha256Hex(List<int> key, List<int> data) =>
    crypto.Hmac(crypto.sha256, key).convert(data).toString();

List<int> hmacSha256Bytes(List<int> key, List<int> data) =>
    crypto.Hmac(crypto.sha256, key).convert(data).bytes;

bool constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

bool constantTimeEqualsString(String a, String b) =>
    constantTimeEquals(utf8.encode(a), utf8.encode(b));

/// Atomic text write: write to a sibling temp file then rename over the target.
Future<void> atomicWriteString(String path, String contents) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  final tmp = File('$path.${randomHex(4)}.tmp');
  await tmp.writeAsString(contents, flush: true);
  try {
    await tmp.rename(path);
  } on FileSystemException {
    // Windows can refuse rename over an existing file while it is open.
    if (await file.exists()) {
      await file.delete();
    }
    await tmp.rename(path);
  }
}

Future<void> restrictFilePermissions(String path) async {
  if (Platform.isWindows) return;
  try {
    await Process.run('chmod', ['600', path]);
  } catch (_) {
    // Best effort; documented as a Phase 1 limitation in docs/security.md.
  }
}

/// Removes path separators and traversal from a network-supplied file name.
String sanitizeFileName(String name) {
  var clean = name.replaceAll('\\', '/').split('/').last;
  clean = clean.replaceAll(RegExp(r'[\x00-\x1f<>:"|?*]'), '_').trim();
  if (clean.isEmpty || clean == '.' || clean == '..') clean = 'file';
  if (clean.length > 180) {
    final dot = clean.lastIndexOf('.');
    final ext = dot > 0 && clean.length - dot <= 10 ? clean.substring(dot) : '';
    clean = clean.substring(0, 180 - ext.length) + ext;
  }
  return clean;
}

/// Sanitizes a nested relative path while preserving directory structure.
String sanitizeRelativePath(String input) {
  final parts = input
      .replaceAll('\\', '/')
      .split('/')
      .where((p) => p.isNotEmpty && p != '.' && p != '..')
      .map(sanitizeFileName)
      .toList();
  if (parts.isEmpty) return 'file';
  return parts.join('/');
}

String prettyBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(value >= 10 ? 0 : 1)} ${units[unit]}';
}

String shortId(String id) => id.length <= 12 ? id : id.substring(0, 12);

/// Hybrid Logical Clock: physical milliseconds, logical counter, device tiebreak.
class Hlc implements Comparable<Hlc> {
  const Hlc(this.ms, this.counter, this.deviceId);

  final int ms;
  final int counter;
  final String deviceId;

  static Hlc next(Hlc? previous, String deviceId) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (previous == null || now > previous.ms) return Hlc(now, 0, deviceId);
    return Hlc(previous.ms, previous.counter + 1, deviceId);
  }

  static Hlc? tryParse(String value) {
    try {
      return parse(value);
    } catch (_) {
      return null;
    }
  }

  static Hlc parse(String value) {
    final parts = value.split('|');
    if (parts.length != 3) {
      throw FormatException('Invalid HLC: $value');
    }
    return Hlc(int.parse(parts[0]), int.parse(parts[1]), parts[2]);
  }

  String encode() => '$ms|$counter|$deviceId';

  @override
  int compareTo(Hlc other) {
    if (ms != other.ms) return ms.compareTo(other.ms);
    if (counter != other.counter) return counter.compareTo(other.counter);
    return deviceId.compareTo(other.deviceId);
  }

  @override
  String toString() => encode();
}
