import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'discovery.dart';
import 'identity.dart';
import 'util.dart';
import 'x509.dart';

class ApiResponse {
  ApiResponse({
    required this.statusCode,
    required this.body,
    required this.deviceId,
    this.headers = const {},
  });

  final int statusCode;
  final Uint8List body;
  final String deviceId;
  final Map<String, String> headers;

  Map<String, dynamic> get json {
    if (body.isEmpty) return const {};
    final decoded = jsonDecode(utf8.decode(body));
    return decoded is Map<String, dynamic> ? decoded : {'value': decoded};
  }

  bool get isOk => statusCode >= 200 && statusCode < 300;
}

class ApiException implements Exception {
  ApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => 'ApiException($statusCode): $message';
}

/// HTTPS client that refuses any certificate whose SPKI hash differs from the
/// expected DeviceId. Each pinned peer gets its own HttpClient, so a valid
/// certificate from peer A can never satisfy a request to peer B.
class PinnedHttpsClient {
  PinnedHttpsClient({required this.identity});

  final Identity identity;
  final Map<String, _PinnedSession> _sessions = {};

  Future<ApiResponse> request({
    required String host,
    required int port,
    required String method,
    required String path,
    String? expectedDeviceId,
    List<int> body = const [],
    Map<String, String> extraHeaders = const {},
    Duration timeout = const Duration(seconds: 30),
    String? signForDeviceId,
    bool signBody = true,
  }) {
    if (expectedDeviceId == null) {
      return _unpinned(host, port, method, path, body, extraHeaders, timeout,
          signForDeviceId, signBody);
    }
    final session = _sessions.putIfAbsent(
        expectedDeviceId, () => _PinnedSession(expectedDeviceId));
    return session.request(
      client: this,
      host: host,
      port: port,
      method: method,
      path: path,
      body: body,
      extraHeaders: extraHeaders,
      timeout: timeout,
      signForDeviceId: signForDeviceId,
      signBody: signBody,
    );
  }

  Future<ApiResponse> _unpinned(
    String host,
    int port,
    String method,
    String path,
    List<int> body,
    Map<String, String> extraHeaders,
    Duration timeout,
    String? signForDeviceId,
    bool signBody,
  ) async {
    String? observed;
    final client = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..connectionTimeout = const Duration(seconds: 8)
      ..autoUncompress = false;
    client.badCertificateCallback = (certificate, _, __) {
      observed = deviceIdFromCertificate(certificate.der);
      return true;
    };
    try {
      final response = await _perform(
        client: client,
        identity: identity,
        host: host,
        port: port,
        method: method,
        path: path,
        body: body,
        extraHeaders: extraHeaders,
        timeout: timeout,
        signForDeviceId: signForDeviceId,
        signBody: signBody,
      );
      if (response.deviceId.isEmpty) {
        return ApiResponse(
          statusCode: response.statusCode,
          body: response.body,
          deviceId: observed ?? '',
          headers: response.headers,
        );
      }
      return response;
    } finally {
      client.close(force: true);
    }
  }

