package com.peershare.peershare_app.core

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.net.DatagramPacket
import java.net.InetAddress
import java.net.MulticastSocket
import java.nio.charset.StandardCharsets
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

fun discoveryTag(deviceId: String, bucket: Long): String =
    hmacSha256Hex(
        deviceId.toByteArray(StandardCharsets.UTF_8),
        "peershare-eid-v1|$bucket".toByteArray(StandardCharsets.UTF_8),
    ).substring(0, 24)

fun discoveryBucket(nowMs: Long = System.currentTimeMillis()): Long =
    nowMs / (10L * 60L * 1000L)

data class DiscoveryAnnouncement(
    val instanceId: String,
    val alias: String,
    val port: Int,
    val tag: String,
    val bucket: Long,
    val timestamp: Long,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("v", VERSION)
        put("i", instanceId)
        put("a", if (alias.length > 64) alias.substring(0, 64) else alias)
        put("p", port)
        put("t", tag)
        put("b", bucket)
        put("ts", timestamp)
    }

    companion object {
        const val VERSION = 1

        fun tryParse(bytes: ByteArray, length: Int): DiscoveryAnnouncement? {
            return try {
                val json = JSONObject(String(bytes, 0, length, StandardCharsets.UTF_8))
                if (json.optInt("v", -1) != VERSION) return null
                val instanceId = json.optString("i", "").takeIf { it.isNotEmpty() && it.length <= 64 } ?: return null
                val port = json.optInt("p", -1).takeIf { it in 1..65535 } ?: return null
                val tag = json.optString("t", "").takeIf { it.isNotEmpty() && it.length <= 64 } ?: return null
                if (!json.has("b")) return null
                val bucket = json.optLong("b")
                val alias = json.optString("a", "").trim().ifEmpty { "PeerShare device" }
                val ts = json.optLong("ts", System.currentTimeMillis())
                DiscoveryAnnouncement(instanceId, alias, port, tag, bucket, ts)
            } catch (_: Exception) {
                null
            }
        }
    }
}

