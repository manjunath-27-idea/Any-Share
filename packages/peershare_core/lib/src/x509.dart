import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'util.dart';

import 'package:asn1lib/asn1lib.dart';
import 'package:basic_utils/basic_utils.dart';
import 'package:pointycastle/export.dart';

/// Minimal, RFC 5280-correct X.509 v3 self-signed certificate generation.
///
/// `package:basic_utils` ships a generator that BoringSSL (and therefore
/// Dart's own `SecureServerSocket`) rejects, so PeerShare builds the DER
/// structures directly. The certificate's SubjectPublicKeyInfo is the
/// canonical device identity: `DeviceId = SHA-256(SPKI)`.
const ecdsaWithSha256Oid = '1.2.840.10045.4.3.2';
const ecPublicKeyOid = '1.2.840.10045.2.1';
const prime256v1Oid = '1.2.840.10045.3.1.7';

List<int> _cat(Iterable<List<int>> parts) => [for (final p in parts) ...p];

Uint8List _tlv(int tag, List<int> content) {
  final out = <int>[tag];
  final n = content.length;
  if (n < 0x80) {
    out.add(n);
  } else {
    final lenBytes = <int>[];
    var v = n;
    while (v > 0) {
      lenBytes.insert(0, v & 0xff);
      v >>= 8;
    }
    out.add(0x80 | lenBytes.length);
    out.addAll(lenBytes);
  }
  out.addAll(content);
  return Uint8List.fromList(out);
}

Uint8List _seq(Iterable<List<int>> content) => _tlv(0x30, _cat(content));
Uint8List _set(Iterable<List<int>> content) => _tlv(0x31, _cat(content));
Uint8List _utf8(String s) => _tlv(0x0c, utf8.encode(s));
Uint8List _octet(List<int> b) => _tlv(0x04, b);
Uint8List _bitString(List<int> b) => _tlv(0x03, [0, ...b]);
Uint8List _bool(bool v) => _tlv(0x01, [v ? 0xff : 0x00]);

List<int> _bigIntBytes(BigInt v) {
  var hex = v.toRadixString(16);
  if (hex.length.isOdd) hex = '0$hex';
  final bytes = <int>[
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16)
  ];
  if (bytes.isEmpty) return [0];
  if ((bytes.first & 0x80) != 0) bytes.insert(0, 0);
  return bytes;
}

Uint8List _integer(BigInt v) => _tlv(0x02, _bigIntBytes(v));

List<int> _oidBytes(String oid) {
  final parts = oid.split('.').map(int.parse).toList();
  final out = <int>[parts[0] * 40 + parts[1]];
  for (final p in parts.skip(2)) {
    if (p == 0) {
      out.add(0);
      continue;
    }
    final tmp = <int>[];
    var v = p;
    while (v > 0) {
      tmp.insert(0, v & 0x7f);
      v >>= 7;
    }
    for (var i = 0; i < tmp.length - 1; i++) {
      tmp[i] |= 0x80;
    }
    out.addAll(tmp);
  }
  return out;
}

Uint8List _oid(String oid) => _tlv(0x06, _oidBytes(oid));

Uint8List _utcTime(DateTime t) {
  String p(int n) => n.toString().padLeft(2, '0');
  final u = t.toUtc();
  return _tlv(
      0x17,
      ascii.encode('${p(u.year % 100)}${p(u.month)}${p(u.day)}'
          '${p(u.hour)}${p(u.minute)}${p(u.second)}Z'));
}

Uint8List _name(String commonName) => _seq([
      _set([
        _seq([_oid('2.5.4.3'), _utf8(commonName)])
      ])
    ]);

/// DER-encoded SubjectPublicKeyInfo for a P-256 public key.
Uint8List spkiDerFromPublicKey(ECPublicKey publicKey) => _seq([
      _seq([_oid(ecPublicKeyOid), _oid(prime256v1Oid)]),
      _bitString(publicKey.Q!.getEncoded(false)),
    ]);

String deviceIdFromPublicKey(ECPublicKey publicKey) =>
    sha256Hex(spkiDerFromPublicKey(publicKey));

String deviceIdFromPublicKeyPem(String pem) =>
    deviceIdFromPublicKey(CryptoUtils.ecPublicKeyFromPem(pem));

