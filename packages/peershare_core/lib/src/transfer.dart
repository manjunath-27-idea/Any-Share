import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'identity.dart';
import 'file_safety.dart';
import 'models.dart';
import 'store.dart';
import 'transport.dart';
import 'util.dart';

typedef Endpoint = ({String host, int port});
typedef EndpointResolver = Future<Endpoint?> Function(String peerId);

abstract class TransferHost {
  Identity get identity;
  Store get store;
  PinnedHttpsClient get client;
  int get port;
  int get chunkSize;
  String get downloadsDir;
  int get maxParallelChunks;
  void onTransferUpdate(TransferJob job);
  void onTransferComplete(TransferJob job);
}

/// Chunked, resumable file transfer.
///
/// Each 1 MiB chunk is staged as its own file inside the incoming transfer
/// directory. That makes resume trivial and crash-safe on every platform
/// (Dart has no portable "open existing file for positional writing" mode),
/// and assembly into the final `.part` file is sequential and constant-memory.
/// The receiver only atomically renames a file after the whole-file SHA-256
/// matches, so a partial or corrupted file can never appear in Downloads.
class TransferManager {
  TransferManager(this.host, {this.endpointResolver});

  final TransferHost host;
  final EndpointResolver? endpointResolver;

  final Map<String, Map<String, Set<int>>> _received = {};
  final Map<String, RandomAccessFile> _readHandles = {};
  final Set<String> _dirty = {};
  Timer? _flushTimer;
  bool _initialized = false;

  String get _incomingRoot =>
      '${host.store.root}${Platform.pathSeparator}incoming';

  String _transferDir(String transferId) =>
      '$_incomingRoot${Platform.pathSeparator}$transferId';

  String _chunksDir(String transferId, String fileId) =>
      '${_transferDir(transferId)}${Platform.pathSeparator}$fileId';

  String _chunkPath(String transferId, String fileId, int index) =>
      '${_chunksDir(transferId, fileId)}${Platform.pathSeparator}${index.toString().padLeft(8, '0')}.chunk';

