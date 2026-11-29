package io.github.rwnicholas.hiklens.ui

import android.app.Application
import android.graphics.Bitmap
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import io.github.rwnicholas.hiklens.data.SettingsRepository
import io.github.rwnicholas.hiklens.model.ActivityLogEntry
import io.github.rwnicholas.hiklens.model.DvrConfig
import io.github.rwnicholas.hiklens.model.QualityMode
import io.github.rwnicholas.hiklens.model.VideoEngine
import io.github.rwnicholas.hiklens.model.ViewerSettings
import io.github.rwnicholas.hiklens.network.AlertStreamClient
import io.github.rwnicholas.hiklens.network.CameraFrame
import io.github.rwnicholas.hiklens.network.HttpSnapshotWorker
import io.github.rwnicholas.hiklens.storage.SnapshotSaver
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong

data class CameraTileState(
    val channel: Int,
    val bitmap: Bitmap? = null,
    val width: Int = 0,
    val height: Int = 0,
    val status: String = "Idle",
    val isOnline: Boolean = false,
    val fps: Float = 0f,
    val motionActive: Boolean = false,
)

data class HikLensUiState(
    val config: DvrConfig = DvrConfig(),
    val settings: ViewerSettings = ViewerSettings(),
    val focusedChannel: Int? = null,
    val paused: Boolean = false,
    val tiles: Map<Int, CameraTileState> = emptyMap(),
    val alertStatus: String = "AlertStream Idle",
    val logs: List<ActivityLogEntry> = emptyList(),
    val toastMessage: String? = null,
)

class HikLensViewModel(application: Application) : AndroidViewModel(application) {
    private val repository = SettingsRepository(application)
    private val logIdCounter = AtomicLong(0)
    private val latestJpegBytes = ConcurrentHashMap<Int, ByteArray>()
    private val httpWorkers = ConcurrentHashMap<Int, HttpSnapshotWorker>()
    private val motionResetJobs = ConcurrentHashMap<Int, Job>()
    private var alertClient: AlertStreamClient? = null
    private var appInForeground = true

    private val _uiState = MutableStateFlow(loadInitialState())
    val uiState: StateFlow<HikLensUiState> = _uiState.asStateFlow()

    init {
        restartStreams()
        restartAlertStream()
    }

    private fun loadInitialState(): HikLensUiState {
        val config = repository.loadDvrConfig()
        val settings = repository.loadViewerSettings(config.channels)
        val initialTiles = config.channels.associateWith { ch -> CameraTileState(channel = ch) }
        return HikLensUiState(
            config = config,
            settings = settings,
            tiles = initialTiles,
        )
    }

    fun onAppForegroundChanged(inForeground: Boolean) {
        if (appInForeground == inForeground) return
        appInForeground = inForeground
        if (inForeground) {
            restartStreams()
            restartAlertStream()
        } else {
            stopAllHttpWorkers()
            stopAlertStream()
        }
    }

    fun updateDvrConfig(newConfig: DvrConfig) {
        repository.saveDvrConfig(newConfig)
        val currentSettings = _uiState.value.settings
        val updatedVisible = currentSettings.visibleChannels
            .filter { it in newConfig.channels }
            .ifEmpty { newConfig.channels }
        val updatedSettings = currentSettings.copy(visibleChannels = updatedVisible)
        repository.saveViewerSettings(updatedSettings)

        val currentFocused = _uiState.value.focusedChannel?.takeIf { it in newConfig.channels }
        val newTiles = newConfig.channels.associateWith { ch ->
            _uiState.value.tiles[ch] ?: CameraTileState(channel = ch)
        }

        _uiState.update {
            it.copy(
                config = newConfig,
                settings = updatedSettings,
                focusedChannel = currentFocused,
                tiles = newTiles,
            )
        }
        appendLog(null, "info", "DVR configuration updated (${newConfig.ip})")
        restartStreams()
        restartAlertStream()
    }

    fun setEngine(engine: VideoEngine) {
        if (_uiState.value.settings.engine == engine) return
        val updated = _uiState.value.settings.copy(engine = engine)
        repository.saveViewerSettings(updated)
        _uiState.update { it.copy(settings = updated) }
        appendLog(null, "info", "Switched engine to ${engine.label}")
        restartStreams()
    }

