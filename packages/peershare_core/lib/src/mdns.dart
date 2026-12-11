import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'discovery.dart';
import 'identity.dart';
import 'util.dart';

/// Minimal DNS-SD/mDNS responder for `_appshare._tcp.local`.
///
/// This is deliberately small: it advertises one service, answers PTR/SRV/TXT
/// queries, and publishes A/AAAA records. mDNS is a hint, never an identity:
/// the permanent DeviceId is never advertised, and TLS pinning authenticates
/// every connection regardless of how the peer was found.
const mdnsServiceName = '_appshare._tcp.local';

class MdnsAdvertiser {
  MdnsAdvertiser({
    required this.identity,
    required this.port,
    required this.alias,
  }) {
    final suffix = randomHex(3);
    instance = 'PeerShare-$suffix._appshare._tcp.local';
    target = 'peershare-$suffix.local';
  }

  final Identity identity;
  final int port;
  final String alias;
  late final String instance;
  late final String target;
  static const service = mdnsServiceName;

  RawDatagramSocket? _v4;
  RawDatagramSocket? _v6;
  List<InternetAddress> _cachedAddresses = const [];
  Timer? _timer;
  bool _running = false;

  Future<void> start() async {
    if (_running) return;
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        5353,
        reuseAddress: true,
        reusePort: true,
      );
      socket.multicastLoopback = true;
      try {
        socket.joinMulticast(InternetAddress('224.0.0.251'));
      } catch (_) {}
      socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final datagram = socket.receive();
        if (datagram == null) return;
        _handleQuery(socket, datagram.data, datagram.address, datagram.port);
      });
      _v4 = socket;
    } catch (_) {
      _v4 = null;
    }
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv6,
        5353,
        reuseAddress: true,
        reusePort: true,
      );
      try {
        socket.joinMulticast(InternetAddress('ff02::fb'));
      } catch (_) {}
      socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final datagram = socket.receive();
        if (datagram == null) return;
        _handleQuery(socket, datagram.data, datagram.address, datagram.port);
      });
      _v6 = socket;
    } catch (_) {
      _v6 = null;
    }
    if (_v4 == null && _v6 == null) return;
    _running = true;
    _announce();
    _timer = Timer.periodic(const Duration(seconds: 60), (_) => _announce());
  }

  Future<void> stop() async {
    _running = false;
    _timer?.cancel();
    _v4?.close();
    _v6?.close();
    _v4 = null;
    _v6 = null;
  }

  Future<List<InternetAddress>> _addresses() async {
    final result = <InternetAddress>[];
    try {
      for (final interface
          in await NetworkInterface.list(includeLoopback: false)) {
        for (final address in interface.addresses) {
          if (address.address.startsWith('169.254.')) continue;
          result.add(address);
        }
      }
    } catch (_) {}
    if (result.isEmpty) result.add(InternetAddress.loopbackIPv4);
    return result;
  }

  void _announce() {
    if (!_running) return;
    unawaited(_announceAsync());
  }

  Future<void> _announceAsync() async {
    final addresses = await _addresses();
    _cachedAddresses = addresses;
    final packet = buildMdnsResponse(
      instance: instance,
      target: target,
      port: port,
      alias: alias,
      addresses: addresses,
      tag: discoveryTag(identity.deviceId, discoveryBucket()),
      bucket: discoveryBucket(),
    );
    for (final group in [
      InternetAddress('224.0.0.251'),
      InternetAddress('ff02::fb')
    ]) {
      try {
        (_v4 ?? _v6)?.send(packet, group, 5353);
      } catch (_) {}
    }
  }

  void _handleQuery(RawDatagramSocket socket, Uint8List data,
      InternetAddress from, int fromPort) {
    if (!_running || data.length < 12) return;
    final questions = parseMdnsQuestions(data);
    if (questions.isEmpty) return;
    final wanted = questions.any((q) {
      final name = q.name.toLowerCase();
      return name == service ||
          name == instance.toLowerCase() ||
          name == target ||
          name.endsWith('._appshare._tcp.local');
    });
    if (!wanted) return;
    final packet = buildMdnsResponse(
      instance: instance,
      target: target,
      port: port,
      alias: alias,
      addresses: _cachedAddresses,
      tag: discoveryTag(identity.deviceId, discoveryBucket()),
      bucket: discoveryBucket(),
    );
    try {
      socket.send(packet, from, fromPort == 0 ? 5353 : fromPort);
    } catch (_) {}
  }
}

class DnsQuestion {
  DnsQuestion(this.name, this.type);

  final String name;
  final int type;
}

// ---------------------------------------------------------------- DNS codec

List<int> _u16(int value) => [(value >> 8) & 0xff, value & 0xff];
List<int> _u32(int value) => [
      (value >> 24) & 0xff,
      (value >> 16) & 0xff,
      (value >> 8) & 0xff,
      value & 0xff,
    ];

