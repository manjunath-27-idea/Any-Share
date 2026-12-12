package com.peershare.peershare_app.core

import org.json.JSONArray
import org.json.JSONObject
import java.net.URLEncoder
import java.net.URLDecoder
import java.nio.charset.StandardCharsets

enum class MessageKind(val wireName: String) {
    TEXT("text"),
    IMAGE("image"),
    GIF("gif"),
    FILE("file"),
    SYSTEM("system");

    companion object {
        fun fromWire(value: String?): MessageKind =
            entries.firstOrNull { it.wireName == value } ?: TEXT
    }
}

enum class MessageStatus(val wireName: String) {
    QUEUED("queued"),
    SENDING("sending"),
    SENT("sent"),
    DELIVERED("delivered"),
    FAILED("failed");

    companion object {
        fun fromWire(value: String?): MessageStatus =
            entries.firstOrNull { it.wireName == value } ?: QUEUED
    }
}

enum class TransferDirection(val wireName: String) {
    INCOMING("incoming"),
    OUTGOING("outgoing");

    companion object {
        fun fromWire(value: String?): TransferDirection =
            if (value == "outgoing") OUTGOING else INCOMING
    }
}

enum class TransferStatus(val wireName: String) {
    QUEUED("queued"),
    PREPARING("preparing"),
    TRANSFERRING("transferring"),
    PAUSED("paused"),
    COMPLETED("completed"),
    FAILED("failed"),
    CANCELLED("cancelled");

    companion object {
        fun fromWire(value: String?): TransferStatus =
            entries.firstOrNull { it.wireName == value } ?: QUEUED
    }
}

data class Endpoint(
    val host: String,
    val port: Int,
)

data class Contact(
    val deviceId: String,
    val alias: String,
    val publicKeyPem: String,
    val addedAt: Long,
    val lastSeen: Long? = null,
    val lastHost: String? = null,
    val lastPort: Int? = null,
    val trusted: Boolean = true,
    val sasConfirmed: Boolean = false,
    val blocked: Boolean = false,
    val commandsEnabled: Boolean = false,
    val commandsIsolated: Boolean = false,
    val commandsIsolationReason: String? = null,
    val commandsEnabledAt: Long? = null,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("deviceId", deviceId)
        put("alias", alias)
        put("publicKeyPem", publicKeyPem)
        put("addedAt", addedAt)
        if (lastSeen != null) put("lastSeen", lastSeen) else put("lastSeen", JSONObject.NULL)
        if (lastHost != null) put("lastHost", lastHost) else put("lastHost", JSONObject.NULL)
        if (lastPort != null) put("lastPort", lastPort) else put("lastPort", JSONObject.NULL)
        put("trusted", trusted)
        put("sasConfirmed", sasConfirmed)
        put("blocked", blocked)
        put("commandsEnabled", commandsEnabled)
        put("commandsIsolated", commandsIsolated)
        if (commandsIsolationReason != null) {
            put("commandsIsolationReason", commandsIsolationReason)
        } else {
            put("commandsIsolationReason", JSONObject.NULL)
        }
        if (commandsEnabledAt != null) {
            put("commandsEnabledAt", commandsEnabledAt)
        } else {
            put("commandsEnabledAt", JSONObject.NULL)
        }
    }

    companion object {
        fun fromJson(json: JSONObject): Contact = Contact(
            deviceId = json.getString("deviceId"),
            alias = json.optString("alias", "Unknown device").ifEmpty { "Unknown device" },
            publicKeyPem = json.getString("publicKeyPem"),
            addedAt = json.optLong("addedAt", 0L),
            lastSeen = if (json.isNull("lastSeen")) null else json.optLong("lastSeen"),
            lastHost = if (json.isNull("lastHost")) null else json.optString("lastHost").takeIf { it.isNotEmpty() },
            lastPort = if (json.isNull("lastPort")) null else json.optInt("lastPort"),
            trusted = json.optBoolean("trusted", true),
            sasConfirmed = json.optBoolean("sasConfirmed", false),
            blocked = json.optBoolean("blocked", false),
            commandsEnabled = json.optBoolean("commandsEnabled", false),
            commandsIsolated = json.optBoolean("commandsIsolated", false),
            commandsIsolationReason = if (json.isNull("commandsIsolationReason")) {
                null
            } else {
                json.optString("commandsIsolationReason").takeIf { it.isNotEmpty() }
            },
            commandsEnabledAt = if (json.isNull("commandsEnabledAt")) null else json.optLong("commandsEnabledAt"),
        )
    }
}