    fun setQualityMode(mode: QualityMode) {
        if (_uiState.value.settings.qualityMode == mode) return
        val updated = _uiState.value.settings.copy(qualityMode = mode)
        repository.saveViewerSettings(updated)
        _uiState.update { it.copy(settings = updated) }
        httpWorkers.values.forEach { it.qualityMode = mode }
    }

    fun setTargetFps(fps: Int) {
        val clamped = fps.coerceIn(1, 30)
        val updated = _uiState.value.settings.copy(targetFps = clamped)
        repository.saveViewerSettings(updated)
        _uiState.update { it.copy(settings = updated) }
        httpWorkers.values.forEach { it.targetFps = clamped }
    }

    fun setVisibleChannels(channels: List<Int>) {
        if (channels.isEmpty()) return
        val updated = _uiState.value.settings.copy(visibleChannels = channels)
        repository.saveViewerSettings(updated)
        _uiState.update { it.copy(settings = updated) }
        restartStreams()
    }

    fun setAlertsEnabled(enabled: Boolean) {
        val updated = _uiState.value.settings.copy(alertsEnabled = enabled)
        repository.saveViewerSettings(updated)
        _uiState.update { it.copy(settings = updated) }
        restartAlertStream()
    }

    fun setAutoSaveOnMotion(enabled: Boolean) {
        val updated = _uiState.value.settings.copy(autoSaveOnMotion = enabled)
        repository.saveViewerSettings(updated)
        _uiState.update { it.copy(settings = updated) }
    }

    fun togglePause() {
        val nextPaused = !_uiState.value.paused
        _uiState.update { it.copy(paused = nextPaused) }
        httpWorkers.values.forEach { it.paused = nextPaused }
    }

    fun focusChannel(channel: Int?) {
        _uiState.update { it.copy(focusedChannel = channel) }
        if (_uiState.value.settings.engine == VideoEngine.HTTP_FAST) {
            restartStreams()
        }
    }

    fun stepFocusedChannel(delta: Int) {
        val visible = _uiState.value.settings.visibleChannels
        if (visible.isEmpty()) return
        val current = _uiState.value.focusedChannel ?: return
        val idx = visible.indexOf(current).takeIf { it >= 0 } ?: 0
        val nextIdx = (idx + delta + visible.size) % visible.size
        focusChannel(visible[nextIdx])
    }

    fun updateRtspTileStatus(channel: Int, status: String, isOnline: Boolean, width: Int = 0, height: Int = 0) {
        _uiState.update { state ->
            val prev = state.tiles[channel] ?: CameraTileState(channel)
            val updatedTile = prev.copy(
                status = status,
                isOnline = isOnline,
                width = if (width > 0) width else prev.width,
                height = if (height > 0) height else prev.height,
            )
            state.copy(tiles = state.tiles + (channel to updatedTile))
        }
    }

    fun saveSnapshot(channel: Int, overrideBitmap: Bitmap? = null) {
        val tile = _uiState.value.tiles[channel]
        val jpeg = if (overrideBitmap == null) latestJpegBytes[channel] else null
        val bmp = overrideBitmap ?: tile?.bitmap
        val w = overrideBitmap?.width ?: tile?.width ?: 0
        val h = overrideBitmap?.height ?: tile?.height ?: 0

        viewModelScope.launch(Dispatchers.IO) {
            val result = SnapshotSaver.saveJpeg(
                context = getApplication(),
                channel = channel,
                jpegBytes = jpeg,
                bitmap = bmp,
                width = w,
                height = h,
            )
            result.onSuccess { path ->
                appendLog(channel, "info", "Snapshot saved: $path")
                _uiState.update { it.copy(toastMessage = "Saved Cam $channel snapshot") }
            }.onFailure { err ->
                appendLog(channel, "error", "Snapshot failed: ${err.message}")
                _uiState.update { it.copy(toastMessage = "Snapshot failed: ${err.message}") }
            }
        }
    }

    fun clearLogs() {
        _uiState.update { it.copy(logs = emptyList()) }
    }

    fun consumeToast() {
        _uiState.update { it.copy(toastMessage = null) }
    }

