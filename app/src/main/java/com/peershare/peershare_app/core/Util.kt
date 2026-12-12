package com.peershare.peershare_app.core

import java.io.File
import java.io.FileInputStream
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Locale
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

private val secureRandom = SecureRandom()
private val invalidFileNameChars = Regex("""[\x00-\x1f<>:"|?*]""")

fun randomBytes(count: Int): ByteArray = ByteArray(count).also { secureRandom.nextBytes(it) }

fun randomHex(byteCount: Int): String = randomBytes(byteCount).toHex()

fun ByteArray.toHex(): String {
    val sb = StringBuilder(size * 2)
    for (b in this) {
        sb.append(String.format(Locale.US, "%02x", b.toInt() and 0xff))
    }
    return sb.toString()
}

fun sha256Bytes(data: ByteArray): ByteArray =
    MessageDigest.getInstance("SHA-256").digest(data)

fun sha256Hex(data: ByteArray): String = sha256Bytes(data).toHex()

fun hmacSha256Bytes(key: ByteArray, data: ByteArray): ByteArray {
    val mac = Mac.getInstance("HmacSHA256")
    mac.init(SecretKeySpec(key, "HmacSHA256"))
    return mac.doFinal(data)
}

fun hmacSha256Hex(key: ByteArray, data: ByteArray): String =
    hmacSha256Bytes(key, data).toHex()

fun constantTimeEquals(a: ByteArray, b: ByteArray): Boolean {
    if (a.size != b.size) return false
    var diff = 0
    for (i in a.indices) {
        diff = diff or (a[i].toInt() xor b[i].toInt())
    }
    return diff == 0
}

fun constantTimeEqualsString(a: String, b: String): Boolean =
    constantTimeEquals(a.toByteArray(StandardCharsets.UTF_8), b.toByteArray(StandardCharsets.UTF_8))

fun atomicWriteString(path: String, contents: String) {
    val target = File(path)
    target.parentFile?.mkdirs()
    val tmp = File("$path.${randomHex(4)}.tmp")
    tmp.writeText(contents, StandardCharsets.UTF_8)
    if (!tmp.renameTo(target)) {
        if (target.exists()) target.delete()
        if (!tmp.renameTo(target)) {
            tmp.copyTo(target, overwrite = true)
            tmp.delete()
        }
    }
}

fun sanitizeFileName(name: String): String {
    var clean = name.replace('\\', '/').substringAfterLast('/')
    clean = clean.replace(invalidFileNameChars, "_").trim()
    if (clean.isEmpty() || clean == "." || clean == "..") clean = "file"
    if (clean.length > 180) {
        val dot = clean.lastIndexOf('.')
        val ext = if (dot > 0 && clean.length - dot <= 10) clean.substring(dot) else ""
        clean = clean.substring(0, 180 - ext.length) + ext
    }
    return clean
}

fun sanitizeRelativePath(input: String): String {
    val parts = input
        .replace('\\', '/')
        .split('/')
        .filter { it.isNotEmpty() && it != "." && it != ".." }
        .map { sanitizeFileName(it) }
    return if (parts.isEmpty()) "file" else parts.joinToString("/")
}

fun shortId(id: String): String = if (id.length <= 12) id else id.substring(0, 12)

fun hashFile(path: String): String {
    val digest = MessageDigest.getInstance("SHA-256")
    val buffer = ByteArray(64 * 1024)
    FileInputStream(File(path)).use { input ->
        while (true) {
            val read = input.read(buffer)
            if (read <= 0) break
            digest.update(buffer, 0, read)
        }
    }
    return digest.digest().toHex()
}

fun formatBytes(bytes: Long): String {
    if (bytes < 1024L) return "$bytes B"
    val units = arrayOf("KB", "MB", "GB", "TB")
    var value = bytes.toDouble() / 1024.0
    var unit = 0
    while (value >= 1024.0 && unit < units.lastIndex) {
        value /= 1024.0
        unit++
    }
    val pattern = if (value >= 10.0) "%.0f" else "%.1f"
    return "${String.format(Locale.US, pattern, value)} ${units[unit]}"
}

fun relativeTime(milliseconds: Long?): String {
    if (milliseconds == null || milliseconds == 0L) return "never"
    val delta = System.currentTimeMillis() - milliseconds
    if (delta < 0L) return "just now"
    val seconds = delta / 1000L
    if (seconds < 45L) return "just now"
    val minutes = seconds / 60L
    if (minutes < 60L) return "${minutes}m ago"
    val hours = minutes / 60L
    if (hours < 24L) return "${hours}h ago"
    val days = hours / 24L
    return "${days}d ago"
}

data class Hlc(
    val ms: Long,
    val counter: Int,
    val deviceId: String,
) : Comparable<Hlc> {
    fun encode(): String = "$ms|$counter|$deviceId"

    override fun compareTo(other: Hlc): Int {
        val msCmp = ms.compareTo(other.ms)
        if (msCmp != 0) return msCmp
        val cntCmp = counter.compareTo(other.counter)
        if (cntCmp != 0) return cntCmp
        return deviceId.compareTo(other.deviceId)
    }

    override fun toString(): String = encode()

    companion object {
        fun next(previous: Hlc?, deviceId: String): Hlc {
            val now = System.currentTimeMillis()
            if (previous == null || now > previous.ms) return Hlc(now, 0, deviceId)
            return Hlc(previous.ms, previous.counter + 1, deviceId)
        }

        fun tryParse(value: String): Hlc? = try {
            parse(value)
        } catch (_: Exception) {
            null
        }

        fun parse(value: String): Hlc {
            val parts = value.split('|')
            require(parts.size == 3) { "Invalid HLC: $value" }
            return Hlc(parts[0].toLong(), parts[1].toInt(), parts[2])
        }
    }
}
