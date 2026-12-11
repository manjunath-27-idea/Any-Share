import 'dart:convert';
import 'dart:io';

import 'models.dart';
import 'util.dart';

/// On-device persistence.
///
/// Phase 1 uses authenticated-encryption-free local files protected by OS app
/// sandboxing; `docs/security.md` documents the SQLCipher migration path. The
/// on-disk layout is deliberately simple and crash-safe: contacts/settings as
/// atomically replaced JSON, chat history as append-only JSONL per peer, and
/// transfer manifests as atomically replaced JSON.
class Store {
  Store._(this.root);

  final String root;
  final Map<String, Contact> _contacts = {};
  final Map<String, List<Message>> _messages = {};
  final Map<String, Message> _messageIndex = {};
  final Map<String, TransferJob> _transfers = {};
  final Map<String, String> _syncCursor = {};
  Settings settings = Settings();

  static Future<Store> open(String root) async {
    final store = Store._(root);
    await Directory(root).create(recursive: true);
    await Directory(store._messagesDir).create(recursive: true);
    await Directory(store._transfersDir).create(recursive: true);
    await store._loadContacts();
    await store._loadSettings();
    await store._loadTransfers();
    await store._loadMessages();
    await store._loadSync();
    return store;
  }

  String get _messagesDir => '$root${Platform.pathSeparator}messages';
  String get _transfersDir => '$root${Platform.pathSeparator}transfers';
  String get _contactsPath => '$root${Platform.pathSeparator}contacts.json';
  String get _settingsPath => '$root${Platform.pathSeparator}settings.json';
  String get _syncPath => '$root${Platform.pathSeparator}sync.json';

  Future<void> _loadContacts() async {
    final file = File(_contactsPath);
    if (!await file.exists()) return;
    final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    for (final item in (json['contacts'] as List<dynamic>? ?? const [])) {
      final contact = Contact.fromJson(item as Map<String, dynamic>);
      _contacts[contact.deviceId] = contact;
    }
  }

  Future<void> _loadSettings() async {
    final file = File(_settingsPath);
    if (!await file.exists()) return;
    settings = Settings.fromJson(
        jsonDecode(await file.readAsString()) as Map<String, dynamic>);
  }

  Future<void> _loadTransfers() async {
    final dir = Directory(_transfersDir);
    if (!await dir.exists()) return;
    await for (final entity in dir.list()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      try {
        final job = TransferJob.fromJson(
            jsonDecode(await entity.readAsString()) as Map<String, dynamic>);
        _transfers[job.id] = job;
      } catch (_) {
        // Ignore a corrupt manifest; the transfer can be restarted.
      }
    }
  }

  Future<void> _loadMessages() async {
    final dir = Directory(_messagesDir);
    if (!await dir.exists()) return;
    await for (final entity in dir.list()) {
      if (entity is! File || !entity.path.endsWith('.jsonl')) continue;
      final peerId = entity.uri.pathSegments.last.replaceAll('.jsonl', '');
      final list = <Message>[];
      for (final line in await entity.readAsLines()) {
        if (line.trim().isEmpty) continue;
        try {
          final message =
              Message.fromJson(jsonDecode(line) as Map<String, dynamic>);
          list.add(message);
          _messageIndex[message.id] = message;
        } catch (_) {
          // Skip a partially written trailing line after a crash.
        }
      }
      list.sort((a, b) => Hlc.parse(a.hlc).compareTo(Hlc.parse(b.hlc)));
      _messages[peerId] = list;
    }
  }

  Future<void> _loadSync() async {
    final file = File(_syncPath);
    if (!await file.exists()) return;
    final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    for (final entry in json.entries) {
      _syncCursor[entry.key] = entry.value as String;
    }
  }

  List<Contact> get contacts => _contacts.values.toList()
    ..sort((a, b) => a.alias.toLowerCase().compareTo(b.alias.toLowerCase()));

  Contact? contact(String deviceId) => _contacts[deviceId];

  bool isTrusted(String deviceId) {
    final contact = _contacts[deviceId];
    return contact != null && contact.trusted && !contact.blocked;
  }

  Future<void> saveContact(Contact contact) async {
    _contacts[contact.deviceId] = contact;
    await atomicWriteString(
      _contactsPath,
      encodeJson({
        'version': 1,
        'contacts': _contacts.values.map((c) => c.toJson()).toList()
      }),
    );
  }

  Future<void> removeContact(String deviceId) async {
    _contacts.remove(deviceId);
    await atomicWriteString(
      _contactsPath,
      encodeJson({
        'version': 1,
        'contacts': _contacts.values.map((c) => c.toJson()).toList()
      }),
    );
  }

  Future<void> saveSettings() =>
      atomicWriteString(_settingsPath, encodeJson(settings.toJson()));

  List<Message> messagesFor(String peerId) =>
      List<Message>.unmodifiable(_messages[peerId] ?? const []);

  Message? messageById(String id) => _messageIndex[id];

  String _messagesPath(String peerId) =>
      '$_messagesDir${Platform.pathSeparator}$peerId.jsonl';

  Future<void> addMessage(Message message) async {
    final list = _messages.putIfAbsent(message.peerId, () => []);
    if (_messageIndex.containsKey(message.id)) return;
    list.add(message);
    list.sort((a, b) => Hlc.parse(a.hlc).compareTo(Hlc.parse(b.hlc)));
    _messageIndex[message.id] = message;
    final file = File(_messagesPath(message.peerId));
    await file.parent.create(recursive: true);
    await file.writeAsString('${jsonEncode(message.toJson())}\n',
        mode: FileMode.append, flush: true);
  }

  Future<void> updateMessage(Message message) async {
    _messageIndex[message.id] = message;
    final list = _messages[message.peerId];
    if (list == null) return;
    final index = list.indexWhere((m) => m.id == message.id);
    if (index != -1) list[index] = message;
    await _rewriteMessages(message.peerId);
  }

  Future<void> deleteMessages(String peerId) async {
    final list = _messages.remove(peerId) ?? const <Message>[];
    for (final message in list) {
      _messageIndex.remove(message.id);
    }
    final file = File(_messagesPath(peerId));
    if (await file.exists()) await file.delete();
  }

  Future<void> _rewriteMessages(String peerId) async {
    final list = _messages[peerId] ?? const <Message>[];
    final contents = list.map((m) => jsonEncode(m.toJson())).join('\n');
    await atomicWriteString(
        _messagesPath(peerId), contents.isEmpty ? '' : '$contents\n');
  }

  List<TransferJob> get transfers => _transfers.values.toList()
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  TransferJob? transfer(String id) => _transfers[id];

  String get transfersDirectory => _transfersDir;

  Future<void> saveTransfer(TransferJob job) async {
    _transfers[job.id] = job;
    await atomicWriteString(
      '$_transfersDir${Platform.pathSeparator}${job.id}.json',
      encodeJson(job.toJson()),
    );
  }

  Future<void> deleteTransfer(String id) async {
    _transfers.remove(id);
    final file = File('$_transfersDir${Platform.pathSeparator}$id.json');
    if (await file.exists()) await file.delete();
  }

  String? syncCursor(String peerId) => _syncCursor[peerId];

  Future<void> setSyncCursor(String peerId, String hlc) async {
    _syncCursor[peerId] = hlc;
    await atomicWriteString(_syncPath, encodeJson(_syncCursor));
  }
}