data class Attachment(
    val transferId: String,
    val fileName: String,
    val size: Long,
    val sha256: String,
    val mime: String? = null,
    val localPath: String? = null,
    val fileId: String? = null,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("transferId", transferId)
        put("fileName", fileName)
        put("size", size)
        put("sha256", sha256)
        if (mime != null) put("mime", mime) else put("mime", JSONObject.NULL)
        if (localPath != null) put("localPath", localPath) else put("localPath", JSONObject.NULL)
        if (fileId != null) put("fileId", fileId) else put("fileId", JSONObject.NULL)
    }

    companion object {
        fun fromJson(json: JSONObject): Attachment = Attachment(
            transferId = json.getString("transferId"),
            fileName = json.optString("fileName", "file").ifEmpty { "file" },
            size = json.optLong("size", 0L),
            sha256 = json.optString("sha256", ""),
            mime = if (json.isNull("mime")) null else json.optString("mime").takeIf { it.isNotEmpty() },
            localPath = if (json.isNull("localPath")) null else json.optString("localPath").takeIf { it.isNotEmpty() },
            fileId = if (json.isNull("fileId")) null else json.optString("fileId").takeIf { it.isNotEmpty() },
        )
    }
}

data class Message(
    val id: String,
    val peerId: String,
    val direction: TransferDirection,
    val kind: MessageKind,
    val hlc: String,
    val createdAt: Long,
    val text: String = "",
    val attachment: Attachment? = null,
    val status: MessageStatus = MessageStatus.QUEUED,
) {
    val isOutgoing: Boolean get() = direction == TransferDirection.OUTGOING

    fun toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        put("peerId", peerId)
        put("direction", direction.wireName)
        put("kind", kind.wireName)
        put("text", text)
        if (attachment != null) put("attachment", attachment.toJson()) else put("attachment", JSONObject.NULL)
        put("hlc", hlc)
        put("createdAt", createdAt)
        put("status", status.wireName)
    }

    companion object {
        fun fromJson(json: JSONObject): Message = Message(
            id = json.getString("id"),
            peerId = json.getString("peerId"),
            direction = TransferDirection.fromWire(json.optString("direction", "incoming")),
            kind = MessageKind.fromWire(json.optString("kind", "text")),
            text = json.optString("text", ""),
            attachment = json.optJSONObject("attachment")?.let { Attachment.fromJson(it) },
            hlc = json.optString("hlc", "0|0|unknown"),
            createdAt = json.optLong("createdAt", 0L),
            status = MessageStatus.fromWire(json.optString("status", "queued")),
        )
    }
}

data class DiscoveredPeer(
    val alias: String,
    val host: String,
    val port: Int,
    val lastSeen: Long,
    val deviceId: String? = null,
    val instanceId: String? = null,
    val tag: String? = null,
    val manual: Boolean = false,
    val trusted: Boolean = false,
) {
    val key: String get() = deviceId ?: "$host:$port"
}

data class TransferFile(
    val fileId: String,
    val name: String,
    val relPath: String,
    val size: Long,
    val sha256: String,
    val receivedBytes: Long = 0L,
    val localPath: String? = null,
    val status: TransferStatus = TransferStatus.QUEUED,
    val error: String? = null,
    val quarantined: Boolean = false,
    val quarantineReason: String? = null,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("fileId", fileId)
        put("name", name)
        put("relPath", relPath)
        put("size", size)
        put("sha256", sha256)
        put("receivedBytes", receivedBytes)
        if (localPath != null) put("localPath", localPath) else put("localPath", JSONObject.NULL)
        put("status", status.wireName)
        if (error != null) put("error", error) else put("error", JSONObject.NULL)
        put("quarantined", quarantined)
        if (quarantineReason != null) put("quarantineReason", quarantineReason) else put("quarantineReason", JSONObject.NULL)
    }

    companion object {
        fun fromJson(json: JSONObject): TransferFile = TransferFile(
            fileId = json.getString("fileId"),
            name = json.optString("name", "file"),
            relPath = json.optString("relPath", "file"),
            size = json.optLong("size", 0L),
            sha256 = json.optString("sha256", ""),
            receivedBytes = json.optLong("receivedBytes", 0L),
            localPath = if (json.isNull("localPath")) null else json.optString("localPath").takeIf { it.isNotEmpty() },
            status = TransferStatus.fromWire(json.optString("status", "queued")),
            error = if (json.isNull("error")) null else json.optString("error").takeIf { it.isNotEmpty() },
            quarantined = json.optBoolean("quarantined", false),
            quarantineReason = if (json.isNull("quarantineReason")) null else json.optString("quarantineReason").takeIf { it.isNotEmpty() },
        )
    }
}

