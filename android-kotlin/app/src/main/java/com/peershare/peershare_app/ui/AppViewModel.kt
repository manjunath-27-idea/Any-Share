package com.peershare.peershare_app.ui

import android.app.Application
import android.net.Uri
import android.os.Environment
import android.provider.OpenableColumns
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.peershare.peershare_app.core.ApiException
import com.peershare.peershare_app.core.Attachment
import com.peershare.peershare_app.core.Contact
import com.peershare.peershare_app.core.DiscoveredPeer
import com.peershare.peershare_app.core.Message
import com.peershare.peershare_app.core.OtpCode
import com.peershare.peershare_app.core.PairLink
import com.peershare.peershare_app.core.PairResult
import com.peershare.peershare_app.core.PeerShare
import com.peershare.peershare_app.core.TransferFile
import com.peershare.peershare_app.core.TransferJob
import com.peershare.peershare_app.core.sanitizeFileName
import com.peershare.peershare_app.core.shortId
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream
import java.util.Locale

data class AppUiState(
    val starting: Boolean = true,
    val fatalError: String? = null,
    val running: Boolean = false,
    val alias: String = "",
    val deviceId: String = "",
    val shortDeviceId: String = "",
    val port: String = "—",
    val localAddress: String = "—",
    val downloadsDir: String = "",
    val discoveryStatus: String = "—",
    val discoveryEnabled: Boolean = false,
    val stealthAlias: Boolean = false,
    val maxParallelChunks: Int = 4,
    val isolationSuspected: Boolean = false,
    val lastNotice: String? = null,
    val pairingCode: OtpCode? = null,
    val contacts: List<Contact> = emptyList(),
    val onlineDeviceIds: Set<String> = emptySet(),
    val nearby: List<DiscoveredPeer> = emptyList(),
    val transfers: List<TransferJob> = emptyList(),
    val messagesByPeer: Map<String, List<Message>> = emptyMap(),
    val tick: Long = 0L,
) {
    val chatsWithCommands: Int get() = contacts.count { it.commandsEnabled }

    fun contact(deviceId: String): Contact? = contacts.firstOrNull { it.deviceId == deviceId }

    fun isOnline(deviceId: String): Boolean = deviceId in onlineDeviceIds

    fun messagesFor(peerId: String): List<Message> = messagesByPeer[peerId].orEmpty()

    fun transferFileFor(attachment: Attachment?): TransferFile? {
        if (attachment == null) return null
        val job = transfers.firstOrNull { it.id == attachment.transferId } ?: return null
        return job.files.firstOrNull { attachment.fileId == null || it.fileId == attachment.fileId }
    }
}

class AppViewModel(application: Application) : AndroidViewModel(application) {
    private var core: PeerShare? = null
    private val _uiState = MutableStateFlow(AppUiState())
    val uiState: StateFlow<AppUiState> = _uiState.asStateFlow()

    init {
        initialize()
    }

