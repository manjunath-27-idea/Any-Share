import 'dart:async';
import 'dart:io';

import 'package:peershare_core/peershare_core.dart';

/// Headless CLI, useful for acceptance testing two machines without the UI.
///
/// Usage:
///   dart run tool/peershare_cli.dart serve  --dir DIR [--alias NAME] [--port N] [--stealth]
///   dart run tool/peershare_cli.dart peers  --dir DIR [--seconds N]
///   dart run tool/peershare_cli.dart pair   --dir DIR --host H --port P --otp 123456
///   dart run tool/peershare_cli.dart contacts --dir DIR
///   dart run tool/peershare_cli.dart text   --dir DIR --peer DEVICE_ID --text "hi"
///   dart run tool/peershare_cli.dart file   --dir DIR --peer DEVICE_ID --path FILE
///   dart run tool/peershare_cli.dart qr     --dir DIR [--alias NAME]
Future<void> main(List<String> args) async {
  if (args.isEmpty || args.first == 'help' || args.first == '--help') {
    stdout.writeln(_usage);
    return;
  }
  final command = args.first;
  final options = _parseOptions(args.skip(1).toList());
  final dir = options['dir'] ??
      '${Directory.current.path}${Platform.pathSeparator}.peershare';

  PeerShare? peer;
  try {
    peer = await PeerShare.open(
      storageDir: dir,
      alias: options['alias'],
      port: int.tryParse(options['port'] ?? ''),
      enableMdns: options['no-mdns'] == null,
    );
    if (command == 'peers' || options['discover'] != null) {
      await peer.setDiscoveryEnabled(true);
    } else if (options['no-discovery'] != null) {
      await peer.setDiscoveryEnabled(false);
    }
    switch (command) {
      case 'serve':
        await _serve(peer, options);
      case 'peers':
        await _peers(peer, options);
      case 'pair':
        await _pair(peer, options);
      case 'contacts':
        _contacts(peer);
      case 'text':
        await _text(peer, options);
      case 'file':
        await _file(peer, options);
      case 'qr':
        await _qr(peer, options);
      default:
        stderr.writeln('Unknown command: $command\n\n$_usage');
        exitCode = 64;
    }
  } finally {
    await peer?.stop();
  }
}

Future<void> _serve(PeerShare peer, Map<String, String> options) async {
  if (options['stealth'] != null) await peer.setStealthAlias(true);
  await peer.start();
  await _banner(peer);
  stdout.writeln('Serving on port ${peer.port}. Press Ctrl+C to stop.');
  await stdout.flush();
  peer.messageEvents.listen((message) {
    final contact = peer.store.contact(message.peerId);
    stdout.writeln(
        '[message] ${contact?.alias ?? message.peerId}: ${message.text}');
    stdout.flush();
  });
  peer.transferEvents.listen((job) {
    stdout.writeln(
        '[transfer] ${job.id} ${job.status.name} ${job.transferredBytes}/${job.totalBytes}');
    stdout.flush();
  });
  peer.pairedEvents.listen((result) {
    stdout.writeln(
        '[paired] ${result.contact.alias} (${result.contact.deviceId}) SAS ${result.sas}');
    stdout.flush();
  });
  final codes = Timer.periodic(const Duration(seconds: 30), (_) {
    stdout.writeln('[pairing-code] ${peer.pairingCode.code} '
        '(${peer.pairingCode.secondsRemaining}s)');
  });
  await ProcessSignal.sigint.watch().first;
  codes.cancel();
}

Future<void> _peers(PeerShare peer, Map<String, String> options) async {
  await peer.start();
  final seconds = int.tryParse(options['seconds'] ?? '') ?? 15;
  stdout.writeln('Discovering for ${seconds}s…');
  final seen = <String>{};
  final subscription = peer.peerEvents.listen((p) {
    if (!seen.add(p.key)) return;
    stdout.writeln('${p.alias}  ${p.host}:${p.port}  '
        '${p.deviceId == null ? 'unpaired' : 'paired ${shortId(p.deviceId!)}'}');
  });
  await Future<void>.delayed(Duration(seconds: seconds));
  await subscription.cancel();
  stdout.writeln('Discovery status: ${peer.discoveryStatus}');
  await stdout.flush();
}

