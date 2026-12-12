package com.peershare.peershare_app.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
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
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Devices
import androidx.compose.material.icons.filled.Speed
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material.icons.filled.WifiTethering
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.Shield
import androidx.compose.material.icons.outlined.StopCircle
import androidx.compose.material.icons.outlined.VisibilityOff
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(
    uiState: AppUiState,
    viewModel: AppViewModel,
    onBack: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val snackbarHostState = remember { SnackbarHostState() }

    var aliasInput by remember(uiState.alias) { mutableStateOf(uiState.alias) }
    var savingAlias by remember { mutableStateOf(false) }
    var parallelSlider by remember(uiState.maxParallelChunks) {
        mutableFloatStateOf(uiState.maxParallelChunks.toFloat())
    }
    var showDisableAllDialog by remember { mutableStateOf(false) }

    fun saveAlias() {
        val trimmed = aliasInput.trim()
        if (trimmed.isEmpty() || trimmed == uiState.alias || savingAlias) return
        scope.launch {
            savingAlias = true
            try {
                viewModel.setAlias(trimmed)
                snackbarHostState.showSnackbar("Display name updated")
            } finally {
                savingAlias = false
            }
        }
    }

    Scaffold(
        snackbarHost = { SnackbarHost(snackbarHostState) },
        topBar = {
            TopAppBar(
                title = { Text("Settings") },
                navigationIcon = {
                    IconButton(
                        onClick = onBack,
                        modifier = Modifier.testTag("settings_back_button"),
                    ) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
            )
        },
    ) { padding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding),
            contentAlignment = Alignment.TopCenter,
        ) {
            LazyColumn(
                modifier = Modifier
                    .fillMaxSize()
                    .widthIn(max = 720.dp),
                contentPadding = PaddingValues(start = 16.dp, top = 8.dp, end = 16.dp, bottom = 32.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                item { SettingsSectionTitle("This device") }
                item {
                    Card(modifier = Modifier.fillMaxWidth()) {
                        Column(
                            modifier = Modifier.padding(16.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            OutlinedTextField(
                                value = aliasInput,
                                onValueChange = { if (it.length <= 48) aliasInput = it },
                                label = { Text("Display name") },
                                supportingText = {
                                    Text("Shown to paired contacts; only in beacons if Visible on LAN is on")
                                },
                                singleLine = true,
                                trailingIcon = {
                                    if (savingAlias) {
                                        CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                                    } else {
                                        IconButton(
                                            onClick = ::saveAlias,
                                            modifier = Modifier.testTag("settings_save_alias_button"),
                                        ) {
                                            Icon(Icons.Filled.Check, contentDescription = "Save")
                                        }
                                    }
                                },
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .testTag("settings_alias_input"),
                            )
                            KeyValueRow("Device ID", uiState.deviceId)
                            KeyValueRow("HTTPS port", "${uiState.port} (TLS 1.3, pinned)")
                            KeyValueRow("Discovery", uiState.discoveryStatus)
                        }
                    }
                }

                item { SettingsSectionTitle("Transfers") }
                item {
                    Card(modifier = Modifier.fillMaxWidth()) {
                        Column {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(16.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(Icons.Outlined.Folder, contentDescription = null)
                                Spacer(Modifier.width(16.dp))
                                Column(modifier = Modifier.weight(1f)) {
                                    Text("Downloads folder", style = MaterialTheme.typography.titleSmall)
                                    Text(
                                        text = uiState.downloadsDir,
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                            }
                            HorizontalDivider()
                            Column(modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp)) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Icon(Icons.Filled.Speed, contentDescription = null)
                                    Spacer(Modifier.width(16.dp))
                                    Column {
                                        Text(
                                            text = "Parallel chunks: ${parallelSlider.roundToInt()}",
                                            style = MaterialTheme.typography.titleSmall,
                                        )
                                        Text(
                                            text = "More connections use more memory but can hide TLS latency on fast links.",
                                            style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                    }
                                }
                                Slider(
                                    value = parallelSlider,
                                    onValueChange = { parallelSlider = it },
                                    onValueChangeFinished = {
                                        viewModel.setMaxParallelChunks(parallelSlider.roundToInt())
                                    },
                                    valueRange = 1f..16f,
                                    steps = 14,
                                    modifier = Modifier.testTag("settings_parallel_slider"),
                                )
                            }
                        }
                    }
                }

                item { SettingsSectionTitle("Visibility & privacy") }
                item {
                    Card(modifier = Modifier.fillMaxWidth()) {
                        Column {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(16.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(Icons.Filled.WifiTethering, contentDescription = null)
                                Spacer(Modifier.width(16.dp))
                                Column(modifier = Modifier.weight(1f)) {
                                    Text("Visible on LAN", style = MaterialTheme.typography.titleSmall)
                                    Text(
                                        text = "Off by default. When on, this device sends LAN beacons and answers mDNS so nearby devices can find it. Pairing by code, QR or address always works.",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                                Spacer(Modifier.width(12.dp))
                                Switch(
                                    checked = uiState.discoveryEnabled,
                                    onCheckedChange = { viewModel.setDiscoveryEnabled(it) },
                                    modifier = Modifier.testTag("settings_visible_on_lan_switch"),
                                )
                            }
                            HorizontalDivider()
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(16.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(Icons.Outlined.VisibilityOff, contentDescription = null)
                                Spacer(Modifier.width(16.dp))
                                Column(modifier = Modifier.weight(1f)) {
                                    Text("Hide my name in beacons", style = MaterialTheme.typography.titleSmall)
                                    Text(
                                        text = "Only used while Visible on LAN is on. Paired contacts still recognise your rotating tag; unpaired devices only see \"Any-Share device\".",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                                Spacer(Modifier.width(12.dp))
                                Switch(
                                    checked = uiState.stealthAlias,
                                    enabled = uiState.discoveryEnabled,
                                    onCheckedChange = { viewModel.setStealthAlias(it) },
                                    modifier = Modifier.testTag("settings_stealth_alias_switch"),
                                )
                            }
                            HorizontalDivider()
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(16.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(Icons.Outlined.Lock, contentDescription = null)
                                Spacer(Modifier.width(16.dp))
                                Column {
                                    Text("No unsolicited traffic when off", style = MaterialTheme.typography.titleSmall)
                                    Text(
                                        text = "With Visible on LAN off, Any-Share opens no multicast or broadcast sockets. Returning sessions reconnect only to addresses you already paired with.",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                        }
                    }
                }

                item { SettingsSectionTitle("Command execution") }
                item {
                    Card(modifier = Modifier.fillMaxWidth()) {
                        Column {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(16.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(Icons.Filled.Terminal, contentDescription = null)
                                Spacer(Modifier.width(16.dp))
                                Column {
                                    Text("Off by default, per chat", style = MaterialTheme.typography.titleSmall)
                                    Text(
                                        text = if (uiState.chatsWithCommands == 0) {
                                            "No chat can run commands. Enable it from the shield/terminal button inside a specific chat."
                                        } else {
                                            "${uiState.chatsWithCommands} chat${if (uiState.chatsWithCommands == 1) "" else "s"} can run sandboxed commands. Each chat is an independent allow-list sandbox."
                                        },
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                            if (uiState.chatsWithCommands > 0) {
                                HorizontalDivider()
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(16.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Icon(Icons.Outlined.StopCircle, contentDescription = null)
                                    Spacer(Modifier.width(16.dp))
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text("Disable command execution everywhere", style = MaterialTheme.typography.titleSmall)
                                        Text(
                                            text = "Emergency stop. Does not delete chats or files.",
                                            style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                    }
                                    Spacer(Modifier.width(8.dp))
                                    FilledTonalButton(
                                        onClick = { showDisableAllDialog = true },
                                        modifier = Modifier.testTag("settings_disable_all_commands_button"),
                                    ) {
                                        Text("Disable all")
                                    }
                                }
                            }
                        }
                    }
                }

                item { SettingsSectionTitle("Security") }
                item {
                    Card(modifier = Modifier.fillMaxWidth()) {
                        Column(modifier = Modifier.padding(16.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Icon(Icons.Outlined.Shield, contentDescription = null)
                                Spacer(Modifier.width(10.dp))
                                Text(
                                    text = "Long-term P-256 identity, self-signed certificate, per-contact pinning",
                                    style = MaterialTheme.typography.titleSmall,
                                )
                            }
                            Spacer(Modifier.height(10.dp))
                            Text(
                                text = "Private keys never leave this device. Every request except the hello and pairing handshakes is signed and replay-protected. Bulk data relies on TLS 1.3 AEAD for integrity to avoid double-hashing large files.",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            Spacer(Modifier.height(12.dp))
                            OutlinedButton(
                                onClick = {
                                    val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                                    cm.setPrimaryClip(ClipData.newPlainText("Device ID", uiState.deviceId))
                                    scope.launch { snackbarHostState.showSnackbar("Device ID copied") }
                                },
                                modifier = Modifier.testTag("settings_copy_device_id_button"),
                            ) {
                                Icon(Icons.Filled.ContentCopy, contentDescription = null, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(8.dp))
                                Text("Copy device ID")
                            }
                        }
                    }
                }

                item { SettingsSectionTitle("About") }
                item {
                    Card(modifier = Modifier.fillMaxWidth()) {
                        Column {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(16.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(Icons.Outlined.Info, contentDescription = null)
                                Spacer(Modifier.width(16.dp))
                                Column {
                                    Text("Any-Share", style = MaterialTheme.typography.titleSmall)
                                    Text(
                                        text = "Offline-first LAN chat and large-file transfer. No cloud, no accounts, no internet.",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                            HorizontalDivider()
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(16.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Icon(Icons.Filled.Devices, contentDescription = null)
                                Spacer(Modifier.width(16.dp))
                                Column {
                                    Text("Platforms", style = MaterialTheme.typography.titleSmall)
                                    Text(
                                        text = "Windows · macOS · Linux · Android · iOS",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    if (showDisableAllDialog) {
        AlertDialog(
            onDismissRequest = { showDisableAllDialog = false },
            title = { Text("Disable command execution everywhere?") },
            text = {
                Text(
                    "Every chat loses the permission immediately. You can re-enable a specific chat later with its confirmation dialog.",
                )
            },
            dismissButton = {
                TextButton(onClick = { showDisableAllDialog = false }) { Text("Cancel") }
            },
            confirmButton = {
                Button(
                    onClick = {
                        viewModel.disableAllCommands()
                        showDisableAllDialog = false
                        scope.launch {
                            snackbarHostState.showSnackbar("Command execution disabled for every chat")
                        }
                    },
                ) {
                    Text("Disable all")
                }
            },
        )
    }
}

@Composable
private fun SettingsSectionTitle(title: String) {
    Text(
        text = title.uppercase(),
        style = MaterialTheme.typography.labelMedium.copy(letterSpacing = 1.1.sp),
        color = MaterialTheme.colorScheme.primary,
        modifier = Modifier.padding(start = 4.dp, top = 12.dp, bottom = 2.dp),
    )
}

@Composable
private fun KeyValueRow(label: String, value: String) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.Top,
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.width(88.dp),
        )
        SelectionContainer(modifier = Modifier.weight(1f)) {
            Text(
                text = value,
                style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
            )
        }
    }
}
