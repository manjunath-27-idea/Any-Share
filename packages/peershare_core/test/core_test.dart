import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:peershare_core/peershare_core.dart';
import 'package:peershare_core/src/pairing.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('peershare_unit_');
  });

  tearDown(() async {
    try {
      await temp.delete(recursive: true);
    } catch (_) {}
  });

  group('identity and certificates', () {
    test('identity is stable across restarts and binds the TLS certificate',
        () async {
      final identity = await Identity.loadOrCreate(temp.path, alias: 'Alice');
      expect(identity.deviceId, hasLength(64));
      expect(identity.alias, 'Alice');

      final reloaded = await Identity.loadOrCreate(temp.path);
      expect(reloaded.deviceId, identity.deviceId);
      expect(reloaded.publicKeyPem, identity.publicKeyPem);

      final certBytes = base64.decode(
        identity.certPem
            .replaceAll('-----BEGIN CERTIFICATE-----', '')
            .replaceAll('-----END CERTIFICATE-----', '')
            .replaceAll(RegExp(r'\s'), ''),
      );
      expect(deviceIdFromCertificate(Uint8List.fromList(certBytes)),
          identity.deviceId);
      expect(
          deviceIdFromPublicKeyPem(identity.publicKeyPem), identity.deviceId);
      expect(spkiDerFromCertificate(Uint8List.fromList(certBytes)),
          spkiDerFromPublicKey(identity.publicKey));
    });

    test('signatures verify and tampering fails', () async {
      final identity = await Identity.loadOrCreate(temp.path);
      final signature = identity.signBase64('hello');
      expect(Identity.verifyBase64(identity.publicKeyPem, 'hello', signature),
          isTrue);
      expect(Identity.verifyBase64(identity.publicKeyPem, 'hello!', signature),
          isFalse);
    });

    test('SAS is symmetric and six digits', () async {
      final a = await Identity.loadOrCreate('${temp.path}/a');
      final b = await Identity.loadOrCreate('${temp.path}/b');
      final ab = pairingSas(a.deviceId, b.deviceId);
      final ba = pairingSas(b.deviceId, a.deviceId);
      expect(ab, ba);
      expect(RegExp(r'^\d{6}$').hasMatch(ab), isTrue);
      expect(ab, isNot(pairingSas(a.deviceId, a.deviceId)));
    });
  });

  group('discovery privacy', () {
    test('rotating tags change every bucket but are stable within it', () {
      final id = 'a' * 64;
      final first = discoveryTag(id, 100);
      expect(first, discoveryTag(id, 100));
      expect(first, isNot(discoveryTag(id, 101)));
      expect(first, isNot(discoveryTag('b' * 64, 100)));
      expect(first, hasLength(24));
    });

    test('announcements round-trip and reject malformed beacons', () {
      final announcement = DiscoveryAnnouncement(
        instanceId: 'abc123',
        alias: 'Alice',
        port: 53317,
        tag: 'deadbeefdeadbeefdeadbeef',
        bucket: 42,
        timestamp: 123,
      );
      final decoded = DiscoveryAnnouncement.tryParse(
          utf8.encode(jsonEncode(announcement.toJson())))!;
      expect(decoded.alias, 'Alice');
      expect(decoded.port, 53317);
      expect(decoded.bucket, 42);
      expect(DiscoveryAnnouncement.tryParse(utf8.encode('not json')), isNull);
      expect(DiscoveryAnnouncement.tryParse(utf8.encode('{"v":2}')), isNull);
    });

    test('pairing QR payloads parse only valid links', () {
      final uri = buildPairingUri(
          host: '192.168.1.7', port: 53317, otp: '123456', alias: 'Bob');
      final parsed = PairLink.tryParse(uri)!;
      expect(parsed.host, '192.168.1.7');
      expect(parsed.port, 53317);
      expect(parsed.otp, '123456');
      expect(PairLink.tryParse('https://example.com'), isNull);
      expect(PairLink.tryParse(uri.replaceAll('123456', '12')), isNull);
    });
  });

  group('mDNS codec', () {
    test('queries parse and responses carry PTR/SRV/TXT/A', () {
      final query = _queryPacket('_appshare._tcp.local');
      final questions = parseMdnsQuestions(query);
      expect(questions, hasLength(1));
      expect(questions.first.name, '_appshare._tcp.local');
      expect(questions.first.type, 12);

      final response = buildMdnsResponse(
        instance: 'PeerShare-aaa._appshare._tcp.local',
        target: 'peershare-aaa.local',
        port: 53317,
        alias: 'Alice',
        addresses: [InternetAddress('192.168.1.5')],
        tag: 'cafebabe',
        bucket: 7,
      );
      final answers = parseMdnsAnswers(response);
      final types = answers.map((a) => a['type']).toSet();
      expect(types, containsAll(<int>[12, 33, 16, 1]));
      final txt =
          answers.firstWhere((a) => a['type'] == 16)['rdata'] as Uint8List;
      expect(utf8.decode(txt, allowMalformed: true), contains('alias=Alice'));
      expect(utf8.decode(txt, allowMalformed: true), contains('tag=cafebabe'));
    });
  });

  group('transfer bookkeeping', () {
    test('chunk ranges round-trip', () {
      final ranges =
          rangesFromChunks({0, 1, 2, 5, 6}, 8 * 1024 * 1024, 1024 * 1024);
      expect(ranges, [
        [0, 2],
        [5, 6]
      ]);
      expect(chunksFromRanges(ranges), {0, 1, 2, 5, 6});
      expect(rangesFromChunks({}, 10, 5), isEmpty);
      expect(rangesFromChunks({4}, 10, 5), isEmpty);
    });

    test('file names cannot escape the downloads directory', () {
      expect(sanitizeFileName('../../etc/passwd'), 'passwd');
      expect(sanitizeRelativePath('../../a/./b/c.txt'), 'a/b/c.txt');
      expect(sanitizeFileName('..'), 'file');
      expect(sanitizeFileName('a<b>c:d.txt'), 'a_b_c_d.txt');
    });

    test('HLC is monotonic under a frozen clock', () {
      final a = Hlc.next(null, 'device');
      final b = Hlc.next(a, 'device');
      expect(b.compareTo(a), greaterThan(0));
      expect(Hlc.parse(b.encode()).toString(), b.toString());
      expect(Hlc.tryParse('nonsense'), isNull);
    });
  });

  group('pairing service', () {
    test(
        'three bad OTPs lock pairing and correct codes are refused while locked',
        () {
      final pairing = PairingService();
      final good = pairing.code.code;
      expect(pairing.verify('000000x'), 'invalid_otp');
      expect(pairing.verify('000000x'), 'invalid_otp');
      expect(pairing.verify('000000x'), 'invalid_otp');
      expect(pairing.isLocked, isTrue);
      expect(pairing.verify(good), 'locked');
    });

    test('a correct OTP is accepted once and rotates', () {
      final pairing = PairingService();
      final first = pairing.code.code;
      expect(pairing.verify(first), isNull);
      expect(pairing.code.code, isNot(first));
      expect(pairing.verify(first), 'invalid_otp');
    });
  });
}

Uint8List _queryPacket(String name) {
  final bytes = <int>[];
  for (final label in name.split('.')) {
    final encoded = utf8.encode(label);
    bytes.add(encoded.length);
    bytes.addAll(encoded);
  }
  bytes.add(0);
  return Uint8List.fromList([
    0,
    0,
    0,
    0,
    0,
    1,
    0,
    0,
    0,
    0,
    0,
    0,
    ...bytes,
    0,
    12,
    0,
    1,
  ]);
}
