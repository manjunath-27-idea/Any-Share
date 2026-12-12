package com.peershare.peershare_app.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.AttachFile
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.DoneAll
import androidx.compose.material.icons.filled.Fingerprint
import androidx.compose.material.icons.filled.Schedule
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.GppBad
import androidx.compose.material.icons.outlined.InsertDriveFile
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.VerifiedUser
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import com.peershare.peershare_app.core.Attachment
import com.peershare.peershare_app.core.Contact
import com.peershare.peershare_app.core.Message
import com.peershare.peershare_app.core.MessageStatus
import com.peershare.peershare_app.core.formatBytes
import com.peershare.peershare_app.core.pairingSas
import com.peershare.peershare_app.ui.theme.OnlineGreen
import kotlinx.coroutines.launch
import java.io.File
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ChatScreen(
    peerId: String,
    uiState: AppUiState,
    viewModel: AppViewModel,
    onBack: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val snackbarHostState = remember { SnackbarHostState() }
    val listState = rememberLazyListState()

    val contact = uiState.contact(peerId)
    val alias = contact?.alias ?: "Device"
    val online = uiState.isOnline(peerId)
    val messages = uiState.messagesFor(peerId)

    var textInput by remember { mutableStateOf("") }
    var sending by remember { mutableStateOf(false) }
    var showVerifyDialog by remember { mutableStateOf(false) }
    var showCommandsDialog by remember { mutableStateOf(false) }
    var openPathDialog by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(peerId) {
        viewModel.loadMessages(peerId)
    }

    LaunchedEffect(messages.size) {
        if (messages.isNotEmpty()) {
            listState.animateScrollToItem(messages.lastIndex)
        }
    }

    val filePicker = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenMultipleDocuments(),
    ) { uris ->
        if (uris.isEmpty()) return@rememberLauncherForActivityResult
        scope.launch {
            try {
                viewModel.sendUris(peerId, uris)
            } catch (e: Exception) {
                snackbarHostState.showSnackbar("Attachment failed: ${viewModel.describeError(e)}")
            }
        }
    }

    fun sendCurrent() {
        val value = textInput.trimEnd()
        if (value.isBlank() || sending) return
        scope.launch {
            sending = true
            try {
                textInput = ""
                viewModel.sendText(peerId, value)
            } catch (e: Exception) {
                snackbarHostState.showSnackbar("Could not send: ${viewModel.describeError(e)}")
            } finally {
                sending = false
            }
        }
    }

    Scaffold(
        snackbarHost = { SnackbarHost(snackbarHostState) },
        topBar = {
            TopAppBar(
                navigationIcon = {
                    IconButton(
                        onClick = onBack,
                        modifier = Modifier.testTag("chat_back_button"),
                    ) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
                title = {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box(
                            modifier = Modifier
                                .size(34.dp)
                                .clip(CircleShape)
                                .background(MaterialTheme.colorScheme.primaryContainer),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                text = alias.firstOrNull()?.uppercase() ?: "?",
                                color = MaterialTheme.colorScheme.onPrimaryContainer,
                                style = MaterialTheme.typography.titleSmall,
                            )
                        }
                        Spacer(Modifier.width(10.dp))
                        Column {
                            Text(
                                text = alias,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                style = MaterialTheme.typography.titleMedium,
                            )
                            Text(
                                text = when {
                                    online -> "Online · pinned TLS"
                                    contact == null -> "Unknown device"
                                    else -> "Offline · messages will queue"
                                },
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                },
                actions = {
                    if (contact != null && !contact.sasConfirmed) {
                        IconButton(
                            onClick = { showVerifyDialog = true },
                            modifier = Modifier.testTag("chat_verify_button"),
                        ) {
                            Icon(Icons.Outlined.VerifiedUser, contentDescription = "Verify safety code")
                        }
                    }
                    IconButton(
                        enabled = contact != null,
                        onClick = { showCommandsDialog = true },
                        modifier = Modifier.testTag("chat_commands_button"),
                    ) {
                        Icon(
                            imageVector = if (contact?.commandsIsolated == true) {
                                Icons.Outlined.GppBad
                            } else {
                                Icons.Filled.Terminal
                            },
                            contentDescription = "Command execution settings",
                            tint = when {
                                contact?.commandsIsolated == true -> MaterialTheme.colorScheme.error
                                contact?.commandsEnabled == true -> MaterialTheme.colorScheme.primary
                                else -> MaterialTheme.colorScheme.onSurface
                            },
                        )
                    }
                    IconButton(
                        onClick = {
                            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                            cm.setPrimaryClip(ClipData.newPlainText("Device ID", peerId))
                            scope.launch { snackbarHostState.showSnackbar("Device id copied") }
                        },
                        modifier = Modifier.testTag("chat_copy_id_button"),
                    ) {
                        Icon(Icons.Filled.Fingerprint, contentDescription = "Copy device id")
                    }
                },
            )
        },
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .imePadding(),
        ) {
            if (contact != null && (contact.commandsEnabled || contact.commandsIsolated)) {
                CommandBanner(
                    contact = contact,
                    onConfigure = { showCommandsDialog = true },
                )
            }

            if (messages.isEmpty()) {
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth()
                        .padding(32.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Icon(
                            imageVector = Icons.Outlined.Lock,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.outline,
                            modifier = Modifier.size(48.dp),
                        )
                        Spacer(Modifier.height(16.dp))
                        Text(
                            text = "End-to-end LAN chat with $alias",
                            style = MaterialTheme.typography.titleMedium,
                            textAlign = TextAlign.Center,
                        )
                        Spacer(Modifier.height(8.dp))
                        Text(
                            text = "Messages and files travel directly over pinned TLS and never touch a server. Multiline text, emoji, images, GIFs and any file type are supported.",
                            style = MaterialTheme.typography.bodyMedium,
                            textAlign = TextAlign.Center,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            } else {
                LazyColumn(
                    state = listState,
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth(),
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 14.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    itemsIndexed(messages, key = { _, m -> m.id }) { index, msg ->
                        val prev = if (index == 0) null else messages[index - 1]
                        val showDay = prev == null || !sameDay(prev.createdAt, msg.createdAt)
                        if (showDay) {
                            DayDivider(milliseconds = msg.createdAt)
                        }
                        MessageBubble(
                            message = msg,
                            quarantined = uiState.transferFileFor(msg.attachment)?.quarantined == true,
                            onOpenPath = { openPathDialog = it },
                        )
                    }
                }
            }

            ComposerBar(
                value = textInput,
                onValueChange = { textInput = it },
                sending = sending,
                commandsEnabled = contact?.commandsEnabled == true,
                onSend = ::sendCurrent,
                onAttach = { filePicker.launch(arrayOf("*/*")) },
            )
        }
    }

    if (showVerifyDialog && contact != null) {
        val sas = pairingSas(uiState.deviceId, contact.deviceId)
        AlertDialog(
            onDismissRequest = { showVerifyDialog = false },
            title = { Text("Verify $alias") },
            text = {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text("Confirm this code matches the other device.")
                    Spacer(Modifier.height(16.dp))
                    SelectionContainer {
                        Text(
                            text = sas,
                            style = MaterialTheme.typography.displaySmall.copy(
                                letterSpacing = 8.sp,
                                fontWeight = FontWeight.Bold,
                            ),
                        )
                    }
                }
            },
            dismissButton = {
                TextButton(onClick = { showVerifyDialog = false }) { Text("Close") }
            },
            confirmButton = {
                Button(
                    onClick = {
                        viewModel.confirmSas(contact.deviceId)
                        showVerifyDialog = false
                    },
                ) {
                    Text("Matches")
                }
            },
        )
    }

    if (showCommandsDialog && contact != null) {
        CommandConfigDialog(
            contact = contact,
            onConfirmToggle = { enable ->
                viewModel.setCommandsEnabled(contact.deviceId, enable, acknowledgeRisk = enable)
                showCommandsDialog = false
            },
            onDismiss = { showCommandsDialog = false },
        )
    }

    openPathDialog?.let { path ->
        AlertDialog(
            onDismissRequest = { openPathDialog = null },
            title = { Text("Attachment") },
            text = { SelectionContainer { Text(path) } },
            confirmButton = {
                TextButton(onClick = { openPathDialog = null }) { Text("Close") }
            },
        )
    }
}

@Composable
private fun CommandBanner(
    contact: Contact,
    onConfigure: () -> Unit,
) {
    val isolated = contact.commandsIsolated
    val bg = if (isolated) MaterialTheme.colorScheme.errorContainer else MaterialTheme.colorScheme.primaryContainer
    val fg = if (isolated) MaterialTheme.colorScheme.onErrorContainer else MaterialTheme.colorScheme.onPrimaryContainer

    Surface(color = bg, modifier = Modifier.fillMaxWidth()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 12.dp, end = 6.dp, top = 6.dp, bottom = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = if (isolated) Icons.Outlined.GppBad else Icons.Filled.Terminal,
                contentDescription = null,
                tint = fg,
                modifier = Modifier.size(20.dp),
            )
            Spacer(Modifier.width(10.dp))
            Text(
                text = if (isolated) {
                    "Command execution is isolated: ${contact.commandsIsolationReason ?: "policy violation"}"
                } else {
                    "Command execution is ON for this chat. Sandboxed /run only."
                },
                color = fg,
                fontSize = 12.5.sp,
                modifier = Modifier.weight(1f),
            )
            TextButton(onClick = onConfigure) {
                Text(if (isolated) "Review" else "Turn off")
            }
        }
    }
}

