import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';

import 'models.dart';
import 'util.dart';
import 'x509.dart';

/// Long-term, network-independent device identity.
///
/// The private key never leaves the device. The public key is embedded in a
/// self-signed X.509 certificate used by the embedded HTTPS server, so the
/// certificate's SPKI hash *is* the DeviceId. Pin the DeviceId and you pin the
/// TLS key.
class Identity {
  Identity({
    required this.deviceId,
    required this.alias,
    required this.certPem,
    required this.publicKeyPem,
    required this.privateKeyPem,
    required this.createdAt,
  }) {
    _privateKey = CryptoUtils.ecPrivateKeyFromPem(privateKeyPem);
    _publicKey = CryptoUtils.ecPublicKeyFromPem(publicKeyPem);
  }

  final String deviceId;
  String alias;
  final String certPem;
  final String publicKeyPem;
  final String privateKeyPem;
  final int createdAt;

  late final ECPrivateKey _privateKey;
  late final ECPublicKey _publicKey;

  ECPrivateKey get privateKey => _privateKey;
  ECPublicKey get publicKey => _publicKey;

  static const _fileName = 'identity.json';

  static Future<Identity> loadOrCreate(
    String directory, {
    String? alias,
    int keyBits = 256,
  }) async {
    final path = '$directory${Platform.pathSeparator}$_fileName';
    final file = File(path);
    if (await file.exists()) {
      final json =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final identity = Identity(
        deviceId: json['deviceId'] as String,
        alias: json['alias'] as String? ?? _defaultAlias(),
        certPem: json['certPem'] as String,
        publicKeyPem: json['publicKeyPem'] as String,
        privateKeyPem: json['privateKeyPem'] as String,
        createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      );
      // Reject a tampered or mismatched identity file outright.
      final derived = deviceIdFromPublicKey(identity.publicKey);
      if (derived != identity.deviceId) {
        throw StateError('Identity file is corrupt: device id mismatch');
      }
      if (alias != null && alias.trim().isNotEmpty) {
        identity.alias = alias.trim();
        await identity._persist(directory);
      }
      return identity;
    }

    final pair = CryptoUtils.generateEcKeyPair(curve: 'prime256v1');
    final privateKey = pair.privateKey as ECPrivateKey;
    final publicKey = pair.publicKey as ECPublicKey;
    final publicPem = CryptoUtils.encodeEcPublicKeyToPem(publicKey);
    final deviceId = deviceIdFromPublicKey(publicKey);
    final identityAlias = (alias == null || alias.trim().isEmpty)
        ? _defaultAlias()
        : alias.trim();

    final certPem = generateSelfSignedCertificate(
      privateKey: privateKey,
      publicKey: publicKey,
      commonName: 'PeerShare ${shortId(deviceId)}',
      dnsNames: const ['peershare.local', 'localhost'],
      ips: [InternetAddress('127.0.0.1'), InternetAddress('::1')],
    );

    final identity = Identity(
      deviceId: deviceId,
      alias: identityAlias,
      certPem: certPem,
      publicKeyPem: publicPem,
      privateKeyPem: CryptoUtils.encodeEcPrivateKeyToPem(privateKey),
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    await identity._persist(directory);
    return identity;
  }

  Future<void> _persist(String directory) async {
    final path = '$directory${Platform.pathSeparator}$_fileName';
    await atomicWriteString(
      path,
      encodeJson({
        'version': 1,
        'deviceId': deviceId,
        'alias': alias,
        'certPem': certPem,
        'publicKeyPem': publicKeyPem,
        'privateKeyPem': privateKeyPem,
        'createdAt': createdAt,
      }),
    );
    await restrictFilePermissions(path);
  }

  Future<void> setAlias(String directory, String value) async {
    alias = value.trim().isEmpty ? _defaultAlias() : value.trim();
    await _persist(directory);
  }

  static String _defaultAlias() {
    var host = Platform.localHostname.trim();
    if (host.isEmpty) host = 'PeerShare device';
    return host.length > 48 ? host.substring(0, 48) : host;
  }

  String signBase64(String payload) {
    final signature = CryptoUtils.ecSign(
      _privateKey,
      Uint8List.fromList(utf8.encode(payload)),
      algorithmName: 'SHA-256/ECDSA',
    );
    return CryptoUtils.ecSignatureToBase64(signature);
  }

  static bool verifyBase64(
      String publicKeyPem, String payload, String signatureBase64) {
    try {
      final publicKey = CryptoUtils.ecPublicKeyFromPem(publicKeyPem);
      final signature = CryptoUtils.ecSignatureFromBase64(signatureBase64);
      final signer = Signer('SHA-256/ECDSA')
        ..init(false, PublicKeyParameter<ECPublicKey>(publicKey));
      return signer.verifySignature(utf8.encode(payload), signature);
    } catch (_) {
      return false;
    }
  }
}

/// Six-digit offline pairing code with a 60-second lifetime.
class OtpCode {
  OtpCode._(this.code, this.expiresAt);

  final String code;
  final int expiresAt;

  static OtpCode generate({Duration lifetime = const Duration(seconds: 60)}) {
    final buffer = randomBytes(4);
    final value =
        (buffer[0] << 24 | buffer[1] << 16 | buffer[2] << 8 | buffer[3]) %
            1000000;
    return OtpCode._(
      value.toString().padLeft(6, '0'),
      DateTime.now().add(lifetime).millisecondsSinceEpoch,
    );
  }

  bool get isExpired => DateTime.now().millisecondsSinceEpoch > expiresAt;

  int get secondsRemaining {
    final remaining = expiresAt - DateTime.now().millisecondsSinceEpoch;
    return remaining <= 0 ? 0 : (remaining / 1000).ceil();
  }

  bool matches(String candidate) =>
      constantTimeEqualsString(code, candidate.trim());
}
