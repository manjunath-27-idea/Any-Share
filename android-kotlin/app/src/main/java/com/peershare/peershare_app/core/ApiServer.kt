package com.peershare.peershare_app.core

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.SocketException
import java.nio.charset.StandardCharsets
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket
import kotlin.math.abs
import kotlin.math.max

interface ApiHost {
    val identity: Identity
    val store: Store
    val pairing: PairingService
    val port: Int
    val alias: String

    fun onPeerPaired(contact: Contact, sas: String)
    suspend fun onIncomingMessage(message: Message)
    suspend fun messagesSince(peerId: String, sinceHlc: String?): List<Message>
    suspend fun prepareIncoming(peerId: String, body: JSONObject): JSONObject
    suspend fun receiveChunk(
        peerId: String,
        transferId: String,
        fileId: String,
        offset: Long,
        data: ByteArray,
        chunkCount: Int,
    ): JSONObject

    suspend fun completeIncoming(peerId: String, transferId: String, fileId: String): JSONObject
    fun transferStatus(peerId: String, transferId: String): JSONObject
    suspend fun cancelIncoming(peerId: String, transferId: String)
}

private class IpRateLimiter {
    private val events = mutableMapOf<String, MutableList<Long>>()

    @Synchronized
    fun allow(ip: String, max: Int = 8, windowMs: Long = 60_000L): Boolean {
        val now = System.currentTimeMillis()
        val cutoff = now - windowMs
        val list = events.getOrPut(ip) { mutableListOf() }
        list.removeAll { it < cutoff }
        if (list.size >= max) return false
        list.add(now)
        return true
    }
}

private data class HttpReq(
    val method: String,
    val rawTarget: String,
    val path: String,
    val headers: Map<String, String>,
    val body: ByteArray,
    val remoteIp: String,
)