  String _partPath(String transferId, String fileId) =>
      '${_transferDir(transferId)}${Platform.pathSeparator}$fileId.part';

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    for (final job in host.store.transfers) {
      if (job.direction != TransferDirection.incoming) continue;
      final perFile = <String, Set<int>>{};
      for (final file in job.files) {
        perFile[file.fileId] = await _scanChunks(job.id, file.fileId);
      }
      _received[job.id] = perFile;
      if (job.status == TransferStatus.transferring) {
        job.status = TransferStatus.paused;
        await host.store.saveTransfer(job);
      }
    }
    _flushTimer =
        Timer.periodic(const Duration(seconds: 1), (_) => _flushDirty());
  }

  Future<void> dispose() async {
    _flushTimer?.cancel();
    for (final handle in _readHandles.values) {
      try {
        await handle.close();
      } catch (_) {}
    }
    _readHandles.clear();
    await _flushDirty();
  }

  Future<Set<int>> _scanChunks(String transferId, String fileId) async {
    final dir = Directory(_chunksDir(transferId, fileId));
    if (!await dir.exists()) return <int>{};
    final chunks = <int>{};
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (!name.endsWith('.chunk')) continue;
      final index = int.tryParse(name.substring(0, name.length - 6));
      if (index != null && index >= 0) chunks.add(index);
    }
    return chunks;
  }

  // ----------------------------------------------------------------- inbound

  Future<Map<String, dynamic>> prepareIncoming(
      String peerId, Map<String, dynamic> body) async {
    final transferId = body['transferId'] as String? ?? '';
    final files = body['files'];
    if (!_validId(transferId) ||
        files is! List ||
        files.isEmpty ||
        files.length > 1000) {
      return {'error': 'invalid_prepare'};
    }

    var existing = host.store.transfer(transferId);
    if (existing != null && existing.peerId != peerId) {
      return {'error': 'transfer_conflict'};
    }
    if (existing != null && existing.status == TransferStatus.completed) {
      return {
        'ok': true,
        'completed': true,
        'chunkSize': host.chunkSize,
        'received': const {},
      };
    }

    if (existing == null) {
      final job = TransferJob(
        id: transferId,
        peerId: peerId,
        direction: TransferDirection.incoming,
        files: [],
        createdAt: DateTime.now().millisecondsSinceEpoch,
        status: TransferStatus.transferring,
      );
      for (final raw in files) {
        if (raw is! Map) return {'error': 'invalid_file'};
        final fileId = raw['fileId'] as String? ?? '';
        final size = (raw['size'] as num?)?.toInt() ?? -1;
        final sha = raw['sha256'] as String? ?? '';
        final name = raw['name'] as String? ?? 'file';
        final relPath = raw['relPath'] as String? ?? name;
        if (!_validId(fileId) || size < 0 || !_validSha(sha)) {
          return {'error': 'invalid_file'};
        }
        job.files.add(TransferFile(
          fileId: fileId,
          name: sanitizeFileName(name),
          relPath: sanitizeRelativePath(relPath),
          size: size,
          sha256: sha,
          status: TransferStatus.transferring,
        ));
      }
      await Directory(_transferDir(transferId)).create(recursive: true);
      await host.store.saveTransfer(job);
      existing = job;
      _received[transferId] = <String, Set<int>>{};
    } else {
      if (files.length != existing.files.length)
        return {'error': 'transfer_conflict'};
      for (var i = 0; i < files.length; i++) {
        final raw = files[i];
        if (raw is! Map) return {'error': 'invalid_file'};
        final file = existing.files[i];
        if (raw['fileId'] != file.fileId ||
            (raw['size'] as num?)?.toInt() != file.size ||
            raw['sha256'] != file.sha256) {
          return {'error': 'transfer_conflict'};
        }
      }
    }

    final perFile =
        _received.putIfAbsent(transferId, () => <String, Set<int>>{});
    final receivedRanges = <String, dynamic>{};
    final completed = <String, bool>{};
    for (final file in existing.files) {
      await Directory(_chunksDir(transferId, file.fileId))
          .create(recursive: true);
      final chunks = await _scanChunks(transferId, file.fileId);
      perFile[file.fileId] = chunks;
      file.receivedBytes = _bytesFromChunks(chunks, file.size, host.chunkSize);
      if (file.status == TransferStatus.completed) {
        completed[file.fileId] = true;
        receivedRanges[file.fileId] = const [];
      } else {
        receivedRanges[file.fileId] =
            rangesFromChunks(chunks, file.size, host.chunkSize);
      }
    }
    existing.status = TransferStatus.transferring;
    existing.error = null;
    await host.store.saveTransfer(existing);
    host.onTransferUpdate(existing);
    return {
      'ok': true,
      'transferId': transferId,
      'chunkSize': host.chunkSize,
      'received': receivedRanges,
      'completed': completed,
    };
  }

  Future<Map<String, dynamic>> receiveChunk(
    String peerId,
    String transferId,
    String fileId,
    int offset,
    Uint8List data, {
    int chunkCount = 1,
  }) async {
    final job = host.store.transfer(transferId);
    if (job == null ||
        job.peerId != peerId ||
        job.direction != TransferDirection.incoming) {
      return {'error': 'unknown_transfer'};
    }
    if (job.status == TransferStatus.cancelled) return {'error': 'cancelled'};
    if (!_validId(fileId)) return {'error': 'invalid_file'};
    final file = job.files.where((f) => f.fileId == fileId).firstOrNull;
    if (file == null) return {'error': 'unknown_file'};
    if (chunkCount < 1 || chunkCount > 64)
      return {'error': 'invalid_chunk_count'};
    if (offset < 0 ||
        offset % host.chunkSize != 0 ||
        offset + data.length > file.size ||
        data.isEmpty) {
      return {'error': 'invalid_offset'};
    }

    final firstIndex = offset ~/ host.chunkSize;
    var expected = 0;
    for (var i = 0; i < chunkCount; i++) {
      final start = (firstIndex + i) * host.chunkSize;
      if (start >= file.size) return {'error': 'invalid_chunk_count'};
      expected += min(host.chunkSize, file.size - start);
    }
    if (expected != data.length) return {'error': 'invalid_chunk_size'};

    final set = _received
        .putIfAbsent(transferId, () => <String, Set<int>>{})
        .putIfAbsent(fileId, () => <int>{});
    await Directory(_chunksDir(transferId, fileId)).create(recursive: true);

    var cursor = 0;
    for (var i = 0; i < chunkCount; i++) {
      final index = firstIndex + i;
      final length = min(host.chunkSize, file.size - index * host.chunkSize);
      final target = File(_chunkPath(transferId, fileId, index));
      final tmp = File('${target.path}.${randomHex(4)}.tmp');
      await tmp.writeAsBytes(
          Uint8List.sublistView(data, cursor, cursor + length),
          flush: false);
      if (await target.exists()) {
        await target.delete();
      }
      await tmp.rename(target.path);
      set.add(index);
      cursor += length;
    }

    file.receivedBytes = _bytesFromChunks(set, file.size, host.chunkSize);
    job.status = TransferStatus.transferring;
    _dirty.add(transferId);
    host.onTransferUpdate(job);
    return {
      'ok': true,
      'received': file.receivedBytes,
      'nextOffset': min(offset + data.length, file.size),
    };
  }

  Future<Map<String, dynamic>> completeIncoming(
    String peerId,
    String transferId,
    String fileId,
  ) async {
    final job = host.store.transfer(transferId);
    if (job == null || job.peerId != peerId)
      return {'error': 'unknown_transfer'};
    final file = job.files.where((f) => f.fileId == fileId).firstOrNull;
    if (file == null) return {'error': 'unknown_file'};
    if (file.status == TransferStatus.completed) {
      return {'ok': true, 'path': file.localPath, 'alreadyComplete': true};
    }

    final totalChunks = (file.size / host.chunkSize).ceil();
    // Never delete staged chunks for a transfer that is not actually complete.
    for (var index = 0; index < totalChunks; index++) {
      final chunk = File(_chunkPath(transferId, fileId, index));
      if (!await chunk.exists() ||
          await chunk.length() !=
              _chunkLength(index, file.size, host.chunkSize)) {
        return {'error': 'incomplete_file'};
      }
    }

    final part = File(_partPath(transferId, fileId));
    await part.parent.create(recursive: true);
    final output = await part.open(mode: FileMode.write);
    final digestSink = _DigestSink();
    final digestInput = crypto.sha256.startChunkedConversion(digestSink);
    var complete = true;
    try {
      for (var index = 0; index < totalChunks; index++) {
        final chunk = File(_chunkPath(transferId, fileId, index));
        if (!await chunk.exists()) {
          complete = false;
          break;
        }
        final bytes = await chunk.readAsBytes();
        if (bytes.length != _chunkLength(index, file.size, host.chunkSize)) {
          complete = false;
          break;
        }
        await output.writeFrom(bytes);
        digestInput.add(bytes);
        await chunk.delete();
      }
    } finally {
      await output.close();
    }
    if (!complete) {
      await part.delete();
      return {'error': 'incomplete_file'};
    }
    digestInput.close();
    if (!constantTimeEqualsString(digestSink.value.toString(), file.sha256)) {
      await part.delete();
      _received[transferId]?.remove(fileId);
      file.receivedBytes = 0;
      await host.store.saveTransfer(job);
      return {'error': 'checksum_mismatch', 'reset': true};
    }

    final unsafe = await riskyFileReason(part.path, name: file.name);
    final destination = unsafe == null
        ? await _uniqueDestination(file.relPath)
        : await _quarantineDestination(transferId, file.name);
    await Directory(File(destination).parent.path).create(recursive: true);
    try {
      await part.rename(destination);
    } on FileSystemException {
      await part.copy(destination);
      await part.delete();
    }
    await restrictFilePermissions(destination);
    file.localPath = destination;
    file.status = TransferStatus.completed;
    file.receivedBytes = file.size;
    file.quarantined = unsafe != null;
    file.quarantineReason = unsafe;
    await host.store.saveTransfer(job);

    if (job.files.every((f) => f.status == TransferStatus.completed)) {
      job.status = TransferStatus.completed;
      await host.store.saveTransfer(job);
      host.onTransferComplete(job);
    }
    host.onTransferUpdate(job);
    return {
      'ok': true,
      'path': destination,
      'sha256': digestSink.value.toString()
    };
  }

  Map<String, dynamic> transferStatus(String peerId, String transferId) {
    final job = host.store.transfer(transferId);
    if (job == null || job.peerId != peerId)
      return {'error': 'unknown_transfer'};
    final perFile = _received[transferId] ?? <String, Set<int>>{};
    return {
      'ok': true,
      'status': job.status.name,
      'files': {
        for (final file in job.files)
          file.fileId: {
            'received': rangesFromChunks(
                perFile[file.fileId] ?? <int>{}, file.size, host.chunkSize),
            'status': file.status.name,
            'localPath': file.localPath,
          }
      },
    };
  }

  Future<void> cancelIncoming(String peerId, String transferId) async {
    final job = host.store.transfer(transferId);
    if (job == null || job.peerId != peerId) return;
    job.status = TransferStatus.cancelled;
    await host.store.saveTransfer(job);
    _received.remove(transferId);
    _dirty.remove(transferId);
    try {
      await Directory(_transferDir(transferId)).delete(recursive: true);
    } catch (_) {}
    host.onTransferUpdate(job);
  }

  // ---------------------------------------------------------------- outbound

  Future<TransferJob> sendFiles({
    required String peerId,
    required List<String> paths,
    required Endpoint endpoint,
  }) async {
    final files = <TransferFile>[];
    for (final path in paths) {
      final file = File(path);
      if (!await file.exists())
        throw FileSystemException('File not found', path);
      final size = await file.length();
      final sha = await hashFile(path);
      files.add(TransferFile(
        fileId: randomHex(8),
        name: sanitizeFileName(file.uri.pathSegments.last),
        relPath: sanitizeFileName(file.uri.pathSegments.last),
        size: size,
        sha256: sha,
        localPath: path,
        status: TransferStatus.queued,
      ));
    }
    final job = TransferJob(
      id: randomHex(8),
      peerId: peerId,
      direction: TransferDirection.outgoing,
      files: files,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      status: TransferStatus.queued,
    );
    await host.store.saveTransfer(job);
    host.onTransferUpdate(job);
    unawaited(_uploadJob(job, endpoint));
    return job;
  }

  /// Re-drives persisted outgoing jobs (e.g. after an app restart).
  Future<void> resumeOutgoing() async {
    for (final job in host.store.transfers) {
      if (job.direction != TransferDirection.outgoing) continue;
      if (job.status == TransferStatus.completed ||
          job.status == TransferStatus.cancelled) continue;
      final endpoint = await endpointResolver?.call(job.peerId);
      if (endpoint == null) continue;
      job.status = TransferStatus.queued;
      unawaited(_uploadJob(job, endpoint));
    }
  }

  Future<void> _uploadJob(TransferJob job, Endpoint endpoint) async {
    var attempt = 0;
    while (attempt < 6) {
      attempt++;
      try {
        job.status = TransferStatus.transferring;
        job.error = null;
        await host.store.saveTransfer(job);
        host.onTransferUpdate(job);
        await _uploadOnce(job, endpoint);
        return;
      } catch (error) {
        job.error = error.toString();
        if (attempt >= 6 ||
            job.error!.contains('checksum_mismatch') ||
            job.error!.contains('checksum')) {
          job.status = TransferStatus.failed;
          await host.store.saveTransfer(job);
          host.onTransferUpdate(job);
          return;
        }
        job.status = TransferStatus.paused;
        await host.store.saveTransfer(job);
        host.onTransferUpdate(job);
        await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
        final refreshed = await endpointResolver?.call(job.peerId);
        if (refreshed != null) endpoint = refreshed;
      }
    }
  }

  Future<void> _uploadOnce(TransferJob job, Endpoint endpoint) async {
    final prepare = await host.client.postJson(
      endpoint.host,
      endpoint.port,
      '/api/v1/transfers/prepare',
      {
        'transferId': job.id,
        'files': [
          for (final file in job.files)
            {
              'fileId': file.fileId,
              'name': file.name,
              'relPath': file.relPath,
              'size': file.size,
              'sha256': file.sha256,
            }
        ],
      },
      expectedDeviceId: job.peerId,
      signForDeviceId: host.identity.deviceId,
      timeout: const Duration(seconds: 30),
    );
    if (!prepare.isOk) {
      throw ApiException('Receiver rejected transfer: ${prepare.json['error']}',
          statusCode: prepare.statusCode);
    }
    final response = prepare.json;
    if (response['completed'] == true) {
      job.status = TransferStatus.completed;
      for (final file in job.files) {
        file.status = TransferStatus.completed;
        file.receivedBytes = file.size;
      }
      await host.store.saveTransfer(job);
      host.onTransferComplete(job);
      host.onTransferUpdate(job);
      return;
    }
    final serverChunkSize =
        (response['chunkSize'] as num?)?.toInt() ?? host.chunkSize;
    final received =
        (response['received'] as Map<String, dynamic>? ?? const {});
    final completed =
        (response['completed'] as Map<String, dynamic>? ?? const {});

    final tasks = <_ChunkTask>[];
    for (var index = 0; index < job.files.length; index++) {
      final file = job.files[index];
      final ranges = (received[file.fileId] as List<dynamic>? ?? const []);
      final chunks = chunksFromRanges(ranges);
      file.receivedBytes = _bytesFromChunks(chunks, file.size, serverChunkSize);
      if (completed[file.fileId] == true) {
        file.status = TransferStatus.completed;
        file.receivedBytes = file.size;
        continue;
      }
      final totalChunks = (file.size / serverChunkSize).ceil();
      for (var chunk = 0; chunk < totalChunks; chunk++) {
        if (chunks.contains(chunk)) continue;
        tasks.add(_ChunkTask(index, chunk));
      }
    }
    host.onTransferUpdate(job);

    final jobs = <Future<void>>[];
    var cursor = 0;
    final concurrency = max(1, host.maxParallelChunks);
    // Coalesce adjacent chunks into one signed request. ECDSA sign+verify costs
    // more than the TLS body transfer for small chunks, so batching keeps the
    // logical 1 MiB resume granularity while amortising request overhead.
    final batchSize = max(1, (4 * 1024 * 1024) ~/ serverChunkSize);
    for (var worker = 0; worker < concurrency; worker++) {
      jobs.add(Future(() async {
        while (true) {
          final current = cursor++;
          if (current >= tasks.length) return;
          final task = tasks[current];
          final batch = <_ChunkTask>[task];
          var lookahead = current + 1;
          while (batch.length < batchSize && lookahead < tasks.length) {
            final candidate = tasks[lookahead];
            if (candidate.fileIndex != task.fileIndex ||
                candidate.chunkIndex != batch.last.chunkIndex + 1) {
              break;
            }
            batch.add(candidate);
            lookahead++;
          }
          cursor += batch.length - 1;

          final file = job.files[task.fileIndex];
          final offset = task.chunkIndex * serverChunkSize;
          var length = 0;
          for (final item in batch) {
            final start = item.chunkIndex * serverChunkSize;
            length += min(serverChunkSize, file.size - start);
          }
          if (length <= 0) continue;
          final bytes = await _readFileRange(file.localPath!, offset, length);
          final upload = await host.client.request(
            host: endpoint.host,
            port: endpoint.port,
            method: 'PUT',
            path: '/api/v1/transfers/${job.id}/files/${file.fileId}',
            expectedDeviceId: job.peerId,
            signForDeviceId: host.identity.deviceId,
            body: bytes,
            extraHeaders: {
              'x-ps-offset': '$offset',
              if (batch.length > 1) 'x-ps-chunk-count': '${batch.length}',
            },
            signBody: false,
            timeout: const Duration(seconds: 60),
          );
          if (!upload.isOk) {
            throw ApiException(
                'Chunk rejected at $offset: ${upload.json['error']}',
                statusCode: upload.statusCode);
          }
          file.receivedBytes = min(file.size, file.receivedBytes + length);
          job.status = TransferStatus.transferring;
          host.onTransferUpdate(job);
        }
      }));
    }
    await Future.wait(jobs);
    _closeReadHandles();

    for (final file in job.files) {
      if (file.status == TransferStatus.completed) continue;
      final complete = await host.client.postJson(
        endpoint.host,
        endpoint.port,
        '/api/v1/transfers/${job.id}/files/${file.fileId}/complete',
        const {},
        expectedDeviceId: job.peerId,
        signForDeviceId: host.identity.deviceId,
        timeout: const Duration(minutes: 5),
      );
      if (!complete.isOk || complete.json['error'] != null) {
        throw ApiException(
            'Receiver failed checksum: ${complete.json['error']}',
            statusCode: complete.statusCode);
      }
      file.status = TransferStatus.completed;
      file.receivedBytes = file.size;
      host.onTransferUpdate(job);
    }

    job.status = TransferStatus.completed;
    await host.store.saveTransfer(job);
    host.onTransferComplete(job);
    host.onTransferUpdate(job);
  }

  Future<Uint8List> _readFileRange(String path, int offset, int length) async {
    final raf = _readHandles.putIfAbsent(path, () => File(path).openSync());
    raf.setPositionSync(offset);
    return raf.readSync(length);
  }

  void _closeReadHandles() {
    for (final handle in _readHandles.values) {
      try {
        handle.closeSync();
      } catch (_) {}
    }
    _readHandles.clear();
  }

  // ----------------------------------------------------------------- helpers

  Future<void> _flushDirty() async {
    if (_dirty.isEmpty) return;
    final ids = _dirty.toList();
    _dirty.clear();
    for (final id in ids) {
      final job = host.store.transfer(id);
      if (job != null) await host.store.saveTransfer(job);
    }
  }

  Future<String> _uniqueDestination(String relPath) async {
    final safe = sanitizeRelativePath(relPath);
    final base = host.downloadsDir;
    final candidate =
        '$base${Platform.pathSeparator}${safe.replaceAll('/', Platform.pathSeparator)}';
    return _uniquePath(candidate);
  }

  Future<String> _quarantineDestination(String transferId, String name) async {
    final base =
        '${host.downloadsDir}${Platform.pathSeparator}.peershare-quarantine'
        '${Platform.pathSeparator}$transferId';
    return _uniquePath(
        '$base${Platform.pathSeparator}${sanitizeFileName(name)}');
  }

  Future<String> _uniquePath(String candidate) async {
    if (!await File(candidate).exists()) return candidate;
    final dot = candidate.lastIndexOf('.');
    final extent = dot > candidate.lastIndexOf(Platform.pathSeparator)
        ? candidate.substring(dot)
        : '';
    final stem = extent.isEmpty ? candidate : candidate.substring(0, dot);
    var counter = 1;
    while (await File('$stem ($counter)$extent').exists()) {
      counter++;
    }
    return '$stem ($counter)$extent';
  }

  static int _chunkLength(int index, int size, int chunkSize) {
    final start = index * chunkSize;
    return min(chunkSize, size - start);
  }

  static bool _validId(String value) =>
      RegExp(r'^[a-f0-9]{6,64}$').hasMatch(value);

  static bool _validSha(String value) =>
      RegExp(r'^[a-f0-9]{64}$').hasMatch(value);

  static int _bytesFromChunks(Set<int> chunks, int size, int chunkSize) {
    var total = 0;
    for (final index in chunks) {
      final start = index * chunkSize;
      if (start >= size) continue;
      total += min(chunkSize, size - start);
    }
    return total;
  }
}

