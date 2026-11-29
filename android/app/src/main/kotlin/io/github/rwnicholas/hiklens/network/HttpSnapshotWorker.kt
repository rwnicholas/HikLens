package io.github.rwnicholas.hiklens.network

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import io.github.rwnicholas.hiklens.model.DvrConfig
import io.github.rwnicholas.hiklens.model.QualityMode
import io.github.rwnicholas.hiklens.model.effectiveMaxResolution
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import okhttp3.ConnectionPool
import okhttp3.OkHttpClient
import okhttp3.Request
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

data class CameraFrame(
    val channel: Int,
    val bitmap: Bitmap,
    val jpegBytes: ByteArray,
    val width: Int,
    val height: Int,
)

/**
 * Fast HTTP Digest snapshot poller matching the desktop HikLens CameraWorker.
 * Uses persistent keep-alive connections + preemptive Digest auth and up to 2 concurrent
 * sub-workers per channel when target FPS > 5.
 */
class HttpSnapshotWorker(
    private val channel: Int,
    private val config: DvrConfig,
    private val onFrame: (CameraFrame) -> Unit,
    private val onStatus: (channel: Int, status: String, online: Boolean) -> Unit,
    private val onFps: (channel: Int, fps: Float) -> Unit,
    private val onErrorLog: (channel: Int, message: String) -> Unit,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val digestAuth = DigestAuthenticator(config.username, config.password)
    private val client: OkHttpClient = OkHttpClient.Builder()
        .authenticator(digestAuth)
        .addInterceptor(digestAuth)
        .connectionPool(ConnectionPool(4, 30, TimeUnit.SECONDS))
        .connectTimeout(2500, TimeUnit.MILLISECONDS)
        .readTimeout(2500, TimeUnit.MILLISECONDS)
        .retryOnConnectionFailure(true)
        .build()

    @Volatile
    var paused: Boolean = false

    @Volatile
    var focused: Boolean = false

    @Volatile
    var qualityMode: QualityMode = QualityMode.AUTO

    @Volatile
    var targetFps: Int = 5

    private val framesCounted = AtomicInteger(0)
    private var jobs: List<Job> = emptyList()

    fun start() {
        if (jobs.isNotEmpty()) return
        onStatus(channel, "Connecting…", false)

        val worker0 = scope.launch { subWorker(0) }
        val worker1 = scope.launch { subWorker(1) }
        val fpsJob = scope.launch {
            var lastTime = System.nanoTime()
            while (isActive) {
                delay(950)
                val now = System.nanoTime()
                val durSec = (now - lastTime) / 1_000_000_000.0
                if (durSec >= 0.8) {
                    val count = framesCounted.getAndSet(0)
                    val fps = ((count / durSec) * 10.0).toInt() / 10.0f
                    onFps(channel, fps)
                    lastTime = now
                }
            }
        }
        jobs = listOf(worker0, worker1, fpsJob)
    }

    fun stop() {
        jobs.forEach { it.cancel() }
        jobs = emptyList()
        scope.cancel()
        client.dispatcher.cancelAll()
        client.connectionPool.evictAll()
    }

    private suspend fun subWorker(subId: Int) {
        if (subId > 0) delay(subId * 80L)
        var backoffMs = 500L
        var failureLogged = false

        while (scope.isActive) {
            if (paused) {
                delay(100)
                continue
            }
            if (subId > 0 && targetFps <= 5) {
                delay(150)
                continue
            }

            val maxRes = effectiveMaxResolution(qualityMode, focused)
            val url = config.snapshotUrl(channel, maxRes)
            val reqStart = System.nanoTime()

            try {
                val request = Request.Builder().url(url).get().build()
                client.newCall(request).execute().use { response ->
                    if (response.isSuccessful) {
                        val bytes = response.body?.bytes()
                        if (bytes != null && bytes.isNotEmpty()) {
                            val bmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                            if (bmp != null) {
                                framesCounted.incrementAndGet()
                                onFrame(
                                    CameraFrame(
                                        channel = channel,
                                        bitmap = bmp,
                                        jpegBytes = bytes,
                                        width = bmp.width,
                                        height = bmp.height,
                                    )
                                )
                                onStatus(channel, "Online", true)
                                backoffMs = 500L
                                failureLogged = false
                            }
                        }
                    } else {
                        val code = response.code
                        onStatus(channel, "HTTP $code", false)
                        if (!failureLogged) {
                            onErrorLog(channel, "HTTP snapshot request failed (HTTP $code)")
                            failureLogged = true
                        }
                        delay(backoffMs)
                        backoffMs = (backoffMs * 3 / 2).coerceAtMost(4000L)
                    }
                }
            } catch (e: Exception) {
                if (!scope.isActive) break
                onStatus(channel, "Offline", false)
                if (!failureLogged) {
                    onErrorLog(channel, "HTTP snapshot failed (${e.javaClass.simpleName})")
                    failureLogged = true
                }
                delay(backoffMs)
                backoffMs = (backoffMs * 3 / 2).coerceAtMost(4000L)
            }

            val elapsedMs = (System.nanoTime() - reqStart) / 1_000_000L
            val workerCount = if (targetFps <= 5) 1 else 2
            val targetGapMs = (workerCount * 1000L) / targetFps.coerceIn(1, 30)
            if (elapsedMs < targetGapMs) {
                delay(targetGapMs - elapsedMs)
            }
        }
    }
}
