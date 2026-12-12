import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'identity.dart';
import 'models.dart';
import 'store.dart';
import 'util.dart';

/// Cleartext discovery beacon.
///
/// The beacon deliberately contains no permanent device id and no owner name:
/// only a random per-process instance id, the user-chosen alias, the HTTPS
/// port, and a rotating HMAC tag that only already-paired peers can correlate.
class DiscoveryAnnouncement {
  DiscoveryAnnouncement({
    required this.instanceId,
    required this.alias,
    required this.port,
    required this.tag,
    required this.bucket,
    required this.timestamp,
  });

  final String instanceId;
  final String alias;
  int port;
  final String tag;
  final int bucket;
  final int timestamp;

  static const version = 1;

  Map<String, dynamic> toJson() => {
        'v': version,
        'i': instanceId,
        'a': alias.length > 64 ? alias.substring(0, 64) : alias,
        'p': port,
        't': tag,
        'b': bucket,
        'ts': timestamp,
      };

  static DiscoveryAnnouncement? tryParse(List<int> bytes) {
    try {
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      if (json['v'] != version) return null;
      final instanceId = json['i'] as String?;
      final port = (json['p'] as num?)?.toInt();
      final tag = json['t'] as String?;
      final bucket = (json['b'] as num?)?.toInt();
      if (instanceId == null || tag == null || port == null || bucket == null)
        return null;
      if (instanceId.length > 64 ||
          tag.length > 64 ||
          port <= 0 ||
          port > 65535) return null;
      final alias = (json['a'] as String?)?.trim();
      return DiscoveryAnnouncement(
        instanceId: instanceId,
        alias: (alias == null || alias.isEmpty) ? 'PeerShare device' : alias,
        port: port,
        tag: tag,
        bucket: bucket,
        timestamp: (json['ts'] as num?)?.toInt() ??
            DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Rotating, contact-scoped discovery tag.
///
/// `HMAC-SHA256(deviceId, "peershare-eid-v1|bucket")` means only devices that
/// already know a peer's DeviceId can recognise its beacon. A passive observer
/// sees a different random value every 10 minutes and cannot track the device.
String discoveryTag(String deviceId, int bucket) => hmacSha256Hex(
        utf8.encode(deviceId), utf8.encode('peershare-eid-v1|$bucket'))
    .substring(0, 24);

int discoveryBucket([DateTime? now]) =>
    (now ?? DateTime.now()).toUtc().millisecondsSinceEpoch ~/ (10 * 60 * 1000);

class DiscoveryService {
  DiscoveryService({
    required this.identity,
    required this.store,
    required this.port,
    this.discoveryPort = 53318,
    this.enabled = false,
    this.stealthAlias = false,
    List<InternetAddress>? groups,
    List<DiscoverySeed>? seeds,
    required this.onPeer,
    required this.onPeerLost,
    this.onStatus,
  })  : groups = groups ?? [InternetAddress('224.0.0.167')],
        seeds = seeds ?? const [];

  final Identity identity;
  final Store store;
  int port;
  final int discoveryPort;
  bool enabled;
  bool stealthAlias;
  final List<InternetAddress> groups;
  final List<DiscoverySeed> seeds;
  final void Function(DiscoveredPeer peer) onPeer;
  final void Function(String key) onPeerLost;
  final void Function(String status)? onStatus;

  final String _instanceId = randomHex(8);
  final Map<String, DiscoveredPeer> _peers = {};
  final Map<String, int> _lastSeen = {};
  RawDatagramSocket? _socketV4;
  RawDatagramSocket? _socketV6;
  Timer? _announceTimer;
  Timer? _sweepTimer;
  bool _running = false;
  String _status = 'starting';
  DateTime _startedAt = DateTime.now();

  String get instanceId => _instanceId;
  String get status => _status;
  bool get multicastActive => _socketV4 != null;
  bool get isolationSuspected =>
      _running &&
      enabled &&
      _peers.isEmpty &&
      DateTime.now().difference(_startedAt) > const Duration(seconds: 20);

  List<DiscoveredPeer> get peers => _peers.values.toList()
    ..sort((a, b) => a.alias.toLowerCase().compareTo(b.alias.toLowerCase()));

  Future<void> start() async {
    if (_running) return;
    _running = true;
    _startedAt = DateTime.now();
    if (enabled) {
      await _openSockets();
      _announce();
      _announceTimer =
          Timer.periodic(const Duration(seconds: 1), (_) => _announce());
      _sweepTimer = Timer.periodic(const Duration(seconds: 2), (_) => _sweep());
    }
    _setStatus(enabled
        ? (_socketV4 == null ? 'unicast fallback' : 'discovering')
        : 'discovery off');
  }

  /// Turns multicast beacons on or off while the app is running.
  ///
  /// Discovery is opt-in: when disabled the socket is closed, timers stop and
  /// known peers are forgotten, so the device sends no unsolicited traffic.
  Future<void> setEnabled(bool value) async {
    if (enabled == value) return;
    enabled = value;
    if (!_running) return;
    if (value) {
      _startedAt = DateTime.now();
      await _openSockets();
      _announce();
      _announceTimer ??=
          Timer.periodic(const Duration(seconds: 1), (_) => _announce());
      _sweepTimer ??=
          Timer.periodic(const Duration(seconds: 2), (_) => _sweep());
      _setStatus(_socketV4 == null ? 'unicast fallback' : 'discovering');
    } else {
      _announceTimer?.cancel();
      _announceTimer = null;
      _sweepTimer?.cancel();
      _sweepTimer = null;
      _socketV4?.close();
      _socketV6?.close();
      _socketV4 = null;
      _socketV6 = null;
      final keys = _peers.keys.toList();
      _peers.clear();
      _lastSeen.clear();
      for (final key in keys) {
        onPeerLost(key);
      }
      _setStatus('discovery off');
    }
  }

  Future<void> _openSockets() async {
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryPort,
        reuseAddress: true,
      );
      socket.broadcastEnabled = true;
      socket.multicastLoopback = true;
      for (final group in groups) {
        try {
          socket.joinMulticast(group);
        } catch (_) {
          // Some adapters (VPN, virtual NIC) refuse the group; keep going.
        }
      }
      socket.listen(_handleV4);
      _socketV4 = socket;
    } catch (e) {
      _socketV4 = null;
      _setStatus('multicast unavailable');
    }

    try {
      final socketV6 = await RawDatagramSocket.bind(
        InternetAddress.anyIPv6,
        discoveryPort,
        reuseAddress: true,
      );
      socketV6.multicastLoopback = true;
      try {
        socketV6.joinMulticast(InternetAddress('ff02::1'));
      } catch (_) {}
      socketV6.listen((event) {
        if (event == RawSocketEvent.read) {
          final datagram = socketV6.receive();
          if (datagram != null)
            _handlePayload(datagram.data, datagram.address.address);
        }
      });
      _socketV6 = socketV6;
    } catch (_) {
      _socketV6 = null;
    }
  }

  void _handleV4(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final datagram = _socketV4?.receive();
    if (datagram == null) return;
    _handlePayload(datagram.data, datagram.address.address);
  }

  void _handlePayload(Uint8List data, String host) {
    final announcement = DiscoveryAnnouncement.tryParse(data);
    if (announcement == null || announcement.instanceId == _instanceId) return;
    if (announcement.tag ==
        discoveryTag(identity.deviceId, announcement.bucket)) {
      return; // Loopback of our own beacon.
    }

    String? matchedId;
    for (final contact in store.contacts) {
      for (var offset = -1; offset <= 1; offset++) {
        if (discoveryTag(contact.deviceId, announcement.bucket + offset) ==
            announcement.tag) {
          matchedId = contact.deviceId;
          break;
        }
      }
      if (matchedId != null) break;
    }

    final key = matchedId ?? '${announcement.instanceId}';
    final existing = _peers[key];
    final peer = DiscoveredPeer(
      alias: matchedId != null
          ? (store.contact(matchedId)?.alias ?? announcement.alias)
          : announcement.alias,
      host: host,
      port: announcement.port,
      lastSeen: DateTime.now().millisecondsSinceEpoch,
      deviceId: matchedId,
      instanceId: announcement.instanceId,
      tag: announcement.tag,
      manual: existing?.manual ?? false,
      trusted: matchedId != null && store.isTrusted(matchedId),
    );
    _peers[key] = peer;
    _lastSeen[key] = peer.lastSeen;
    onPeer(peer);
  }

  void _announce() {
    if (!_running || !enabled) return;
    final bucket = discoveryBucket();
    final payload = utf8.encode(jsonEncode(DiscoveryAnnouncement(
      instanceId: _instanceId,
      alias: stealthAlias ? 'PeerShare device' : identity.alias,
      port: port,
      tag: discoveryTag(identity.deviceId, bucket),
      bucket: bucket,
      timestamp: DateTime.now().millisecondsSinceEpoch,
    ).toJson()));

    for (final group in groups) {
      try {
        _socketV4?.send(payload, group, discoveryPort);
      } catch (_) {}
    }
    try {
      _socketV6?.send(payload, InternetAddress('ff02::1'), discoveryPort);
    } catch (_) {}
    for (final seed in seeds) {
      try {
        _socketV4?.send(payload, InternetAddress(seed.host), seed.port);
      } catch (_) {}
    }
  }

  void _sweep() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final dead = <String>[];
    for (final entry in _lastSeen.entries) {
      if (now - entry.value > 7000) dead.add(entry.key);
    }
    for (final key in dead) {
      _lastSeen.remove(key);
      final peer = _peers.remove(key);
      if (peer != null && !peer.manual) onPeerLost(key);
    }
  }

  /// Adds a peer reached by manual IP entry or a QR/deep link.
  void rememberManual({
    required String host,
    required int port,
    required String alias,
    String? deviceId,
    bool trusted = false,
  }) {
    final key = deviceId ?? '$host:$port';
    final peer = DiscoveredPeer(
      alias: alias,
      host: host,
      port: port,
      lastSeen: DateTime.now().millisecondsSinceEpoch,
      deviceId: deviceId,
      manual: true,
      trusted: trusted,
    );
    _peers[key] = peer;
    _lastSeen[key] = peer.lastSeen;
    onPeer(peer);
  }

  void markOffline(String key) {
    final peer = _peers.remove(key);
    _lastSeen.remove(key);
    if (peer != null) onPeerLost(key);
  }

  Future<void> stop() async {
    _running = false;
    _announceTimer?.cancel();
    _sweepTimer?.cancel();
    _socketV4?.close();
    _socketV6?.close();
    _socketV4 = null;
    _socketV6 = null;
    _peers.clear();
    _lastSeen.clear();
  }

  void _setStatus(String value) {
    _status = value;
    onStatus?.call(value);
  }
}

class DiscoverySeed {
  const DiscoverySeed(this.host, this.port);