  Future<ApiResponse> _perform({
    required HttpClient client,
    required Identity identity,
    required String host,
    required int port,
    required String method,
    required String path,
    required List<int> body,
    required Map<String, String> extraHeaders,
    required Duration timeout,
    String? signForDeviceId,
    bool signBody = true,
  }) async {
    final uri = Uri.parse('https://${uriHost(host)}:$port$path');
    final bytes = body is Uint8List ? body : Uint8List.fromList(body);
    HttpClientRequest? request;
    var completed = false;
    try {
      request = await client.openUrl(method, uri).timeout(timeout);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.headers.set('x-peershare-version', '1');
      if (bytes.isNotEmpty) {
        request.headers.contentType = ContentType.binary;
        request.headers.contentLength = bytes.length;
      }
      extraHeaders.forEach(request.headers.set);
      if (signForDeviceId != null) {
        final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
        final nonce = base64Url.encode(randomBytes(16)).replaceAll('=', '');
        final canonical = signedPayload(
          method: method,
          path: path,
          timestamp: timestamp,
          nonce: nonce,
          body: bytes,
          bodyDigest: signBody ? null : 'tls',
        );
        request.headers.set('x-ps-device', signForDeviceId);
        request.headers.set('x-ps-timestamp', timestamp);
        request.headers.set('x-ps-nonce', nonce);
        request.headers.set('x-ps-signature', identity.signBase64(canonical));
        if (!signBody) request.headers.set('x-ps-body-binding', 'tls');
      }
      if (bytes.isNotEmpty) request.add(bytes);
      final response = await request.close().timeout(timeout);
      final collected = await response.fold<List<int>>(
          <int>[], (acc, chunk) => acc..addAll(chunk)).timeout(timeout);
      completed = true;
      return ApiResponse(
        statusCode: response.statusCode,
        body: Uint8List.fromList(collected),
        deviceId: '',
        headers: {
          for (final name in ['content-type', 'x-ps-error'])
            if (response.headers.value(name) != null)
              name: response.headers.value(name)!,
        },
      );
    } on TimeoutException {
      request?.abort();
      throw ApiException('Timed out contacting peer', statusCode: 408);
    } on HandshakeException catch (error) {
      throw ApiException('TLS handshake failed: $error', statusCode: 495);
    } finally {
      if (!completed) request?.abort();
    }
  }

  Future<ApiResponse> get(
    String host,
    int port,
    String path, {
    String? expectedDeviceId,
    String? signForDeviceId,
  }) =>
      request(
        host: host,
        port: port,
        method: 'GET',
        path: path,
        expectedDeviceId: expectedDeviceId,
        signForDeviceId: signForDeviceId,
      );

  Future<ApiResponse> postJson(
    String host,
    int port,
    String path,
    Map<String, dynamic> payload, {
    String? expectedDeviceId,
    String? signForDeviceId,
    Duration timeout = const Duration(seconds: 30),
  }) =>
      request(
        host: host,
        port: port,
        method: 'POST',
        path: path,
        expectedDeviceId: expectedDeviceId,
        signForDeviceId: signForDeviceId,
        body: utf8.encode(jsonEncode(payload)),
        extraHeaders: const {'content-type': 'application/json'},
        timeout: timeout,
      );

  void close() {
    for (final session in _sessions.values) {
      session.close();
    }
    _sessions.clear();
  }
}

class _PinnedSession {
  _PinnedSession(this.expectedDeviceId);

  final String expectedDeviceId;
  HttpClient? _client;
  String? _verified;

  HttpClient _ensureClient() {
    if (_client != null) return _client!;
    final client = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..connectionTimeout = const Duration(seconds: 8)
      ..autoUncompress = false
      ..idleTimeout = const Duration(seconds: 15);
    client.badCertificateCallback = (certificate, _, __) {
      final observed = deviceIdFromCertificate(certificate.der);
      if (!constantTimeEqualsString(observed, expectedDeviceId)) {
        return false;
      }
      _verified = observed;
      return true;
    };
    _client = client;
    return client;
  }

  Future<ApiResponse> request({
    required PinnedHttpsClient client,
    required String host,
    required int port,
    required String method,
    required String path,
    required List<int> body,
    required Map<String, String> extraHeaders,
    required Duration timeout,
    String? signForDeviceId,
    bool signBody = true,
  }) async {
    final http = _ensureClient();
    final response = await client._perform(
      client: http,
      identity: client.identity,
      host: host,
      port: port,
      method: method,
      path: path,
      body: body,
      extraHeaders: extraHeaders,
      timeout: timeout,
      signForDeviceId: signForDeviceId,
      signBody: signBody,
    );
    if (_verified == null) {
      throw ApiException('Peer did not present a pinned certificate',
          statusCode: 495);
    }
    return ApiResponse(
      statusCode: response.statusCode,
      body: response.body,
      deviceId: _verified!,
      headers: response.headers,
    );
  }

  void close() {
    _client?.close(force: true);
    _client = null;
  }
}

String signedPayload({
  required String method,
  required String path,
  required String timestamp,
  required String nonce,
  required List<int> body,
  String? bodyDigest,
}) =>
    '$method\n$path\n$timestamp\n$nonce\n${bodyDigest ?? sha256Hex(body)}';
