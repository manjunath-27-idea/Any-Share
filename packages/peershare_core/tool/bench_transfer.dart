import 'dart:io';
import 'dart:typed_data';

import 'package:peershare_core/peershare_core.dart';

/// End-to-end throughput benchmark over loopback.
///
///   dart run tool/bench_transfer.dart [sizeMB]
///
/// Prints sender/receiver throughput. Run it on the target hardware to size
/// expectations: the Dart `dart:io` TLS stack and pure-Dart SHA-256 are the
/// bottlenecks, not the protocol framing.
Future<void> main(List<String> args) async {
  final mb = int.tryParse(args.isNotEmpty ? args.first : '') ?? 64;
  final root = await Directory.systemTemp.createTemp('peershare_bench_');
  final a = await PeerShare.open(
    storageDir: '${root.path}/a',
    alias: 'Bench A',
    port: 0,
    discoveryEnabled: false,
    enableMdns: false,
    autoPortFallback: false,
  );
  final b = await PeerShare.open(
    storageDir: '${root.path}/b',
    alias: 'Bench B',
    port: 0,
    discoveryEnabled: false,
    enableMdns: false,
    autoPortFallback: false,
  );
  try {
    await a.start();
    await b.start();
    await a.pairWith(
      host: '127.0.0.1',
      port: b.port,
      otp: b.pairingCode.code,
      expectedDeviceId: b.identity.deviceId,
    );

    final file = File('${root.path}/payload.bin');
    final output = await file.open(mode: FileMode.write);
    final block = Uint8List(1024 * 1024);
    var state = 123456789;
    for (var i = 0; i < mb; i++) {
      for (var j = 0; j < block.length; j += 4) {
        state = (state * 1664525 + 1013904223) & 0xffffffff;
        block[j] = state & 0xff;
        block[j + 1] = (state >> 8) & 0xff;
        block[j + 2] = (state >> 16) & 0xff;
        block[j + 3] = (state >> 24) & 0xff;
      }
      await output.writeFrom(block);
    }
    await output.close();

    final expected = await hashFile(file.path);
    final stopwatch = Stopwatch()..start();
    final job = await a.sendFiles(b.identity.deviceId, [file.path]);
    while (job.status != TransferStatus.completed &&
        job.status != TransferStatus.failed) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    stopwatch.stop();
    if (job.status != TransferStatus.completed) {
      stderr.writeln('Transfer failed: ${job.error}');
      exitCode = 1;
      return;
    }
    final received = b.store.transfer(job.id)!;
    final actual = await hashFile(received.files.single.localPath!);
    final seconds = stopwatch.elapsedMilliseconds / 1000;
    stdout.writeln('Transferred $mb MiB in ${seconds.toStringAsFixed(2)}s');
    stdout.writeln('Throughput: ${(mb / seconds).toStringAsFixed(1)} MiB/s');
    stdout.writeln('SHA-256 match: ${actual == expected}');
  } finally {
    await a.stop();
    await b.stop();
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  }
}