    private fun restartStreams() {
        stopAllHttpWorkers()
        val state = _uiState.value
        if (!appInForeground || !state.config.isConfigured) return
        if (state.settings.engine != VideoEngine.HTTP_FAST) return

        val activeChannels = if (state.focusedChannel != null) {
            listOf(state.focusedChannel)
        } else {
            state.settings.visibleChannels
        }

        for (ch in activeChannels) {
            val worker = HttpSnapshotWorker(
                channel = ch,
                config = state.config,
                onFrame = { frame -> handleHttpFrame(frame) },
                onStatus = { channel, status, online ->
                    _uiState.update { cur ->
                        val prev = cur.tiles[channel] ?: CameraTileState(channel)
                        cur.copy(tiles = cur.tiles + (channel to prev.copy(status = status, isOnline = online)))
                    }
                },
                onFps = { channel, fps ->
                    _uiState.update { cur ->
                        val prev = cur.tiles[channel] ?: CameraTileState(channel)
                        cur.copy(tiles = cur.tiles + (channel to prev.copy(fps = fps)))
                    }
                },
                onErrorLog = { channel, message ->
                    appendLog(channel, "error", message)
                },
            ).apply {
                paused = state.paused
                focused = (state.focusedChannel == ch)
                qualityMode = state.settings.qualityMode
                targetFps = state.settings.targetFps
            }
            httpWorkers[ch] = worker
            worker.start()
        }
    }

    private fun handleHttpFrame(frame: CameraFrame) {
        latestJpegBytes[frame.channel] = frame.jpegBytes
        _uiState.update { cur ->
            val prev = cur.tiles[frame.channel] ?: CameraTileState(frame.channel)
            cur.copy(
                tiles = cur.tiles + (
                    frame.channel to prev.copy(
                        bitmap = frame.bitmap,
                        width = frame.width,
                        height = frame.height,
                        isOnline = true,
                        status = "Online",
                    )
                )
            )
        }
    }

    private fun stopAllHttpWorkers() {
        httpWorkers.values.forEach { it.stop() }
        httpWorkers.clear()
    }

    private fun restartAlertStream() {
        stopAlertStream()
        val state = _uiState.value
        if (!appInForeground || !state.config.isConfigured || !state.settings.alertsEnabled) {
            _uiState.update { it.copy(alertStatus = "AlertStream Paused") }
            return
        }
        val client = AlertStreamClient(
            config = state.config,
            onMotion = { ch, ts -> handleMotionEvent(ch, ts) },
            onStatus = { status -> _uiState.update { it.copy(alertStatus = status) } },
        )
        alertClient = client
        client.start()
    }

    private fun stopAlertStream() {
        alertClient?.stop()
        alertClient = null
    }

    private fun handleMotionEvent(channel: Int, timestamp: String) {
        appendLog(channel, "motion", "Motion detected on Camera $channel", timestamp)
        _uiState.update { cur ->
            val prev = cur.tiles[channel] ?: CameraTileState(channel)
            cur.copy(tiles = cur.tiles + (channel to prev.copy(motionActive = true)))
        }
        if (_uiState.value.settings.autoSaveOnMotion) {
            saveSnapshot(channel)
        }
        motionResetJobs[channel]?.cancel()
        motionResetJobs[channel] = viewModelScope.launch {
            delay(5000)
            _uiState.update { cur ->
                val prev = cur.tiles[channel] ?: return@update cur
                cur.copy(tiles = cur.tiles + (channel to prev.copy(motionActive = false)))
            }
        }
    }

    private fun appendLog(
        channel: Int?,
        level: String,
        message: String,
        timestamp: String = SimpleDateFormat("HH:mm:ss", Locale.US).format(Date()),
    ) {
        val entry = ActivityLogEntry(
            id = logIdCounter.incrementAndGet(),
            timestamp = timestamp,
            channel = channel,
            level = level,
            message = message,
        )
        _uiState.update { cur ->
            cur.copy(logs = (listOf(entry) + cur.logs).take(150))
        }
    }

    override fun onCleared() {
        super.onCleared()
        stopAllHttpWorkers()
        stopAlertStream()
    }
}
