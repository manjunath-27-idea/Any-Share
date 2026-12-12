package com.peershare.peershare_app.core

import java.io.File
import java.nio.charset.StandardCharsets
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

class CommandViolation(val reason: String) : Exception(reason)

data class CommandResult(
    val exitCode: Int,
    val output: String,
    val isolated: Boolean = false,
)

/**
 * Hermetic, allow-listed per-chat command interpreter.
 * Never spawns OS processes or a shell.
 */
class CommandSandbox(
    private val root: String,
    private val alias: String,
) {
    private fun rootPath(): String {
        val dir = File(root)
        dir.mkdirs()
        return slashes(dir.canonicalPath)
    }

    fun execute(input: String): CommandResult {
        val raw = input.trim()
        if (raw.isEmpty()) return CommandResult(1, "Empty command.")
        if (raw.length > MAX_INPUT) {
            throw CommandViolation("command exceeds $MAX_INPUT characters")
        }
        if (CONTROL_CHARS.containsMatchIn(raw)) {
            throw CommandViolation("control characters are not allowed")
        }
        if (SHELL_METACHARS.containsMatchIn(raw) || raw.contains('\n') || raw.contains('\r')) {
            throw CommandViolation("shell metacharacters are not allowed")
        }

        val tokens = tokenize(raw)
        if (tokens.isEmpty()) return CommandResult(1, "Empty command.")
        val name = tokens.first().lowercase(Locale.US)
        val args = tokens.drop(1)

        if (name in ESCAPE_ATTEMPTS) {
            throw CommandViolation("attempted to launch \"$name\" outside the sandbox")
        }
        if (name !in ALLOWED) {
            return CommandResult(
                exitCode = 1,
                output = "Unknown command \"$name\". Type \"help\" for the allow-list.",
            )
        }

        val rp = rootPath()
        return try {
            val output = when (name) {
                "help" -> helpText()
                "pwd" -> "/"
                "ls" -> ls(rp, args)
                "cat" -> cat(rp, args)
                "mkdir" -> mkdir(rp, args)
                "rm" -> rm(rp, args)
                "echo" -> args.joinToString(" ")
                "sha256" -> sha256(rp, args)
                "date" -> utcIsoNow()
                "whoami" -> alias
                else -> ""
            }
            CommandResult(0, truncate(output))
        } catch (v: CommandViolation) {
            throw v
        } catch (e: Exception) {
            CommandResult(1, e.message ?: "Command error")
        }
    }

    private fun tokenize(input: String): List<String> {
        val tokens = mutableListOf<String>()
        val current = StringBuilder()
        var quote: Char? = null
        var hasToken = false
        for (ch in input) {
            if (quote != null) {
                if (ch == quote) {
                    quote = null
                } else {
                    current.append(ch)
                }
                hasToken = true
                continue
            }
            if (ch == '"' || ch == '\'') {
                quote = ch
                hasToken = true
                continue
            }
            if (ch == ' ' || ch == '\t') {
                if (hasToken) {
                    tokens.add(current.toString())
                    current.clear()
                    hasToken = false
                }
                continue
            }
            current.append(ch)
            hasToken = true
        }
        if (quote != null) throw CommandViolation("unclosed quote")
        if (hasToken) tokens.add(current.toString())
        return tokens
    }

    private fun resolve(rootPath: String, input: String, mustExist: Boolean = true): String {
        val cleaned = input.replace('\\', '/').trim()
        if (cleaned.isEmpty()) throw CommandViolation("empty path")
        if (cleaned.startsWith("/") || WINDOWS_DRIVE.containsMatchIn(cleaned) || cleaned.startsWith("~")) {
            throw CommandViolation("absolute paths are not allowed")
        }
        val parts = cleaned.split('/')
        if (parts.any { it == ".." }) {
            throw CommandViolation("parent-directory traversal is not allowed")
        }
        val normalized = parts.filter { it.isNotEmpty() && it != "." }.joinToString("/")
        if (normalized.isEmpty()) throw CommandViolation("empty path")
        if (INVALID_PATH_CHARS.containsMatchIn(normalized)) {
            throw CommandViolation("invalid path characters")
        }
        val candidate = File(rootPath, normalized)
        if (mustExist) {
            if (!candidate.exists()) return slashes(candidate.absolutePath)
            val canonical = try {
                slashes(candidate.canonicalPath)
            } catch (_: Exception) {
                throw CommandViolation("unresolvable symlink")
            }
            assertInside(rootPath, canonical)
            return canonical
        }
        val parent = candidate.parentFile ?: throw CommandViolation("parent directory does not exist")
        if (!parent.isDirectory) throw CommandViolation("parent directory does not exist")
        val canonicalParent = try {
            slashes(parent.canonicalPath)
        } catch (_: Exception) {
            throw CommandViolation("unresolvable symlink")
        }
        assertInside(rootPath, canonicalParent)
        return slashes(candidate.absolutePath)
    }

    private fun assertInside(rootPath: String, candidate: String) {
        if (candidate != rootPath && !candidate.startsWith("$rootPath/")) {
            throw CommandViolation("path escapes the chat sandbox")
        }
    }

    private fun displayPath(rootPath: String, path: String): String {
        val normalized = slashes(path)
        return if (normalized.startsWith("$rootPath/")) {
            "/${normalized.substring(rootPath.length + 1)}"
        } else {
            normalized
        }
    }

    private fun helpText(): String = """
Safe commands (no shell, no OS processes):
  help                 show this list
  pwd                  print the chat sandbox root
  ls [path]            list files and folders
  cat <file>           print a text file (max 256 KiB)
  mkdir <dir>          create a folder
  rm [-r] <path>       delete a file, or a folder with -r
  echo <text>          print text
  sha256 <file>        print the SHA-256 of a file
  date                 UTC timestamp
  whoami               this device's alias

Everything runs inside this chat's private folder. Executables are refused.
    """.trimIndent()

    private fun ls(rootPath: String, args: List<String>): String {
        if (args.size > 1) return "usage: ls [path]"
        val path = if (args.isEmpty()) rootPath else resolve(rootPath, args.first())
        val target = File(path)
        if (!target.exists()) return "ls: not found"
        if (!target.isDirectory) return displayPath(rootPath, path)
        val entries = (target.listFiles()?.toList() ?: emptyList())
            .sortedBy { it.name.lowercase(Locale.US) }
        if (entries.isEmpty()) return ""
        val lines = mutableListOf<String>()
        for (entry in entries.take(MAX_ENTRIES)) {
            if (entry.isDirectory) {
                lines.add("${entry.name}/")
            } else {
                lines.add("${entry.name}  (${entry.length()} B)")
            }
        }
        if (entries.size > MAX_ENTRIES) lines.add("… truncated")
        return lines.joinToString("\n")
    }

    private fun cat(rootPath: String, args: List<String>): String {
        if (args.size != 1) return "usage: cat <file>"
        val path = resolve(rootPath, args.first())
        val file = File(path)
        if (!file.isFile) return "cat: not a file"
        val risky = riskyFileReason(path)
        if (risky != null) throw CommandViolation("refused to read a risky file: $risky")
        if (file.length() > MAX_READ) return "cat: file is larger than 256 KiB"
        return String(file.readBytes(), StandardCharsets.UTF_8)
    }

    private fun mkdir(rootPath: String, args: List<String>): String {
        if (args.size != 1) return "usage: mkdir <dir>"
        val path = resolve(rootPath, args.first(), mustExist = false)
        val dir = File(path)
        if (!dir.mkdir()) return "mkdir: could not create ${displayPath(rootPath, path)}"
        return "created ${displayPath(rootPath, path)}"
    }

    private fun rm(rootPath: String, args: List<String>): String {
        var recursive = false
        val paths = mutableListOf<String>()
        for (arg in args) {
            if (arg == "-r" || arg == "-rf" || arg == "--recursive") {
                recursive = true
            } else {
                paths.add(arg)
            }
        }
        if (paths.size != 1) return "usage: rm [-r] <path>"
        val path = resolve(rootPath, paths.first())
        if (path == rootPath) throw CommandViolation("refusing to delete the sandbox root")
        val target = File(path)
        if (!target.exists()) return "rm: not found"
        if (target.isDirectory) {
            if (!recursive) return "rm: is a directory (use -r)"
            target.deleteRecursively()
        } else {
            target.delete()
        }
        return "removed ${displayPath(rootPath, path)}"
    }

    private fun sha256(rootPath: String, args: List<String>): String {
        if (args.size != 1) return "usage: sha256 <file>"
        val path = resolve(rootPath, args.first())
        val file = File(path)
        if (!file.isFile) return "sha256: not a file"
        val risky = riskyFileReason(path)
        if (risky != null) throw CommandViolation("refused to hash a risky file: $risky")
        return hashFile(path)
    }

    private fun utcIsoNow(): String {
        val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }
        return fmt.format(Date())
    }

    private fun truncate(value: String): String =
        if (value.length <= MAX_OUTPUT) value else "${value.substring(0, MAX_OUTPUT)}\n… truncated"

    companion object {
        private const val MAX_INPUT = 512
        private const val MAX_OUTPUT = 32 * 1024
        private const val MAX_READ = 256 * 1024
        private const val MAX_ENTRIES = 200

        private val CONTROL_CHARS = Regex("""[\x00-\x08\x0b\x0c\x0e-\x1f]""")
        private val SHELL_METACHARS = Regex("""[;&|<>`$]""")
        private val WINDOWS_DRIVE = Regex("""^[A-Za-z]:""")
        private val INVALID_PATH_CHARS = Regex("""[\x00-\x1f<>:"|?*]""")

        private val ALLOWED = setOf(
            "help", "pwd", "ls", "cat", "mkdir", "rm", "echo", "sha256", "date", "whoami",
        )

        private val ESCAPE_ATTEMPTS = setOf(
            "sh", "bash", "zsh", "fish", "cmd", "powershell", "pwsh",
            "python", "python3", "node", "ruby", "perl", "php",
            "exec", "eval", "system", "curl", "wget", "nc", "netcat",
            "ssh", "scp", "chmod", "chown", "sudo",
        )

        private fun slashes(path: String): String = path.replace('\\', '/')
    }
}