  final String host;
  final int port;
}

/// QR / deep link payload for hotspots and networks where multicast is blocked.
String buildPairingUri({
  required String host,
  required int port,
  required String otp,
  required String alias,
}) {
  final uri = Uri(
    scheme: 'peershare',
    host: 'pair',
    queryParameters: {
      'host': host,
      'port': '$port',
      'otp': otp,
      'alias': alias,
    },
  );
  return uri.toString();
}

class PairLink {
  PairLink(
      {required this.host,
      required this.port,
      required this.otp,
      required this.alias});

  final String host;
  final int port;
  final String otp;
  final String alias;

  static PairLink? tryParse(String input) {
    try {
      final uri = Uri.parse(input.trim());
      if (uri.scheme != 'peershare') return null;
      final host = uri.queryParameters['host'];
      final port = int.tryParse(uri.queryParameters['port'] ?? '');
      final otp = uri.queryParameters['otp'];
      if (host == null || port == null || otp == null) return null;
      if (!RegExp(r'^\d{6}$').hasMatch(otp)) return null;
      return PairLink(
        host: host,
        port: port,
        otp: otp,
        alias: uri.queryParameters['alias'] ?? 'PeerShare device',
      );
    } catch (_) {
      return null;
    }
  }
}

String uriHost(String host) =>
    host.contains(':') && !host.startsWith('[') ? '[$host]' : host;
