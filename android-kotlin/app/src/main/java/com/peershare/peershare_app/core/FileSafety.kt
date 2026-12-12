package com.peershare.peershare_app.core

import java.io.File
import java.io.FileInputStream
import java.util.Locale

val riskyExtensions: Set<String> = setOf(
    "exe", "dll", "sys", "scr", "com", "cpl", "msi", "msp", "msix", "appx",
    "bat", "cmd", "ps1", "psd1", "psm1", "vbs", "vbe", "js", "jse", "wsf",
    "wsh", "hta", "lnk", "chm", "jar", "apk", "aab", "app", "dmg", "pkg",
    "deb", "rpm", "sh", "bash", "zsh", "fish", "py", "pl", "rb", "php",
    "docm", "xlsm", "pptm", "xlam", "dotm", "potm",
)

fun riskyFileReason(path: String, name: String? = null): String? {
    val leaf = name ?: path.replace('\\', '/').substringAfterLast('/')
    val dot = leaf.lastIndexOf('.')
    val ext = if (dot <= 0) "" else leaf.substring(dot + 1).lowercase(Locale.US)
    if (ext in riskyExtensions) {
        return "executable or script extension (.$ext)"
    }
    return try {
        val file = File(path)
        if (!file.exists() || !file.isFile) return null
        val head = ByteArray(8)
        val count = FileInputStream(file).use { it.read(head) }
        if (count <= 0) return null
        if (count >= 2 && head[0].toInt() == 0x4d && head[1].toInt() == 0x5a) {
            return "Windows executable header (MZ)"
        }
        if (count >= 4 &&
            (head[0].toInt() and 0xff) == 0x7f &&
            (head[1].toInt() and 0xff) == 0x45 &&
            (head[2].toInt() and 0xff) == 0x4c &&
            (head[3].toInt() and 0xff) == 0x46
        ) {
            return "ELF executable header"
        }
        if (count >= 4) {
            val magic = ((head[0].toLong() and 0xff) shl 24) or
                ((head[1].toLong() and 0xff) shl 16) or
                ((head[2].toLong() and 0xff) shl 8) or
                (head[3].toLong() and 0xff)
            if (magic == 0xfeedfaceL || magic == 0xfeedfacfL ||
                magic == 0xcefaedfeL || magic == 0xcffaedfeL
            ) {
                return "Mach-O executable header"
            }
            if (magic == 0xcafebabeL) return "universal binary header"
        }
        if (count >= 2 && head[0].toInt() == 0x23 && head[1].toInt() == 0x21) {
            return "script interpreter header (#!)"
        }
        null
    } catch (_: Exception) {
        null
    }
}

fun riskyFileName(name: String): Boolean {
    val dot = name.lastIndexOf('.')
    if (dot <= 0) return false
    return name.substring(dot + 1).lowercase(Locale.US) in riskyExtensions
}
