import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'commands.dart';
import 'discovery.dart';
import 'identity.dart';
import 'models.dart';
import 'pairing.dart';
import 'mdns.dart';
import 'server.dart';
import 'store.dart';
import 'transfer.dart';
import 'transport.dart';
import 'util.dart';
import 'x509.dart';

/// Facade used by the Flutter UI and the headless CLI.
class PeerShare implements ApiHost, TransferHost {
  PeerShare._({
    required this.identity,
    required this.store,
    required this.client,
    required this.pairing,
    required this.chunkSize,
    required this.maxParallelChunks,
    required this.downloadsDir,
    required this.discovery,
    required this.autoPortFallback,
    required this.mdnsEnabled,
  }) {
    transfers = TransferManager(this, endpointResolver: resolveEndpoint);
    server = ApiServer(this, chunkSize: chunkSize);
  }

  static Future<PeerShare> open({
    required String storageDir,
    String? alias,
    String? downloadsDir,
    int? port,
    int discoveryPort = 53318,
    List<DiscoverySeed> seeds = const [],
    bool? discoveryEnabled,
    bool enableMdns = true,
    bool autoPortFallback = true,
    int chunkSize = 1024 * 1024,
    int? maxParallelChunks,
  }) async {
    final store = await Store.open(storageDir);
    if (port != null) store.settings.port = port;
    if (alias != null && alias.trim().isNotEmpty)
      store.settings.alias = alias.trim();
    if (discoveryEnabled != null)
      store.settings.discoveryEnabled = discoveryEnabled;
    final identity =
        await Identity.loadOrCreate(storageDir, alias: store.settings.alias);
    final resolvedDownloads = downloadsDir ??
        store.settings.downloadsDir ??
        '$storageDir${Platform.pathSeparator}Downloads';
    await Directory(resolvedDownloads).create(recursive: true);
    final client = PinnedHttpsClient(identity: identity);
    late final PeerShare peerShare;
    peerShare = PeerShare._(
      identity: identity,
      store: store,
      client: client,
      pairing: PairingService(),
      chunkSize: chunkSize,
      maxParallelChunks: maxParallelChunks ?? store.settings.maxParallelChunks,
      downloadsDir: resolvedDownloads,
      discovery: DiscoveryService(
        identity: identity,
        store: store,
        port: store.settings.port,
        discoveryPort: discoveryPort,
        enabled: store.settings.discoveryEnabled,
        stealthAlias: store.settings.stealthAlias,
        seeds: seeds,
        onPeer: (peer) => peerShare._handlePeerSeen(peer),
        onPeerLost: (key) => peerShare._handlePeerLost(key),
        onStatus: (status) => peerShare._discoveryStatus = status,
      ),
      autoPortFallback: autoPortFallback,
      mdnsEnabled: enableMdns,
    );
    return peerShare;
  }

  @override
  final Identity identity;
  @override
  final Store store;
  @override
  final PinnedHttpsClient client;
  @override
  final PairingService pairing;
  @override
  final int chunkSize;
  @override
  @override
  int maxParallelChunks;
  @override
  String downloadsDir;
  final DiscoveryService discovery;
  final bool autoPortFallback;
  final bool mdnsEnabled;

  late final TransferManager transfers;
  late final ApiServer server;
  MdnsAdvertiser? _mdns;
  final Map<String, DiscoveredPeer> _peers = {};
  final Map<String, int> _lastKnownPort = {};
  final Map<String, String> _lastKnownHost = {};
  final Set<String> _delivering = {};
  final Set<String> _executingCommands = {};
  final Map<String, int> _lastCommandAt = {};
  final Map<String, int> _lastSync = {};
  final Map<String, int> _lastReachable = {};
  Hlc? _lastHlc;
  Timer? _retryTimer;
  bool _running = false;
  bool _retrying = false;
  String _discoveryStatus = 'starting';

  final _messages = StreamController<Message>.broadcast();
  final _pairedEvents = StreamController<PairResult>.broadcast();
  final _transferEvents = StreamController<TransferJob>.broadcast();
  final _peerEvents = StreamController<DiscoveredPeer>.broadcast();
  final _peerLostEvents = StreamController<String>.broadcast();

