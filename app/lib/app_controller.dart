import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:peershare_core/peershare_core.dart';

/// Thin ChangeNotifier wrapper around [PeerShare] for the Flutter UI.
///
/// All protocol logic lives in `packages/peershare_core`; this class only owns
/// lifecycle, subscriptions and the small amount of view state (toasts,
/// selected peer, filter text).
class AppController extends ChangeNotifier {
  PeerShare? _core;
  Timer? _ticker;
  bool _starting = true;
  String? _fatalError;
  String _status = 'Starting…';
  String _localAddress = '';
  String? _lastNotice;

  final Map<String, List<Message>> _messages = {};
  final Map<String, TransferJob> _transfers = {};
  final List<DiscoveredPeer> _nearby = [];
  final List<Contact> _contacts = [];

  PeerShare? get core => _core;
  bool get starting => _starting;
  String? get fatalError => _fatalError;
  String get status => _status;
  String? get lastNotice => _lastNotice;
  bool get running => _core?.isRunning ?? false;

  List<Contact> get contacts => List<Contact>.unmodifiable(_contacts);
  List<DiscoveredPeer> get nearby => List<DiscoveredPeer>.unmodifiable(_nearby);
  List<TransferJob> get transfers {
    final list = _transfers.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return list;
  }

  List<Message> messagesFor(String peerId) =>
      List<Message>.unmodifiable(_messages[peerId] ?? const <Message>[]);

  String get alias => _core?.alias ?? '';
  String get deviceId => _core?.identity.deviceId ?? '';
  String get shortDeviceId =>
      _core == null ? '' : shortId(_core!.identity.deviceId);
  String get port => '${_core?.port ?? '—'}';
  String get localAddress => _localAddress.isEmpty ? '—' : _localAddress;
  String get discoveryStatus => _core?.discoveryStatus ?? '—';
  bool get discoveryEnabled => _core?.store.settings.discoveryEnabled ?? false;
  bool get isolationSuspected => _core?.discovery.isolationSuspected ?? false;
  OtpCode? get pairingCode => _core?.pairingCode;

  bool isOnline(String deviceId) => _core?.isOnline(deviceId) ?? false;

  Future<void> initialize() async {
    try {
      final support = await getApplicationSupportDirectory();
      final storage = Directory(
        '${support.path}${Platform.pathSeparator}peershare',
      );
      await storage.create(recursive: true);
      Directory? downloads;
      try {
        downloads = await getDownloadsDirectory();
      } catch (_) {}
      final core = await PeerShare.open(
        storageDir: storage.path,
        downloadsDir: downloads == null
            ? '${storage.path}${Platform.pathSeparator}Downloads'
            : '${downloads.path}${Platform.pathSeparator}Any-Share',
        enableMdns: true,
      );
      _core = core;
      _bind(core);
      await core.start();
      _localAddress = await core.primaryLocalAddress();
      _status = core.discoveryStatus;
      _starting = false;
      _refreshContacts();
      _refreshNearby();
      _refreshTransfers();
      _ticker = Timer.periodic(const Duration(seconds: 2), (_) {
        _refreshContacts();
        notifyListeners();
      });
      notifyListeners();
    } catch (error) {
      _starting = false;
      _fatalError = _describe(error);
      notifyListeners();
    }
  }

  void _bind(PeerShare core) {
    core.messageEvents.listen((message) {
      final list = _messages.putIfAbsent(message.peerId, () => []);
      final index = list.indexWhere((m) => m.id == message.id);
      if (index >= 0) {
        list[index] = message;
      } else {
        list.add(message);
      }
      list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
      _refreshTransfers();
      notifyListeners();
    });
    core.pairedEvents.listen((result) {
      _notice(
        'Paired with ${result.contact.alias}. Verify code ${result.sas}.',
      );
      _refreshContacts();
      unawaited(loadMessages(result.contact.deviceId));
      notifyListeners();
    });
    core.transferEvents.listen((job) {
      _transfers[job.id] = job;
      notifyListeners();
    });
    core.peerEvents.listen((peer) {
      final index = _nearby.indexWhere((p) => p.key == peer.key);
      if (index >= 0) {
        _nearby[index] = peer;
      } else {
        _nearby.add(peer);
      }
      _nearby.removeWhere(
        (p) =>
            p.deviceId != null &&
            _contacts.any((c) => c.deviceId == p.deviceId),
      );
      _nearby.sort(
        (a, b) => a.alias.toLowerCase().compareTo(b.alias.toLowerCase()),
      );
      _status = core.discoveryStatus;
      notifyListeners();
    });
    core.peerLostEvents.listen((key) {
      _nearby.removeWhere((p) => p.key == key);
      notifyListeners();
    });
  }

  Future<void> loadMessages(String peerId) async {
    final core = _core;
    if (core == null) return;
    _messages[peerId] = core.messagesFor(peerId).toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    notifyListeners();
  }

  void _refreshContacts() {
    final core = _core;
    if (core == null) return;
    _contacts
      ..clear()
      ..addAll(core.contacts.where((c) => c.trusted && !c.blocked));
    _contacts.sort((a, b) => (b.lastSeen ?? 0).compareTo(a.lastSeen ?? 0));
    _nearby.removeWhere(
      (p) =>
          p.deviceId != null && _contacts.any((c) => c.deviceId == p.deviceId),
    );
  }