Future<void> _pair(PeerShare peer, Map<String, String> options) async {
  final host = options['host'];
  final port = int.tryParse(options['port'] ?? '');
  final otp = options['otp'];
  if (host == null || port == null || otp == null) {
    stderr.writeln('pair requires --host, --port and --otp');
    exitCode = 64;
    return;
  }
  await peer.start();
  final result = await peer.pairWith(host: host, port: port, otp: otp);
  stdout.writeln('Paired with ${result.contact.alias}');
  stdout.writeln('Device: ${result.contact.deviceId}');
  stdout.writeln('Safety code: ${result.sas}');
  stdout.writeln('Compare this code on both devices before trusting the link.');
  await stdout.flush();
}

void _contacts(PeerShare peer) {
  for (final contact in peer.contacts) {
    stdout.writeln('${contact.alias}\t${contact.deviceId}\t'
        '${contact.lastHost ?? '-'}:${contact.lastPort ?? '-'}\t'
        '${contact.sasConfirmed ? 'verified' : 'unverified'}');
  }
}

Future<void> _text(PeerShare peer, Map<String, String> options) async {
  final target = options['peer'];
  final text = options['text'];
  if (target == null || text == null) {
    stderr.writeln('text requires --peer and --text');
    exitCode = 64;
    return;
  }
  await peer.start();
  final contact = peer.store.contact(target);
  if (contact?.lastHost != null) {
    await peer.addManualPeer(contact!.lastHost!, contact.lastPort ?? 53317);
  }
  await peer.sendText(target, text);
  stdout.writeln('Queued message to $target');
  await Future<void>.delayed(const Duration(milliseconds: 800));
}

Future<void> _file(PeerShare peer, Map<String, String> options) async {
  final target = options['peer'];
  final path = options['path'];
  if (target == null || path == null) {
    stderr.writeln('file requires --peer and --path');
    exitCode = 64;
    return;
  }
  await peer.start();
  final contact = peer.store.contact(target);
  if (contact?.lastHost != null) {
    await peer.addManualPeer(contact!.lastHost!, contact.lastPort ?? 53317);
  }
  final job = await peer.sendFiles(target, [path]);
  stdout.writeln('Transfer ${job.id} started (${job.totalBytes} bytes)');
  final deadline = DateTime.now().add(const Duration(minutes: 30));
  var lastPrinted = -1;
  while (DateTime.now().isBefore(deadline)) {
    final current = peer.store.transfer(job.id);
    if (current == null) break;
    final transferred = current.transferredBytes;
    if (transferred != lastPrinted) {
      stdout
          .writeln('${current.status.name} $transferred/${current.totalBytes}');
      lastPrinted = transferred;
    }
    if (current.status == TransferStatus.completed ||
        current.status == TransferStatus.failed) {
      if (current.status == TransferStatus.failed) {
        stderr.writeln('Transfer failed: ${current.error ?? 'unknown error'}');
        exitCode = 1;
      }
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  stderr.writeln('Transfer timed out');
  exitCode = 1;
}

Future<void> _qr(PeerShare peer, Map<String, String> options) async {
  await peer.start();
  await _banner(peer);
  stdout.writeln(await peer.buildQrPayload());
  await stdout.flush();
  await peer.stop();
}

Future<void> _banner(PeerShare peer) async {
  stdout.writeln('Alias:     ${peer.alias}');
  stdout.writeln('Address:   ${await peer.primaryLocalAddress()}:${peer.port}');
  stdout.writeln('Device ID: ${peer.identity.deviceId}');
  stdout.writeln('Port:      ${peer.port}');
  stdout.writeln('Pair code: ${peer.pairingCode.code}');
  stdout.writeln('Discovery: ${peer.discoveryStatus}');
  await stdout.flush();
}

Map<String, String> _parseOptions(List<String> args) {
  final result = <String, String>{};
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (!arg.startsWith('--')) continue;
    final key = arg.substring(2);
    if (key == 'stealth' || key == 'no-discovery' || key == 'no-mdns') {
      result[key] = 'true';
      continue;
    }
    if (i + 1 < args.length && !args[i + 1].startsWith('--')) {
      result[key] = args[++i];
    } else {
      result[key] = 'true';
    }
  }
  return result;
}

const _usage = '''
PeerShare CLI

  serve    --dir DIR [--alias NAME] [--port N] [--stealth] [--discover] [--no-mdns]
  peers    --dir DIR [--seconds N]          (enables discovery for the probe)
  pair     --dir DIR --host H --port P --otp 123456
  contacts --dir DIR
  text     --dir DIR --peer DEVICE_ID --text "hello"
  file     --dir DIR --peer DEVICE_ID --path FILE
  qr       --dir DIR [--alias NAME]

Discovery is OFF by default. Use --discover only when you explicitly want
the device to send LAN beacons/mDNS.
''';