  Stream<Message> get messageEvents => _messages.stream;
  Stream<PairResult> get pairedEvents => _pairedEvents.stream;
  Stream<TransferJob> get transferEvents => _transferEvents.stream;
  Stream<DiscoveredPeer> get peerEvents => _peerEvents.stream;
  Stream<String> get peerLostEvents => _peerLostEvents.stream;

  String get alias => identity.alias;
  int get port => server.isRunning ? server.port : store.settings.port;
  String get discoveryStatus => _discoveryStatus;
  bool get isRunning => _running;
  List<Contact> get contacts => store.contacts;
  List<DiscoveredPeer> get peers => discovery.peers;
  List<TransferJob> get transferJobs => store.transfers;
  List<Message> messagesFor(String peerId) => store.messagesFor(peerId);

  OtpCode get pairingCode => pairing.code;
  OtpCode refreshPairingCode() => pairing.refresh();

  Future<void> start() async {
    if (_running) return;
    for (final message
        in store.contacts.expand((c) => store.messagesFor(c.deviceId))) {
      final hlc = Hlc.tryParse(message.hlc);
      if (hlc != null && (_lastHlc == null || hlc.compareTo(_lastHlc!) > 0))
        _lastHlc = hlc;
    }
    await server.start(
        port: store.settings.port, autoPortFallback: autoPortFallback);
    store.settings.port = server.port;
    discovery.port = server.port;
    await store.saveSettings();
    await transfers.initialize();
    await discovery.start();
    if (mdnsEnabled && discovery.enabled) {
      _mdns =
          MdnsAdvertiser(identity: identity, port: server.port, alias: alias);
      unawaited(_mdns!.start());
    }
    _running = true;
    _retryTimer =
        Timer.periodic(const Duration(seconds: 8), (_) => _retryPending());
    unawaited(transfers.resumeOutgoing());
  }

  Future<void> stop() async {
    _running = false;
    _retryTimer?.cancel();
    await _mdns?.stop();
    await discovery.stop();
    await transfers.dispose();
    await server.stop();
    client.close();
    await _messages.close();
    await _pairedEvents.close();
    await _transferEvents.close();
    await _peerEvents.close();
    await _peerLostEvents.close();
  }

  // -------------------------------------------------------------- discovery

  void _handlePeerSeen(DiscoveredPeer peer) {
    _peers[peer.key] = peer;
    if (peer.deviceId != null) {
      _lastKnownHost[peer.deviceId!] = peer.host;
      _lastKnownPort[peer.deviceId!] = peer.port;
      final contact = store.contact(peer.deviceId!);
      if (contact != null) {
        contact.lastSeen = DateTime.now().millisecondsSinceEpoch;
        unawaited(store.saveContact(contact));
        unawaited(_onPeerOnline(peer.deviceId!));
      }
    }
    if (!_peerEvents.isClosed) _peerEvents.add(peer);
  }

  void _handlePeerLost(String key) {
    _peers.remove(key);
    if (!_peerLostEvents.isClosed) _peerLostEvents.add(key);
  }

