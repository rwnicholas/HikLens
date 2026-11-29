package io.github.rwnicholas.hiklens.data

import android.content.Context
import android.content.SharedPreferences
import io.github.rwnicholas.hiklens.model.DvrConfig
import io.github.rwnicholas.hiklens.model.QualityMode
import io.github.rwnicholas.hiklens.model.VideoEngine
import io.github.rwnicholas.hiklens.model.ViewerSettings

class SettingsRepository(context: Context) {
    private val prefs: SharedPreferences =
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun loadDvrConfig(): DvrConfig {
        val ip = prefs.getString(KEY_IP, "192.0.2.1")?.trim().orEmpty().ifEmpty { "192.0.2.1" }
        val httpPort = prefs.getInt(KEY_HTTP_PORT, 80).coerceIn(1, 65535)
        val rtspPort = prefs.getInt(KEY_RTSP_PORT, 554).coerceIn(1, 65535)
        val username = prefs.getString(KEY_USERNAME, "")?.trim().orEmpty()
        val password = prefs.getString(KEY_PASSWORD, "").orEmpty()
        val channelsRaw = prefs.getString(KEY_CHANNELS, "1,2,3,4").orEmpty()
        val channels = DvrConfig.parseChannels(channelsRaw) ?: listOf(1, 2, 3, 4)

        return DvrConfig(
            ip = ip,
            httpPort = httpPort,
            rtspPort = rtspPort,
            username = username,
            password = password,
            channels = channels,
        )
    }

    fun saveDvrConfig(config: DvrConfig) {
        prefs.edit()
            .putString(KEY_IP, config.ip.trim())
            .putInt(KEY_HTTP_PORT, config.httpPort.coerceIn(1, 65535))
            .putInt(KEY_RTSP_PORT, config.rtspPort.coerceIn(1, 65535))
            .putString(KEY_USERNAME, config.username.trim())
            .putString(KEY_PASSWORD, config.password)
            .putString(KEY_CHANNELS, config.channels.joinToString(","))
            .apply()
    }

    fun loadViewerSettings(allChannels: List<Int>): ViewerSettings {
        val engineName = prefs.getString(KEY_ENGINE, VideoEngine.HTTP_FAST.name)
        val engine = VideoEngine.entries.firstOrNull { it.name == engineName } ?: VideoEngine.HTTP_FAST

        val qualityName = prefs.getString(KEY_QUALITY, QualityMode.AUTO.name)
        val quality = QualityMode.entries.firstOrNull { it.name == qualityName } ?: QualityMode.AUTO

        val fps = prefs.getInt(KEY_FPS, 5).let { if (it in listOf(5, 10, 15, 30)) it else 5 }

        val visibleRaw = prefs.getString(KEY_VISIBLE_CHANNELS, null)
        val parsedVisible = visibleRaw?.let { DvrConfig.parseChannels(it) }
        val visible = parsedVisible?.filter { it in allChannels }?.ifEmpty { allChannels } ?: allChannels

        val alertsEnabled = prefs.getBoolean(KEY_ALERTS_ENABLED, true)
        val autoSave = prefs.getBoolean(KEY_AUTO_SAVE_MOTION, false)

        return ViewerSettings(
            engine = engine,
            qualityMode = quality,
            targetFps = fps,
            visibleChannels = visible,
            alertsEnabled = alertsEnabled,
            autoSaveOnMotion = autoSave,
        )
    }

    fun saveViewerSettings(settings: ViewerSettings) {
        prefs.edit()
            .putString(KEY_ENGINE, settings.engine.name)
            .putString(KEY_QUALITY, settings.qualityMode.name)
            .putInt(KEY_FPS, settings.targetFps)
            .putString(KEY_VISIBLE_CHANNELS, settings.visibleChannels.joinToString(","))
            .putBoolean(KEY_ALERTS_ENABLED, settings.alertsEnabled)
            .putBoolean(KEY_AUTO_SAVE_MOTION, settings.autoSaveOnMotion)
            .apply()
    }

    companion object {
        private const val PREFS_NAME = "hiklens_prefs"
        private const val KEY_IP = "dvr_ip"
        private const val KEY_HTTP_PORT = "dvr_http_port"
        private const val KEY_RTSP_PORT = "dvr_rtsp_port"
        private const val KEY_USERNAME = "dvr_username"
        private const val KEY_PASSWORD = "dvr_password"
        private const val KEY_CHANNELS = "dvr_channels"
        private const val KEY_ENGINE = "viewer_engine"
        private const val KEY_QUALITY = "viewer_quality"
        private const val KEY_FPS = "viewer_fps"
        private const val KEY_VISIBLE_CHANNELS = "viewer_visible_channels"
        private const val KEY_ALERTS_ENABLED = "viewer_alerts_enabled"
        private const val KEY_AUTO_SAVE_MOTION = "viewer_auto_save_motion"
    }
}
