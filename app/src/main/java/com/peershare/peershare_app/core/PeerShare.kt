package com.peershare.peershare_app.core

import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.net.Inet4Address
import java.net.NetworkInterface
import java.util.concurrent.ConcurrentHashMap

class PeerShare private constructor(
    override val identity: Identity,
    override val store: Store,
    override val client: PinnedHttpsClient,
    override val pairing: PairingService,
    override val chunkSize: Int,
    @Volatile override var maxParallelChunks: Int,
    @Volatile override var downloadsDir: String,
    private val autoPortFallback: Boolean,
    context: Context,
) : ApiHost, TransferHost {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val peersMap = ConcurrentHashMap<String, DiscoveredPeer>()
    private val lastKnownHost = ConcurrentHashMap<String, String>()
    private val lastKnownPort = ConcurrentHashMap<String, Int>()
    private val delivering = ConcurrentHashMap.newKeySet<String>()
    private val executingCommands = ConcurrentHashMap.newKeySet<String>()
    private val lastCommandAt = ConcurrentHashMap<String, Long>()
    private val lastSync = ConcurrentHashMap<String, Long>()
    private val lastReachable = ConcurrentHashMap<String, Long>()

    @Volatile private var lastHlc: Hlc? = null
    @Volatile private var running = false
    @Volatile private var retrying = false
    @Volatile private var currentDiscoveryStatus = "starting"
    private var retryJob: Job? = null

    private val _messageEvents = MutableSharedFlow<Message>(extraBufferCapacity = 64)
    private val _pairedEvents = MutableSharedFlow<PairResult>(extraBufferCapacity = 16)
    private val _transferEvents = MutableSharedFlow<TransferJob>(extraBufferCapacity = 64)
    private val _peerEvents = MutableSharedFlow<DiscoveredPeer>(extraBufferCapacity = 32)
    private val _peerLostEvents = MutableSharedFlow<String>(extraBufferCapacity = 32)

    val messageEvents: SharedFlow<Message> = _messageEvents.asSharedFlow()
    val pairedEvents: SharedFlow<PairResult> = _pairedEvents.asSharedFlow()
    val transferEvents: SharedFlow<TransferJob> = _transferEvents.asSharedFlow()
    val peerEvents: SharedFlow<DiscoveredPeer> = _peerEvents.asSharedFlow()
    val peerLostEvents: SharedFlow<String> = _peerLostEvents.asSharedFlow()

    val discovery: DiscoveryService = DiscoveryService(
        context = context,
        identity = identity,
        store = store,
        port = store.settings.port,
        initialEnabled = store.settings.discoveryEnabled,
        stealthAlias = store.settings.stealthAlias,
        onPeer = { handlePeerSeen(it) },
        onPeerLost = { handlePeerLost(it) },
        onStatus = { currentDiscoveryStatus = it },
    )

    val transfers: TransferManager = TransferManager(this, endpointResolver = { resolveEndpoint(it) })
    val server: ApiServer = ApiServer(this, chunkSize = chunkSize)

    override val alias: String get() = identity.alias
    override val port: Int get() = if (server.isRunning) server.port else store.settings.port
    val discoveryStatus: String get() = currentDiscoveryStatus
    val isRunning: Boolean get() = running
    val contacts: List<Contact> get() = store.contacts()
    val peers: List<DiscoveredPeer> get() = discovery.peers()
    val transferJobs: List<TransferJob> get() = store.transfers()
    fun messagesFor(peerId: String): List<Message> = store.messagesFor(peerId)

    val pairingCode: OtpCode get() = pairing.code
    fun refreshPairingCode(): OtpCode = pairing.refresh()

    suspend fun start() = withContext(Dispatchers.IO) {
        if (running) return@withContext
        for (c in store.contacts()) {
            for (m in store.messagesFor(c.deviceId)) {
                val h = Hlc.tryParse(m.hlc)
                if (h != null && (lastHlc == null || h > lastHlc!!)) {
                    lastHlc = h
                }
            }
        }
        server.start(preferredPort = store.settings.port, autoPortFallback = autoPortFallback)
        store.settings = store.settings.copy(port = server.port)
        discovery.port = server.port
        store.saveSettings()
        transfers.initialize()
        discovery.start()
        currentDiscoveryStatus = discovery.status
        running = true
        retryJob = scope.launch {
            while (isActive) {
                delay(8_000L)
                retryPending()
            }
        }
        transfers.resumeOutgoing()
    }

    fun stop() {
        running = false
        retryJob?.cancel()
        discovery.stop()
        transfers.dispose()
        server.stop()
        client.close()
        scope.cancel()
    }

    private fun handlePeerSeen(peer: DiscoveredPeer) {
        peersMap[peer.key] = peer
        val devId = peer.deviceId
        if (devId != null) {
            lastKnownHost[devId] = peer.host
            lastKnownPort[devId] = peer.port
            val contact = store.contact(devId)
            if (contact != null) {
                store.saveContact(contact.copy(lastSeen = System.currentTimeMillis()))
                scope.launch { onPeerOnline(devId) }
            }
        }
        _peerEvents.tryEmit(peer)
    }

    private fun handlePeerLost(key: String) {
        peersMap.remove(key)
        _peerLostEvents.tryEmit(key)
    }

    fun isOnline(deviceId: String): Boolean {
        val now = System.currentTimeMillis()
        if (now - (lastReachable[deviceId] ?: 0L) < 15_000L) return true
        return peersMap.values.any { it.deviceId == deviceId && now - it.lastSeen < 12_000L }
    }

    private fun touch(deviceId: String) {
        lastReachable[deviceId] = System.currentTimeMillis()
    }

    fun resolveEndpoint(peerId: String): Endpoint? {
        val now = System.currentTimeMillis()
        for (peer in peersMap.values) {
            if (peer.deviceId == peerId && now - peer.lastSeen < 15_000L) {
                return Endpoint(peer.host, peer.port)
            }
        }
        val contact = store.contact(peerId)
        val host = lastKnownHost[peerId] ?: contact?.lastHost
        val port = lastKnownPort[peerId] ?: contact?.lastPort
        return if (host != null && port != null) Endpoint(host, port) else null
    }

    private suspend fun onPeerOnline(peerId: String) {
        touch(peerId)
        flushQueued(peerId)
        val now = System.currentTimeMillis()
        if (now - (lastSync[peerId] ?: 0L) < 5_000L) return
        lastSync[peerId] = now
        syncFrom(peerId)
    }

    suspend fun retryNow() = retryPending()

    private suspend fun retryPending() {
        if (!running || retrying) return
        retrying = true
        try {
            for (contact in store.contacts().filter { it.trusted && !it.blocked }) {
                resolveEndpoint(contact.deviceId) ?: continue
                flushQueued(contact.deviceId)
                val now = System.currentTimeMillis()
                if (now - (lastSync[contact.deviceId] ?: 0L) < 15_000L) continue
                lastSync[contact.deviceId] = now
                syncFrom(contact.deviceId)
            }
        } finally {
            retrying = false
        }
    }

    suspend fun addManualPeer(host: String, port: Int) {
        val response = client.request(
            host = host,
            port = port,
            method = "GET",
            path = "/api/v1/hello",
            expectedDeviceId = null,
            timeoutSeconds = 6L,
        )
        if (!response.isOk) {
            throw ApiException("Peer did not answer", response.statusCode)
        }
        val observed = response.deviceId
        if (observed.isEmpty()) throw ApiException("Peer identity could not be verified")
        val contact = store.contact(observed)
        if (contact != null) {
            store.saveContact(
                contact.copy(
                    lastSeen = System.currentTimeMillis(),
                    lastHost = host,
                    lastPort = port,
                ),
            )
            lastKnownHost[observed] = host
            lastKnownPort[observed] = port
            touch(observed)
        }
        discovery.rememberManual(
            host = host,
            port = port,
            alias = contact?.alias ?: "Device ${shortId(observed)}",
            deviceId = observed,
            trusted = contact != null && contact.trusted,
        )
    }

    // ----------------------------------------------------------------- pairing

    suspend fun pairWith(
        host: String,
        port: Int,
        otp: String,
        expectedDeviceId: String? = null,
    ): PairResult {
        val hello = client.request(
            host = host,
            port = port,
            method = "GET",
            path = "/api/v1/hello",
            expectedDeviceId = null,
            timeoutSeconds = 8L,
        )
        if (!hello.isOk) throw ApiException("Peer did not answer", hello.statusCode)
        val observed = hello.deviceId
        if (observed.isEmpty()) throw ApiException("Peer identity could not be verified")
        if (expectedDeviceId != null && !constantTimeEqualsString(expectedDeviceId, observed)) {
            throw ApiException("This device is not the peer you selected")
        }

        val payload = JSONObject().apply {
            put("otp", otp.trim())
            put("deviceId", identity.deviceId)
            put("alias", alias)
            put("publicKey", identity.publicKeyPem)
            put("port", this@PeerShare.port)
        }
        val response = client.postJson(
            host = host,
            port = port,
            path = "/api/v1/pair/request",
            payload = payload,
            expectedDeviceId = observed,
            timeoutSeconds = 10L,
        )
        if (!response.isOk) {
            val error = response.json.optString("error", "pairing_failed")
            throw ApiException(pairingErrorText(error), response.statusCode)
        }
        val json = response.json
        val peerId = response.deviceId.ifEmpty { observed }
        if (!constantTimeEqualsString(peerId, observed)) {
            throw ApiException("Pairing response came from a different certificate")
        }
        if (!constantTimeEqualsString(json.optString("deviceId", ""), peerId)) {
            throw ApiException("Pairing response device id mismatch")
        }
        val publicKeyPem = json.optString("publicKey", "")
        val derived = X509.deviceIdFromPublicKeyPem(publicKeyPem)
        if (!constantTimeEqualsString(derived, peerId)) {
            throw ApiException("Peer public key does not match its device id")
        }
        val serverSas = json.optString("sas", "")
        val expectedSas = pairingSas(identity.deviceId, peerId)
        if (!constantTimeEqualsString(serverSas, expectedSas)) {
            throw ApiException("Short authentication code mismatch")
        }
        val peerAlias = json.optString("alias", "PeerShare device").ifBlank { "PeerShare device" }
        val existing = store.contact(peerId)
        val now = System.currentTimeMillis()
        val contact = (existing ?: Contact(
            deviceId = peerId,
            alias = peerAlias,
            publicKeyPem = publicKeyPem,
            addedAt = now,
        )).copy(
            alias = peerAlias,
            trusted = true,
            blocked = false,
            lastSeen = now,
            lastHost = host,
            lastPort = port,
        )
        store.saveContact(contact)
        lastKnownHost[peerId] = host
        lastKnownPort[peerId] = port
        touch(peerId)
        discovery.rememberManual(
            host = host,
            port = port,
            alias = peerAlias,
            deviceId = peerId,
            trusted = true,
        )
        return PairResult(contact = contact, sas = expectedSas, alreadyTrusted = existing?.trusted == true)
    }

    override fun onPeerPaired(contact: Contact, sas: String) {
        touch(contact.deviceId)
        _pairedEvents.tryEmit(PairResult(contact = contact, sas = sas))
    }

    private fun pairingErrorText(error: String): String = when (error) {
        "locked" -> "Too many wrong codes. Pairing is temporarily locked."
        "invalid_otp" -> "That pairing code is not correct."
        "expired" -> "That pairing code expired. Ask the other device for a new one."
        "rate_limited" -> "Too many pairing attempts. Wait a minute and retry."
        "key_mismatch", "invalid_key" -> "The peer sent an invalid identity key."
        "self_pair" -> "A device cannot pair with itself."
        else -> "Pairing failed: $error"
    }

    suspend fun forgetPeer(deviceId: String, deleteHistory: Boolean = true) = withContext(Dispatchers.IO) {
        store.removeContact(deviceId)
        peersMap.remove(deviceId)
        lastKnownHost.remove(deviceId)
        lastKnownPort.remove(deviceId)
        lastCommandAt.remove(deviceId)
        File(File(store.root, "commands"), deviceId).deleteRecursively()
        if (deleteHistory) store.deleteMessages(deviceId)
    }

    suspend fun setCommandsEnabled(
        deviceId: String,
        enabled: Boolean,
        acknowledgeRisk: Boolean = false,
    ) = withContext(Dispatchers.IO) {
        val contact = store.contact(deviceId) ?: throw ApiException("Unknown contact")
        if (!contact.trusted || contact.blocked) {
            throw ApiException("Only a trusted, unblocked contact can run commands")
        }
        if (enabled && !acknowledgeRisk) {
            throw ApiException("Command execution needs explicit confirmation")
        }
        val updated = contact.copy(
            commandsEnabled = enabled,
            commandsEnabledAt = if (enabled) System.currentTimeMillis() else null,
            commandsIsolated = if (enabled) false else contact.commandsIsolated,
            commandsIsolationReason = if (enabled) null else contact.commandsIsolationReason,
        )
        store.saveContact(updated)
    }

    suspend fun disableAllCommands() = withContext(Dispatchers.IO) {
        for (c in store.contacts()) {
            if (!c.commandsEnabled && !c.commandsIsolated) continue
            store.saveContact(c.copy(commandsEnabled = false, commandsEnabledAt = null))
        }
        lastCommandAt.clear()
    }

    suspend fun confirmSas(deviceId: String) = withContext(Dispatchers.IO) {
        val contact = store.contact(deviceId) ?: return@withContext
        store.saveContact(contact.copy(sasConfirmed = true))
    }

    fun buildQrPayload(): String {
        val host = primaryLocalAddress()
        return buildPairingUri(host = host, port = port, otp = pairingCode.code, alias = alias)
    }

    fun primaryLocalAddress(): String = primaryIPv4Address() ?: "127.0.0.1"

    // ---------------------------------------------------------------- messages

    suspend fun sendText(peerId: String, text: String): Message = withContext(Dispatchers.IO) {
        val trimmed = text.trimEnd()
        require(trimmed.isNotEmpty()) { "Message is empty" }
        require(trimmed.length <= 64 * 1024) { "Message is too large" }
        val message = Message(
            id = randomHex(12),
            peerId = peerId,
            direction = TransferDirection.OUTGOING,
            kind = MessageKind.TEXT,
            text = trimmed,
            hlc = nextHlc().encode(),
            createdAt = System.currentTimeMillis(),
            status = MessageStatus.QUEUED,
        )
        store.addMessage(message)
        _messageEvents.tryEmit(message)
        scope.launch { deliver(message) }
        message
    }

    suspend fun sendFiles(peerId: String, paths: List<String>, kind: MessageKind = MessageKind.FILE): TransferJob {
        val endpoint = resolveEndpoint(peerId)
            ?: throw ApiException("Peer is offline; no known address")
        val job = transfers.sendFiles(peerId = peerId, paths = paths, endpoint = endpoint)
        val first = job.files.first()
        val message = Message(
            id = randomHex(12),
            peerId = peerId,
            direction = TransferDirection.OUTGOING,
            kind = kind,
            text = "",
            hlc = nextHlc().encode(),
            createdAt = System.currentTimeMillis(),
            status = MessageStatus.QUEUED,
            attachment = Attachment(
                transferId = job.id,
                fileId = first.fileId,
                fileName = first.name,
                size = first.size,
                sha256 = first.sha256,
                localPath = first.localPath,
            ),
        )
        store.addMessage(message)
        _messageEvents.tryEmit(message)
        scope.launch { deliver(message) }
        return job
    }

    @Synchronized
    private fun nextHlc(): Hlc {
        val next = Hlc.next(lastHlc, identity.deviceId)
        lastHlc = next
        return next
    }

    private suspend fun deliver(message: Message) {
        if (!delivering.add(message.id)) return
        try {
            val endpoint = resolveEndpoint(message.peerId) ?: return
            val wire = message.copy(
                peerId = identity.deviceId,
                direction = TransferDirection.INCOMING,
                status = MessageStatus.DELIVERED,
            )
            val response = client.postJson(
                host = endpoint.host,
                port = endpoint.port,
                path = "/api/v1/messages",
                payload = JSONObject().put("message", wire.toJson()),
                expectedDeviceId = message.peerId,
                signForDeviceId = identity.deviceId,
            )
            if (response.isOk) {
                touch(message.peerId)
                val sent = message.copy(status = MessageStatus.SENT)
                store.updateMessage(sent)
                _messageEvents.tryEmit(sent)
            }
        } catch (_: Exception) {
        } finally {
            delivering.remove(message.id)
        }
    }

    private suspend fun flushQueued(peerId: String) {
        val queued = store.messagesFor(peerId).filter {
            it.isOutgoing && (it.status == MessageStatus.QUEUED || it.status == MessageStatus.FAILED)
        }
        for (m in queued) deliver(m)
    }

    private suspend fun syncFrom(peerId: String) {
        val endpoint = resolveEndpoint(peerId) ?: return
        try {
            val response = client.postJson(
                host = endpoint.host,
                port = endpoint.port,
                path = "/api/v1/sync",
                payload = JSONObject().put("since", store.syncCursor(peerId) ?: ""),
                expectedDeviceId = peerId,
                signForDeviceId = identity.deviceId,
            )
            if (!response.isOk) return
            touch(peerId)
            val list = response.json.optJSONArray("messages") ?: return
            var newest: String? = null
            for (i in 0 until list.length()) {
                val raw = list.optJSONObject(i) ?: continue
                val rawMessage = Message.fromJson(raw)
                val message = rawMessage.copy(
                    peerId = peerId,
                    direction = if (rawMessage.isOutgoing) TransferDirection.INCOMING else TransferDirection.OUTGOING,
                    status = if (rawMessage.isOutgoing) MessageStatus.DELIVERED else MessageStatus.SENT,
                )
                if (store.messageById(message.id) != null) continue
                store.addMessage(message)
                _messageEvents.tryEmit(message)
                val h = Hlc.tryParse(message.hlc)
                if (h != null && (newest == null || h > Hlc.parse(newest))) {
                    newest = message.hlc
                }
            }
            if (newest != null) store.setSyncCursor(peerId, newest)
        } catch (_: Exception) {
        }
    }

    override suspend fun onIncomingMessage(message: Message) {
        if (store.messageById(message.id) != null) return
        touch(message.peerId)
        val incoming = message.copy(
            direction = TransferDirection.INCOMING,
            status = MessageStatus.DELIVERED,
        )
        store.addMessage(incoming)
        _messageEvents.tryEmit(incoming)
        maybeHandleCommand(incoming)
    }

    private suspend fun maybeHandleCommand(message: Message) {
        val text = message.text.trim()
        if (!text.startsWith("/run ")) return
        val contact = store.contact(message.peerId) ?: return
        if (!contact.trusted || contact.blocked) return
        val command = text.removePrefix("/run ").trim()
        if (contact.commandsIsolated) {
            replyToCommand(
                message.peerId,
                "Commands are blocked in this chat after a sandbox violation. Re-enable them deliberately on the executing device.",
            )
            return
        }
        if (!contact.commandsEnabled) {
            replyToCommand(
                message.peerId,
                "Command execution is OFF for this chat. It must be enabled on the device that would run the command.",
            )
            return
        }
        val now = System.currentTimeMillis()
        if (now - (lastCommandAt[message.peerId] ?: 0L) < 1_500L) {
            replyToCommand(message.peerId, "Rate limited: wait a moment.")
            return
        }
        lastCommandAt[message.peerId] = now
        if (command.isEmpty()) {
            replyToCommand(message.peerId, "Usage: /run <command>")
            return
        }
        if (!executingCommands.add(message.id)) return
        try {
            val sandbox = CommandSandbox(
                root = File(File(store.root, "commands"), message.peerId).absolutePath,
                alias = alias,
            )
            val result = sandbox.execute(command)
            val body = result.output.trim().ifEmpty { "(no output)" }
            replyToCommand(message.peerId, "Command: /run $command\nExit: ${result.exitCode}\n$body")
        } catch (v: CommandViolation) {
            store.saveContact(
                contact.copy(
                    commandsEnabled = false,
                    commandsEnabledAt = null,
                    commandsIsolated = true,
                    commandsIsolationReason = v.reason,
                ),
            )
            replyToCommand(
                message.peerId,
                "Command blocked and this chat isolated: ${v.reason}. The device owner must review and re-enable command execution.",
            )
        } catch (e: Exception) {
            replyToCommand(message.peerId, "Command failed: ${e.message}")
        } finally {
            executingCommands.remove(message.id)
        }
    }

    private suspend fun replyToCommand(peerId: String, text: String) {
        try {
            sendText(peerId, text)
        } catch (_: Exception) {
        }
    }

    override suspend fun messagesSince(peerId: String, sinceHlc: String?): List<Message> {
        val since = sinceHlc?.takeIf { it.isNotEmpty() }?.let { Hlc.tryParse(it) }
        val list = store.messagesFor(peerId).filter {
            since == null || (Hlc.tryParse(it.hlc)?.let { h -> h > since } ?: true)
        }
        return if (list.size > 500) list.takeLast(500) else list
    }

    // --------------------------------------------------------------- transfers

    override suspend fun prepareIncoming(peerId: String, body: JSONObject): JSONObject =
        transfers.prepareIncoming(peerId, body)

    override suspend fun receiveChunk(
        peerId: String,
        transferId: String,
        fileId: String,
        offset: Long,
        data: ByteArray,
        chunkCount: Int,
    ): JSONObject = transfers.receiveChunk(peerId, transferId, fileId, offset, data, chunkCount)

    override suspend fun completeIncoming(peerId: String, transferId: String, fileId: String): JSONObject =
        transfers.completeIncoming(peerId, transferId, fileId)

    override fun transferStatus(peerId: String, transferId: String): JSONObject =
        transfers.transferStatus(peerId, transferId)

    override suspend fun cancelIncoming(peerId: String, transferId: String) =
        transfers.cancelIncoming(peerId, transferId)

    override fun onTransferUpdate(job: TransferJob) {
        _transferEvents.tryEmit(job)
    }

    override fun onTransferComplete(job: TransferJob) {
        for (message in store.messagesFor(job.peerId)) {
            if (message.attachment?.transferId != job.id) continue
            val first = job.files.firstOrNull() ?: continue
            val updated = message.copy(attachment = message.attachment.copy(localPath = first.localPath))
            store.updateMessage(updated)
            _messageEvents.tryEmit(updated)
        }
    }

    // ---------------------------------------------------------------- settings

    suspend fun updateAlias(newAlias: String) = withContext(Dispatchers.IO) {
        identity.setAlias(store.root, newAlias)
        store.settings = store.settings.copy(alias = identity.alias)
        store.saveSettings()
    }

    suspend fun setDownloadsDir(path: String) = withContext(Dispatchers.IO) {
        File(path).mkdirs()
        downloadsDir = path
        store.settings = store.settings.copy(downloadsDir = path)
        store.saveSettings()
    }

    suspend fun setDiscoveryEnabled(enabled: Boolean) = withContext(Dispatchers.IO) {
        store.settings = store.settings.copy(discoveryEnabled = enabled)
        discovery.setEnabled(enabled)
        currentDiscoveryStatus = discovery.status
        store.saveSettings()
    }

    suspend fun setStealthAlias(value: Boolean) = withContext(Dispatchers.IO) {
        store.settings = store.settings.copy(stealthAlias = value)
        discovery.stealthAlias = value
        store.saveSettings()
    }

    suspend fun setMaxParallelChunks(value: Int) = withContext(Dispatchers.IO) {
        maxParallelChunks = value.coerceIn(1, 16)
        store.settings = store.settings.copy(maxParallelChunks = maxParallelChunks)
        store.saveSettings()
    }

    companion object {
        suspend fun open(
            context: Context,
            storageDir: String,
            downloadsDir: String? = null,
            port: Int? = null,
            autoPortFallback: Boolean = true,
            chunkSize: Int = 1024 * 1024,
        ): PeerShare = withContext(Dispatchers.IO) {
            val store = Store.open(storageDir)
            if (port != null) {
                store.settings = store.settings.copy(port = port)
            }
            val identity = Identity.loadOrCreate(storageDir, alias = store.settings.alias)
            val resolvedDownloads = downloadsDir
                ?: store.settings.downloadsDir
                ?: File(storageDir, "Downloads").absolutePath
            File(resolvedDownloads).mkdirs()
            PeerShare(
                identity = identity,
                store = store,
                client = PinnedHttpsClient(identity),
                pairing = PairingService(),
                chunkSize = chunkSize,
                maxParallelChunks = store.settings.maxParallelChunks,
                downloadsDir = resolvedDownloads,
                autoPortFallback = autoPortFallback,
                context = context.applicationContext,
            )
        }
    }
}

fun primaryIPv4Address(): String? {
    return try {
        val interfaces = NetworkInterface.getNetworkInterfaces() ?: return null
        while (interfaces.hasMoreElements()) {
            val iface = interfaces.nextElement()
            if (!iface.isUp || iface.isLoopback) continue
            val addrs = iface.inetAddresses
            while (addrs.hasMoreElements()) {
                val addr = addrs.nextElement()
                if (addr is Inet4Address && !addr.isLoopbackAddress) {
                    val host = addr.hostAddress ?: continue
                    if (host.startsWith("169.254.")) continue
                    return host
                }
            }
        }
        null
    } catch (_: Exception) {
        null
    }
}
