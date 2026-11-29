package io.github.rwnicholas.hiklens.ui

import android.content.res.Configuration
import android.graphics.Bitmap
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.CameraAlt
import androidx.compose.material.icons.filled.ChevronLeft
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.Notifications
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Videocam
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import io.github.rwnicholas.hiklens.model.QualityMode
import io.github.rwnicholas.hiklens.model.VideoEngine
import io.github.rwnicholas.hiklens.model.cameraGridColumns
import io.github.rwnicholas.hiklens.ui.theme.HikBackground
import io.github.rwnicholas.hiklens.ui.theme.HikSky
import io.github.rwnicholas.hiklens.ui.theme.HikSurface
import io.github.rwnicholas.hiklens.ui.theme.HikTextMuted
import io.github.rwnicholas.hiklens.ui.theme.HikTextPrimary

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HikLensApp(viewModel: HikLensViewModel) {
    val state by viewModel.uiState.collectAsState()
    val snackbarHostState = remember { SnackbarHostState() }
    val lifecycleOwner = LocalLifecycleOwner.current
    val configuration = LocalConfiguration.current
    val isLandscape = configuration.orientation == Configuration.ORIENTATION_LANDSCAPE

    var showSettings by remember { mutableStateOf(false) }
    var showEvents by remember { mutableStateOf(false) }
    var showCameraPicker by remember { mutableStateOf(false) }
    val rtspSnapshotProviders = remember { mutableStateMapOf<Int, () -> Bitmap?>() }

    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_START -> viewModel.onAppForegroundChanged(true)
                Lifecycle.Event.ON_STOP -> viewModel.onAppForegroundChanged(false)
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    LaunchedEffect(state.toastMessage) {
        val msg = state.toastMessage ?: return@LaunchedEffect
        snackbarHostState.showSnackbar(msg)
        viewModel.consumeToast()
    }

    BackHandler(enabled = state.focusedChannel != null) {
        viewModel.focusChannel(null)
    }

    Scaffold(
        containerColor = HikBackground,
        snackbarHost = { SnackbarHost(snackbarHostState) },
        topBar = {
            TopAppBar(
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = HikSurface,
                    titleContentColor = HikTextPrimary,
                ),
                navigationIcon = {
                    if (state.focusedChannel != null) {
                        IconButton(onClick = { viewModel.focusChannel(null) }) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back to grid")
                        }
                    }
                },
                title = {
                    val titleText = state.focusedChannel?.let { "Cam $it" } ?: "HikLens"
                    Text(titleText, fontWeight = FontWeight.SemiBold, fontSize = 18.sp)
                },
                actions = {
                    IconButton(onClick = { viewModel.togglePause() }) {
                        Icon(
                            imageVector = if (state.paused) Icons.Default.PlayArrow else Icons.Default.Pause,
                            contentDescription = if (state.paused) "Resume" else "Pause",
                        )
                    }
                    if (state.focusedChannel != null) {
                        val ch = state.focusedChannel!!
                        IconButton(
                            onClick = {
                                val rtspBmp = if (state.settings.engine == VideoEngine.RTSP) {
                                    rtspSnapshotProviders[ch]?.invoke()
                                } else {
                                    null
                                }
                                viewModel.saveSnapshot(ch, overrideBitmap = rtspBmp)
                            }
                        ) {
                            Icon(Icons.Default.CameraAlt, contentDescription = "Save Snapshot")
                        }
                    } else {
                        IconButton(onClick = { showCameraPicker = true }) {
                            Icon(Icons.Default.GridView, contentDescription = "Select Cameras")
                        }
                    }
                    IconButton(onClick = { showEvents = true }) {
                        Icon(Icons.Default.Notifications, contentDescription = "Motion Events")
                    }
                    IconButton(onClick = { showSettings = true }) {
                        Icon(Icons.Default.Settings, contentDescription = "Settings")
                    }
                },
            )
        },
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding),
        ) {
            // Compact quick-control bar
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(HikSurface)
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 10.dp, vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                FilterChip(
                    selected = true,
                    onClick = {
                        val next = if (state.settings.engine == VideoEngine.HTTP_FAST) {
                            VideoEngine.RTSP
                        } else {
                            VideoEngine.HTTP_FAST
                        }
                        viewModel.setEngine(next)
                    },
                    label = { Text("Engine: ${state.settings.engine.shortLabel}", fontSize = 12.sp) },
                )

                FilterChip(
                    selected = false,
                    onClick = {
                        val modes = QualityMode.entries
                        val next = modes[(modes.indexOf(state.settings.qualityMode) + 1) % modes.size]
                        viewModel.setQualityMode(next)
                    },
                    label = { Text("Quality: ${state.settings.qualityMode.shortLabel}", fontSize = 12.sp) },
                )

                if (state.settings.engine == VideoEngine.HTTP_FAST) {
                    FilterChip(
                        selected = false,
                        onClick = {
                            val fpsList = listOf(5, 10, 15, 30)
                            val nextIdx = (fpsList.indexOf(state.settings.targetFps) + 1) % fpsList.size
                            viewModel.setTargetFps(fpsList[nextIdx])
                        },
                        label = { Text("${state.settings.targetFps} FPS", fontSize = 12.sp) },
                    )
                }

                if (state.focusedChannel != null && state.settings.visibleChannels.size > 1) {
                    Spacer(Modifier.width(4.dp))
                    IconButton(onClick = { viewModel.stepFocusedChannel(-1) }) {
                        Icon(Icons.Default.ChevronLeft, contentDescription = "Previous camera")
                    }
                    IconButton(onClick = { viewModel.stepFocusedChannel(1) }) {
                        Icon(Icons.Default.ChevronRight, contentDescription = "Next camera")
                    }
                }
            }

            if (!state.config.isConfigured) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(24.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Surface(
                        color = HikSurface,
                        shape = RoundedCornerShape(16.dp),
                    ) {
                        Column(
                            modifier = Modifier.padding(24.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Default.Videocam,
                                contentDescription = null,
                                tint = HikSky,
                            )
                            Text(
                                text = "Configure your Hikvision DVR",
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.SemiBold,
                            )
                            Text(
                                text = "Enter your DVR IP address, credentials, and channels to start monitoring via HTTP Fast Snapshot or hardware-decoded RTSP.",
                                color = HikTextMuted,
                                fontSize = 13.sp,
                            )
                            Button(onClick = { showSettings = true }) {
                                Text("Open Settings")
                            }
                        }
                    }
                }
            } else if (state.focusedChannel != null) {
                val ch = state.focusedChannel!!
                val tile = state.tiles[ch] ?: CameraTileState(ch)
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(8.dp),
                ) {
                    CameraTile(
                        tile = tile,
                        config = state.config,
                        engine = state.settings.engine,
                        qualityMode = state.settings.qualityMode,
                        paused = state.paused,
                        isFocused = true,
                        onClick = null,
                        onRtspStatus = { status, online, w, h ->
                            viewModel.updateRtspTileStatus(ch, status, online, w, h)
                        },
                        onRtspSnapshotProvider = { provider ->
                            if (provider == null) rtspSnapshotProviders.remove(ch)
                            else rtspSnapshotProviders[ch] = provider
                        },
                        modifier = Modifier.fillMaxSize(),
                    )
                }
            } else {
                val visible = state.settings.visibleChannels
                val columns = cameraGridColumns(visible.size, isLandscape)
                LazyVerticalGrid(
                    columns = GridCells.Fixed(columns),
                    contentPadding = PaddingValues(8.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.fillMaxSize(),
                ) {
                    items(visible, key = { it }) { ch ->
                        val tile = state.tiles[ch] ?: CameraTileState(ch)
                        CameraTile(
                            tile = tile,
                            config = state.config,
                            engine = state.settings.engine,
                            qualityMode = state.settings.qualityMode,
                            paused = state.paused,
                            isFocused = false,
                            onClick = { viewModel.focusChannel(ch) },
                            onRtspStatus = { status, online, w, h ->
                                viewModel.updateRtspTileStatus(ch, status, online, w, h)
                            },
                            onRtspSnapshotProvider = { provider ->
                                if (provider == null) rtspSnapshotProviders.remove(ch)
                                else rtspSnapshotProviders[ch] = provider
                            },
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
            }
        }
    }

    if (showSettings) {
        SettingsDialog(
            config = state.config,
            settings = state.settings,
            onDismiss = { showSettings = false },
            onSaveDvr = { viewModel.updateDvrConfig(it) },
            onEngineChange = { viewModel.setEngine(it) },
            onQualityChange = { viewModel.setQualityMode(it) },
            onFpsChange = { viewModel.setTargetFps(it) },
            onAlertsEnabledChange = { viewModel.setAlertsEnabled(it) },
            onAutoSaveChange = { viewModel.setAutoSaveOnMotion(it) },
        )
    }

    if (showEvents) {
        EventsSheet(
            alertStatus = state.alertStatus,
            logs = state.logs,
            onClear = { viewModel.clearLogs() },
            onDismiss = { showEvents = false },
        )
    }

    if (showCameraPicker) {
        CameraPickerDialog(
            allChannels = state.config.channels,
            selectedChannels = state.settings.visibleChannels,
            onApply = {
                viewModel.setVisibleChannels(it)
                showCameraPicker = false
            },
            onDismiss = { showCameraPicker = false },
        )
    }
}

@Composable
private fun CameraPickerDialog(
    allChannels: List<Int>,
    selectedChannels: List<Int>,
    onApply: (List<Int>) -> Unit,
    onDismiss: () -> Unit,
) {
    var chosen by remember { mutableStateOf(selectedChannels.toSet()) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Grid Cameras") },
        text = {
            Column {
                allChannels.forEach { ch ->
                    val checked = ch in chosen
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable {
                                chosen = if (checked) chosen - ch else chosen + ch
                            }
                            .padding(vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Checkbox(
                            checked = checked,
                            onCheckedChange = { isChecked ->
                                chosen = if (isChecked) chosen + ch else chosen - ch
                            },
                        )
                        Text("Camera $ch")
                    }
                }
            }
        },
        confirmButton = {
            Button(
                enabled = chosen.isNotEmpty(),
                onClick = { onApply(allChannels.filter { it in chosen }) },
            ) {
                Text("Apply")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text("Cancel")
            }
        },
    )
}
