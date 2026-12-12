package com.peershare.peershare_app.core

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.charset.StandardCharsets
import java.util.Locale

class Store private constructor(val root: String) {
    private val contactsMap = mutableMapOf<String, Contact>()
    private val messagesMap = mutableMapOf<String, MutableList<Message>>()
    private val messageIndex = mutableMapOf<String, Message>()
    private val transfersMap = mutableMapOf<String, TransferJob>()
    private val syncCursorMap = mutableMapOf<String, String>()
    @Volatile var settings: Settings = Settings()

    private val messagesDir: File get() = File(root, "messages")
    private val transfersDir: File get() = File(root, "transfers")
    private val contactsFile: File get() = File(root, "contacts.json")
    private val settingsFile: File get() = File(root, "settings.json")
    private val syncFile: File get() = File(root, "sync.json")

    private fun loadAll() {
        File(root).mkdirs()
        messagesDir.mkdirs()
        transfersDir.mkdirs()
        loadContacts()
        loadSettings()
        loadTransfers()
        loadMessages()
        loadSync()
    }

    private fun loadContacts() {
        if (!contactsFile.exists()) return
        try {
            val json = JSONObject(contactsFile.readText(StandardCharsets.UTF_8))
            val arr = json.optJSONArray("contacts") ?: return
            for (i in 0 until arr.length()) {
                val c = Contact.fromJson(arr.getJSONObject(i))
                contactsMap[c.deviceId] = c
            }
        } catch (_: Exception) {
        }
    }

    private fun loadSettings() {
        if (!settingsFile.exists()) return
        try {
            settings = Settings.fromJson(JSONObject(settingsFile.readText(StandardCharsets.UTF_8)))
        } catch (_: Exception) {
        }
    }

    private fun loadTransfers() {
        val files = transfersDir.listFiles() ?: return
        for (file in files) {
            if (!file.isFile || !file.name.endsWith(".json")) continue
            try {
                val job = TransferJob.fromJson(JSONObject(file.readText(StandardCharsets.UTF_8)))
                transfersMap[job.id] = job
            } catch (_: Exception) {
            }
        }
    }

    private fun loadMessages() {
        val files = messagesDir.listFiles() ?: return
        for (file in files) {
            if (!file.isFile || !file.name.endsWith(".jsonl")) continue
            val peerId = file.name.removeSuffix(".jsonl")
            val list = mutableListOf<Message>()
            for (line in file.readLines(StandardCharsets.UTF_8)) {
                if (line.isBlank()) continue
                try {
                    val msg = Message.fromJson(JSONObject(line))
                    list.add(msg)
                    messageIndex[msg.id] = msg
                } catch (_: Exception) {
                }
            }
            list.sortWith(compareBy { Hlc.tryParse(it.hlc) ?: Hlc(it.createdAt, 0, "") })
            messagesMap[peerId] = list
        }
    }

    private fun loadSync() {
        if (!syncFile.exists()) return
        try {
            val json = JSONObject(syncFile.readText(StandardCharsets.UTF_8))
            for (key in json.keys()) {
                syncCursorMap[key] = json.optString(key, "")
            }
        } catch (_: Exception) {
        }
    }

    @Synchronized
    fun contacts(): List<Contact> =
        contactsMap.values.sortedBy { it.alias.lowercase(Locale.US) }

    @Synchronized
    fun contact(deviceId: String): Contact? = contactsMap[deviceId]

    @Synchronized
    fun isTrusted(deviceId: String): Boolean {
        val c = contactsMap[deviceId] ?: return false
        return c.trusted && !c.blocked
    }

    @Synchronized
    fun saveContact(contact: Contact) {
        contactsMap[contact.deviceId] = contact
        persistContacts()
    }

    @Synchronized
    fun removeContact(deviceId: String) {
        contactsMap.remove(deviceId)
        persistContacts()
    }

    private fun persistContacts() {
        val arr = JSONArray().apply { contactsMap.values.forEach { put(it.toJson()) } }
        val json = JSONObject().apply {
            put("version", 1)
            put("contacts", arr)
        }
        atomicWriteString(contactsFile.absolutePath, json.toString(2))
    }

    @Synchronized
    fun saveSettings() {
        atomicWriteString(settingsFile.absolutePath, settings.toJson().toString(2))
    }

    @Synchronized
    fun messagesFor(peerId: String): List<Message> =
        messagesMap[peerId]?.toList() ?: emptyList()

    @Synchronized
    fun messageById(id: String): Message? = messageIndex[id]

    private fun messagesFile(peerId: String): File = File(messagesDir, "$peerId.jsonl")

    @Synchronized
    fun addMessage(message: Message) {
        if (messageIndex.containsKey(message.id)) return
        val list = messagesMap.getOrPut(message.peerId) { mutableListOf() }
        list.add(message)
        list.sortWith(compareBy { Hlc.tryParse(it.hlc) ?: Hlc(it.createdAt, 0, "") })
        messageIndex[message.id] = message
        val file = messagesFile(message.peerId)
        file.parentFile?.mkdirs()
        file.appendText("${message.toJson()}\n", StandardCharsets.UTF_8)
    }

    @Synchronized
    fun updateMessage(message: Message) {
        messageIndex[message.id] = message
        val list = messagesMap[message.peerId] ?: return
        val idx = list.indexOfFirst { it.id == message.id }
        if (idx >= 0) list[idx] = message
        rewriteMessages(message.peerId)
    }

    @Synchronized
    fun deleteMessages(peerId: String) {
        val removed = messagesMap.remove(peerId).orEmpty()
        for (m in removed) messageIndex.remove(m.id)
        val file = messagesFile(peerId)
        if (file.exists()) file.delete()
    }

    private fun rewriteMessages(peerId: String) {
        val list = messagesMap[peerId].orEmpty()
        val body = if (list.isEmpty()) "" else list.joinToString("\n") { it.toJson().toString() } + "\n"
        atomicWriteString(messagesFile(peerId).absolutePath, body)
    }

    @Synchronized
    fun transfers(): List<TransferJob> =
        transfersMap.values.sortedByDescending { it.createdAt }

    @Synchronized
    fun transfer(id: String): TransferJob? = transfersMap[id]

    @Synchronized
    fun saveTransfer(job: TransferJob) {
        transfersMap[job.id] = job
        atomicWriteString(File(transfersDir, "${job.id}.json").absolutePath, job.toJson().toString(2))
    }

    @Synchronized
    fun deleteTransfer(id: String) {
        transfersMap.remove(id)
        val file = File(transfersDir, "$id.json")
        if (file.exists()) file.delete()
    }

    @Synchronized
    fun syncCursor(peerId: String): String? = syncCursorMap[peerId]

    @Synchronized
    fun setSyncCursor(peerId: String, hlc: String) {
        syncCursorMap[peerId] = hlc
        val json = JSONObject().apply {
            syncCursorMap.forEach { (k, v) -> put(k, v) }
        }
        atomicWriteString(syncFile.absolutePath, json.toString(2))
    }

    companion object {
        fun open(root: String): Store = Store(root).apply { loadAll() }
    }
}
