package io.github.rwnicholas.hiklens.model

import java.net.URLEncoder
import java.nio.charset.StandardCharsets

enum class VideoEngine(val label: String, val shortLabel: String) {
    HTTP_FAST("HTTP Snapshot (Fast)", "HTTP"),
    RTSP("RTSP (Hardware Decode)", "RTSP"),
}

enum class QualityMode(val label: String, val shortLabel: String) {
    AUTO("Auto (1080p Focus / 480p Grid)", "Auto"),
    MAX("Max (1080p Full HD Always)", "1080p"),
    STANDARD("Standard (480p Fast)", "480p"),
}

data class DvrConfig(
    val ip: String = "192.0.2.1",
    val httpPort: Int = 80,
    val rtspPort: Int = 554,
    val username: String = "",
    val password: String = "",
    val channels: List<Int> = listOf(1, 2, 3, 4),
) {
    fun snapshotUrl(channel: Int, maxResolution: Boolean): String {
        val base = "http://$ip:$httpPort/ISAPI/Streaming/channels/${channel}01/picture"
        return if (maxResolution) {
            "$base?videoResolutionWidth=1920&videoResolutionHeight=1080"
        } else {
            base
        }
    }

    fun rtspUrl(channel: Int, stream: Int = 1): String {
        val creds = if (username.isNotEmpty() || password.isNotEmpty()) {
            val u = URLEncoder.encode(username, StandardCharsets.UTF_8.toString()).replace("+", "%20")
            val p = URLEncoder.encode(password, StandardCharsets.UTF_8.toString()).replace("+", "%20")
            "$u:$p@"
        } else {
            ""
        }
        return "rtsp://$creds$ip:$rtspPort/Streaming/Channels/${channel}0$stream"
    }

    fun alertUrl(): String = "http://$ip:$httpPort/ISAPI/Event/notification/alertStream"

    val isConfigured: Boolean
        get() = ip.isNotBlank() && ip != "192.0.2.1"

    companion object {
        fun parseChannels(raw: String): List<Int>? {
            val tokens = raw.split(",").map { it.trim() }.filter { it.isNotEmpty() }
            if (tokens.isEmpty()) return null
            val parsed = tokens.mapNotNull { it.toIntOrNull() }
            if (parsed.size != tokens.size) return null
            if (parsed.any { it < 1 } || parsed.distinct().size != parsed.size) return null
            return parsed
        }
    }
}

data class ViewerSettings(
    val engine: VideoEngine = VideoEngine.HTTP_FAST,
    val qualityMode: QualityMode = QualityMode.AUTO,
    val targetFps: Int = 5,
    val visibleChannels: List<Int> = listOf(1, 2, 3, 4),
    val alertsEnabled: Boolean = true,
    val autoSaveOnMotion: Boolean = false,
)

data class ActivityLogEntry(
    val id: Long,
    val timestamp: String,
    val channel: Int?,
    val level: String, // "motion", "error", "info"
    val message: String,
)

fun effectiveMaxResolution(qualityMode: QualityMode, isFocused: Boolean): Boolean =
    when (qualityMode) {
        QualityMode.MAX -> true
        QualityMode.STANDARD -> false
        QualityMode.AUTO -> isFocused
    }

fun effectiveRtspStream(qualityMode: QualityMode, isFocused: Boolean): Int =
    if (effectiveMaxResolution(qualityMode, isFocused)) 1 else 2

fun cameraGridColumns(cameraCount: Int, isLandscape: Boolean): Int {
    if (cameraCount <= 1) return 1
    if (isLandscape) {
        return when {
            cameraCount <= 4 -> 2
            cameraCount <= 9 -> 3
            else -> 4
        }
    }
    return when {
        cameraCount == 2 -> 1
        cameraCount <= 6 -> 2
        else -> 3
    }
}
