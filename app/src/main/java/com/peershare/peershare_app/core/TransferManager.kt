package com.peershare.peershare_app.core

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

interface TransferHost {
    val identity: Identity
    val store: Store
    val client: PinnedHttpsClient
    val port: Int
    val chunkSize: Int
    val downloadsDir: String
    val maxParallelChunks: Int
    fun onTransferUpdate(job: TransferJob)
    fun onTransferComplete(job: TransferJob)
}

class TransferManager(
    private val host: TransferHost,
    private val endpointResolver: suspend (String) -> Endpoint?,
) {
    private val receivedChunks = ConcurrentHashMap<String, ConcurrentHashMap<String, MutableSet<Int>>>()
    private val dirtyIds = ConcurrentHashMap.newKeySet<String>()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var flushJob: Job? = null
    @Volatile private var initialized = false

    private val incomingRoot: File get() = File(host.store.root, "incoming")
    private fun transferDir(transferId: String): File = File(incomingRoot, transferId)
    private fun chunksDir(transferId: String, fileId: String): File = File(transferDir(transferId), fileId)
    private fun chunkFile(transferId: String, fileId: String, index: Int): File =
        File(chunksDir(transferId, fileId), "${index.toString().padStart(8, '0')}.chunk")

    private fun partFile(transferId: String, fileId: String): File =
        File(transferDir(transferId), "$fileId.part")

    fun initialize() {
        if (initialized) return
        initialized = true
        for (job in host.store.transfers()) {
            if (job.direction != TransferDirection.INCOMING) continue
            val perFile = ConcurrentHashMap<String, MutableSet<Int>>()
            for (file in job.files) {
                perFile[file.fileId] = scanChunks(job.id, file.fileId)
            }
            receivedChunks[job.id] = perFile
            if (job.status == TransferStatus.TRANSFERRING) {
                host.store.saveTransfer(job.copy(status = TransferStatus.PAUSED))
            }
        }
        flushJob = scope.launch {
            while (isActive) {
                delay(1_000L)
                flushDirty()
            }
        }
    }

    fun dispose() {
        flushJob?.cancel()
        flushDirty()
        scope.cancel()
    }

    private fun scanChunks(transferId: String, fileId: String): MutableSet<Int> {
        val dir = chunksDir(transferId, fileId)
        val result = ConcurrentHashMap.newKeySet<Int>()
        val files = dir.listFiles() ?: return result
        for (f in files) {
            if (!f.isFile || !f.name.endsWith(".chunk")) continue
            val idx = f.name.removeSuffix(".chunk").toIntOrNull()
            if (idx != null && idx >= 0) result.add(idx)
        }
        return result
    }

    // ----------------------------------------------------------------- inbound

    suspend fun prepareIncoming(peerId: String, body: JSONObject): JSONObject = withContext(Dispatchers.IO) {
        val transferId = body.optString("transferId", "")
        val filesArr = body.optJSONArray("files")
        if (!validId(transferId) || filesArr == null || filesArr.length() == 0 || filesArr.length() > 1000) {
            return@withContext JSONObject().put("error", "invalid_prepare")
        }

        var existing = host.store.transfer(transferId)
        if (existing != null && existing.peerId != peerId) {
            return@withContext JSONObject().put("error", "transfer_conflict")
        }
        if (existing != null && existing.status == TransferStatus.COMPLETED) {
            return@withContext JSONObject().apply {
                put("ok", true)
                put("completed", true)
                put("chunkSize", host.chunkSize)
                put("received", JSONObject())
            }
        }

        if (existing == null) {
            val fileList = mutableListOf<TransferFile>()
            for (i in 0 until filesArr.length()) {
                val raw = filesArr.optJSONObject(i) ?: return@withContext JSONObject().put("error", "invalid_file")
                val fileId = raw.optString("fileId", "")
                val size = raw.optLong("size", -1L)
                val sha = raw.optString("sha256", "")
                val name = raw.optString("name", "file")
                val relPath = raw.optString("relPath", name)
                if (!validId(fileId) || size < 0L || !validSha(sha)) {
                    return@withContext JSONObject().put("error", "invalid_file")
                }
                fileList.add(
                    TransferFile(
                        fileId = fileId,
                        name = sanitizeFileName(name),
                        relPath = sanitizeRelativePath(relPath),
                        size = size,
                        sha256 = sha,
                        status = TransferStatus.TRANSFERRING,
                    ),
                )
            }
            transferDir(transferId).mkdirs()
            val job = TransferJob(
                id = transferId,
                peerId = peerId,
                direction = TransferDirection.INCOMING,
                files = fileList,
                createdAt = System.currentTimeMillis(),
                status = TransferStatus.TRANSFERRING,
            )
            host.store.saveTransfer(job)
            existing = job
            receivedChunks[transferId] = ConcurrentHashMap()
        } else {
            if (filesArr.length() != existing.files.size) {
                return@withContext JSONObject().put("error", "transfer_conflict")
            }
            for (i in 0 until filesArr.length()) {
                val raw = filesArr.optJSONObject(i) ?: return@withContext JSONObject().put("error", "invalid_file")
                val f = existing.files[i]
                if (raw.optString("fileId") != f.fileId ||
                    raw.optLong("size", -1L) != f.size ||
                    raw.optString("sha256") != f.sha256
                ) {
                    return@withContext JSONObject().put("error", "transfer_conflict")
                }
            }
        }

        val perFile = receivedChunks.computeIfAbsent(transferId) { ConcurrentHashMap() }
        val receivedRanges = JSONObject()
        val completed = JSONObject()
        val updatedFiles = existing.files.map { file ->
            chunksDir(transferId, file.fileId).mkdirs()
            val chunks = scanChunks(transferId, file.fileId)
            perFile[file.fileId] = chunks
            val recBytes = bytesFromChunks(chunks, file.size, host.chunkSize)
            if (file.status == TransferStatus.COMPLETED) {
                completed.put(file.fileId, true)
                receivedRanges.put(file.fileId, JSONArray())
            } else {
                receivedRanges.put(file.fileId, rangesToJson(rangesFromChunks(chunks, file.size, host.chunkSize)))
            }
            file.copy(receivedBytes = recBytes)
        }
        val updatedJob = existing.copy(
            files = updatedFiles,
            status = TransferStatus.TRANSFERRING,
            error = null,
        )
        host.store.saveTransfer(updatedJob)
        host.onTransferUpdate(updatedJob)

        JSONObject().apply {
            put("ok", true)
            put("transferId", transferId)
            put("chunkSize", host.chunkSize)
            put("received", receivedRanges)
            put("completed", completed)
        }
    }

    suspend fun receiveChunk(
        peerId: String,
        transferId: String,
        fileId: String,
        offset: Long,
        data: ByteArray,
        chunkCount: Int = 1,
    ): JSONObject = withContext(Dispatchers.IO) {
        val job = host.store.transfer(transferId)
        if (job == null || job.peerId != peerId || job.direction != TransferDirection.INCOMING) {
            return@withContext JSONObject().put("error", "unknown_transfer")
        }
        if (job.status == TransferStatus.CANCELLED) {
            return@withContext JSONObject().put("error", "cancelled")
        }
        if (!validId(fileId)) return@withContext JSONObject().put("error", "invalid_file")
        val fileIndex = job.files.indexOfFirst { it.fileId == fileId }
        if (fileIndex < 0) return@withContext JSONObject().put("error", "unknown_file")
        val file = job.files[fileIndex]
        if (chunkCount !in 1..64) return@withContext JSONObject().put("error", "invalid_chunk_count")
        val cs = host.chunkSize.toLong()
        if (offset < 0L || offset % cs != 0L || offset + data.size > file.size || data.isEmpty()) {
            return@withContext JSONObject().put("error", "invalid_offset")
        }

        val firstIndex = (offset / cs).toInt()
        var expected = 0L
        for (i in 0 until chunkCount) {
            val start = (firstIndex + i).toLong() * cs
            if (start >= file.size) return@withContext JSONObject().put("error", "invalid_chunk_count")
            expected += min(cs, file.size - start)
        }
        if (expected != data.size.toLong()) {
            return@withContext JSONObject().put("error", "invalid_chunk_size")
        }

        val set = receivedChunks
            .computeIfAbsent(transferId) { ConcurrentHashMap() }
            .computeIfAbsent(fileId) { ConcurrentHashMap.newKeySet() }
        chunksDir(transferId, fileId).mkdirs()

        var cursor = 0
        for (i in 0 until chunkCount) {
            val index = firstIndex + i
            val length = min(cs, file.size - index.toLong() * cs).toInt()
            val target = chunkFile(transferId, fileId, index)
            val tmp = File("${target.absolutePath}.${randomHex(4)}.tmp")
            FileOutputStream(tmp).use { it.write(data, cursor, length) }
            if (target.exists()) target.delete()
            if (!tmp.renameTo(target)) {
                tmp.copyTo(target, overwrite = true)
                tmp.delete()
            }
            set.add(index)
            cursor += length
        }

        val newReceived = bytesFromChunks(set, file.size, host.chunkSize)
        val newFiles = job.files.toMutableList()
        newFiles[fileIndex] = file.copy(receivedBytes = newReceived)
        val updated = job.copy(files = newFiles, status = TransferStatus.TRANSFERRING)
        host.store.saveTransfer(updated)
        dirtyIds.add(transferId)
        host.onTransferUpdate(updated)

        JSONObject().apply {
            put("ok", true)
            put("received", newReceived)
            put("nextOffset", min(offset + data.size, file.size))
        }
    }

    suspend fun completeIncoming(
        peerId: String,
        transferId: String,
        fileId: String,
    ): JSONObject = withContext(Dispatchers.IO) {
        val job = host.store.transfer(transferId)
        if (job == null || job.peerId != peerId) {
            return@withContext JSONObject().put("error", "unknown_transfer")
        }
        val fileIndex = job.files.indexOfFirst { it.fileId == fileId }
        if (fileIndex < 0) return@withContext JSONObject().put("error", "unknown_file")
        val file = job.files[fileIndex]
        if (file.status == TransferStatus.COMPLETED) {
            return@withContext JSONObject()
                .put("ok", true)
                .put("path", file.localPath)
                .put("alreadyComplete", true)
        }

        val totalChunks = ceil(file.size.toDouble() / host.chunkSize.toDouble()).toInt()
        for (idx in 0 until totalChunks) {
            val chunk = chunkFile(transferId, fileId, idx)
            if (!chunk.exists() || chunk.length() != chunkLength(idx, file.size, host.chunkSize)) {
                return@withContext JSONObject().put("error", "incomplete_file")
            }
        }

        val part = partFile(transferId, fileId)
        part.parentFile?.mkdirs()
        val digest = MessageDigest.getInstance("SHA-256")
        var complete = true
        FileOutputStream(part).use { out ->
            for (idx in 0 until totalChunks) {
                val chunk = chunkFile(transferId, fileId, idx)
                if (!chunk.exists()) {
                    complete = false
                    break
                }
                val bytes = chunk.readBytes()
                if (bytes.size.toLong() != chunkLength(idx, file.size, host.chunkSize)) {
                    complete = false
                    break
                }
                out.write(bytes)
                digest.update(bytes)
                chunk.delete()
            }
        }
        if (!complete) {
            part.delete()
            return@withContext JSONObject().put("error", "incomplete_file")
        }
        val computedSha = digest.digest().toHex()
        if (!constantTimeEqualsString(computedSha, file.sha256)) {
            part.delete()
            receivedChunks[transferId]?.remove(fileId)
            val newFiles = job.files.toMutableList()
            newFiles[fileIndex] = file.copy(receivedBytes = 0L)
            host.store.saveTransfer(job.copy(files = newFiles))
            return@withContext JSONObject().put("error", "checksum_mismatch").put("reset", true)
        }

        val unsafe = riskyFileReason(part.absolutePath, name = file.name)
        val destination = if (unsafe == null) {
            uniqueDestination(file.relPath)
        } else {
            quarantineDestination(transferId, file.name)
        }
        val destFile = File(destination)
        destFile.parentFile?.mkdirs()
        if (!part.renameTo(destFile)) {
            part.copyTo(destFile, overwrite = true)
            part.delete()
        }

        val completedFile = file.copy(
            localPath = destination,
            status = TransferStatus.COMPLETED,
            receivedBytes = file.size,
            quarantined = unsafe != null,
            quarantineReason = unsafe,
        )
        val newFiles = job.files.toMutableList()
        newFiles[fileIndex] = completedFile
        val allDone = newFiles.all { it.status == TransferStatus.COMPLETED }
        val updatedJob = job.copy(
            files = newFiles,
            status = if (allDone) TransferStatus.COMPLETED else job.status,
        )
        host.store.saveTransfer(updatedJob)
        if (allDone) {
            host.onTransferComplete(updatedJob)
        }
        host.onTransferUpdate(updatedJob)

        JSONObject().apply {
            put("ok", true)
            put("path", destination)
            put("sha256", computedSha)
        }
    }

    fun transferStatus(peerId: String, transferId: String): JSONObject {
        val job = host.store.transfer(transferId)
        if (job == null || job.peerId != peerId) {
            return JSONObject().put("error", "unknown_transfer")
        }
        val perFile = receivedChunks[transferId] ?: emptyMap()
        val filesJson = JSONObject()
        for (file in job.files) {
            filesJson.put(
                file.fileId,
                JSONObject().apply {
                    put("received", rangesToJson(rangesFromChunks(perFile[file.fileId].orEmpty(), file.size, host.chunkSize)))
                    put("status", file.status.wireName)
                    if (file.localPath != null) put("localPath", file.localPath)
                },
            )
        }
        return JSONObject().apply {
            put("ok", true)
            put("status", job.status.wireName)
            put("files", filesJson)
        }
    }

    suspend fun cancelIncoming(peerId: String, transferId: String) = withContext(Dispatchers.IO) {
        val job = host.store.transfer(transferId) ?: return@withContext
        if (job.peerId != peerId) return@withContext
        val updated = job.copy(status = TransferStatus.CANCELLED)
        host.store.saveTransfer(updated)
        receivedChunks.remove(transferId)
        dirtyIds.remove(transferId)
        transferDir(transferId).deleteRecursively()
        host.onTransferUpdate(updated)
    }

    // ---------------------------------------------------------------- outbound

    suspend fun sendFiles(
        peerId: String,
        paths: List<String>,
        endpoint: Endpoint,
    ): TransferJob = withContext(Dispatchers.IO) {
        val files = paths.map { path ->
            val f = File(path)
            if (!f.exists()) throw IllegalArgumentException("File not found: $path")
            val size = f.length()
            val sha = hashFile(path)
            val clean = sanitizeFileName(f.name)
            TransferFile(
                fileId = randomHex(8),
                name = clean,
                relPath = clean,
                size = size,
                sha256 = sha,
                localPath = path,
                status = TransferStatus.QUEUED,
            )
        }
        val job = TransferJob(
            id = randomHex(8),
            peerId = peerId,
            direction = TransferDirection.OUTGOING,
            files = files,
            createdAt = System.currentTimeMillis(),
            status = TransferStatus.QUEUED,
        )
        host.store.saveTransfer(job)
        host.onTransferUpdate(job)
        scope.launch { uploadJob(job.id, endpoint) }
        job
    }

    fun resumeOutgoing() {
        scope.launch {
            for (job in host.store.transfers()) {
                if (job.direction != TransferDirection.OUTGOING) continue
                if (job.status == TransferStatus.COMPLETED || job.status == TransferStatus.CANCELLED) continue
                val endpoint = endpointResolver(job.peerId) ?: continue
                host.store.saveTransfer(job.copy(status = TransferStatus.QUEUED))
                launch { uploadJob(job.id, endpoint) }
            }
        }
    }

    private suspend fun uploadJob(jobId: String, initialEndpoint: Endpoint) {
        var endpoint = initialEndpoint
        var attempt = 0
        while (attempt < 6) {
            attempt++
            val current = host.store.transfer(jobId) ?: return
            try {
                val active = current.copy(status = TransferStatus.TRANSFERRING, error = null)
                host.store.saveTransfer(active)
                host.onTransferUpdate(active)
                uploadOnce(jobId, endpoint)
                return
            } catch (e: Exception) {
                val msg = e.message ?: "Transfer failed"
                val latest = host.store.transfer(jobId) ?: return
                if (attempt >= 6 || msg.contains("checksum", ignoreCase = true)) {
                    val failed = latest.copy(status = TransferStatus.FAILED, error = msg)
                    host.store.saveTransfer(failed)
                    host.onTransferUpdate(failed)
                    return
                }
                val paused = latest.copy(status = TransferStatus.PAUSED, error = msg)
                host.store.saveTransfer(paused)
                host.onTransferUpdate(paused)
                delay(300L * attempt)
                endpointResolver(latest.peerId)?.let { endpoint = it }
            }
        }
    }

    private suspend fun uploadOnce(jobId: String, endpoint: Endpoint) {
        var job = host.store.transfer(jobId) ?: return
        val filesJson = JSONArray().apply {
            for (f in job.files) {
                put(
                    JSONObject().apply {
                        put("fileId", f.fileId)
                        put("name", f.name)
                        put("relPath", f.relPath)
                        put("size", f.size)
                        put("sha256", f.sha256)
                    },
                )
            }
        }
        val prepare = host.client.postJson(
            host = endpoint.host,
            port = endpoint.port,
            path = "/api/v1/transfers/prepare",
            payload = JSONObject().put("transferId", job.id).put("files", filesJson),
            expectedDeviceId = job.peerId,
            signForDeviceId = host.identity.deviceId,
            timeoutSeconds = 30L,
        )
        if (!prepare.isOk) {
            throw ApiException("Receiver rejected transfer: ${prepare.json.optString("error")}", prepare.statusCode)
        }
        val response = prepare.json
        if (response.optBoolean("completed", false)) {
            val doneJob = job.copy(
                status = TransferStatus.COMPLETED,
                files = job.files.map { it.copy(status = TransferStatus.COMPLETED, receivedBytes = it.size) },
            )
            host.store.saveTransfer(doneJob)
            host.onTransferComplete(doneJob)
            host.onTransferUpdate(doneJob)
            return
        }

        val serverChunkSize = response.optInt("chunkSize", host.chunkSize)
        val receivedObj = response.optJSONObject("received") ?: JSONObject()
        val completedObj = response.optJSONObject("completed") ?: JSONObject()

        data class ChunkTask(val fileIndex: Int, val chunkIndex: Int)

        val tasks = mutableListOf<ChunkTask>()
        val updatedFiles = job.files.mapIndexed { idx, file ->
            val chunks = chunksFromJsonRanges(receivedObj.optJSONArray(file.fileId))
            val recBytes = bytesFromChunks(chunks, file.size, serverChunkSize)
            if (completedObj.optBoolean(file.fileId, false)) {
                file.copy(status = TransferStatus.COMPLETED, receivedBytes = file.size)
            } else {
                val totalChunks = ceil(file.size.toDouble() / serverChunkSize.toDouble()).toInt()
                for (c in 0 until totalChunks) {
                    if (c !in chunks) tasks.add(ChunkTask(idx, c))
                }
                file.copy(receivedBytes = recBytes)
            }
        }.toMutableList()

        job = job.copy(files = updatedFiles)
        host.store.saveTransfer(job)
        host.onTransferUpdate(job)

        val batchSize = max(1, (4 * 1024 * 1024) / serverChunkSize)
        val batches = mutableListOf<List<ChunkTask>>()
        var t = 0
        while (t < tasks.size) {
            val first = tasks[t]
            val batch = mutableListOf(first)
            var look = t + 1
            while (batch.size < batchSize && look < tasks.size) {
                val cand = tasks[look]
                if (cand.fileIndex != first.fileIndex || cand.chunkIndex != batch.last().chunkIndex + 1) break
                batch.add(cand)
                look++
            }
            batches.add(batch)
            t += batch.size
        }

        val batchCursor = AtomicInteger(0)
        val concurrency = max(1, host.maxParallelChunks)
        val progressLock = Any()

        val workers = (0 until concurrency).map {
            scope.async {
                while (true) {
                    val idx = batchCursor.getAndIncrement()
                    if (idx >= batches.size) break
                    val batch = batches[idx]
                    val fileIdx = batch.first().fileIndex
                    val file = updatedFiles[fileIdx]
                    val offset = batch.first().chunkIndex.toLong() * serverChunkSize.toLong()
                    var length = 0L
                    for (item in batch) {
                        val start = item.chunkIndex.toLong() * serverChunkSize.toLong()
                        length += min(serverChunkSize.toLong(), file.size - start)
                    }
                    if (length <= 0L) continue
                    val bytes = readFileRange(file.localPath!!, offset, length.toInt())
                    val headers = mutableMapOf("x-ps-offset" to offset.toString())
                    if (batch.size > 1) headers["x-ps-chunk-count"] = batch.size.toString()
                    val upload = host.client.request(
                        host = endpoint.host,
                        port = endpoint.port,
                        method = "PUT",
                        path = "/api/v1/transfers/${job.id}/files/${file.fileId}",
                        expectedDeviceId = job.peerId,
                        signForDeviceId = host.identity.deviceId,
                        body = bytes,
                        extraHeaders = headers,
                        signBody = false,
                        timeoutSeconds = 60L,
                    )
                    if (!upload.isOk) {
                        throw ApiException("Chunk rejected at $offset: ${upload.json.optString("error")}", upload.statusCode)
                    }
                    synchronized(progressLock) {
                        val cur = updatedFiles[fileIdx]
                        updatedFiles[fileIdx] = cur.copy(receivedBytes = min(cur.size, cur.receivedBytes + length))
                        job = job.copy(files = updatedFiles.toList(), status = TransferStatus.TRANSFERRING)
                        host.store.saveTransfer(job)
                        host.onTransferUpdate(job)
                    }
                }
            }
        }
        workers.awaitAll()

        for (i in updatedFiles.indices) {
            val file = updatedFiles[i]
            if (file.status == TransferStatus.COMPLETED) continue
            val complete = host.client.postJson(
                host = endpoint.host,
                port = endpoint.port,
                path = "/api/v1/transfers/${job.id}/files/${file.fileId}/complete",
                payload = JSONObject(),
                expectedDeviceId = job.peerId,
                signForDeviceId = host.identity.deviceId,
                timeoutSeconds = 300L,
            )
            if (!complete.isOk || complete.json.has("error")) {
                throw ApiException("Receiver failed checksum: ${complete.json.optString("error")}", complete.statusCode)
            }
            updatedFiles[i] = file.copy(status = TransferStatus.COMPLETED, receivedBytes = file.size)
            job = job.copy(files = updatedFiles.toList())
            host.onTransferUpdate(job)
        }

        val completedJob = job.copy(files = updatedFiles.toList(), status = TransferStatus.COMPLETED)
        host.store.saveTransfer(completedJob)
        host.onTransferComplete(completedJob)
        host.onTransferUpdate(completedJob)
    }

    private fun readFileRange(path: String, offset: Long, length: Int): ByteArray {
        val buf = ByteArray(length)
        RandomAccessFile(File(path), "r").use { raf ->
            raf.seek(offset)
            raf.readFully(buf)
        }
        return buf
    }

    private fun flushDirty() {
        val ids = dirtyIds.toList()
        dirtyIds.clear()
        for (id in ids) {
            host.store.transfer(id)?.let { host.store.saveTransfer(it) }
        }
    }

    private fun uniqueDestination(relPath: String): String {
        val safe = sanitizeRelativePath(relPath)
        val candidate = File(host.downloadsDir, safe).absolutePath
        return uniquePath(candidate)
    }

    private fun quarantineDestination(transferId: String, name: String): String {
        val base = File(File(host.downloadsDir, ".peershare-quarantine"), transferId)
        return uniquePath(File(base, sanitizeFileName(name)).absolutePath)
    }

    private fun uniquePath(candidate: String): String {
        val file = File(candidate)
        if (!file.exists()) return candidate
        val sep = candidate.lastIndexOf(File.separatorChar)
        val dot = candidate.lastIndexOf('.')
        val ext = if (dot > sep) candidate.substring(dot) else ""
        val stem = if (ext.isEmpty()) candidate else candidate.substring(0, dot)
        var counter = 1
        while (File("$stem ($counter)$ext").exists()) counter++
        return "$stem ($counter)$ext"
    }

    companion object {
        private val ID_RE = Regex("""^[a-f0-9]{6,64}$""")
        private val SHA_RE = Regex("""^[a-f0-9]{64}$""")

        private fun validId(value: String): Boolean = ID_RE.matches(value)
        private fun validSha(value: String): Boolean = SHA_RE.matches(value)

        private fun chunkLength(index: Int, size: Long, chunkSize: Int): Long {
            val start = index.toLong() * chunkSize.toLong()
            return min(chunkSize.toLong(), size - start)
        }

        private fun bytesFromChunks(chunks: Set<Int>, size: Long, chunkSize: Int): Long {
            var total = 0L
            for (idx in chunks) {
                val start = idx.toLong() * chunkSize.toLong()
                if (start >= size) continue
                total += min(chunkSize.toLong(), size - start)
            }
            return total
        }

        private fun rangesFromChunks(chunks: Set<Int>, size: Long, chunkSize: Int): List<Pair<Int, Int>> {
            if (chunks.isEmpty()) return emptyList()
            val sorted = chunks.filter { it.toLong() * chunkSize.toLong() < size }.sorted()
            if (sorted.isEmpty()) return emptyList()
            val ranges = mutableListOf<Pair<Int, Int>>()
            var start = sorted.first()
            var prev = start
            for (idx in sorted.drop(1)) {
                if (idx == prev + 1) {
                    prev = idx
                } else {
                    ranges.add(start to prev)
                    start = idx
                    prev = idx
                }
            }
            ranges.add(start to prev)
            return ranges
        }

        private fun rangesToJson(ranges: List<Pair<Int, Int>>): JSONArray = JSONArray().apply {
            for ((s, e) in ranges) {
                put(JSONArray().put(s).put(e))
            }
        }

        private fun chunksFromJsonRanges(arr: JSONArray?): Set<Int> {
            if (arr == null) return emptySet()
            val res = mutableSetOf<Int>()
            for (i in 0 until arr.length()) {
                val pair = arr.optJSONArray(i) ?: continue
                if (pair.length() != 2) continue
                val start = pair.optInt(0)
                val end = pair.optInt(1)
                if (end < start || end - start > 1_000_000) continue
                for (c in start..end) res.add(c)
            }
            return res
        }
    }
}