List<int> encodeDnsName(String name) {
  final out = <int>[];
  for (final label in name.split('.')) {
    if (label.isEmpty) continue;
    final bytes = utf8.encode(label);
    if (bytes.length > 63) throw ArgumentError('DNS label too long');
    out.add(bytes.length);
    out.addAll(bytes);
  }
  out.add(0);
  return out;
}

String readDnsName(Uint8List data, int offset, [int depth = 0]) {
  if (depth > 8) return '';
  final parts = <String>[];
  var position = offset;
  while (position < data.length) {
    final length = data[position];
    if (length == 0) break;
    if ((length & 0xc0) == 0xc0) {
      if (position + 1 >= data.length) break;
      final pointer = ((length & 0x3f) << 8) | data[position + 1];
      final tail = readDnsName(data, pointer, depth + 1);
      if (tail.isNotEmpty) parts.add(tail);
      return parts.join('.');
    }
    position++;
    if (position + length > data.length) break;
    parts.add(utf8.decode(data.sublist(position, position + length),
        allowMalformed: true));
    position += length;
  }
  return parts.join('.');
}

List<DnsQuestion> parseMdnsQuestions(Uint8List data) {
  if (data.length < 12) return const [];
  var offset = 4;
  final count = (data[offset] << 8) | data[offset + 1];
  offset += 8;
  final questions = <DnsQuestion>[];
  for (var i = 0; i < count && offset < data.length; i++) {
    final name = readDnsName(data, offset);
    offset += _encodedNameLength(data, offset);
    if (offset + 4 > data.length) break;
    final type = (data[offset] << 8) | data[offset + 1];
    offset += 4;
    questions.add(DnsQuestion(name, type));
  }
  return questions;
}

int _encodedNameLength(Uint8List data, int offset) {
  var position = offset;
  while (position < data.length) {
    final length = data[position];
    if (length == 0) return position - offset + 1;
    if ((length & 0xc0) == 0xc0) return position - offset + 2;
    position += length + 1;
  }
  return data.length - offset;
}

Uint8List _record(String name, int type, List<int> rdata,
    {bool unique = true, int ttl = 120}) {
  final nameBytes = encodeDnsName(name);
  return Uint8List.fromList([
    ...nameBytes,
    ..._u16(type),
    ..._u16(unique ? 0x8001 : 0x0001),
    ..._u32(ttl),
    ..._u16(rdata.length),
    ...rdata,
  ]);
}

Uint8List buildMdnsResponse({
  required String instance,
  required String target,
  required int port,
  required String alias,
  required List<InternetAddress> addresses,
  String? tag,
  int? bucket,
}) {
  final records = <int>[];
  records.addAll(
      _record(mdnsServiceName, 12, encodeDnsName(instance), unique: false));
  records.addAll(_record(
    instance,
    33,
    [..._u16(0), ..._u16(0), ..._u16(port), ...encodeDnsName(target)],
  ));
  final txt = <int>[];
  for (final entry in {
    'v': '1',
    'alias': alias.length > 64 ? alias.substring(0, 64) : alias,
    if (tag != null) 'tag': tag,
    if (bucket != null) 'b': '$bucket',
  }.entries) {
    final bytes = utf8.encode('${entry.key}=${entry.value}');
    if (bytes.length > 255) continue;
    txt.add(bytes.length);
    txt.addAll(bytes);
  }
  records.addAll(_record(instance, 16, txt));
  for (final address in addresses) {
    if (address.type == InternetAddressType.IPv4) {
      records.addAll(_record(target, 1, address.rawAddress));
    } else {
      records.addAll(_record(target, 28, address.rawAddress));
    }
  }

  final header = <int>[
    0, 0, // transaction id
    0x84, 0x00, // authoritative response
    0, 0, // questions
    ..._u16(3 + addresses.length),
    0, 0,
    0, 0,
  ];
  return Uint8List.fromList([...header, ...records]);
}

/// Big helper used only by tests and tooling: decodes a response's answers.
List<Map<String, dynamic>> parseMdnsAnswers(Uint8List data) {
  if (data.length < 12) return const [];
  var offset = 12;
  final qd = (data[4] << 8) | data[5];
  final an = (data[6] << 8) | data[7];
  for (var i = 0; i < qd; i++) {
    offset += _encodedNameLength(data, offset);
    offset += 4;
  }
  final answers = <Map<String, dynamic>>[];
  for (var i = 0; i < an && offset < data.length; i++) {
    final start = offset;
    final name = readDnsName(data, offset);
    offset += _encodedNameLength(data, offset);
    if (offset + 10 > data.length) break;
    final type = (data[offset] << 8) | data[offset + 1];
    final ttl = (data[offset + 4] << 24) |
        (data[offset + 5] << 16) |
        (data[offset + 6] << 8) |
        data[offset + 7];
    final length = (data[offset + 8] << 8) | data[offset + 9];
    offset += 10;
    final rdata = data.sublist(offset, min(offset + length, data.length));
    answers.add({
      'name': name,
      'type': type,
      'ttl': ttl,
      'rdata': rdata,
      'offset': start,
    });
    offset += length;
  }
  return answers;
}
