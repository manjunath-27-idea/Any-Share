import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'identity.dart';
import 'models.dart';
import 'pairing.dart';
import 'store.dart';
import 'transport.dart';
import 'util.dart';
import 'x509.dart';

abstract class ApiHost {
  Identity get identity;
  Store get store;
  PairingService get pairing;
  int get port;
  String get alias;

  void onPeerPaired(Contact contact, String sas);
  Future<void> onIncomingMessage(Message message);
  Future<List<Message>> messagesSince(String peerId, String? sinceHlc);
  Future<Map<String, dynamic>> prepareIncoming(
      String peerId, Map<String, dynamic> body);
  Future<Map<String, dynamic>> receiveChunk(String peerId, String transferId,
      String fileId, int offset, Uint8List data,
      {int chunkCount = 1});
  Future<Map<String, dynamic>> completeIncoming(
      String peerId, String transferId, String fileId);
  Map<String, dynamic> transferStatus(String peerId, String transferId);
  Future<void> cancelIncoming(String peerId, String transferId);
}

class _IpRateLimiter {
  final Map<String, List<int>> _events = {};

  bool allow(String ip,
      {int max = 6, Duration window = const Duration(minutes: 1)}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final cutoff = now - window.inMilliseconds;
    final list = _events.putIfAbsent(ip, () => []);
    list.removeWhere((t) => t < cutoff);
    if (list.length >= max) return false;
    list.add(now);
    return true;
  }
}

class ApiServer {
  ApiServer(this.host, {this.chunkSize = 1024 * 1024});

  final ApiHost host;
  final int chunkSize;
  HttpServer? _v4;
  HttpServer? _v6;
  int _port = 0;
  bool _running = false;
  final _IpRateLimiter _pairLimiter = _IpRateLimiter();
  final Map<String, Map<String, int>> _seenNonces = {};
  final Set<String> _activeConnections = {};

  int get port => _port;
  bool get isRunning => _running;

  Future<void> start({int port = 53317, bool autoPortFallback = true}) async {
    if (_running) return;
    final context = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(host.identity.certPem))
      ..usePrivateKeyBytes(utf8.encode(host.identity.privateKeyPem));

    Object? lastError;
    final attempts = autoPortFallback ? 11 : 1;
    for (var i = 0; i < attempts; i++) {
      final candidate = port == 0 ? 0 : port + i;
      try {
        _v4 = await HttpServer.bindSecure(
            InternetAddress.anyIPv4, candidate, context,
            shared: false);
        _port = _v4!.port;
        _v4!.listen(_guardedHandle, onError: (_) {});
        break;
      } catch (e) {
        lastError = e;
        _v4 = null;
      }
    }
    if (_v4 == null) {
      throw StateError(
          'Cannot bind HTTPS port ${port == 0 ? '(ephemeral)' : port}: $lastError');
    }