  void _refreshNearby() {
    final core = _core;
    if (core == null) return;
    _nearby
      ..clear()
      ..addAll(
        core.peers.where(
          (p) =>
              p.deviceId == null ||
              !_contacts.any((c) => c.deviceId == p.deviceId),
        ),
      );
  }

  void _refreshTransfers() {
    final core = _core;
    if (core == null) return;
    for (final job in core.transferJobs) {
      _transfers[job.id] = job;
    }
  }

  /// Looks up the received file behind an attachment so the UI can show a
  /// quarantine warning without trusting the message text.
  TransferFile? transferFileFor(Attachment? attachment) {
    if (attachment == null) return null;
    final job = _transfers[attachment.transferId];
    if (job == null) return null;
    for (final file in job.files) {
      if (attachment.fileId == null || file.fileId == attachment.fileId) {
        return file;
      }
    }
    return null;
  }

  // ------------------------------------------------------------------ pairing

  Future<PairResult> pair({
    required String host,
    required int port,
    required String otp,
    String? expectedDeviceId,
  }) async {
    final core = _requireCore();
    final result = await core.pairWith(
      host: host.trim(),
      port: port,
      otp: otp.trim(),
      expectedDeviceId: expectedDeviceId,
    );
    _refreshContacts();
    unawaited(loadMessages(result.contact.deviceId));
    _notice('Paired with ${result.contact.alias}. Compare code ${result.sas}.');
    notifyListeners();
    return result;
  }

  Future<PairResult> pairFromLink(String link) async {
    final parsed = PairLink.tryParse(link);
    if (parsed == null) {
      throw const FormatException('That is not an Any-Share pairing link.');
    }
    return pair(host: parsed.host, port: parsed.port, otp: parsed.otp);
  }

  Future<void> confirmSas(String deviceId) async {
    await _requireCore().confirmSas(deviceId);
    _refreshContacts();
    notifyListeners();
  }

  Future<void> forget(String deviceId) async {
    await _requireCore().forgetPeer(deviceId);
    _messages.remove(deviceId);
    _refreshContacts();
    _refreshNearby();
    notifyListeners();
  }

  Future<void> addManualPeer(String host, int port) async {
    await _requireCore().addManualPeer(host.trim(), port);
    _refreshNearby();
    _notice('Reached the device at $host:$port.');
    notifyListeners();
  }

  Future<String> qrPayload() => _requireCore().buildQrPayload();
  OtpCode refreshPairingCode() {
    final code = _requireCore().refreshPairingCode();
    notifyListeners();
    return code;
  }

  // ----------------------------------------------------------------- messages

  Future<void> sendText(String peerId, String text) async {
    final core = _requireCore();
    await core.sendText(peerId, text);
    await loadMessages(peerId);
  }

  Future<TransferJob> sendFiles(String peerId, List<String> paths) async {
    final core = _requireCore();
    final job = await core.sendFiles(peerId, paths);
    _transfers[job.id] = job;
    await loadMessages(peerId);
    notifyListeners();
    return job;
  }

  Future<void> retry() async {
    await _requireCore().retryNow();
    _notice('Retrying queued messages and transfers.');
    notifyListeners();
  }

  // ----------------------------------------------------------------- settings

  Future<void> setAlias(String value) async {
    await _requireCore().updateAlias(value);
    _refreshContacts();
    notifyListeners();
  }

  Future<void> setDownloads(String path) async {
    await _requireCore().setDownloadsDir(path);
    _notice('Downloads folder updated.');
    notifyListeners();
  }

  Future<void> setDiscoveryEnabled(bool value) async {
    await _requireCore().setDiscoveryEnabled(value);
    _status = _requireCore().discoveryStatus;
    if (value) {
      _notice('LAN discovery enabled. This device now sends beacons.');
    } else {
      _nearby.clear();
      _notice('LAN discovery disabled. Use a code, QR or address to connect.');
    }
    notifyListeners();
  }

  Future<void> setStealthAlias(bool value) async {
    await _requireCore().setStealthAlias(value);
    notifyListeners();
  }

  Future<void> setMaxParallelChunks(int value) async {
    await _requireCore().setMaxParallelChunks(value);
    notifyListeners();
  }

  Future<void> setCommandsEnabled(
    String deviceId,
    bool enabled, {
    bool acknowledgeRisk = false,
  }) async {
    await _requireCore().setCommandsEnabled(
      deviceId,
      enabled,
      acknowledgeRisk: acknowledgeRisk,
    );
    _refreshContacts();
    if (enabled) {
      _notice('Command execution is now ON for this chat (sandbox only).');
    } else {
      _notice('Command execution is OFF for this chat.');
    }
    notifyListeners();
  }

  Future<void> disableAllCommands() async {
    await _requireCore().disableAllCommands();
    _refreshContacts();
    _notice('Command execution disabled for every chat.');
    notifyListeners();
  }

  int get chatsWithCommands =>
      _contacts.where((contact) => contact.commandsEnabled).length;

  Contact? contact(String deviceId) {
    for (final contact in _contacts) {
      if (contact.deviceId == deviceId) return contact;
    }
    return null;
  }

  void clearNotice() {
    _lastNotice = null;
  }

  void _notice(String message) {
    _lastNotice = message;
  }

  PeerShare _requireCore() {
    final core = _core;
    if (core == null) throw StateError('Any-Share is not initialized');
    return core;
  }

  String _describe(Object error) {
    if (error is ApiException) return error.message;
    if (error is SocketException) {
      return 'Networking is unavailable: ${error.message}';
    }
    return error.toString();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _core?.stop();
    super.dispose();
  }
}
