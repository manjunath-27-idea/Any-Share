import 'dart:convert';

enum MessageKind { text, image, gif, file, system }

enum MessageStatus { queued, sending, sent, delivered, failed }

enum TransferDirection { incoming, outgoing }

enum TransferStatus {
  queued,
  preparing,
  transferring,
  paused,
  completed,
  failed,
  cancelled
}

MessageKind messageKindFromString(String? value) => MessageKind.values
    .firstWhere((k) => k.name == value, orElse: () => MessageKind.text);

MessageStatus messageStatusFromString(String? value) => MessageStatus.values
    .firstWhere((s) => s.name == value, orElse: () => MessageStatus.queued);

TransferStatus transferStatusFromString(String? value) => TransferStatus.values
    .firstWhere((s) => s.name == value, orElse: () => TransferStatus.queued);

class Contact {
  Contact({
    required this.deviceId,
    required this.alias,
    required this.publicKeyPem,
    required this.addedAt,
    this.lastSeen,
    this.lastHost,
    this.lastPort,
    this.trusted = true,
    this.sasConfirmed = false,
    this.blocked = false,
    this.commandsEnabled = false,
    this.commandsIsolated = false,
    this.commandsIsolationReason,
    this.commandsEnabledAt,
  });

  final String deviceId;
  String alias;
  final String publicKeyPem;
  final int addedAt;
  int? lastSeen;
  String? lastHost;
  int? lastPort;
  bool trusted;
  bool sasConfirmed;
  bool blocked;

  /// Local, per-contact permission: may this peer run sandboxed commands here?
  ///
  /// Always false until the user enables it explicitly for this chat. It is
  /// never inferred from trust, pairing or a remote request.
  bool commandsEnabled;

  /// Set when a command violated the sandbox policy. Commands stay blocked
  /// until the user reviews the reason and re-enables them deliberately.
  bool commandsIsolated;
  String? commandsIsolationReason;
  int? commandsEnabledAt;

  Map<String, dynamic> toJson() => {
        'deviceId': deviceId,
        'alias': alias,
        'publicKeyPem': publicKeyPem,
        'addedAt': addedAt,
        'lastSeen': lastSeen,
        'lastHost': lastHost,
        'lastPort': lastPort,
        'trusted': trusted,
        'sasConfirmed': sasConfirmed,
        'blocked': blocked,
        'commandsEnabled': commandsEnabled,
        'commandsIsolated': commandsIsolated,
        'commandsIsolationReason': commandsIsolationReason,
        'commandsEnabledAt': commandsEnabledAt,
      };

  factory Contact.fromJson(Map<String, dynamic> json) => Contact(
        deviceId: json['deviceId'] as String,
        alias: json['alias'] as String? ?? 'Unknown device',
        publicKeyPem: json['publicKeyPem'] as String,
        addedAt: (json['addedAt'] as num?)?.toInt() ?? 0,
        lastSeen: (json['lastSeen'] as num?)?.toInt(),
        lastHost: json['lastHost'] as String?,
        lastPort: (json['lastPort'] as num?)?.toInt(),
        trusted: json['trusted'] as bool? ?? true,
        sasConfirmed: json['sasConfirmed'] as bool? ?? false,
        blocked: json['blocked'] as bool? ?? false,
        commandsEnabled: json['commandsEnabled'] as bool? ?? false,
        commandsIsolated: json['commandsIsolated'] as bool? ?? false,
        commandsIsolationReason: json['commandsIsolationReason'] as String?,
        commandsEnabledAt: (json['commandsEnabledAt'] as num?)?.toInt(),
      );
}

class Attachment {
  Attachment({
    required this.transferId,
    required this.fileName,
    required this.size,
    required this.sha256,
    this.mime,
    this.localPath,
    this.fileId,
  });

  final String transferId;
  final String fileName;
  final int size;
  final String sha256;
  final String? mime;
  String? localPath;
  String? fileId;

  Map<String, dynamic> toJson() => {
        'transferId': transferId,
        'fileName': fileName,
        'size': size,
        'sha256': sha256,
        'mime': mime,
        'localPath': localPath,
        'fileId': fileId,
      };