    private fun initialize() {
        viewModelScope.launch {
            try {
                val app = getApplication<Application>()
                val storageDir = File(app.filesDir, "peershare").apply { mkdirs() }
                val extDownloads = app.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)
                val downloadsDir = if (extDownloads != null) {
                    File(extDownloads, "Any-Share")
                } else {
                    File(storageDir, "Downloads")
                }.apply { mkdirs() }

                val instance = PeerShare.open(
                    context = app,
                    storageDir = storageDir.absolutePath,
                    downloadsDir = downloadsDir.absolutePath,
                )
                core = instance
                bindEvents(instance)
                instance.start()
                refreshSnapshot(starting = false)

                launch {
                    while (isActive) {
                        delay(2_000L)
                        refreshSnapshot()
                    }
                }
            } catch (e: Exception) {
                _uiState.update {
                    it.copy(
                        starting = false,
                        fatalError = describeError(e),
                    )
                }
            }
        }
    }

    private fun bindEvents(instance: PeerShare) {
        viewModelScope.launch {
            instance.messageEvents.collect { message ->
                _uiState.update { state ->
                    val existing = state.messagesByPeer[message.peerId].orEmpty().toMutableList()
                    val idx = existing.indexOfFirst { it.id == message.id }
                    if (idx >= 0) existing[idx] = message else existing.add(message)
                    existing.sortBy { it.createdAt }
                    state.copy(
                        messagesByPeer = state.messagesByPeer + (message.peerId to existing),
                        transfers = instance.transferJobs,
                    )
                }
            }
        }
        viewModelScope.launch {
            instance.pairedEvents.collect { result ->
                setNotice("Paired with ${result.contact.alias}. Verify code ${result.sas}.")
                loadMessages(result.contact.deviceId)
                refreshSnapshot()
            }
        }
        viewModelScope.launch {
            instance.transferEvents.collect {
                refreshSnapshot()
            }
        }
        viewModelScope.launch {
            instance.peerEvents.collect {
                refreshSnapshot()
            }
        }
        viewModelScope.launch {
            instance.peerLostEvents.collect {
                refreshSnapshot()
            }
        }
    }

    private fun refreshSnapshot(starting: Boolean? = null) {
        val c = core ?: return
        val trustedContacts = c.contacts
            .filter { it.trusted && !it.blocked }
            .sortedByDescending { it.lastSeen ?: 0L }
        val contactIds = trustedContacts.map { it.deviceId }.toSet()
        val nearbyPeers = c.peers
            .filter { it.deviceId == null || it.deviceId !in contactIds }
            .sortedBy { it.alias.lowercase(Locale.US) }
        val onlineIds = trustedContacts
            .filter { c.isOnline(it.deviceId) }
            .map { it.deviceId }
            .toSet()

        _uiState.update { state ->
            state.copy(
                starting = starting ?: state.starting,
                running = c.isRunning,
                alias = c.alias,
                deviceId = c.identity.deviceId,
                shortDeviceId = shortId(c.identity.deviceId),
                port = c.port.toString(),
                localAddress = c.primaryLocalAddress(),
                downloadsDir = c.downloadsDir,
                discoveryStatus = c.discoveryStatus,
                discoveryEnabled = c.store.settings.discoveryEnabled,
                stealthAlias = c.store.settings.stealthAlias,
                maxParallelChunks = c.maxParallelChunks,
                isolationSuspected = c.discovery.isolationSuspected,
                pairingCode = c.pairingCode,
                contacts = trustedContacts,
                onlineDeviceIds = onlineIds,
                nearby = nearbyPeers,
                transfers = c.transferJobs,
                tick = System.currentTimeMillis(),
            )
        }
    }

    fun loadMessages(peerId: String) {
        val c = core ?: return
        val sorted = c.messagesFor(peerId).sortedBy { it.createdAt }
        _uiState.update { state ->
            state.copy(messagesByPeer = state.messagesByPeer + (peerId to sorted))
        }
    }

    fun qrPayload(): String = core?.buildQrPayload().orEmpty()

    fun refreshPairingCode(): OtpCode? {
        val code = core?.refreshPairingCode()
        refreshSnapshot()
        return code
    }

    suspend fun pair(
        host: String,
        port: Int,
        otp: String,
        expectedDeviceId: String? = null,
    ): PairResult {
        val c = requireCore()
        val result = c.pairWith(
            host = host.trim(),
            port = port,
            otp = otp.trim(),
            expectedDeviceId = expectedDeviceId,
        )
        loadMessages(result.contact.deviceId)
        setNotice("Paired with ${result.contact.alias}. Compare code ${result.sas}.")
        refreshSnapshot()
        return result
    }

    suspend fun pairFromLink(link: String): PairResult {
        val parsed = PairLink.tryParse(link)
            ?: throw IllegalArgumentException("That is not an Any-Share pairing link.")
        return pair(host = parsed.host, port = parsed.port, otp = parsed.otp)
    }

    fun confirmSas(deviceId: String) {
        viewModelScope.launch {
            core?.confirmSas(deviceId)
            refreshSnapshot()
        }
    }

    fun forget(deviceId: String) {
        viewModelScope.launch {
            core?.forgetPeer(deviceId)
            _uiState.update { state ->
                state.copy(messagesByPeer = state.messagesByPeer - deviceId)
            }
            refreshSnapshot()
        }
    }

    suspend fun addManualPeer(host: String, port: Int) {
        requireCore().addManualPeer(host.trim(), port)
        setNotice("Reached the device at ${host.trim()}:$port.")
        refreshSnapshot()
    }

    suspend fun sendText(peerId: String, text: String) {
        requireCore().sendText(peerId, text)
        loadMessages(peerId)
    }

    suspend fun sendUris(peerId: String, uris: List<Uri>) {
        val c = requireCore()
        val stagedPaths = withContext(Dispatchers.IO) {
            stageContentUris(uris)
        }
        if (stagedPaths.isEmpty()) return
        c.sendFiles(peerId, stagedPaths)
        loadMessages(peerId)
        refreshSnapshot()
    }

    private fun stageContentUris(uris: List<Uri>): List<String> {
        val app = getApplication<Application>()
        val resolver = app.contentResolver
        val stagingDir = File(app.cacheDir, "outgoing_staging").apply { mkdirs() }
        val paths = mutableListOf<String>()
        for (uri in uris) {
            var displayName = "file"
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIdx >= 0) {
                        cursor.getString(nameIdx)?.takeIf { it.isNotBlank() }?.let { displayName = it }
                    }
                }
            }
            val safeName = sanitizeFileName(displayName)
            val batchDir = File(stagingDir, System.nanoTime().toString()).apply { mkdirs() }
            val dest = File(batchDir, safeName)
            resolver.openInputStream(uri)?.use { input ->
                FileOutputStream(dest).use { output ->
                    input.copyTo(output, bufferSize = 64 * 1024)
                }
            } ?: continue
            paths.add(dest.absolutePath)
        }
        return paths
    }

    fun retry() {
        viewModelScope.launch {
            core?.retryNow()
            setNotice("Retrying queued messages and transfers.")
            refreshSnapshot()
        }
    }

    suspend fun setAlias(value: String) {
        requireCore().updateAlias(value)
        refreshSnapshot()
    }

    fun setDownloads(path: String) {
        viewModelScope.launch {
            core?.setDownloadsDir(path)
            setNotice("Downloads folder updated.")
            refreshSnapshot()
        }
    }

    fun setDiscoveryEnabled(enabled: Boolean) {
        viewModelScope.launch {
            core?.setDiscoveryEnabled(enabled)
            if (enabled) {
                setNotice("LAN discovery enabled. This device now sends beacons.")
            } else {
                setNotice("LAN discovery disabled. Use a code, QR or address to connect.")
            }
            refreshSnapshot()
        }
    }

    fun setStealthAlias(value: Boolean) {
        viewModelScope.launch {
            core?.setStealthAlias(value)
            refreshSnapshot()
        }
    }

    fun setMaxParallelChunks(value: Int) {
        viewModelScope.launch {
            core?.setMaxParallelChunks(value)
            refreshSnapshot()
        }
    }

    fun setCommandsEnabled(deviceId: String, enabled: Boolean, acknowledgeRisk: Boolean) {
        viewModelScope.launch {
            try {
                core?.setCommandsEnabled(deviceId, enabled, acknowledgeRisk = acknowledgeRisk)
                setNotice(
                    if (enabled) {
                        "Command execution is now ON for this chat (sandbox only)."
                    } else {
                        "Command execution is OFF for this chat."
                    },
                )
                refreshSnapshot()
            } catch (e: Exception) {
                setNotice(describeError(e))
            }
        }
    }

    fun disableAllCommands() {
        viewModelScope.launch {
            core?.disableAllCommands()
            setNotice("Command execution disabled for every chat.")
            refreshSnapshot()
        }
    }

    fun clearNotice() {
        _uiState.update { it.copy(lastNotice = null) }
    }

    private fun setNotice(message: String) {
        _uiState.update { it.copy(lastNotice = message) }
    }

    private fun requireCore(): PeerShare =
        core ?: throw IllegalStateException("Any-Share is not initialized")

    fun describeError(error: Throwable): String = when (error) {
        is ApiException -> error.message
        else -> error.message ?: error.toString()
    }

    override fun onCleared() {
        core?.stop()
        super.onCleared()
    }
}
