package com.peershare.peershare_app.ui

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.filled.QrCode2
import androidx.compose.material.icons.filled.QrCodeScanner
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.SettingsEthernet
import androidx.compose.material.icons.outlined.Lan
import androidx.compose.material.icons.outlined.Pin
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.Button
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import com.peershare.peershare_app.core.DiscoveredPeer
import com.peershare.peershare_app.core.PairResult
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
fun MyCodeDialog(
    uiState: AppUiState,
    viewModel: AppViewModel,
    onDismiss: () -> Unit,
) {
    var payload by remember { mutableStateOf(viewModel.qrPayload()) }
    var tick by remember { mutableIntStateOf(0) }

    LaunchedEffect(Unit) {
        while (true) {
            delay(1_000L)
            val code = uiState.pairingCode
            if (code == null || code.isExpired) {
                viewModel.refreshPairingCode()
                payload = viewModel.qrPayload()
            }
            tick++
        }
    }

    val qrBitmap = remember(payload) {
        if (payload.isEmpty()) null else renderQrBitmap(payload, 512)
    }
    val code = uiState.pairingCode
    // Read tick so countdown updates each second
    val remaining = remember(code, tick) { code?.secondsRemaining ?: 0 }
    val expired = remember(code, tick) { code?.isExpired ?: true }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Pair this device") },
        text = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState()),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(
                    text = "Have the other device scan this code, or type the six-digit code below. Codes expire after 60 seconds and only work once.",
                    style = MaterialTheme.typography.bodyMedium,
                )
                Spacer(Modifier.height(18.dp))
                Box(
                    modifier = Modifier
                        .clip(RoundedCornerShape(16.dp))
                        .background(Color.White)
                        .padding(14.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    if (qrBitmap != null) {
                        Image(
                            bitmap = qrBitmap.asImageBitmap(),
                            contentDescription = "Pairing QR code",
                            modifier = Modifier.size(210.dp),
                        )
                    } else {
                        Box(
                            modifier = Modifier.size(210.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            CircularProgressIndicator()
                        }
                    }
                }
                Spacer(Modifier.height(16.dp))
                SelectionContainer {
                    Text(
                        text = code?.code ?: "------",
                        style = MaterialTheme.typography.displaySmall.copy(
                            letterSpacing = 8.sp,
                            fontWeight = FontWeight.Bold,
                            fontFeatureSettings = "tnum",
                        ),
                        modifier = Modifier.testTag("pairing_otp_code"),
                    )
                }
                Text(
                    text = when {
                        code == null -> ""
                        expired -> "Expired — generating a new code"
                        else -> "Valid for ${remaining}s"
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.height(14.dp))
                FilledTonalButton(
                    onClick = {
                        viewModel.refreshPairingCode()
                        payload = viewModel.qrPayload()
                    },
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("new_pairing_code_button"),
                ) {
                    Icon(Icons.Filled.Refresh, contentDescription = null)
                    Spacer(Modifier.width(8.dp))
                    Text("New code")
                }
                HorizontalDivider(modifier = Modifier.padding(vertical = 16.dp))
                Text(
                    text = "Address ${uiState.localAddress} · Port ${uiState.port} · Device ${uiState.shortDeviceId}",
                    style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.fillMaxWidth(),
                )
                Spacer(Modifier.height(6.dp))
                Text(
                    text = "Compare the 6-digit safety code shown after pairing with the other device. If it differs, someone may be intercepting the connection — forget the contact immediately.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        },
        confirmButton = {
            TextButton(
                onClick = onDismiss,
                modifier = Modifier.testTag("my_code_done_button"),
            ) {
                Text("Done")
            }
        },
    )
}

@Composable
fun PairDeviceDialog(
    peer: DiscoveredPeer?,
    initialLink: String,
    viewModel: AppViewModel,
    onOpenScanner: () -> Unit,
    onPaired: (PairResult) -> Unit,
    onDismiss: () -> Unit,
) {
    var host by remember(peer) { mutableStateOf(peer?.host ?: "") }
    var port by remember(peer) { mutableStateOf(peer?.port?.toString() ?: "53317") }
    var otp by remember { mutableStateOf("") }
    var link by remember(initialLink) { mutableStateOf(initialLink) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()

    fun submit(action: suspend () -> PairResult) {
        scope.launch {
            busy = true
            error = null
            try {
                val result = action()
                onPaired(result)
            } catch (e: Exception) {
                error = viewModel.describeError(e)
            } finally {
                busy = false
            }
        }
    }

    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        title = { Text(if (peer == null) "Pair a device" else "Pair with ${peer.alias}") },
        text = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                if (peer != null) {
                    Text(
                        text = "Ask the other device to open \"My code\" and type the six-digit code below. Addresses are pre-filled from discovery.",
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
                OutlinedTextField(
                    value = host,
                    onValueChange = { host = it },
                    label = { Text("Address") },
                    placeholder = { Text("192.168.1.42") },
                    leadingIcon = { Icon(Icons.Outlined.Lan, contentDescription = null) },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("pair_host_input"),
                )
                OutlinedTextField(
                    value = port,
                    onValueChange = { port = it.filter { ch -> ch.isDigit() } },
                    label = { Text("Port") },
                    leadingIcon = { Icon(Icons.Filled.SettingsEthernet, contentDescription = null) },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("pair_port_input"),
                )
                OutlinedTextField(
                    value = otp,
                    onValueChange = { otp = it.filter { ch -> ch.isDigit() }.take(6) },
                    label = { Text("Pairing code") },
                    placeholder = { Text("123456") },
                    leadingIcon = { Icon(Icons.Outlined.Pin, contentDescription = null) },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("pair_otp_input"),
                )
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Button(
                        enabled = !busy,
                        onClick = {
                            val p = port.toIntOrNull()
                            when {
                                host.trim().isEmpty() -> error = "Address is required"
                                p == null || p !in 1..65535 -> error = "Invalid port"
                                !Regex("""^\d{6}$""").matches(otp) -> error = "Enter a 6-digit pairing code"
                                else -> submit {
                                    viewModel.pair(
                                        host = host,
                                        port = p,
                                        otp = otp,
                                        expectedDeviceId = peer?.deviceId,
                                    )
                                }
                            }
                        },
                        modifier = Modifier
                            .weight(1f)
                            .testTag("pair_submit_button"),
                    ) {
                        if (busy) {
                            CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                        } else {
                            Icon(Icons.Filled.Link, contentDescription = null, modifier = Modifier.size(18.dp))
                        }
                        Spacer(Modifier.width(6.dp))
                        Text("Pair")
                    }
                    OutlinedButton(
                        enabled = !busy,
                        onClick = onOpenScanner,
                        modifier = Modifier.testTag("pair_scan_qr_button"),
                    ) {
                        Icon(Icons.Filled.QrCodeScanner, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("Scan")
                    }
                }

                HorizontalDivider(modifier = Modifier.padding(vertical = 6.dp))

                OutlinedTextField(
                    value = link,
                    onValueChange = { link = it },
                    label = { Text("Or paste a peershare:// link") },
                    leadingIcon = { Icon(Icons.Filled.QrCode2, contentDescription = null) },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("pair_link_input"),
                )
                TextButton(
                    enabled = !busy && link.isNotBlank(),
                    onClick = { submit { viewModel.pairFromLink(link) } },
                    modifier = Modifier
                        .align(Alignment.Start)
                        .testTag("pair_from_link_button"),
                ) {
                    Icon(Icons.AutoMirrored.Filled.ArrowForward, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("Pair from link")
                }

                if (error != null) {
                    Text(
                        text = error!!,
                        color = MaterialTheme.colorScheme.error,
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
            }
        },
        confirmButton = {
            TextButton(
                enabled = !busy,
                onClick = onDismiss,
                modifier = Modifier.testTag("pair_cancel_button"),
            ) {
                Text("Cancel")
            }
        },
    )
}

@Composable
fun SasDialog(
    result: PairResult,
    onConfirmMatch: () -> Unit,
    onForget: () -> Unit,
    onDismiss: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Compare safety codes") },
        text = {
            Column(
                modifier = Modifier.fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(
                    text = "Read this code aloud and confirm it matches the other device. It protects against a man-in-the-middle during pairing.",
                    style = MaterialTheme.typography.bodyMedium,
                )
                Spacer(Modifier.height(18.dp))
                SelectionContainer {
                    Text(
                        text = result.sas,
                        style = MaterialTheme.typography.displayMedium.copy(
                            letterSpacing = 10.sp,
                            fontWeight = FontWeight.Bold,
                        ),
                        textAlign = TextAlign.Center,
                    )
                }
                Spacer(Modifier.height(12.dp))
                Text(
                    text = result.contact.alias,
                    style = MaterialTheme.typography.titleMedium,
                )
            }
        },
        dismissButton = {
            TextButton(
                onClick = onForget,
                modifier = Modifier.testTag("sas_differ_forget_button"),
            ) {
                Text("Codes differ — forget")
            }
        },
        confirmButton = {
            Button(
                onClick = onConfirmMatch,
                modifier = Modifier.testTag("sas_match_button"),
            ) {
                Text("They match")
            }
        },
    )
}

@Composable
fun ManualAddDialog(
    viewModel: AppViewModel,
    onDismiss: () -> Unit,
) {
    var host by remember { mutableStateOf("") }
    var port by remember { mutableStateOf("53317") }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()

    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        title = { Text("Add by address") },
        text = {
            Column(
                modifier = Modifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Text(
                    text = "Use this when multicast discovery is blocked by the network. The device must be on the same LAN.",
                    style = MaterialTheme.typography.bodySmall,
                )
                OutlinedTextField(
                    value = host,
                    onValueChange = { host = it },
                    label = { Text("Address") },
                    placeholder = { Text("192.168.1.42") },
                    leadingIcon = { Icon(Icons.Outlined.Lan, contentDescription = null) },
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("manual_host_input"),
                )
                OutlinedTextField(
                    value = port,
                    onValueChange = { port = it.filter { ch -> ch.isDigit() } },
                    label = { Text("Port") },
                    leadingIcon = { Icon(Icons.Filled.SettingsEthernet, contentDescription = null) },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    singleLine = true,
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("manual_port_input"),
                )
                if (error != null) {
                    Text(
                        text = error!!,
                        color = MaterialTheme.colorScheme.error,
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
            }
        },
        dismissButton = {
            TextButton(
                enabled = !busy,
                onClick = onDismiss,
            ) {
                Text("Cancel")
            }
        },
        confirmButton = {
            Button(
                enabled = !busy,
                onClick = {
                    val p = port.toIntOrNull()
                    if (host.trim().isEmpty() || p == null || p !in 1..65535) {
                        error = "Enter an address and port"
                        return@Button
                    }
                    scope.launch {
                        busy = true
                        error = null
                        try {
                            viewModel.addManualPeer(host, p)
                            onDismiss()
                        } catch (e: Exception) {
                            error = viewModel.describeError(e)
                        } finally {
                            busy = false
                        }
                    }
                },
                modifier = Modifier.testTag("manual_add_submit_button"),
            ) {
                if (busy) {
                    CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                } else {
                    Text("Add")
                }
            }
        },
    )
}

private fun renderQrBitmap(data: String, sizePx: Int): Bitmap? {
    return try {
        val bitMatrix = QRCodeWriter().encode(data, BarcodeFormat.QR_CODE, sizePx, sizePx)
        val pixels = IntArray(sizePx * sizePx)
        for (y in 0 until sizePx) {
            val offset = y * sizePx
            for (x in 0 until sizePx) {
                pixels[offset + x] = if (bitMatrix.get(x, y)) android.graphics.Color.BLACK else android.graphics.Color.WHITE
            }
        }
        Bitmap.createBitmap(sizePx, sizePx, Bitmap.Config.ARGB_8888).apply {
            setPixels(pixels, 0, sizePx, 0, 0, sizePx, sizePx)
        }
    } catch (_: Exception) {
        null
    }
}