    try {
      _v6 = await HttpServer.bindSecure(InternetAddress.anyIPv6, _port, context,
          shared: false);
      _v6!.listen(_guardedHandle, onError: (_) {});
    } catch (_) {
      _v6 = null; // IPv4-only networks are still fully supported.
    }
    _running = true;
  }

  Future<void> stop({bool force = true}) async {
    _running = false;
    await _v4?.close(force: force);
    await _v6?.close(force: force);
    _v4 = null;
    _v6 = null;
    _activeConnections.clear();
  }

  Future<void> _guardedHandle(HttpRequest request) async {
    try {
      await _handle(request);
    } catch (error) {
      try {
        await _writeJson(request, 500, {'error': 'internal_error'});
      } catch (_) {}
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final _reqStart = DateTime.now().microsecondsSinceEpoch;
    final signedPath = request.uri.hasQuery
        ? '${request.uri.path}?${request.uri.query}'
        : request.uri.path;
    final segments = request.uri.pathSegments;

    if (request.method == 'GET' && signedPath == '/api/v1/hello') {
      // Deliberately unauthenticated and identity-free: the DeviceID is the
      // certificate SPKI, which the client computes from the TLS handshake.
      // Nothing here reveals the alias, key or stable identity to a prober.
      await _writeJson(request, 200, {
        'v': 1,
        'protocol': 1,
        'pairing': true,
        'chunkSize': chunkSize,
      });
      return;
    }

    if (request.method == 'POST' && signedPath == '/api/v1/pair/request') {
      await _handlePair(request);
      return;
    }

    final _timing = Platform.environment['PEERSHARE_DEBUG_TIMING'] == '1';

    final body = await _readBody(request,
        maxBytes: max(chunkSize * 8, 32 * 1024 * 1024));
    final tRead = _timing ? DateTime.now().microsecondsSinceEpoch : 0;
    final sender = _verifySigned(request, signedPath, body);
    final tVerify = _timing ? DateTime.now().microsecondsSinceEpoch : 0;
    if (sender == null) {
      await _writeJson(request, 401, {'error': 'unauthorized'});
      return;
    }
    final contact = host.store.contact(sender);
    if (contact == null || !contact.trusted || contact.blocked) {
      await _writeJson(request, 403, {'error': 'untrusted_peer'});
      return;
    }

    if (request.method == 'POST' && signedPath == '/api/v1/messages') {
      final json = _decodeJson(body);
      final raw = json['message'];
      if (raw is! Map<String, dynamic>) {
        await _writeJson(request, 400, {'error': 'invalid_message'});
        return;
      }
      final message = Message.fromJson(raw);
      if (message.peerId != sender) {
        await _writeJson(request, 403, {'error': 'peer_mismatch'});
        return;
      }
      await host.onIncomingMessage(message);
      await _writeJson(request, 200, {'ok': true, 'id': message.id});
      return;
    }

    if (request.method == 'POST' && signedPath == '/api/v1/sync') {
      final json = _decodeJson(body);
      final messages =
          await host.messagesSince(sender, json['since'] as String?);
      await _writeJson(request, 200, {
        'messages': messages.map((m) => m.toJson()).toList(),
        'serverTime': DateTime.now().millisecondsSinceEpoch,
      });
      return;
    }

    if (request.method == 'POST' && signedPath == '/api/v1/transfers/prepare') {
      final json = _decodeJson(body);
      final response = await host.prepareIncoming(sender, json);
      await _writeJson(
          request, response['error'] == null ? 200 : 409, response);
      return;
    }

    if (segments.length >= 6 &&
        segments[0] == 'api' &&
        segments[1] == 'v1' &&
        segments[2] == 'transfers' &&
        segments[4] == 'files') {
      final transferId = segments[3];
      final fileId = segments[5];
      if (request.method == 'PUT' && segments.length == 6) {
        final offset = int.tryParse(request.headers.value('x-ps-offset') ?? '');
        if (offset == null || body.isEmpty) {
          await _writeJson(request, 400, {'error': 'invalid_chunk'});
          return;
        }
        final response = await host.receiveChunk(
          sender,
          transferId,
          fileId,
          offset,
          body,
          chunkCount:
              int.tryParse(request.headers.value('x-ps-chunk-count') ?? '1') ??
                  1,
        );
        if (_timing) {
          final tChunk = DateTime.now().microsecondsSinceEpoch;
          stderr.writeln(
              'TIMING body=${body.length} read=${(tRead - _reqStart) ~/ 1000}ms '
              'verify=${(tVerify - tRead) ~/ 1000}ms chunk=${(tChunk - tVerify) ~/ 1000}ms');
        }
        await _writeJson(
            request, response['error'] == null ? 200 : 400, response);
        return;
      }
      if (request.method == 'POST' &&
          segments.length == 7 &&
          segments[6] == 'complete') {
        final response =
            await host.completeIncoming(sender, transferId, fileId);
        await _writeJson(
            request, response['error'] == null ? 200 : 409, response);
        return;
      }
    }

    if (request.method == 'GET' &&
        segments.length == 5 &&
        segments[0] == 'api' &&
        segments[1] == 'v1' &&
        segments[2] == 'transfers' &&
        segments[4] == 'status') {
      await _writeJson(request, 200, host.transferStatus(sender, segments[3]));
      return;
    }

    if (request.method == 'POST' &&
        segments.length == 5 &&
        segments[0] == 'api' &&
        segments[1] == 'v1' &&
        segments[2] == 'transfers' &&
        segments[4] == 'cancel') {
      await host.cancelIncoming(sender, segments[3]);
      await _writeJson(request, 200, {'ok': true});
      return;
    }

    await _writeJson(request, 404, {'error': 'not_found'});
  }

  Future<void> _handlePair(HttpRequest request) async {
    final ip = request.connectionInfo?.remoteAddress.address ?? 'unknown';
    if (!_pairLimiter.allow(ip, max: 8)) {
      await _writeJson(request, 429, {'error': 'rate_limited'});
      return;
    }
    if (host.pairing.isLocked) {
      await _writeJson(request, 429, {
        'error': 'locked',
        'retryAfter': host.pairing.lockSecondsRemaining,
      });
      return;
    }

    final body = await _readBody(request, maxBytes: 64 * 1024);
    final json = _decodeJson(body);
    final otp = json['otp'] as String? ?? '';
    final deviceId = json['deviceId'] as String? ?? '';
    final alias = (json['alias'] as String? ?? 'PeerShare device').trim();
    final publicKeyPem = json['publicKey'] as String? ?? '';
    final advertisedPort = (json['port'] as num?)?.toInt();
    final remoteHost = request.connectionInfo?.remoteAddress.address;

    String? error;
    try {
      final derived = deviceIdFromPublicKeyPem(publicKeyPem);
      if (!constantTimeEqualsString(derived, deviceId)) error = 'key_mismatch';
    } catch (_) {
      error = 'invalid_key';
    }
    if (error == null && deviceId == host.identity.deviceId)
      error = 'self_pair';
    if (error == null) error = host.pairing.verify(otp);
    if (error != null) {
      await _writeJson(
          request, error == 'locked' ? 429 : 401, {'error': error});
      return;
    }

    final contact = Contact(
      deviceId: deviceId,
      alias: alias.isEmpty ? 'PeerShare device' : alias,
      publicKeyPem: publicKeyPem,
      addedAt: DateTime.now().millisecondsSinceEpoch,
      lastSeen: DateTime.now().millisecondsSinceEpoch,
      // Remember the initiator's address so this side can reconnect later
      // without relying on multicast discovery.
      lastHost: remoteHost,
      lastPort: (advertisedPort != null &&
              advertisedPort > 0 &&
              advertisedPort <= 65535)
          ? advertisedPort
          : null,
      trusted: true,
    );
    await host.store.saveContact(contact);
    final sas = pairingSas(host.identity.deviceId, deviceId);
    host.onPeerPaired(contact, sas);
    await _writeJson(request, 200, {
      'ok': true,
      'deviceId': host.identity.deviceId,
      'alias': host.alias,
      'publicKey': host.identity.publicKeyPem,
      'sas': sas,
      'port': host.port,
    });
  }

  String? _verifySigned(HttpRequest request, String path, Uint8List body) {
    final sender = request.headers.value('x-ps-device');
    final timestampRaw = request.headers.value('x-ps-timestamp');
    final nonce = request.headers.value('x-ps-nonce');
    final signature = request.headers.value('x-ps-signature');
    if (sender == null ||
        timestampRaw == null ||
        nonce == null ||
        signature == null) return null;
    final timestamp = int.tryParse(timestampRaw);
    if (timestamp == null) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    if ((now - timestamp).abs() > 120000) return null;
    if (nonce.length < 16 || nonce.length > 128) return null;

    final contact = host.store.contact(sender);
    if (contact == null) return null;
    // Bulk chunk bodies rely on TLS 1.3 AEAD for integrity instead of paying a
    // second pure-Dart SHA-256 over the same bytes on both ends. The signature
    // still binds method, path (transfer/file ids), timestamp and nonce. This
    // relaxation is accepted only on the chunk-upload route; every control
    // request must sign the body hash.
    final tlsBodyBinding = request.method == 'PUT' &&
        path.startsWith('/api/v1/transfers/') &&
        request.headers.value('x-ps-body-binding') == 'tls';
    final canonical = signedPayload(
      method: request.method,
      path: path,
      timestamp: timestampRaw,
      nonce: nonce,
      body: body,
      bodyDigest: tlsBodyBinding ? 'tls' : null,
    );
    if (!Identity.verifyBase64(contact.publicKeyPem, canonical, signature))
      return null;

    final seen = _seenNonces.putIfAbsent(sender, () => {});
    final cutoff = now - 300000;
    seen.removeWhere((key, value) => value < cutoff);
    if (seen.containsKey(nonce)) return null;
    seen[nonce] = now;
    return sender;
  }

  Map<String, dynamic> _decodeJson(Uint8List body) {
    if (body.isEmpty) return {};
    final decoded = jsonDecode(utf8.decode(body));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Expected a JSON object');
    }
    return decoded;
  }

  Future<Uint8List> _readBody(HttpRequest request,
      {required int maxBytes}) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in request) {
      builder.add(chunk);
      if (builder.length > maxBytes) {
        throw const FormatException('Body too large');
      }
    }
    return builder.takeBytes();
  }

  Future<void> _writeJson(
      HttpRequest request, int status, Map<String, dynamic> data) async {
    final response = request.response;
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.headers.set('x-peershare-version', '1');
    response.write(jsonEncode(data));
    await response.close();
  }
}
