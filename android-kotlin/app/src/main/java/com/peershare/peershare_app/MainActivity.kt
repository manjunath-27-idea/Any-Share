package com.peershare.peershare_app

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import com.peershare.peershare_app.core.DiscoveredPeer
import com.peershare.peershare_app.core.PairResult
import com.peershare.peershare_app.ui.AppViewModel
import com.peershare.peershare_app.ui.ChatScreen
import com.peershare.peershare_app.ui.HomeScreen
import com.peershare.peershare_app.ui.ManualAddDialog
import com.peershare.peershare_app.ui.MyCodeDialog
import com.peershare.peershare_app.ui.PairDeviceDialog
import com.peershare.peershare_app.ui.SasDialog
import com.peershare.peershare_app.ui.ScannerScreen
import com.peershare.peershare_app.ui.SettingsScreen
import com.peershare.peershare_app.ui.theme.AnyShareTheme

class MainActivity : ComponentActivity() {
    private var incomingDeepLink = mutableStateOf<String?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        captureDeepLink(intent)
        setContent {
            AnyShareTheme {
                AnyShareRoot(
                    deepLink = incomingDeepLink.value,
                    onConsumeDeepLink = { incomingDeepLink.value = null },
                )
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        captureDeepLink(intent)
    }

    private fun captureDeepLink(intent: Intent?) {
        val data = intent?.dataString ?: return
        if (data.startsWith("peershare://")) {
            incomingDeepLink.value = data
        }
    }
}

private const val ROUTE_HOME = "home"
private const val ROUTE_SETTINGS = "settings"
private const val ROUTE_SCANNER = "scanner"
private const val ROUTE_CHAT = "chat/{peerId}"

@Composable
private fun AnyShareRoot(
    deepLink: String?,
    onConsumeDeepLink: () -> Unit,
    viewModel: AppViewModel = viewModel(),
) {
    val uiState by viewModel.uiState.collectAsStateWithLifecycle()
    val navController = rememberNavController()

    var showMyCode by remember { mutableStateOf(false) }
    var showPairDialog by remember { mutableStateOf(false) }
    var pairTargetPeer by remember { mutableStateOf<DiscoveredPeer?>(null) }
    var pairInitialLink by remember { mutableStateOf("") }
    var showManualAdd by remember { mutableStateOf(false) }
    var sasResult by remember { mutableStateOf<PairResult?>(null) }

    LaunchedEffect(deepLink) {
        if (!deepLink.isNullOrBlank()) {
            pairTargetPeer = null
            pairInitialLink = deepLink
            showPairDialog = true
            onConsumeDeepLink()
        }
    }

    NavHost(
        navController = navController,
        startDestination = ROUTE_HOME,
    ) {
        composable(ROUTE_HOME) {
            HomeScreen(
                uiState = uiState,
                viewModel = viewModel,
                onOpenChat = { peerId ->
                    navController.navigate("chat/${Uri.encode(peerId)}")
                },
                onOpenSettings = {
                    navController.navigate(ROUTE_SETTINGS)
                },
                onShowMyCode = { showMyCode = true },
                onShowPairDialog = { peer ->
                    pairTargetPeer = peer
                    pairInitialLink = ""
                    showPairDialog = true
                },
                onShowManualAdd = { showManualAdd = true },
            )
        }

        composable(
            route = ROUTE_CHAT,
            arguments = listOf(navArgument("peerId") { type = NavType.StringType }),
        ) { backStackEntry ->
            val peerId = Uri.decode(backStackEntry.arguments?.getString("peerId").orEmpty())
            ChatScreen(
                peerId = peerId,
                uiState = uiState,
                viewModel = viewModel,
                onBack = { navController.popBackStack() },
            )
        }

        composable(ROUTE_SETTINGS) {
            SettingsScreen(
                uiState = uiState,
                viewModel = viewModel,
                onBack = { navController.popBackStack() },
            )
        }

        composable(ROUTE_SCANNER) {
            ScannerScreen(
                onScanned = { raw ->
                    pairInitialLink = raw
                    showPairDialog = true
                    navController.popBackStack()
                },
                onBack = {
                    showPairDialog = true
                    navController.popBackStack()
                },
            )
        }
    }

    if (showMyCode) {
        MyCodeDialog(
            uiState = uiState,
            viewModel = viewModel,
            onDismiss = { showMyCode = false },
        )
    }

    if (showPairDialog) {
        PairDeviceDialog(
            peer = pairTargetPeer,
            initialLink = pairInitialLink,
            viewModel = viewModel,
            onOpenScanner = {
                showPairDialog = false
                navController.navigate(ROUTE_SCANNER)
            },
            onPaired = { result ->
                showPairDialog = false
                pairInitialLink = ""
                sasResult = result
            },
            onDismiss = {
                showPairDialog = false
                pairInitialLink = ""
            },
        )
    }

    sasResult?.let { result ->
        SasDialog(
            result = result,
            onConfirmMatch = {
                viewModel.confirmSas(result.contact.deviceId)
                sasResult = null
            },
            onForget = {
                viewModel.forget(result.contact.deviceId)
                sasResult = null
            },
            onDismiss = { sasResult = null },
        )
    }

    if (showManualAdd) {
        ManualAddDialog(
            viewModel = viewModel,
            onDismiss = { showManualAdd = false },
        )
    }
}
