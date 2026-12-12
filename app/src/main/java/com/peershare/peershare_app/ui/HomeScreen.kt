package com.peershare.peershare_app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.AddLink
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.DevicesOther
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.Error
import androidx.compose.material.icons.filled.GppBad
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.QrCode2
import androidx.compose.material.icons.filled.Radar
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material.icons.filled.Upload
import androidx.compose.material.icons.filled.VerifiedUser
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.Hub
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.PeopleOutline
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.WifiOff
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.peershare.peershare_app.core.Contact
import com.peershare.peershare_app.core.DiscoveredPeer
import com.peershare.peershare_app.core.TransferDirection
import com.peershare.peershare_app.core.TransferJob
import com.peershare.peershare_app.core.TransferStatus
import com.peershare.peershare_app.core.formatBytes
import com.peershare.peershare_app.core.pairingSas
import com.peershare.peershare_app.core.relativeTime
import com.peershare.peershare_app.core.shortId
import com.peershare.peershare_app.ui.theme.OnlineGreen
import com.peershare.peershare_app.ui.theme.StoppedOrange
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen(
    uiState: AppUiState,
    viewModel: AppViewModel,
    onOpenChat: (String) -> Unit,
    onOpenSettings: () -> Unit,
    onShowMyCode: () -> Unit,
    onShowPairDialog: (DiscoveredPeer?) -> Unit,
    onShowManualAdd: () -> Unit,
) {
    var verifyContact by remember { mutableStateOf<Contact?>(null) }
    var forgetContact by remember { mutableStateOf<Contact?>(null) }
    var savedPathDialog by remember { mutableStateOf<String?>(null) }
    var refreshing by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(
                            imageVector = Icons.Outlined.Hub,
                            contentDescription = null,
                        )
                        Spacer(Modifier.width(10.dp))
                        Text("Any-Share")
                    }
                },
                actions = {
                    IconButton(
                        enabled = uiState.running,
                        onClick = { viewModel.retry() },
                        modifier = Modifier.testTag("home_retry_button"),
                    ) {
                        Icon(Icons.Filled.Sync, contentDescription = "Retry queued work")
                    }
                    IconButton(
                        onClick = onOpenSettings,
                        modifier = Modifier.testTag("home_settings_button"),
                    ) {
                        Icon(Icons.Outlined.Settings, contentDescription = "Settings")
                    }
                },
            )
        },
        floatingActionButton = {
            if (uiState.running) {
                ExtendedFloatingActionButton(
                    onClick = onShowMyCode,
                    icon = { Icon(Icons.Filled.QrCode2, contentDescription = null) },
                    text = { Text("My code") },
                    modifier = Modifier.testTag("home_my_code_fab"),
                )
            }
        },
    ) { padding ->
        when {
            uiState.starting -> {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(padding),
                    contentAlignment = Alignment.Center,
                ) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        CircularProgressIndicator()
                        Spacer(Modifier.height(16.dp))
                        Text("Starting local service…")
                    }
                }
            }

            uiState.fatalError != null -> {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(padding)
                        .padding(32.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Icon(
                            imageVector = Icons.Outlined.ErrorOutline,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.error,
                            modifier = Modifier.size(48.dp),
                        )
                        Spacer(Modifier.height(16.dp))
                        Text(
                            text = "Any-Share could not start",
                            style = MaterialTheme.typography.titleLarge,
                        )
                        Spacer(Modifier.height(8.dp))
                        Text(
                            text = uiState.fatalError,
                            textAlign = TextAlign.Center,
                        )
                        Spacer(Modifier.height(8.dp))
                        Text(
                            text = "If the port is already in use, close the conflicting app or retry.",
                            textAlign = TextAlign.Center,
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }
            }

            else -> {
                val recentTransfers = remember(uiState.transfers) { uiState.transfers.take(6) }
                PullToRefreshBox(
                    isRefreshing = refreshing,
                    onRefresh = {
                        scope.launch {
                            refreshing = true
                            viewModel.retry()
                            delay(400)
                            refreshing = false
                        }
                    },
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(padding),
                ) {
                    Box(
                        modifier = Modifier.fillMaxSize(),
                        contentAlignment = Alignment.TopCenter,
                    ) {
                        LazyColumn(
                            modifier = Modifier
                                .fillMaxSize()
                                .widthIn(max = 720.dp),
                            contentPadding = PaddingValues(start = 16.dp, top = 12.dp, end = 16.dp, bottom = 96.dp),
                            verticalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            item(key = "identity") {
                                IdentityCard(
                                    uiState = uiState,
                                    onShowMyCode = onShowMyCode,
                                    onPairDevice = { onShowPairDialog(null) },
                                )
                            }

                            if (uiState.lastNotice != null) {
                                item(key = "notice") {
                                    NoticeCard(
                                        text = uiState.lastNotice,
                                        onDismiss = { viewModel.clearNotice() },
                                    )
                                }
                            }

                            if (uiState.isolationSuspected) {
                                item(key = "isolation") {
                                    Card(
                                        colors = CardDefaults.cardColors(
                                            containerColor = MaterialTheme.colorScheme.errorContainer,
                                        ),
                                    ) {
                                        Row(
                                            modifier = Modifier.padding(14.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                        ) {
                                            Icon(
                                                imageVector = Icons.Outlined.WifiOff,
                                                contentDescription = null,
                                                tint = MaterialTheme.colorScheme.onErrorContainer,
                                            )
                                            Spacer(Modifier.width(12.dp))
                                            Text(
                                                text = "No peers found yet. Many guest/enterprise Wi-Fi networks block multicast. Try a hotspot or add a device by address.",
                                                color = MaterialTheme.colorScheme.onErrorContainer,
                                                style = MaterialTheme.typography.bodyMedium,
                                            )
                                        }
                                    }
                                }
                            }

                            item(key = "contacts_header") {
                                Spacer(Modifier.height(8.dp))
                                SectionHeader(
                                    title = "Contacts",
                                    subtitle = if (uiState.contacts.isEmpty()) {
                                        "Pair a device to start chatting"
                                    } else {
                                        "${uiState.contacts.size} trusted device${if (uiState.contacts.size == 1) "" else "s"}"
                                    },
                                    action = {
                                        TextButton(
                                            onClick = { onShowPairDialog(null) },
                                            modifier = Modifier.testTag("contacts_pair_button"),
                                        ) {
                                            Icon(Icons.Filled.AddLink, contentDescription = null, modifier = Modifier.size(18.dp))
                                            Spacer(Modifier.width(6.dp))
                                            Text("Pair")
                                        }
                                    },
                                )
                            }

                            if (uiState.contacts.isEmpty()) {
                                item(key = "contacts_empty") {
                                    EmptySectionCard(
                                        icon = Icons.Outlined.PeopleOutline,
                                        text = "No contacts yet. Show your code or pair with a nearby device.",
                                    )
                                }
                            } else {
                                items(uiState.contacts, key = { "contact_${it.deviceId}" }) { contact ->
                                    ContactTile(
                                        contact = contact,
                                        online = uiState.isOnline(contact.deviceId),
                                        onOpenChat = {
                                            viewModel.loadMessages(contact.deviceId)
                                            onOpenChat(contact.deviceId)
                                        },
                                        onVerify = { verifyContact = contact },
                                        onForget = { forgetContact = contact },
                                    )
                                }
                            }

                            item(key = "nearby_header") {
                                Spacer(Modifier.height(8.dp))
                                SectionHeader(
                                    title = "Nearby",
                                    subtitle = when {
                                        !uiState.discoveryEnabled -> "Visible on LAN is off"
                                        uiState.nearby.isEmpty() -> "Listening for announcements"
                                        else -> "Devices visible on this network"
                                    },
                                    action = {
                                        IconButton(
                                            onClick = onShowManualAdd,
                                            modifier = Modifier.testTag("nearby_manual_add_button"),
                                        ) {
                                            Icon(Icons.Filled.Add, contentDescription = "Add by address")
                                        }
                                    },
                                )
                            }

                            if (uiState.nearby.isEmpty()) {
                                item(key = "nearby_empty") {
                                    EmptySectionCard(
                                        icon = if (uiState.discoveryEnabled) Icons.Filled.Radar else Icons.Outlined.WifiOff,
                                        text = if (uiState.discoveryEnabled) {
                                            "Searching for Any-Share devices on this LAN…"
                                        } else {
                                            "Turn on “Visible on LAN” in Settings, or add a device by address with +."
                                        },
                                    )
                                }
                            } else {
                                items(uiState.nearby, key = { "nearby_${it.key}" }) { peer ->
                                    NearbyTile(
                                        peer = peer,
                                        onClick = { onShowPairDialog(peer) },
                                    )
                                }
                            }

                            if (recentTransfers.isNotEmpty()) {
                                item(key = "transfers_header") {
                                    Spacer(Modifier.height(8.dp))
                                    SectionHeader(
                                        title = "Transfers",
                                        subtitle = "Recent and active",
                                    )
                                }
                                items(recentTransfers, key = { "transfer_${it.id}" }) { job ->
                                    TransferTile(
                                        job = job,
                                        peerAlias = uiState.contact(job.peerId)?.alias ?: "Device",
                                        onShowPath = { savedPathDialog = it },
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    verifyContact?.let { contact ->
        val sas = pairingSas(uiState.deviceId, contact.deviceId)
        AlertDialog(
            onDismissRequest = { verifyContact = null },
            title = { Text("Verify ${contact.alias}") },
            text = {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(
                        "Compare this safety code with the other device. It is derived from both pinned keys and never changes.",
                    )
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
                TextButton(onClick = { verifyContact = null }) { Text("Close") }
            },
            confirmButton = {
                Button(
                    onClick = {
                        viewModel.confirmSas(contact.deviceId)
                        verifyContact = null
                    },
                ) {
                    Text("Mark verified")
                }
            },
        )
    }

    forgetContact?.let { contact ->
        AlertDialog(
            onDismissRequest = { forgetContact = null },
            title = { Text("Forget ${contact.alias}?") },
            text = {
                Text(
                    "The pinned key and local chat history for this device will be deleted. You will need the pairing code again to reconnect.",
                )
            },
            dismissButton = {
                TextButton(onClick = { forgetContact = null }) { Text("Cancel") }
            },
            confirmButton = {
                Button(
                    onClick = {
                        viewModel.forget(contact.deviceId)
                        forgetContact = null
                    },
                ) {
                    Text("Forget")
                }
            },
        )
    }

    savedPathDialog?.let { path ->
        AlertDialog(
            onDismissRequest = { savedPathDialog = null },
            title = { Text("Saved file") },
            text = { SelectionContainer { Text(path) } },
            confirmButton = {
                TextButton(onClick = { savedPathDialog = null }) { Text("Close") }
            },
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun IdentityCard(
    uiState: AppUiState,
    onShowMyCode: () -> Unit,
    onPairDevice: () -> Unit,
) {
    val scheme = MaterialTheme.colorScheme
    val gradient = Brush.linearGradient(
        colors = listOf(scheme.primaryContainer, scheme.surfaceContainerHighest),
    )

    Card(
        shape = RoundedCornerShape(16.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .background(gradient)
                .padding(18.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(
                    modifier = Modifier
                        .size(52.dp)
                        .clip(CircleShape)
                        .background(scheme.primary),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = uiState.alias.firstOrNull()?.uppercase() ?: "?",
                        color = scheme.onPrimary,
                        style = MaterialTheme.typography.titleLarge,
                    )
                }
                Spacer(Modifier.width(14.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = uiState.alias.ifEmpty { "This device" },
                        style = MaterialTheme.typography.titleLarge,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Spacer(Modifier.height(2.dp))
                    Text(
                        text = "Device ${uiState.shortDeviceId} · port ${uiState.port}",
                        style = MaterialTheme.typography.bodySmall,
                        color = scheme.onSurfaceVariant,
                    )
                }
                StatusPill(
                    label = if (uiState.running) "Online" else "Stopped",
                    color = if (uiState.running) OnlineGreen else StoppedOrange,
                )
            }
            Spacer(Modifier.height(14.dp))
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Button(
                    onClick = onShowMyCode,
                    modifier = Modifier.testTag("identity_show_code_button"),
                ) {
                    Icon(Icons.Filled.QrCode2, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Text("Show pairing code")
                }
                OutlinedButton(
                    onClick = onPairDevice,
                    modifier = Modifier.testTag("identity_pair_device_button"),
                ) {
                    Icon(Icons.Filled.Link, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Text("Pair device")
                }
            }
            Spacer(Modifier.height(10.dp))
            Text(
                text = "${if (uiState.discoveryEnabled) "Visible on LAN: ${uiState.discoveryStatus}" else "Visible on LAN: off"} · TLS 1.3 pinned · no internet required",
                style = MaterialTheme.typography.bodySmall,
                color = scheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun StatusPill(label: String, color: Color) {
    Row(
        modifier = Modifier
            .clip(RoundedCornerShape(20.dp))
            .background(color.copy(alpha = 0.16f))
            .padding(horizontal = 10.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            modifier = Modifier
                .size(8.dp)
                .clip(CircleShape)
                .background(color),
        )
        Spacer(Modifier.width(6.dp))
        Text(text = label, color = color, fontSize = 12.sp, fontWeight = FontWeight.Medium)
    }
}

@Composable
private fun NoticeCard(text: String, onDismiss: () -> Unit) {
    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.secondaryContainer),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(Icons.Outlined.Info, contentDescription = null)
            Spacer(Modifier.width(12.dp))
            Text(text = text, modifier = Modifier.weight(1f))
            IconButton(onClick = onDismiss) {
                Icon(Icons.Filled.Close, contentDescription = "Dismiss")
            }
        }
    }
}

@Composable
private fun SectionHeader(
    title: String,
    subtitle: String? = null,
    action: (@Composable () -> Unit)? = null,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(text = title, style = MaterialTheme.typography.titleMedium)
            if (subtitle != null) {
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        action?.invoke()
    }
}

@Composable
private fun EmptySectionCard(icon: ImageVector, text: String) {
    Card(
        colors = CardDefaults.cardColors(
            containerColor = MaterialTheme.colorScheme.surfaceContainerHighest.copy(alpha = 0.5f),
        ),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier.padding(20.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.outline,
            )
            Spacer(Modifier.width(14.dp))
            Text(text = text, style = MaterialTheme.typography.bodyMedium)
        }
    }
}

@Composable
private fun ContactTile(
    contact: Contact,
    online: Boolean,
    onOpenChat: () -> Unit,
    onVerify: () -> Unit,
    onForget: () -> Unit,
) {
    var menuExpanded by remember { mutableStateOf(false) }

    Card(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .clickable(onClick = onOpenChat)
            .testTag("contact_tile_${shortId(contact.deviceId)}"),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box {
                Box(
                    modifier = Modifier
                        .size(42.dp)
                        .clip(CircleShape)
                        .background(MaterialTheme.colorScheme.primaryContainer),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = contact.alias.firstOrNull()?.uppercase() ?: "?",
                        color = MaterialTheme.colorScheme.onPrimaryContainer,
                        style = MaterialTheme.typography.titleMedium,
                    )
                }
                Box(
                    modifier = Modifier
                        .size(12.dp)
                        .align(Alignment.BottomEnd)
                        .clip(CircleShape)
                        .background(if (online) OnlineGreen else Color.Gray)
                        .border(2.dp, MaterialTheme.colorScheme.surfaceContainerLow, CircleShape),
                )
            }
            Spacer(Modifier.width(14.dp))
            Column(modifier = Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        text = contact.alias,
                        style = MaterialTheme.typography.titleMedium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (contact.sasConfirmed) {
                        Spacer(Modifier.width(6.dp))
                        Icon(
                            imageVector = Icons.Filled.VerifiedUser,
                            contentDescription = "Safety code verified",
                            tint = OnlineGreen,
                            modifier = Modifier.size(16.dp),
                        )
                    }
                    if (contact.commandsEnabled || contact.commandsIsolated) {
                        Spacer(Modifier.width(6.dp))
                        Icon(
                            imageVector = if (contact.commandsIsolated) Icons.Filled.GppBad else Icons.Filled.Terminal,
                            contentDescription = "Command status",
                            tint = if (contact.commandsIsolated) {
                                MaterialTheme.colorScheme.error
                            } else {
                                MaterialTheme.colorScheme.primary
                            },
                            modifier = Modifier.size(16.dp),
                        )
                    }
                }
                Text(
                    text = "${if (online) "Online" else "Last seen ${relativeTime(contact.lastSeen)}"} · device ${shortId(contact.deviceId)}",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Box {
                IconButton(onClick = { menuExpanded = true }) {
                    Icon(Icons.Filled.MoreVert, contentDescription = "Contact options")
                }
                DropdownMenu(
                    expanded = menuExpanded,
                    onDismissRequest = { menuExpanded = false },
                ) {
                    DropdownMenuItem(
                        text = { Text("Open chat") },
                        onClick = {
                            menuExpanded = false
                            onOpenChat()
                        },
                    )
                    DropdownMenuItem(
                        text = { Text("Verify safety code") },
                        onClick = {
                            menuExpanded = false
                            onVerify()
                        },
                    )
                    DropdownMenuItem(
                        text = { Text("Forget device") },
                        onClick = {
                            menuExpanded = false
                            onForget()
                        },
                    )
                }
            }
        }
    }
}

@Composable
private fun NearbyTile(
    peer: DiscoveredPeer,
    onClick: () -> Unit,
) {
    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                modifier = Modifier
                    .size(40.dp)
                    .clip(CircleShape)
                    .background(MaterialTheme.colorScheme.secondaryContainer),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.Filled.DevicesOther, contentDescription = null)
            }
            Spacer(Modifier.width(14.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(text = peer.alias, style = MaterialTheme.typography.titleMedium)
                Text(
                    text = "${if (peer.trusted) "Known device" else "Not paired"} · ${peer.host}:${peer.port}",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            FilledTonalButton(onClick = onClick) {
                Text(if (peer.trusted) "Open" else "Pair")
            }
        }
    }
}

@Composable
private fun TransferTile(
    job: TransferJob,
    peerAlias: String,
    onShowPath: (String) -> Unit,
) {
    val done = job.status == TransferStatus.COMPLETED
    val failed = job.status == TransferStatus.FAILED
    val active = job.status == TransferStatus.TRANSFERRING ||
        job.status == TransferStatus.PREPARING ||
        job.status == TransferStatus.QUEUED
    val progress = if (done) 1f else job.progress

    val (icon, color) = when {
        done -> Icons.Filled.CheckCircle to OnlineGreen
        failed -> Icons.Filled.Error to MaterialTheme.colorScheme.error
        job.direction == TransferDirection.OUTGOING -> Icons.Filled.Upload to MaterialTheme.colorScheme.primary
        else -> Icons.Filled.Download to MaterialTheme.colorScheme.tertiary
    }
    val title = if (job.files.size == 1) job.files.first().name else "${job.files.size} files"
    val speed = if (active && job.transferredBytes > 0L) {
        "${formatBytes(job.transferredBytes)} of ${formatBytes(job.totalBytes)}"
    } else {
        "${formatBytes(job.totalBytes)} · ${job.status.wireName}"
    }

    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(modifier = Modifier.padding(14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(icon, contentDescription = null, tint = color)
                Spacer(Modifier.width(12.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(
                        text = "${if (job.direction == TransferDirection.OUTGOING) "To" else "From"} $peerAlias · $speed",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                if (done) {
                    val savedPath = job.files.firstOrNull()?.localPath
                    TextButton(
                        enabled = savedPath != null,
                        onClick = { savedPath?.let(onShowPath) },
                    ) {
                        Text("Path")
                    }
                }
            }
            Spacer(Modifier.height(10.dp))
            LinearProgressIndicator(
                progress = { progress },
                modifier = Modifier
                    .fillMaxWidth()
                    .height(6.dp)
                    .clip(RoundedCornerShape(8.dp)),
                color = color,
                trackColor = MaterialTheme.colorScheme.surfaceContainerHighest,
            )
            if (failed && job.error != null) {
                Spacer(Modifier.height(6.dp))
                Text(
                    text = job.error,
                    style = MaterialTheme.typography.bodySmall,
                    color = color,
                )
            }
        }
    }
}