  factory Attachment.fromJson(Map<String, dynamic> json) => Attachment(
        transferId: json['transferId'] as String,
        fileName: json['fileName'] as String? ?? 'file',
        size: (json['size'] as num?)?.toInt() ?? 0,
        sha256: json['sha256'] as String? ?? '',
        mime: json['mime'] as String?,
        localPath: json['localPath'] as String?,
        fileId: json['fileId'] as String?,
      );
}

class Message {
  Message({
    required this.id,
    required this.peerId,
    required this.direction,
    required this.kind,
    required this.hlc,
    required this.createdAt,
    this.text = '',
    this.attachment,
    this.status = MessageStatus.queued,
  });

  final String id;
  final String peerId;
  final TransferDirection direction;
  final MessageKind kind;
  final String text;
  final Attachment? attachment;
  final String hlc;
  final int createdAt;
  MessageStatus status;

  bool get isOutgoing => direction == TransferDirection.outgoing;

  Message copyWith({
    String? peerId,
    TransferDirection? direction,
    MessageStatus? status,
    String? text,
    Attachment? attachment,
  }) =>
      Message(
        id: id,
        peerId: peerId ?? this.peerId,
        direction: direction ?? this.direction,
        kind: kind,
        text: text ?? this.text,
        attachment: attachment ?? this.attachment,
        hlc: hlc,
        createdAt: createdAt,
        status: status ?? this.status,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'peerId': peerId,
        'direction': direction.name,
        'kind': kind.name,
        'text': text,
        'attachment': attachment?.toJson(),
        'hlc': hlc,
        'createdAt': createdAt,
        'status': status.name,
      };

  factory Message.fromJson(Map<String, dynamic> json) => Message(
        id: json['id'] as String,
        peerId: json['peerId'] as String,
        direction: json['direction'] == 'outgoing'
            ? TransferDirection.outgoing
            : TransferDirection.incoming,
        kind: messageKindFromString(json['kind'] as String?),
        text: json['text'] as String? ?? '',
        attachment: json['attachment'] == null
            ? null
            : Attachment.fromJson(json['attachment'] as Map<String, dynamic>),
        hlc: json['hlc'] as String? ?? '0|0|unknown',
        createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
        status: messageStatusFromString(json['status'] as String?),
      );
}

class DiscoveredPeer {
  DiscoveredPeer({
    required this.alias,
    required this.host,
    required this.port,
    required this.lastSeen,
    this.deviceId,
    this.instanceId,
    this.tag,
    this.manual = false,
    this.trusted = false,
  });

  final String alias;
  final String host;
  final int port;
  final int lastSeen;
  final String? deviceId;
  final String? instanceId;
  final String? tag;
  final bool manual;
  final bool trusted;

  String get key => deviceId ?? '$host:$port';

  DiscoveredPeer copyWith({
    String? alias,
    String? host,
    int? port,
    int? lastSeen,
    String? deviceId,
    String? instanceId,
    String? tag,
    bool? manual,
    bool? trusted,
  }) =>
      DiscoveredPeer(
        alias: alias ?? this.alias,
        host: host ?? this.host,
        port: port ?? this.port,
        lastSeen: lastSeen ?? this.lastSeen,
        deviceId: deviceId ?? this.deviceId,
        instanceId: instanceId ?? this.instanceId,
        tag: tag ?? this.tag,
        manual: manual ?? this.manual,
        trusted: trusted ?? this.trusted,
      );

  Map<String, dynamic> toJson() => {
        'alias': alias,
        'host': host,
        'port': port,
        'lastSeen': lastSeen,
        'deviceId': deviceId,
        'instanceId': instanceId,
        'tag': tag,
        'manual': manual,
        'trusted': trusted,
      };
}

class TransferFile {
  TransferFile({
    required this.fileId,
    required this.name,
    required this.relPath,
    required this.size,
    required this.sha256,
    this.receivedBytes = 0,
    this.localPath,
    this.status = TransferStatus.queued,
    this.error,
    this.quarantined = false,
    this.quarantineReason,
  });

  final String fileId;
  final String name;
  final String relPath;
  final int size;
  final String sha256;
  int receivedBytes;
  String? localPath;
  TransferStatus status;
  String? error;