data class TransferJob(
    val id: String,
    val peerId: String,
    val direction: TransferDirection,
    val files: List<TransferFile>,
    val createdAt: Long,
    val status: TransferStatus = TransferStatus.QUEUED,
    val error: String? = null,
    val sas: String? = null,
) {
    val totalBytes: Long get() = files.sumOf { it.size }
    val transferredBytes: Long get() = files.sumOf { it.receivedBytes }
    val progress: Float
        get() {
            val total = totalBytes
            if (total <= 0L) return 0f
            return (transferredBytes.toDouble() / total.toDouble()).toFloat().coerceIn(0f, 1f)
        }

    fun toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        put("peerId", peerId)
        put("direction", direction.wireName)
        put("files", JSONArray().apply { files.forEach { put(it.toJson()) } })
        put("createdAt", createdAt)
        put("status", status.wireName)
        if (error != null) put("error", error) else put("error", JSONObject.NULL)
        if (sas != null) put("sas", sas) else put("sas", JSONObject.NULL)
    }

    companion object {
        fun fromJson(json: JSONObject): TransferJob {
            val filesJson = json.optJSONArray("files") ?: JSONArray()
            val files = buildList {
                for (i in 0 until filesJson.length()) {
                    add(TransferFile.fromJson(filesJson.getJSONObject(i)))
                }
            }
            return TransferJob(
                id = json.getString("id"),
                peerId = json.getString("peerId"),
                direction = TransferDirection.fromWire(json.optString("direction", "incoming")),
                files = files,
                createdAt = json.optLong("createdAt", 0L),
                status = TransferStatus.fromWire(json.optString("status", "queued")),
                error = if (json.isNull("error")) null else json.optString("error").takeIf { it.isNotEmpty() },
                sas = if (json.isNull("sas")) null else json.optString("sas").takeIf { it.isNotEmpty() },
            )
        }
    }
}

data class PairResult(
    val contact: Contact,
    val sas: String,
    val alreadyTrusted: Boolean = false,
)

data class Settings(
    val alias: String? = null,
    val port: Int = 53317,
    val downloadsDir: String? = null,
    val discoveryEnabled: Boolean = false,
    val maxParallelChunks: Int = 4,
    val stealthAlias: Boolean = false,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        if (alias != null) put("alias", alias) else put("alias", JSONObject.NULL)
        put("port", port)
        if (downloadsDir != null) put("downloadsDir", downloadsDir) else put("downloadsDir", JSONObject.NULL)
        put("discoveryEnabled", discoveryEnabled)
        put("maxParallelChunks", maxParallelChunks)
        put("stealthAlias", stealthAlias)
    }

    companion object {
        fun fromJson(json: JSONObject): Settings = Settings(
            alias = if (json.isNull("alias")) null else json.optString("alias").takeIf { it.isNotEmpty() },
            port = json.optInt("port", 53317),
            downloadsDir = if (json.isNull("downloadsDir")) null else json.optString("downloadsDir").takeIf { it.isNotEmpty() },
            discoveryEnabled = json.optBoolean("discoveryEnabled", false),
            maxParallelChunks = json.optInt("maxParallelChunks", 4).coerceIn(1, 16),
            stealthAlias = json.optBoolean("stealthAlias", false),
        )
    }
}

data class PairLink(
    val host: String,
    val port: Int,
    val otp: String,
    val alias: String,
) {
    companion object {
        private val sixDigits = Regex("""^\d{6}$""")

        fun tryParse(input: String): PairLink? {
            return try {
                val trimmed = input.trim()
                if (!trimmed.startsWith("peershare://")) return null
                val queryIndex = trimmed.indexOf('?')
                if (queryIndex < 0) return null
                val query = trimmed.substring(queryIndex + 1)
                val params = mutableMapOf<String, String>()
                for (pair in query.split('&')) {
                    val eq = pair.indexOf('=')
                    if (eq <= 0) continue
                    val key = URLDecoder.decode(pair.substring(0, eq), "UTF-8")
                    val value = URLDecoder.decode(pair.substring(eq + 1), "UTF-8")
                    params[key] = value
                }
                val host = params["host"]?.takeIf { it.isNotBlank() } ?: return null
                val port = params["port"]?.toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
                val otp = params["otp"]?.takeIf { sixDigits.matches(it) } ?: return null
                val alias = params["alias"]?.takeIf { it.isNotBlank() } ?: "PeerShare device"
                PairLink(host = host, port = port, otp = otp, alias = alias)
            } catch (_: Exception) {
                null
            }
        }
    }
}

fun buildPairingUri(host: String, port: Int, otp: String, alias: String): String {
    fun enc(s: String): String = URLEncoder.encode(s, StandardCharsets.UTF_8.name()).replace("+", "%20")
    return "peershare://pair?host=${enc(host)}&port=$port&otp=${enc(otp)}&alias=${enc(alias)}"
}

fun uriHost(host: String): String =
    if (host.contains(':') && !host.startsWith('[')) "[$host]" else host