class ApiServer(
    private val host: ApiHost,
    private val chunkSize: Int = 1024 * 1024,
) {
    private var serverSocket: SSLServerSocket? = null
    private var scope: CoroutineScope? = null
    private var acceptJob: Job? = null
    @Volatile private var boundPort: Int = 0
    @Volatile private var running: Boolean = false

    private val pairLimiter = IpRateLimiter()
    private val seenNonces = ConcurrentHashMap<String, ConcurrentHashMap<String, Long>>()

    val port: Int get() = boundPort
    val isRunning: Boolean get() = running

    fun start(preferredPort: Int = 53317, autoPortFallback: Boolean = true) {
        if (running) return
        val sslContext = host.identity.createServerSslContext()
        val factory = sslContext.serverSocketFactory
        val attempts = if (autoPortFallback) 11 else 1
        var lastError: Throwable? = null
        var bound: SSLServerSocket? = null

        for (i in 0 until attempts) {
            val candidate = if (preferredPort == 0) 0 else preferredPort + i
            try {
                val sock = factory.createServerSocket(
                    candidate,
                    64,
                    InetAddress.getByName("0.0.0.0"),
                ) as SSLServerSocket
                val supported = sock.supportedProtocols.toSet()
                val preferred = listOf("TLSv1.3", "TLSv1.2").filter { it in supported }
                if (preferred.isNotEmpty()) {
                    sock.enabledProtocols = preferred.toTypedArray()
                }
                sock.reuseAddress = true
                bound = sock
                break
            } catch (e: Throwable) {
                lastError = e
            }
        }

        val sock = bound ?: error("Cannot bind HTTPS port $preferredPort: ${lastError?.message}")
        serverSocket = sock
        boundPort = sock.localPort
        running = true

        val serverScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        scope = serverScope
        acceptJob = serverScope.launch {
            while (isActive && running) {
                val client = try {
                    sock.accept() as SSLSocket
                } catch (_: SocketException) {
                    break
                } catch (_: Exception) {
                    continue
                }
                launch {
                    handleConnection(client)
                }
            }
        }
    }

    fun stop() {
        running = false
        try {
            serverSocket?.close()
        } catch (_: Exception) {
        }
        serverSocket = null
        acceptJob?.cancel()
        scope?.cancel()
        scope = null
    }

    private suspend fun handleConnection(socket: SSLSocket) {
        try {
            socket.soTimeout = 30_000
            socket.startHandshake()
            val remoteIp = socket.inetAddress?.hostAddress ?: "unknown"
            val input = BufferedInputStream(socket.inputStream, 64 * 1024)
            val output = socket.outputStream

            while (running && !socket.isClosed) {
                val req = readRequest(input, remoteIp) ?: break
                val (status, json) = try {
                    route(req)
                } catch (_: Exception) {
                    500 to JSONObject().put("error", "internal_error")
                }
                val close = req.headers["connection"]?.lowercase(Locale.US) == "close"
                writeJson(output, status, json, keepAlive = !close)
                if (close) break
            }
        } catch (_: Exception) {
        } finally {
            try {
                socket.close()
            } catch (_: Exception) {
            }
        }
    }

    private fun readRequest(input: BufferedInputStream, remoteIp: String): HttpReq? {
        val requestLine = readLineCrlf(input) ?: return null
        if (requestLine.isBlank()) return null
        val parts = requestLine.split(' ')
        if (parts.size < 2) return null
        val method = parts[0].uppercase(Locale.US)
        val rawTarget = parts[1]
        val path = rawTarget.substringBefore('?')

        val headers = mutableMapOf<String, String>()
        while (true) {
            val line = readLineCrlf(input) ?: break
            if (line.isEmpty()) break
            val colon = line.indexOf(':')
            if (colon > 0) {
                val k = line.substring(0, colon).trim().lowercase(Locale.US)
                val v = line.substring(colon + 1).trim()
                headers[k] = v
            }
        }

        val maxBytes = max(chunkSize * 8, 32 * 1024 * 1024)
        val body = when {
            headers["transfer-encoding"]?.lowercase(Locale.US)?.contains("chunked") == true -> {
                readChunkedBody(input, maxBytes)
            }
            headers.containsKey("content-length") -> {
                val len = headers["content-length"]?.toIntOrNull() ?: 0
                if (len < 0 || len > maxBytes) throw IllegalArgumentException("Body too large")
                readExact(input, len)
            }
            else -> ByteArray(0)
        }

        return HttpReq(
            method = method,
            rawTarget = rawTarget,
            path = path,
            headers = headers,
            body = body,
            remoteIp = remoteIp,
        )
    }

    private fun readLineCrlf(input: InputStream): String? {
        val buf = ByteArrayOutputStream()
        var prev = -1
        while (true) {
            val b = input.read()
            if (b == -1) {
                return if (buf.size() == 0) null else String(buf.toByteArray(), StandardCharsets.US_ASCII)
            }
            if (b == '\n'.code) {
                val bytes = buf.toByteArray()
                val end = if (prev == '\r'.code && bytes.isNotEmpty()) bytes.size - 1 else bytes.size
                return String(bytes, 0, end, StandardCharsets.US_ASCII)
            }
            buf.write(b)
            prev = b
            if (buf.size() > 16 * 1024) throw IllegalArgumentException("Header line too long")
        }
    }

    private fun readExact(input: InputStream, length: Int): ByteArray {
        val data = ByteArray(length)
        var offset = 0
        while (offset < length) {
            val read = input.read(data, offset, length - offset)
            if (read < 0) throw EOFException("Unexpected EOF")
            offset += read
        }
        return data
    }

    private fun readChunkedBody(input: InputStream, maxBytes: Int): ByteArray {
        val out = ByteArrayOutputStream()
        while (true) {
            val sizeLine = readLineCrlf(input) ?: break
            val hex = sizeLine.substringBefore(';').trim()
            val chunkLen = hex.toIntOrNull(16) ?: break
            if (chunkLen == 0) {
                // Consume trailing headers
                while (true) {
                    val trailer = readLineCrlf(input) ?: break
                    if (trailer.isEmpty()) break
                }
                break
            }
            if (out.size() + chunkLen > maxBytes) throw IllegalArgumentException("Body too large")
            out.write(readExact(input, chunkLen))
            readLineCrlf(input) // trailing CRLF after chunk
        }
        return out.toByteArray()
    }

    private fun writeJson(output: OutputStream, status: Int, data: JSONObject, keepAlive: Boolean) {
        val bodyBytes = data.toString().toByteArray(StandardCharsets.UTF_8)
        val reason = when (status) {
            200 -> "OK"
            400 -> "Bad Request"
            401 -> "Unauthorized"
            403 -> "Forbidden"
            404 -> "Not Found"
            409 -> "Conflict"
            429 -> "Too Many Requests"
            else -> "Internal Server Error"
        }
        val header = buildString {
            append("HTTP/1.1 $status $reason\r\n")
            append("Content-Type: application/json; charset=utf-8\r\n")
            append("Content-Length: ${bodyBytes.size}\r\n")
            append("x-peershare-version: 1\r\n")
            append("Connection: ${if (keepAlive) "keep-alive" else "close"}\r\n")
            append("\r\n")
        }.toByteArray(StandardCharsets.US_ASCII)
        output.write(header)
        output.write(bodyBytes)
        output.flush()
    }

    private suspend fun route(req: HttpReq): Pair<Int, JSONObject> {
        val signedPath = req.rawTarget
        val segments = req.path.split('/').filter { it.isNotEmpty() }

        if (req.method == "GET" && signedPath == "/api/v1/hello") {
            return 200 to JSONObject().apply {
                put("v", 1)
                put("protocol", 1)
                put("pairing", true)
                put("chunkSize", chunkSize)
            }
        }

        if (req.method == "POST" && signedPath == "/api/v1/pair/request") {
            return handlePair(req)
        }

        val sender = verifySigned(req, signedPath)
            ?: return 401 to JSONObject().put("error", "unauthorized")

        val contact = host.store.contact(sender)
        if (contact == null || !contact.trusted || contact.blocked) {
            return 403 to JSONObject().put("error", "untrusted_peer")
        }

        if (req.method == "POST" && signedPath == "/api/v1/messages") {
            val json = decodeJson(req.body)
            val raw = json.optJSONObject("message")
                ?: return 400 to JSONObject().put("error", "invalid_message")
            val message = Message.fromJson(raw)
            if (message.peerId != sender) {
                return 403 to JSONObject().put("error", "peer_mismatch")
            }
            host.onIncomingMessage(message)
            return 200 to JSONObject().put("ok", true).put("id", message.id)
        }

        if (req.method == "POST" && signedPath == "/api/v1/sync") {
            val json = decodeJson(req.body)
            val since = if (json.isNull("since")) null else json.optString("since").takeIf { it.isNotEmpty() }
            val messages = host.messagesSince(sender, since)
            return 200 to JSONObject().apply {
                put("messages", JSONArray().apply { messages.forEach { put(it.toJson()) } })
                put("serverTime", System.currentTimeMillis())
            }
        }

        if (req.method == "POST" && signedPath == "/api/v1/transfers/prepare") {
            val json = decodeJson(req.body)
            val response = host.prepareIncoming(sender, json)
            val code = if (response.isNull("error") && !response.has("error")) 200 else 409
            return code to response
        }

        if (segments.size >= 6 &&
            segments[0] == "api" &&
            segments[1] == "v1" &&
            segments[2] == "transfers" &&
            segments[4] == "files"
        ) {
            val transferId = segments[3]
            val fileId = segments[5]
            if (req.method == "PUT" && segments.size == 6) {
                val offset = req.headers["x-ps-offset"]?.toLongOrNull()
                if (offset == null || req.body.isEmpty()) {
                    return 400 to JSONObject().put("error", "invalid_chunk")
                }
                val chunkCount = req.headers["x-ps-chunk-count"]?.toIntOrNull() ?: 1
                val response = host.receiveChunk(sender, transferId, fileId, offset, req.body, chunkCount)
                val code = if (!response.has("error")) 200 else 400
                return code to response
            }
            if (req.method == "POST" && segments.size == 7 && segments[6] == "complete") {
                val response = host.completeIncoming(sender, transferId, fileId)
                val code = if (!response.has("error")) 200 else 409
                return code to response
            }
        }

        if (req.method == "GET" &&
            segments.size == 5 &&
            segments[0] == "api" &&
            segments[1] == "v1" &&
            segments[2] == "transfers" &&
            segments[4] == "status"
        ) {
            return 200 to host.transferStatus(sender, segments[3])
        }

        if (req.method == "POST" &&
            segments.size == 5 &&
            segments[0] == "api" &&
            segments[1] == "v1" &&
            segments[2] == "transfers" &&
            segments[4] == "cancel"
        ) {
            host.cancelIncoming(sender, segments[3])
            return 200 to JSONObject().put("ok", true)
        }

        return 404 to JSONObject().put("error", "not_found")
    }

    private fun handlePair(req: HttpReq): Pair<Int, JSONObject> {
        if (!pairLimiter.allow(req.remoteIp, max = 8)) {
            return 429 to JSONObject().put("error", "rate_limited")
        }
        if (host.pairing.isLocked) {
            return 429 to JSONObject()
                .put("error", "locked")
                .put("retryAfter", host.pairing.lockSecondsRemaining)
        }

        val json = decodeJson(req.body)
        val otp = json.optString("otp", "")
        val deviceId = json.optString("deviceId", "")
        val alias = json.optString("alias", "PeerShare device").trim().ifEmpty { "PeerShare device" }
        val publicKeyPem = json.optString("publicKey", "")
        val advertisedPort = if (json.has("port") && !json.isNull("port")) json.optInt("port", -1) else -1

        var error: String? = null
        try {
            val derived = X509.deviceIdFromPublicKeyPem(publicKeyPem)
            if (!constantTimeEqualsString(derived, deviceId)) error = "key_mismatch"
        } catch (_: Exception) {
            error = "invalid_key"
        }
        if (error == null && deviceId == host.identity.deviceId) error = "self_pair"
        if (error == null) error = host.pairing.verify(otp)
        if (error != null) {
            return (if (error == "locked") 429 else 401) to JSONObject().put("error", error)
        }

        val now = System.currentTimeMillis()
        val contact = Contact(
            deviceId = deviceId,
            alias = alias,
            publicKeyPem = publicKeyPem,
            addedAt = now,
            lastSeen = now,
            lastHost = req.remoteIp.takeIf { it != "unknown" },
            lastPort = advertisedPort.takeIf { it in 1..65535 },
            trusted = true,
        )
        host.store.saveContact(contact)
        val sas = pairingSas(host.identity.deviceId, deviceId)
        host.onPeerPaired(contact, sas)
        return 200 to JSONObject().apply {
            put("ok", true)
            put("deviceId", host.identity.deviceId)
            put("alias", host.alias)
            put("publicKey", host.identity.publicKeyPem)
            put("sas", sas)
            put("port", host.port)
        }
    }

    private fun verifySigned(req: HttpReq, path: String): String? {
        val sender = req.headers["x-ps-device"] ?: return null
        val timestampRaw = req.headers["x-ps-timestamp"] ?: return null
        val nonce = req.headers["x-ps-nonce"] ?: return null
        val signature = req.headers["x-ps-signature"] ?: return null
        val timestamp = timestampRaw.toLongOrNull() ?: return null
        val now = System.currentTimeMillis()
        if (abs(now - timestamp) > 120_000L) return null
        if (nonce.length !in 16..128) return null

        val contact = host.store.contact(sender) ?: return null
        val tlsBodyBinding = req.method == "PUT" &&
            path.startsWith("/api/v1/transfers/") &&
            req.headers["x-ps-body-binding"] == "tls"
        val canonical = signedPayload(
            method = req.method,
            path = path,
            timestamp = timestampRaw,
            nonce = nonce,
            body = req.body,
            bodyDigest = if (tlsBodyBinding) "tls" else null,
        )
        if (!Identity.verifyBase64(contact.publicKeyPem, canonical, signature)) return null

        val seen = seenNonces.computeIfAbsent(sender) { ConcurrentHashMap() }
        val cutoff = now - 300_000L
        seen.entries.removeIf { it.value < cutoff }
        if (seen.putIfAbsent(nonce, now) != null) return null
        return sender
    }

    private fun decodeJson(body: ByteArray): JSONObject {
        if (body.isEmpty()) return JSONObject()
        return JSONObject(String(body, StandardCharsets.UTF_8))
    }
}