class DiscoveryService(
    private val context: Context,
    private val identity: Identity,
    private val store: Store,
    @Volatile var port: Int,
    private val discoveryPort: Int = 53318,
    initialEnabled: Boolean = false,
    @Volatile var stealthAlias: Boolean = false,
    private val onPeer: (DiscoveredPeer) -> Unit,
    private val onPeerLost: (String) -> Unit,
    private val onStatus: (String) -> Unit,
) {
    @Volatile private var _enabled: Boolean = initialEnabled
    val enabled: Boolean get() = _enabled

    private val instanceId = randomHex(8)
    private val peersMap = ConcurrentHashMap<String, DiscoveredPeer>()
    private val lastSeenMap = ConcurrentHashMap<String, Long>()
    private val groupAddress: InetAddress = InetAddress.getByName("224.0.0.167")

    private var socket: MulticastSocket? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private var nsdManager: NsdManager? = null
    private var nsdListener: NsdManager.RegistrationListener? = null
    private var scope: CoroutineScope? = null
    private var listenJob: Job? = null
    private var announceJob: Job? = null
    private var sweepJob: Job? = null

    @Volatile private var running = false
    @Volatile private var startedAt = System.currentTimeMillis()
    @Volatile private var currentStatus = "starting"

    val status: String get() = currentStatus

    val isolationSuspected: Boolean
        get() = running && _enabled && peersMap.isEmpty() &&
            (System.currentTimeMillis() - startedAt) > 20_000L

    fun peers(): List<DiscoveredPeer> =
        peersMap.values.sortedBy { it.alias.lowercase(Locale.US) }

    fun start() {
        if (running) return
        running = true
        startedAt = System.currentTimeMillis()
        scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        if (_enabled) {
            activateSockets()
        } else {
            updateStatus("discovery off")
        }
    }

    fun setEnabled(value: Boolean) {
        if (_enabled == value) return
        _enabled = value
        if (!running) return
        if (value) {
            startedAt = System.currentTimeMillis()
            activateSockets()
        } else {
            deactivateSockets()
            val keys = peersMap.keys.toList()
            peersMap.clear()
            lastSeenMap.clear()
            for (k in keys) onPeerLost(k)
            updateStatus("discovery off")
        }
    }

    private fun activateSockets() {
        val activeScope = scope ?: return
        acquireMulticastLock()
        try {
            val ms = MulticastSocket(discoveryPort).apply {
                reuseAddress = true
                broadcast = true
                try {
                    @Suppress("DEPRECATION")
                    joinGroup(groupAddress)
                } catch (_: Exception) {
                }
            }
            socket = ms
            updateStatus("discovering")
            listenJob = activeScope.launch {
                val buf = ByteArray(4096)
                while (isActive && running && enabled) {
                    try {
                        val packet = DatagramPacket(buf, buf.size)
                        ms.receive(packet)
                        handlePayload(packet.data, packet.length, packet.address.hostAddress ?: continue)
                    } catch (_: Exception) {
                        if (!running || !enabled) break
                    }
                }
            }
            announceJob = activeScope.launch {
                while (isActive && running && enabled) {
                    announceOnce()
                    delay(1_000L)
                }
            }
            sweepJob = activeScope.launch {
                while (isActive && running && enabled) {
                    delay(2_000L)
                    sweep()
                }
            }
            registerNsd()
        } catch (_: Exception) {
            socket = null
            updateStatus("unicast fallback")
        }
    }

    private fun deactivateSockets() {
        unregisterNsd()
        announceJob?.cancel()
        sweepJob?.cancel()
        listenJob?.cancel()
        announceJob = null
        sweepJob = null
        listenJob = null
        try {
            socket?.close()
        } catch (_: Exception) {
        }
        socket = null
        releaseMulticastLock()
    }

    private fun acquireMulticastLock() {
        try {
            val wm = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            val lock = wm?.createMulticastLock("anyshare_lan_discovery")?.apply {
                setReferenceCounted(false)
                acquire()
            }
            multicastLock = lock
        } catch (_: Exception) {
        }
    }

    private fun releaseMulticastLock() {
        try {
            if (multicastLock?.isHeld == true) {
                multicastLock?.release()
            }
        } catch (_: Exception) {
        }
        multicastLock = null
    }

    private fun registerNsd() {
        try {
            val mgr = context.getSystemService(Context.NSD_SERVICE) as? NsdManager ?: return
            val info = NsdServiceInfo().apply {
                serviceName = "AnyShare-${shortId(identity.deviceId)}"
                serviceType = "_appshare._tcp."
                this.port = this@DiscoveryService.port
            }
            val listener = object : NsdManager.RegistrationListener {
                override fun onServiceRegistered(serviceInfo: NsdServiceInfo) = Unit
                override fun onRegistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) = Unit
                override fun onServiceUnregistered(serviceInfo: NsdServiceInfo) = Unit
                override fun onUnregistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) = Unit
            }
            mgr.registerService(info, NsdManager.PROTOCOL_DNS_SD, listener)
            nsdManager = mgr
            nsdListener = listener
        } catch (_: Exception) {
        }
    }

    private fun unregisterNsd() {
        try {
            val listener = nsdListener
            if (listener != null) {
                nsdManager?.unregisterService(listener)
            }
        } catch (_: Exception) {
        }
        nsdListener = null
        nsdManager = null
    }

    private fun announceOnce() {
        val ms = socket ?: return
        val bucket = discoveryBucket()
        val payload = DiscoveryAnnouncement(
            instanceId = instanceId,
            alias = if (stealthAlias) "Any-Share device" else identity.alias,
            port = port,
            tag = discoveryTag(identity.deviceId, bucket),
            bucket = bucket,
            timestamp = System.currentTimeMillis(),
        ).toJson().toString().toByteArray(StandardCharsets.UTF_8)
        try {
            ms.send(DatagramPacket(payload, payload.size, groupAddress, discoveryPort))
        } catch (_: Exception) {
        }
    }

    private fun handlePayload(data: ByteArray, length: Int, host: String) {
        val announcement = DiscoveryAnnouncement.tryParse(data, length) ?: return
        if (announcement.instanceId == instanceId) return
        if (announcement.tag == discoveryTag(identity.deviceId, announcement.bucket)) return

        var matchedId: String? = null
        for (contact in store.contacts()) {
            for (offset in -1L..1L) {
                if (discoveryTag(contact.deviceId, announcement.bucket + offset) == announcement.tag) {
                    matchedId = contact.deviceId
                    break
                }
            }
            if (matchedId != null) break
        }

        val key = matchedId ?: announcement.instanceId
        val existing = peersMap[key]
        val now = System.currentTimeMillis()
        val peer = DiscoveredPeer(
            alias = if (matchedId != null) {
                store.contact(matchedId)?.alias ?: announcement.alias
            } else {
                announcement.alias
            },
            host = host,
            port = announcement.port,
            lastSeen = now,
            deviceId = matchedId,
            instanceId = announcement.instanceId,
            tag = announcement.tag,
            manual = existing?.manual ?: false,
            trusted = matchedId != null && store.isTrusted(matchedId),
        )
        peersMap[key] = peer
        lastSeenMap[key] = now
        onPeer(peer)
    }

    private fun sweep() {
        val now = System.currentTimeMillis()
        val dead = lastSeenMap.entries.filter { now - it.value > 7_000L }.map { it.key }
        for (key in dead) {
            lastSeenMap.remove(key)
            val peer = peersMap.remove(key)
            if (peer != null && !peer.manual) {
                onPeerLost(key)
            }
        }
    }

    fun rememberManual(
        host: String,
        port: Int,
        alias: String,
        deviceId: String? = null,
        trusted: Boolean = false,
    ) {
        val key = deviceId ?: "$host:$port"
        val now = System.currentTimeMillis()
        val peer = DiscoveredPeer(
            alias = alias,
            host = host,
            port = port,
            lastSeen = now,
            deviceId = deviceId,
            manual = true,
            trusted = trusted,
        )
        peersMap[key] = peer
        lastSeenMap[key] = now
        onPeer(peer)
    }

    fun stop() {
        running = false
        deactivateSockets()
        scope?.cancel()
        scope = null
        peersMap.clear()
        lastSeenMap.clear()
    }

    private fun updateStatus(value: String) {
        currentStatus = value
        onStatus(value)
    }
}