  bool isOnline(String deviceId) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - (_lastReachable[deviceId] ?? 0) < 15000) return true;
    return _peers.values
        .any((p) => p.deviceId == deviceId && now - p.lastSeen < 12000);
  }

  void _touch(String deviceId) {
    _lastReachable[deviceId] = DateTime.now().millisecondsSinceEpoch;
  }

  Future<Endpoint?> resolveEndpoint(String peerId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final peer in _peers.values) {
      if (peer.deviceId == peerId && now - peer.lastSeen < 15000) {
        return (host: peer.host, port: peer.port);
      }
    }
    final host = _lastKnownHost[peerId] ?? store.contact(peerId)?.lastHost;
    final port = _lastKnownPort[peerId] ?? store.contact(peerId)?.lastPort;
    if (host != null && port != null) return (host: host, port: port);
    return null;
  }

  Future<void> _onPeerOnline(String peerId) async {
    _touch(peerId);
    await _flushQueued(peerId);
    final last = _lastSync[peerId] ?? 0;
    if (DateTime.now().millisecondsSinceEpoch - last < 5000) return;
    _lastSync[peerId] = DateTime.now().millisecondsSinceEpoch;
    await _syncFrom(peerId);
  }

  /// Forces an immediate outbox flush; used after manual reconnect and by tests.
  Future<void> retryNow() => _retryPending();

  /// Retries queued work against cached endpoints.
  ///
  /// Discovery is opt-in, so the app cannot rely on a fresh beacon to learn
  /// that a peer is reachable. Every trusted contact is probed at the last
  /// known address; failures are silent and retried on the next tick. This is
  /// what makes returning sessions work after an app restart without scanning
  /// the LAN.
  Future<void> _retryPending() async {
    if (!_running || _retrying) return;
    _retrying = true;
    try {
      for (final contact
          in store.contacts.where((c) => c.trusted && !c.blocked)) {
        final endpoint = await resolveEndpoint(contact.deviceId);
        if (endpoint == null) continue;
        await _flushQueued(contact.deviceId);
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - (_lastSync[contact.deviceId] ?? 0) < 15000) continue;
        _lastSync[contact.deviceId] = now;
        await _syncFrom(contact.deviceId);
      }
    } finally {
      _retrying = false;
    }
  }

  Future<void> addManualPeer(String host, int port) async {
    final response = await client.request(
      host: host,
      port: port,
      method: 'GET',
      path: '/api/v1/hello',
      expectedDeviceId: null,
      timeout: const Duration(seconds: 6),
    );
    if (!response.isOk)
      throw ApiException('Peer did not answer',
          statusCode: response.statusCode);
    final observed = response.deviceId;
    if (observed.isEmpty) {
      throw ApiException('Peer identity could not be verified');
    }
    final contact = store.contact(observed);
    if (contact != null) {
      contact.lastSeen = DateTime.now().millisecondsSinceEpoch;
      contact.lastHost = host;
      contact.lastPort = port;
      await store.saveContact(contact);
      _lastKnownHost[observed] = host;
      _lastKnownPort[observed] = port;
      _touch(observed);
    }
    discovery.rememberManual(
      host: host,
      port: port,
      alias: contact?.alias ?? 'Device ${shortId(observed)}',
      deviceId: observed,
      trusted: contact != null && contact.trusted,
    );
  }

  // ----------------------------------------------------------------- pairing

  Future<PairResult> pairWith({
    required String host,
    required int port,
    required String otp,
    String? expectedDeviceId,
  }) async {
    final hello = await client.request(
      host: host,
      port: port,
      method: 'GET',
      path: '/api/v1/hello',
      expectedDeviceId: null,
      timeout: const Duration(seconds: 8),
    );
    if (!hello.isOk)
      throw ApiException('Peer did not answer', statusCode: hello.statusCode);
    // /hello deliberately carries no identity. The pinned DeviceID comes from
    // the certificate SPKI observed on this TLS connection.
    final observed = hello.deviceId;
    if (observed.isEmpty) {
      throw ApiException('Peer identity could not be verified');
    }
    if (expectedDeviceId != null &&
        !constantTimeEqualsString(expectedDeviceId, observed)) {
      throw ApiException('This device is not the peer you selected');
    }

    final response = await client.request(
      host: host,
      port: port,
      method: 'POST',
      path: '/api/v1/pair/request',
      expectedDeviceId: observed,
      body: utf8.encode(jsonEncode({
        'otp': otp.trim(),
        'deviceId': identity.deviceId,
        'alias': alias,
        'publicKey': identity.publicKeyPem,
        'port': this.port,
      })),
      extraHeaders: {'content-type': 'application/json'},
      timeout: const Duration(seconds: 10),
    );
    if (!response.isOk) {
      final error = response.json['error'] as String? ?? 'pairing_failed';
      throw ApiException(_pairingErrorText(error),
          statusCode: response.statusCode);
    }
    final json = response.json;
    final peerId = response.deviceId.isEmpty ? observed : response.deviceId;
    if (!constantTimeEqualsString(peerId, observed)) {
      throw ApiException('Pairing response came from a different certificate');
    }
    if (!constantTimeEqualsString(json['deviceId'] as String? ?? '', peerId)) {
      throw ApiException('Pairing response device id mismatch');
    }
    final publicKeyPem = json['publicKey'] as String? ?? '';
    final derived = deviceIdFromPublicKeyPem(publicKeyPem);
    if (!constantTimeEqualsString(derived, peerId)) {
      throw ApiException('Peer public key does not match its device id');
    }
    final serverSas = json['sas'] as String? ?? '';
    final expectedSas = pairingSas(identity.deviceId, peerId);
    if (!constantTimeEqualsString(serverSas, expectedSas)) {
      throw ApiException('Short authentication code mismatch');
    }
    final peerAlias = (json['alias'] as String?) ?? 'PeerShare device';

    final existing = store.contact(peerId);
    final contact = existing ??
        Contact(
          deviceId: peerId,
          alias: peerAlias,
          publicKeyPem: publicKeyPem,
          addedAt: DateTime.now().millisecondsSinceEpoch,
        );
    contact
      ..alias = peerAlias
      ..trusted = true
      ..blocked = false
      ..lastSeen = DateTime.now().millisecondsSinceEpoch
      ..lastHost = host
      ..lastPort = port;
    await store.saveContact(contact);
    _lastKnownHost[peerId] = host;
    _lastKnownPort[peerId] = port;
    _touch(peerId);
    discovery.rememberManual(
      host: host,
      port: port,
      alias: peerAlias,
      deviceId: peerId,
      trusted: true,
    );
    return PairResult(
        contact: contact,
        sas: expectedSas,
        alreadyTrusted: existing?.trusted ?? false);
  }

  @override
  void onPeerPaired(Contact contact, String sas) {
    contact.lastSeen = DateTime.now().millisecondsSinceEpoch;
    _touch(contact.deviceId);
    if (!_pairedEvents.isClosed) {
      _pairedEvents.add(PairResult(contact: contact, sas: sas));
    }
  }

  String _pairingErrorText(String error) => switch (error) {
        'locked' => 'Too many wrong codes. Pairing is temporarily locked.',
        'invalid_otp' => 'That pairing code is not correct.',
        'expired' =>
          'That pairing code expired. Ask the other device for a new one.',
        'rate_limited' => 'Too many pairing attempts. Wait a minute and retry.',
        'key_mismatch' ||
        'invalid_key' =>
          'The peer sent an invalid identity key.',
        'self_pair' => 'A device cannot pair with itself.',
        _ => 'Pairing failed: $error',
      };

  Future<void> forgetPeer(String deviceId, {bool deleteHistory = true}) async {
    await store.removeContact(deviceId);
    _peers.remove(deviceId);
    _lastKnownHost.remove(deviceId);
    _lastKnownPort.remove(deviceId);
    _lastCommandAt.remove(deviceId);
    try {
      await Directory('${store.root}${Platform.pathSeparator}commands'
              '${Platform.pathSeparator}$deviceId')
          .delete(recursive: true);
    } catch (_) {}
    if (deleteHistory) await store.deleteMessages(deviceId);
  }

  // ----------------------------------------------------- command permissions

  /// Whether this device currently lets [deviceId] run sandboxed commands.
  bool commandsEnabledFor(String deviceId) =>
      store.contact(deviceId)?.commandsEnabled ?? false;

  /// Turns per-chat command execution on or off.
  ///
  /// Enabling always requires [acknowledgeRisk] so a stray tap, a restored
  /// backup, a plugin or a remote request can never switch it on silently.
  /// Enabling also clears a previous isolation flag; that is the deliberate
  /// "I reviewed the violation and want to try again" action.
  Future<void> setCommandsEnabled(
    String deviceId,
    bool enabled, {
    bool acknowledgeRisk = false,
  }) async {
    final contact = store.contact(deviceId);
    if (contact == null) throw ApiException('Unknown contact');
    if (!contact.trusted || contact.blocked) {
      throw ApiException('Only a trusted, unblocked contact can run commands');
    }
    if (enabled && !acknowledgeRisk) {
      throw ApiException('Command execution needs explicit confirmation');
    }
    contact.commandsEnabled = enabled;
    contact.commandsEnabledAt =
        enabled ? DateTime.now().millisecondsSinceEpoch : null;
    if (enabled) {
      contact.commandsIsolated = false;
      contact.commandsIsolationReason = null;
    }
    await store.saveContact(contact);
  }

  /// Emergency stop: revokes command permission for every chat at once.
  Future<void> disableAllCommands() async {
    for (final contact in store.contacts) {
      if (!contact.commandsEnabled && !contact.commandsIsolated) continue;
      contact.commandsEnabled = false;
      contact.commandsEnabledAt = null;
      await store.saveContact(contact);
    }
    _lastCommandAt.clear();
  }

  Future<void> setContactAlias(String deviceId, String alias) async {
    final contact = store.contact(deviceId);
    if (contact == null) return;
    contact.alias = alias.trim().isEmpty ? contact.alias : alias.trim();
    await store.saveContact(contact);
  }

  Future<void> confirmSas(String deviceId) async {
    final contact = store.contact(deviceId);
    if (contact == null) return;
    contact.sasConfirmed = true;
    await store.saveContact(contact);
  }

  Future<String> buildQrPayload() async {
    final host = await primaryLocalAddress();
    return buildPairingUri(
        host: host, port: port, otp: pairingCode.code, alias: alias);
  }

  Future<String> primaryLocalAddress() async =>
      await primaryIPv4Address() ?? '127.0.0.1';

  // ---------------------------------------------------------------- messages

  Future<Message> sendText(String peerId, String text) async {
    final trimmed = text.trimRight();
    if (trimmed.isEmpty) throw ArgumentError('Message is empty');
    if (trimmed.length > 64 * 1024) throw ArgumentError('Message is too large');
    final message = Message(
      id: randomHex(12),
      peerId: peerId,
      direction: TransferDirection.outgoing,
      kind: MessageKind.text,
      text: trimmed,
      hlc: _nextHlc().encode(),
      createdAt: DateTime.now().millisecondsSinceEpoch,
      status: MessageStatus.queued,
    );
    await store.addMessage(message);
    if (!_messages.isClosed) _messages.add(message);
    unawaited(_deliver(message));
    return message;
  }

  Future<TransferJob> sendFiles(String peerId, List<String> paths,
      {MessageKind kind = MessageKind.file}) async {
    final endpoint = await resolveEndpoint(peerId);
    if (endpoint == null)
      throw ApiException('Peer is offline; no known address');
    final job = await transfers.sendFiles(
        peerId: peerId, paths: paths, endpoint: endpoint);
    final message = Message(
      id: randomHex(12),
      peerId: peerId,
      direction: TransferDirection.outgoing,
      kind: kind,
      text: '',
      hlc: _nextHlc().encode(),
      createdAt: DateTime.now().millisecondsSinceEpoch,
      status: MessageStatus.queued,
      attachment: Attachment(
        transferId: job.id,
        fileId: job.files.first.fileId,
        fileName: job.files.first.name,
        size: job.files.first.size,
        sha256: job.files.first.sha256,
        localPath: job.files.first.localPath,
      ),
    );
    await store.addMessage(message);
    if (!_messages.isClosed) _messages.add(message);
    unawaited(_deliver(message));
    return job;
  }

  Hlc _nextHlc() {
    _lastHlc = Hlc.next(_lastHlc, identity.deviceId);
    return _lastHlc!;
  }

  Future<void> _deliver(Message message) async {
    if (_delivering.contains(message.id)) return;
    _delivering.add(message.id);
    try {
      final endpoint = await resolveEndpoint(message.peerId);
      if (endpoint == null) return;
      // On the wire the message is authored by us: peerId identifies the
      // sender, and direction is always "incoming" from the receiver's view.
      final wire = message.copyWith(
        peerId: identity.deviceId,
        direction: TransferDirection.incoming,
        status: MessageStatus.delivered,
      );
      final response = await client.postJson(
        endpoint.host,
        endpoint.port,
        '/api/v1/messages',
        {'message': wire.toJson()},
        expectedDeviceId: message.peerId,
        signForDeviceId: identity.deviceId,
      );
      if (response.isOk) {
        _touch(message.peerId);
        message.status = MessageStatus.sent;
        await store.updateMessage(message);
        if (!_messages.isClosed) _messages.add(message);
      }
    } catch (_) {
      // Stay queued; discovery/retry will try again.
    } finally {
      _delivering.remove(message.id);
    }
  }

  Future<void> _flushQueued(String peerId) async {
    final queued = store.messagesFor(peerId).where((m) =>
        m.isOutgoing &&
        (m.status == MessageStatus.queued || m.status == MessageStatus.failed));
    for (final message in queued.toList()) {
      await _deliver(message);
    }
  }

  Future<void> _syncFrom(String peerId) async {
    final endpoint = await resolveEndpoint(peerId);
    if (endpoint == null) return;
    try {
      final response = await client.postJson(
        endpoint.host,
        endpoint.port,
        '/api/v1/sync',
        {'since': store.syncCursor(peerId) ?? ''},
        expectedDeviceId: peerId,
        signForDeviceId: identity.deviceId,
      );
      if (!response.isOk) return;
      _touch(peerId);
      final list = response.json['messages'] as List<dynamic>? ?? const [];
      String? newest;
      for (final raw in list) {
        if (raw is! Map<String, dynamic>) continue;
        final rawMessage = Message.fromJson(raw);
        final message = rawMessage.copyWith(
          peerId: peerId,
          direction: rawMessage.isOutgoing
              ? TransferDirection.incoming
              : TransferDirection.outgoing,
          status: rawMessage.isOutgoing
              ? MessageStatus.delivered
              : MessageStatus.sent,
        );
        if (store.messageById(message.id) != null) continue;
        await store.addMessage(message);
        if (!_messages.isClosed) _messages.add(message);
        final hlc = Hlc.tryParse(message.hlc);
        if (hlc != null &&
            (newest == null || hlc.compareTo(Hlc.parse(newest)) > 0)) {
          newest = message.hlc;
        }
      }
      if (newest != null) await store.setSyncCursor(peerId, newest);
    } catch (_) {}
  }

  @override
  Future<void> onIncomingMessage(Message message) async {
    if (store.messageById(message.id) != null) return;
    _touch(message.peerId);
    final incoming = message.copyWith(
      direction: TransferDirection.incoming,
      status: MessageStatus.delivered,
    );
    await store.addMessage(incoming);
    if (!_messages.isClosed) _messages.add(incoming);
    await _maybeHandleCommand(incoming);
  }

  /// Executes `/run <command>` messages only when this chat has explicitly
  /// opted in. The command runs in a per-chat sandbox; a policy violation
  /// disables commands for the chat and requires human re-enable.
  Future<void> _maybeHandleCommand(Message message) async {
    final text = message.text.trim();
    if (!text.startsWith('/run ')) return;
    final contact = store.contact(message.peerId);
    if (contact == null || !contact.trusted || contact.blocked) return;
    final command = text.substring('/run '.length).trim();
    if (contact.commandsIsolated) {
      await _replyToCommand(
        message.peerId,
        'Commands are blocked in this chat after a sandbox violation. '
        'Re-enable them deliberately on the executing device.',
      );
      return;
    }
    if (!contact.commandsEnabled) {
      await _replyToCommand(
        message.peerId,
        'Command execution is OFF for this chat. It must be enabled on the '
        'device that would run the command.',
      );
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - (_lastCommandAt[message.peerId] ?? 0) < 1500) {
      await _replyToCommand(message.peerId, 'Rate limited: wait a moment.');
      return;
    }
    _lastCommandAt[message.peerId] = now;
    if (command.isEmpty) {
      await _replyToCommand(message.peerId, 'Usage: /run <command>');
      return;
    }
    if (!_executingCommands.add(message.id)) return;
    try {
      final sandbox = CommandSandbox(
        root: '${store.root}${Platform.pathSeparator}commands'
            '${Platform.pathSeparator}${message.peerId}',
        alias: alias,
      );
      final result = await sandbox.execute(command);
      await _replyToCommand(
          message.peerId, _formatCommandResult(command, result));
    } on CommandViolation catch (violation) {
      contact
        ..commandsEnabled = false
        ..commandsEnabledAt = null
        ..commandsIsolated = true
        ..commandsIsolationReason = violation.reason;
      await store.saveContact(contact);
      await _replyToCommand(
        message.peerId,
        'Command blocked and this chat isolated: ${violation.reason}. '
        'The device owner must review and re-enable command execution.',
      );
    } catch (error) {
      await _replyToCommand(message.peerId, 'Command failed: $error');
    } finally {
      _executingCommands.remove(message.id);
    }
  }

  String _formatCommandResult(String command, CommandResult result) {
    final body = result.output.trim();
    return 'Command: /run $command\n'
        'Exit: ${result.exitCode}\n'
        '${body.isEmpty ? '(no output)' : body}';
  }

  Future<void> _replyToCommand(String peerId, String text) async {
    try {
      await sendText(peerId, text);
    } catch (_) {}
  }

  @override
  Future<List<Message>> messagesSince(String peerId, String? sinceHlc) async {
    final since =
        (sinceHlc == null || sinceHlc.isEmpty) ? null : Hlc.tryParse(sinceHlc);
    final list = store
        .messagesFor(peerId)
        .where((m) => since == null || Hlc.parse(m.hlc).compareTo(since) > 0)
        .toList();
    return list.length > 500 ? list.sublist(list.length - 500) : list;
  }

  // --------------------------------------------------------------- transfers

  @override
  Future<Map<String, dynamic>> prepareIncoming(
          String peerId, Map<String, dynamic> body) =>
      transfers.prepareIncoming(peerId, body);

  @override
  Future<Map<String, dynamic>> receiveChunk(String peerId, String transferId,
          String fileId, int offset, Uint8List data, {int chunkCount = 1}) =>
      transfers.receiveChunk(peerId, transferId, fileId, offset, data,
          chunkCount: chunkCount);

  @override
  Future<Map<String, dynamic>> completeIncoming(
          String peerId, String transferId, String fileId) =>
      transfers.completeIncoming(peerId, transferId, fileId);

  @override
  Map<String, dynamic> transferStatus(String peerId, String transferId) =>
      transfers.transferStatus(peerId, transferId);

  @override
  Future<void> cancelIncoming(String peerId, String transferId) =>
      transfers.cancelIncoming(peerId, transferId);

  @override
  void onTransferUpdate(TransferJob job) {
    if (!_transferEvents.isClosed) _transferEvents.add(job);
  }

  @override
  void onTransferComplete(TransferJob job) {
    for (final message in store.messagesFor(job.peerId)) {
      if (message.attachment?.transferId != job.id) continue;
      final file = job.files.first;
      message.attachment!.localPath = file.localPath;
      unawaited(store.updateMessage(message));
    }
  }

  // ---------------------------------------------------------------- settings

  Future<void> updateAlias(String newAlias) async {
    await identity.setAlias(store.root, newAlias);
    store.settings.alias = identity.alias;
    await store.saveSettings();
  }

  Future<void> setDownloadsDir(String path) async {
    await Directory(path).create(recursive: true);
    downloadsDir = path;
    store.settings.downloadsDir = path;
    await store.saveSettings();
  }

  Future<void> setDiscoveryEnabled(bool enabled) async {
    store.settings.discoveryEnabled = enabled;
    discovery.enabled = enabled;
    if (!_running) {
      await store.saveSettings();
      return;
    }
    await discovery.setEnabled(enabled);
    if (enabled) {
      if (mdnsEnabled && _mdns == null) {
        _mdns = MdnsAdvertiser(identity: identity, port: port, alias: alias);
        unawaited(_mdns!.start());
      }
    } else {
      final mdns = _mdns;
      _mdns = null;
      await mdns?.stop();
    }
    _discoveryStatus = discovery.status;
    await store.saveSettings();
  }

  Future<void> setStealthAlias(bool value) async {
    store.settings.stealthAlias = value;
    discovery.stealthAlias = value;
    await store.saveSettings();
  }

  Future<void> setMaxParallelChunks(int value) async {
    maxParallelChunks = value.clamp(1, 16);
    store.settings.maxParallelChunks = maxParallelChunks;
    await store.saveSettings();
  }
}

Future<String?> primaryIPv4Address() async {
  try {
    for (final interfaces
        in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      for (final address in interfaces.addresses) {
        if (address.isLoopback) continue;
        if (address.address.startsWith('169.254.')) continue;
        return address.address;
      }
    }
  } catch (_) {}
  return null;
}
