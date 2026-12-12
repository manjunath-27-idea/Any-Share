import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:peershare_core/peershare_core.dart';

class Harness {
  final List<PeerShare> peers = [];
  final List<Directory> dirs = [];

  Future<PeerShare> peer(String alias) async {
    final dir = Directory.systemTemp.createTempSync('peershare_${alias}_');
    dirs.add(dir);
    final peer = await PeerShare.open(
      storageDir: dir.path,
      alias: alias,
      port: 0,
      discoveryEnabled: false,
      enableMdns: false,
      autoPortFallback: false,
    );
    await peer.start();
    peers.add(peer);
    return peer;
  }

  Future<void> close() async {
    for (final peer in peers.reversed) {
      try {
        await peer.stop();
      } catch (_) {}
    }
    peers.clear();
    for (final dir in dirs) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
    dirs.clear();
  }
}

Future<PairResult> pair(PeerShare initiator, PeerShare responder) {
  return initiator.pairWith(
    host: '127.0.0.1',
    port: responder.port,
    otp: responder.pairingCode.code,
    expectedDeviceId: responder.identity.deviceId,
  );
}

Future<void> waitFor(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 20),
  String label = 'condition',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
  throw TimeoutException('Timed out waiting for $label');
}

Future<File> writeRandomFile(String path, int size, {int seed = 1}) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  final output = await file.open(mode: FileMode.write);
  var written = 0;
  var state = seed & 0xffffffff;
  const block = 64 * 1024;
  try {
    while (written < size) {
      final length = size - written < block ? size - written : block;
      final bytes = Uint8List(length);
      for (var i = 0; i < length; i++) {
        state = (state * 1664525 + 1013904223) & 0xffffffff;
        bytes[i] = (state >> 16) & 0xff;
      }
      await output.writeFrom(bytes);
      written += length;
    }
  } finally {
    await output.close();
  }
  return file;
}

Future<(int, String)> rawPost(
  int port,
  String path,
  List<int> body,
  Map<String, String> headers,
) async {
  final client = HttpClient(context: SecurityContext(withTrustedRoots: false))
    ..badCertificateCallback = (_, __, ___) => true;
  try {
    final request =
        await client.postUrl(Uri.parse('https://127.0.0.1:$port$path'));
    headers.forEach(request.headers.set);
    request.headers.contentLength = body.length;
    request.add(body);
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    return (response.statusCode, text);
  } finally {
    client.close(force: true);
  }
}