class _ChunkTask {
  _ChunkTask(this.fileIndex, this.chunkIndex);

  final int fileIndex;
  final int chunkIndex;
}

Future<String> hashFile(String path) async {
  final sink = _DigestSink();
  final input = crypto.sha256.startChunkedConversion(sink);
  await for (final chunk in File(path).openRead()) {
    input.add(chunk);
  }
  input.close();
  return sink.value.toString();
}

class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? _value;

  crypto.Digest get value => _value ?? crypto.sha256.convert(const []);

  @override
  void add(crypto.Digest data) => _value = data;

  @override
  void close() {}
}

List<List<int>> rangesFromChunks(Set<int> chunks, int size, int chunkSize) {
  if (chunks.isEmpty) return const [];
  final sorted = chunks.where((i) => i * chunkSize < size).toList()..sort();
  if (sorted.isEmpty) return const [];
  final ranges = <List<int>>[];
  var start = sorted.first;
  var previous = start;
  for (final index in sorted.skip(1)) {
    if (index == previous + 1) {
      previous = index;
      continue;
    }
    ranges.add([start, previous]);
    start = index;
    previous = index;
  }
  ranges.add([start, previous]);
  return ranges;
}

Set<int> chunksFromRanges(List<dynamic> ranges) {
  final result = <int>{};
  for (final range in ranges) {
    if (range is! List || range.length != 2) continue;
    final start = (range[0] as num).toInt();
    final end = (range[1] as num).toInt();
    if (end < start || end - start > 1000000) continue;
    for (var index = start; index <= end; index++) {
      result.add(index);
    }
  }
  return result;
}