/// Generates a 10-year self-signed P-256 certificate for the identity key.
String generateSelfSignedCertificate({
  required ECPrivateKey privateKey,
  required ECPublicKey publicKey,
  required String commonName,
  List<String> dnsNames = const ['peershare.local', 'localhost'],
  List<InternetAddress> ips = const [],
  int days = 3650,
}) {
  final now = DateTime.now().toUtc();
  final rand = Random.secure();
  final serial = BigInt.parse(
      List.generate(16, (_) => rand.nextInt(256))
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join(),
      radix: 16);

  final spki = spkiDerFromPublicKey(publicKey);

  final sanItems = <List<int>>[
    for (final d in dnsNames) _tlv(0x82, ascii.encode(d)),
    for (final ip in ips) _tlv(0x87, ip.rawAddress),
  ];
  final sanExt = _seq([_oid('2.5.29.17'), _octet(_seq(sanItems))]);
  final basicConstraints = _seq([
    _oid('2.5.29.19'),
    _bool(true),
    _octet(_seq([_bool(true), _integer(BigInt.zero)])),
  ]);
  final keyUsage = _seq([
    _oid('2.5.29.15'),
    _bool(true),
    _octet(_bitString([0x80])),
  ]);
  final eku = _seq([
    _oid('2.5.29.37'),
    _octet(_seq([_oid('1.3.6.1.5.5.7.3.1'), _oid('1.3.6.1.5.5.7.3.2')])),
  ]);
  final exts = _seq([basicConstraints, keyUsage, eku, sanExt]);

  final tbs = _seq([
    _tlv(0xa0, _integer(BigInt.from(2))),
    _integer(serial),
    _seq([_oid(ecdsaWithSha256Oid)]),
    _name(commonName),
    _seq([
      _utcTime(now.subtract(const Duration(days: 1))),
      _utcTime(now.add(Duration(days: days))),
    ]),
    _name(commonName),
    spki,
    _tlv(0xa3, exts),
  ]);

  final random = FortunaRandom()
    ..seed(KeyParameter(
        Uint8List.fromList(List.generate(32, (_) => rand.nextInt(256)))));
  final signer = Signer('SHA-256/ECDSA')
    ..init(
        true,
        ParametersWithRandom(
            PrivateKeyParameter<ECPrivateKey>(privateKey), random));
  final signature = signer.generateSignature(tbs) as ECSignature;
  final cert = _seq([
    tbs,
    _seq([_oid(ecdsaWithSha256Oid)]),
    _bitString(_seq([_integer(signature.r), _integer(signature.s)]))
  ]);

  final b64 = base64.encode(cert);
  final lines = <String>[];
  for (var i = 0; i < b64.length; i += 64) {
    lines.add(b64.substring(i, min(i + 64, b64.length)));
  }
  return '-----BEGIN CERTIFICATE-----\n${lines.join('\n')}\n-----END CERTIFICATE-----\n';
}

/// Extracts the exact DER bytes of the certificate's SubjectPublicKeyInfo.
Uint8List spkiDerFromCertificate(Uint8List certificateDer) {
  final parser = ASN1Parser(certificateDer);
  final certificate = parser.nextObject() as ASN1Sequence;
  final tbs = certificate.elements[0] as ASN1Sequence;
  final spki = tbs.elements[6] as ASN1Sequence;
  return Uint8List.fromList(spki.encodedBytes);
}

/// SHA-256 of the SPKI. This is the stable, cert-renewal-proof device id.
String deviceIdFromCertificate(Uint8List certificateDer) =>
    sha256Hex(spkiDerFromCertificate(certificateDer));

/// 6-digit Short Authentication String derived from both identity keys.
///
/// Two honest peers always compute the same value; a relay MITM terminates
/// two different TLS sessions and therefore produces different codes.
String pairingSas(String deviceA, String deviceB) {
  final ids = [deviceA, deviceB]..sort();
  final digest =
      sha256Bytes(utf8.encode('peershare-sas-v1|${ids[0]}|${ids[1]}'));
  final value =
      (digest[0] << 24 | digest[1] << 16 | digest[2] << 8 | digest[3]) %
          1000000;
  return value.toString().padLeft(6, '0');
}