  /// Risky files (executables, scripts, macro documents) are stored in a
  /// quarantine folder and never opened or executed automatically.
  bool quarantined;
  String? quarantineReason;

  Map<String, dynamic> toJson() => {
        'fileId': fileId,
        'name': name,
        'relPath': relPath,
        'size': size,
        'sha256': sha256,
        'receivedBytes': receivedBytes,
        'localPath': localPath,
        'status': status.name,
        'error': error,
        'quarantined': quarantined,
        'quarantineReason': quarantineReason,
      };

  factory TransferFile.fromJson(Map<String, dynamic> json) => TransferFile(
        fileId: json['fileId'] as String,
        name: json['name'] as String? ?? 'file',
        relPath: json['relPath'] as String? ?? 'file',
        size: (json['size'] as num?)?.toInt() ?? 0,
        sha256: json['sha256'] as String? ?? '',
        receivedBytes: (json['receivedBytes'] as num?)?.toInt() ?? 0,
        localPath: json['localPath'] as String?,
        status: transferStatusFromString(json['status'] as String?),
        error: json['error'] as String?,
        quarantined: json['quarantined'] as bool? ?? false,
        quarantineReason: json['quarantineReason'] as String?,
      );
}

class TransferJob {
  TransferJob({
    required this.id,
    required this.peerId,
    required this.direction,
    required this.files,
    required this.createdAt,
    this.status = TransferStatus.queued,
    this.error,
    this.sas,
  });

  final String id;
  String peerId;
  final TransferDirection direction;
  final List<TransferFile> files;
  final int createdAt;
  TransferStatus status;
  String? error;
  String? sas;

  int get totalBytes => files.fold(0, (sum, f) => sum + f.size);
  int get transferredBytes => files.fold(0, (sum, f) => sum + f.receivedBytes);

  double get progress {
    final total = totalBytes;
    if (total == 0) return 0;
    return (transferredBytes / total).clamp(0.0, 1.0);
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'peerId': peerId,
        'direction': direction.name,
        'files': files.map((f) => f.toJson()).toList(),
        'createdAt': createdAt,
        'status': status.name,
        'error': error,
        'sas': sas,
      };

  factory TransferJob.fromJson(Map<String, dynamic> json) => TransferJob(
        id: json['id'] as String,
        peerId: json['peerId'] as String,
        direction: json['direction'] == 'outgoing'
            ? TransferDirection.outgoing
            : TransferDirection.incoming,
        files: (json['files'] as List<dynamic>)
            .map((f) => TransferFile.fromJson(f as Map<String, dynamic>))
            .toList(),
        createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
        status: transferStatusFromString(json['status'] as String?),
        error: json['error'] as String?,
        sas: json['sas'] as String?,
      );
}

class PairResult {
  PairResult({
    required this.contact,
    required this.sas,
    this.alreadyTrusted = false,
  });

  final Contact contact;
  final String sas;
  final bool alreadyTrusted;
}

class Settings {
  Settings({
    this.alias,
    this.port = 53317,
    this.downloadsDir,
    this.discoveryEnabled = false,
    this.maxParallelChunks = 4,
    this.stealthAlias = false,
  });

  String? alias;
  int port;
  String? downloadsDir;
  bool discoveryEnabled;
  int maxParallelChunks;
  bool stealthAlias;

  Map<String, dynamic> toJson() => {
        'alias': alias,
        'port': port,
        'downloadsDir': downloadsDir,
        'discoveryEnabled': discoveryEnabled,
        'maxParallelChunks': maxParallelChunks,
        'stealthAlias': stealthAlias,
      };

  factory Settings.fromJson(Map<String, dynamic> json) => Settings(
        alias: json['alias'] as String?,
        port: (json['port'] as num?)?.toInt() ?? 53317,
        downloadsDir: json['downloadsDir'] as String?,
        discoveryEnabled: json['discoveryEnabled'] as bool? ?? false,
        maxParallelChunks: (json['maxParallelChunks'] as num?)?.toInt() ?? 4,
        stealthAlias: json['stealthAlias'] as bool? ?? false,
      );
}

String encodeJson(Object value) =>
    const JsonEncoder.withIndent('  ').convert(value);