@Composable
private fun MessageBubble(
    message: Message,
    quarantined: Boolean,
    onOpenPath: (String) -> Unit,
) {
    val mine = message.isOutgoing
    val scheme = MaterialTheme.colorScheme
    val bubbleColor = if (mine) scheme.primaryContainer else scheme.surfaceContainerHighest
    val shape = RoundedCornerShape(
        topStart = 16.dp,
        topEnd = 16.dp,
        bottomStart = if (mine) 16.dp else 4.dp,
        bottomEnd = if (mine) 4.dp else 16.dp,
    )

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 2.dp),
        contentAlignment = if (mine) Alignment.CenterEnd else Alignment.CenterStart,
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = 310.dp)
                .clip(shape)
                .background(bubbleColor)
                .padding(horizontal = 14.dp, vertical = 10.dp),
        ) {
            if (message.text.isNotBlank()) {
                SelectionContainer {
                    Text(
                        text = message.text,
                        style = MaterialTheme.typography.bodyLarge,
                    )
                }
            }
            if (message.attachment != null) {
                Spacer(Modifier.height(6.dp))
                AttachmentView(
                    attachment = message.attachment,
                    quarantined = quarantined,
                    onOpenPath = onOpenPath,
                )
            }
            Spacer(Modifier.height(4.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = formatTime(message.createdAt),
                    style = MaterialTheme.typography.labelSmall,
                    color = scheme.onSurfaceVariant,
                )
                if (mine) {
                    Spacer(Modifier.width(6.dp))
                    StatusIcon(message.status)
                }
            }
        }
    }
}

