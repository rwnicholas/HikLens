package io.github.rwnicholas.hiklens.network

import io.github.rwnicholas.hiklens.model.DvrConfig
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.InterruptedIOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.TimeUnit

/**
 * Connects to Hikvision ISAPI /ISAPI/Event/notification/alertStream and emits
 * real-time motion detection events (VMD / motion / Motion alarm).
 */
class AlertStreamClient(
    private val config: DvrConfig,
    private val onMotion: (channel: Int, timestamp: String) -> Unit,
    private val onStatus: (status: String) -> Unit,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val digestAuth = DigestAuthenticator(config.username, config.password)
    private val client = OkHttpClient.Builder()
        .authenticator(digestAuth)
        .addInterceptor(digestAuth)
        .connectTimeout(5, TimeUnit.SECONDS)
        .readTimeout(15, TimeUnit.SECONDS)
        .build()

    private var job: Job? = null

    fun start() {
        if (job != null) return
        job = scope.launch {
            val url = config.alertUrl()
            while (isActive) {
                try {
                    onStatus("Connecting to AlertStream…")
                    val request = Request.Builder().url(url).get().build()
                    client.newCall(request).execute().use { response ->
                        if (!response.isSuccessful) {
                            onStatus("AlertStream HTTP ${response.code}")
                            delay(5000)
                            return@use
                        }
                        onStatus("AlertStream Active")
                        val stream = response.body?.byteStream() ?: return@use
                        val chunk = ByteArray(2048)
                        val buffer = StringBuilder()

                        while (isActive) {
                            val read = stream.read(chunk)
                            if (read <= 0) break
                            buffer.append(String(chunk, 0, read, Charsets.ISO_8859_1))

                            var endIdx = buffer.indexOf(CLOSING_TAG)
                            while (endIdx != -1) {
                                val block = buffer.substring(0, endIdx)
                                buffer.delete(0, endIdx + CLOSING_TAG.length)
                                parseMotionChannel(block)?.let { ch ->
                                    val timeStr = SimpleDateFormat("HH:mm:ss", Locale.US).format(Date())
                                    onMotion(ch, timeStr)
                                }
                                endIdx = buffer.indexOf(CLOSING_TAG)
                            }

                            if (buffer.length > 100_000) {
                                buffer.delete(0, buffer.length - 4096)
                            }
                        }
                    }
                } catch (_: InterruptedIOException) {
                    // Normal keepalive read timeout; reconnect quietly
                    if (isActive) continue
                } catch (_: Exception) {
                    if (!isActive) break
                    onStatus("AlertStream reconnecting…")
                    delay(3000)
                }
            }
        }
    }

    fun stop() {
        job?.cancel()
        job = null
        scope.cancel()
        client.dispatcher.cancelAll()
        client.connectionPool.evictAll()
    }

    companion object {
        private const val CLOSING_TAG = "</EventNotificationAlert>"
        private val CHANNEL_REGEX = Regex("""<channelID>(\d+)</channelID>""")

        fun parseMotionChannel(xmlBlock: String): Int? {
            val isMotion = xmlBlock.contains("<eventType>VMD</eventType>") ||
                xmlBlock.contains("<eventType>motion</eventType>") ||
                xmlBlock.contains("<eventType>Motion alarm</eventType>")
            if (!isMotion) return null
            val match = CHANNEL_REGEX.find(xmlBlock) ?: return null
            return match.groupValues[1].toIntOrNull()
        }
    }
}