@Composable
private fun StatusIcon(status: MessageStatus) {
    val color = MaterialTheme.colorScheme.onSurfaceVariant
    when (status) {
        MessageStatus.QUEUED, MessageStatus.SENDING -> {
            Icon(Icons.Filled.Schedule, contentDescription = "Queued", tint = color, modifier = Modifier.size(13.dp))
        }
        MessageStatus.SENT -> {
            Icon(Icons.Filled.Check, contentDescription = "Sent", tint = color, modifier = Modifier.size(15.dp))
        }
        MessageStatus.DELIVERED -> {
            Icon(Icons.Filled.DoneAll, contentDescription = "Delivered", tint = OnlineGreen, modifier = Modifier.size(15.dp))
        }
        MessageStatus.FAILED -> {
            Icon(
                Icons.Outlined.ErrorOutline,
                contentDescription = "Failed",
                tint = MaterialTheme.colorScheme.error,
                modifier = Modifier.size(15.dp),
            )
        }
    }
}

@Composable
private fun AttachmentView(
    attachment: Attachment,
    quarantined: Boolean,
    onOpenPath: (String) -> Unit,
) {
    val path = attachment.localPath
    val file = path?.let { File(it) }
    val isImage = !quarantined && file != null && file.exists() && isImageName(attachment.fileName)

    if (isImage) {
        AsyncImage(
            model = file,
            contentDescription = attachment.fileName,
            contentScale = ContentScale.Crop,
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(max = 240.dp)
                .clip(RoundedCornerShape(12.dp))
                .clickable { onOpenPath(path!!) },
        )
        return
    }

    val scheme = MaterialTheme.colorScheme
    Row(
        modifier = Modifier
            .clip(RoundedCornerShape(10.dp))
            .background(scheme.surface.copy(alpha = 0.7f))
            .clickable(enabled = path != null) { path?.let(onOpenPath) }
            .padding(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            imageVector = if (quarantined) Icons.Outlined.GppBad else Icons.Outlined.InsertDriveFile,
            contentDescription = null,
            tint = if (quarantined) scheme.error else scheme.onSurface,
        )
        Spacer(Modifier.width(10.dp))
        Column {
            Text(
                text = attachment.fileName,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = if (quarantined) {
                    "${formatBytes(attachment.size)} · quarantined, do not run"
                } else {
                    "${formatBytes(attachment.size)} · ${if (path == null) "transferring…" else "saved"}"
                },
                style = MaterialTheme.typography.bodySmall,
                color = if (quarantined) scheme.error else scheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun ComposerBar(
    value: String,
    onValueChange: (String) -> Unit,
    sending: Boolean,
    commandsEnabled: Boolean,
    onSend: () -> Unit,
    onAttach: () -> Unit,
) {
    val scheme = MaterialTheme.colorScheme
    Surface(
        color = scheme.surface,
        modifier = Modifier
            .fillMaxWidth()
            .navigationBarsPadding(),
    ) {
        Column {
            HorizontalDivider(color = scheme.outlineVariant.copy(alpha = 0.5f))
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 10.dp, vertical = 8.dp),
                verticalAlignment = Alignment.Bottom,
            ) {
                IconButton(
                    onClick = onAttach,
                    modifier = Modifier.testTag("chat_attach_button"),
                ) {
                    Icon(Icons.Filled.AttachFile, contentDescription = "Attach file")
                }
                TextField(
                    value = value,
                    onValueChange = onValueChange,
                    placeholder = {
                        Text(
                            if (commandsEnabled) {
                                "Message… or /run help for the safe command list"
                            } else {
                                "Message, emoji or paste text…"
                            },
                        )
                    },
                    maxLines = 6,
                    shape = RoundedCornerShape(22.dp),
                    colors = TextFieldDefaults.colors(
                        focusedContainerColor = scheme.surfaceContainerHighest.copy(alpha = 0.6f),
                        unfocusedContainerColor = scheme.surfaceContainerHighest.copy(alpha = 0.6f),
                        focusedIndicatorColor = Color.Transparent,
                        unfocusedIndicatorColor = Color.Transparent,
                    ),
                    modifier = Modifier
                        .weight(1f)
                        .testTag("chat_message_input"),
                )
                Spacer(Modifier.width(8.dp))
                FilledIconButton(
                    enabled = !sending,
                    onClick = onSend,
                    modifier = Modifier
                        .size(48.dp)
                        .testTag("chat_send_button"),
                ) {
                    if (sending) {
                        CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                    } else {
                        Icon(Icons.AutoMirrored.Filled.Send, contentDescription = "Send message")
                    }
                }
            }
        }
    }
}

@Composable
private fun CommandConfigDialog(
    contact: Contact,
    onConfirmToggle: (Boolean) -> Unit,
    onDismiss: () -> Unit,
) {
    val enabled = contact.commandsEnabled
    var acknowledged by remember { mutableStateOf(false) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = {
            Text(
                if (enabled) "Turn off command execution?" else "Let ${contact.alias} run commands here?",
            )
        },
        text = {
            Column(
                modifier = Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (contact.commandsIsolated) {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(8.dp))
                            .background(MaterialTheme.colorScheme.errorContainer)
                            .padding(10.dp),
                    ) {
                        Text(
                            text = "Commands were isolated after a policy violation: ${contact.commandsIsolationReason ?: "unknown reason"}. They stay blocked until you re-enable them here.",
                            color = MaterialTheme.colorScheme.onErrorContainer,
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }
                if (enabled) {
                    Text(
                        "The other device will no longer be able to run commands in this chat. Normal messages and file transfer continue to work.",
                    )
                } else {
                    Text(
                        "This lets ${contact.alias} send /run commands that execute inside a private per-chat sandbox on THIS device. It is off by default and is not enabled by pairing.",
                    )
                    Text("• No shell and no OS processes are started.")
                    Text("• Fixed allow-list: ls, cat, mkdir, rm, sha256, echo, date, pwd, whoami, help.")
                    Text("• Absolute paths, .. traversal, symlink escapes, shell syntax and executables are refused.")
                    Text("• Any violation immediately disables commands and isolates the chat until you review it.")
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { acknowledged = !acknowledged }
                            .padding(top = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Checkbox(
                            checked = acknowledged,
                            onCheckedChange = { acknowledged = it },
                            modifier = Modifier.testTag("commands_ack_checkbox"),
                        )
                        Spacer(Modifier.width(8.dp))
                        Text(
                            text = "I understand this gives this contact a way to run allow-listed commands on this device.",
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Cancel") }
        },
        confirmButton = {
            Button(
                enabled = enabled || acknowledged,
                onClick = { onConfirmToggle(!enabled) },
                colors = if (enabled) {
                    ButtonDefaults.buttonColors()
                } else {
                    ButtonDefaults.buttonColors(
                        containerColor = MaterialTheme.colorScheme.error,
                        contentColor = MaterialTheme.colorScheme.onError,
                    )
                },
                modifier = Modifier.testTag("commands_confirm_button"),
            ) {
                Text(if (enabled) "Disable" else "Enable for this chat")
            }
        },
    )
}

@Composable
private fun DayDivider(milliseconds: Long) {
    val cal = Calendar.getInstance().apply { timeInMillis = milliseconds }
    val today = Calendar.getInstance()
    val yesterday = Calendar.getInstance().apply { add(Calendar.DAY_OF_YEAR, -1) }
    val label = when {
        sameCalendarDay(cal, today) -> "Today"
        sameCalendarDay(cal, yesterday) -> "Yesterday"
        else -> "${cal.get(Calendar.DAY_OF_MONTH)}/${cal.get(Calendar.MONTH) + 1}/${cal.get(Calendar.YEAR)}"
    }
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 10.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.outline,
        )
    }
}

private fun sameCalendarDay(a: Calendar, b: Calendar): Boolean =
    a.get(Calendar.YEAR) == b.get(Calendar.YEAR) &&
        a.get(Calendar.DAY_OF_YEAR) == b.get(Calendar.DAY_OF_YEAR)

private fun sameDay(aMs: Long, bMs: Long): Boolean {
    val a = Calendar.getInstance().apply { timeInMillis = aMs }
    val b = Calendar.getInstance().apply { timeInMillis = bMs }
    return sameCalendarDay(a, b)
}

private fun formatTime(ms: Long): String =
    SimpleDateFormat("HH:mm", Locale.US).format(Date(ms))

private fun isImageName(name: String): Boolean {
    val lower = name.lowercase(Locale.US)
    return lower.endsWith(".png") ||
        lower.endsWith(".jpg") ||
        lower.endsWith(".jpeg") ||
        lower.endsWith(".webp") ||
        lower.endsWith(".gif")
}
