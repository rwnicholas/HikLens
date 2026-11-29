package io.github.rwnicholas.hiklens.ui

import android.graphics.Bitmap
import android.view.LayoutInflater
import android.view.TextureView
import androidx.annotation.OptIn
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.rtsp.RtspMediaSource
import androidx.media3.ui.PlayerView
import io.github.rwnicholas.hiklens.R

/**
 * Native hardware-decoded RTSP video view powered by AndroidX Media3 ExoPlayer.
 * Uses RTP over TCP for reliable Hikvision DVR streaming and a TextureView surface
 * so instant snapshots can be captured cleanly.
 */
@OptIn(UnstableApi::class)
@Composable
fun RtspCameraSurface(
    rtspUrl: String,
    paused: Boolean,
    onStatusChanged: (status: String, isOnline: Boolean, width: Int, height: Int) -> Unit,
    onSnapshotProviderReady: ((() -> Bitmap?)?) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current

    val player = remember(rtspUrl) {
        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                /* minBufferMs = */ 500,
                /* maxBufferMs = */ 2000,
                /* bufferForPlaybackMs = */ 250,
                /* bufferForPlaybackAfterRebufferMs = */ 500,
            )
            .build()

        ExoPlayer.Builder(context)
            .setLoadControl(loadControl)
            .build()
            .apply {
                volume = 0f
                playWhenReady = !paused
            }
    }

    DisposableEffect(player, rtspUrl) {
        val listener = object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                when (playbackState) {
                    Player.STATE_BUFFERING -> onStatusChanged("Connecting RTSP…", false, 0, 0)
                    Player.STATE_READY -> onStatusChanged("Online (RTSP)", true, 0, 0)
                    Player.STATE_ENDED -> onStatusChanged("Stream ended", false, 0, 0)
                    Player.STATE_IDLE -> Unit
                }
            }

            override fun onVideoSizeChanged(videoSize: VideoSize) {
                if (videoSize.width > 0 && videoSize.height > 0) {
                    onStatusChanged("Online (RTSP)", true, videoSize.width, videoSize.height)
                }
            }

            override fun onPlayerError(error: PlaybackException) {
                val msg = error.errorCodeName.take(28)
                onStatusChanged("RTSP err: $msg", false, 0, 0)
            }
        }
        player.addListener(listener)

        try {
            onStatusChanged("Connecting RTSP…", false, 0, 0)
            val mediaSource = RtspMediaSource.Factory()
                .setForceUseRtpTcp(true)
                .setTimeoutMs(8_000L)
                .createMediaSource(MediaItem.fromUri(rtspUrl))
            player.setMediaSource(mediaSource)
            player.prepare()
        } catch (e: Exception) {
            onStatusChanged("RTSP error", false, 0, 0)
        }

        onDispose {
            onSnapshotProviderReady(null)
            player.removeListener(listener)
            player.release()
        }
    }

    LaunchedEffect(player, paused) {
        player.playWhenReady = !paused
    }

    AndroidView(
        modifier = modifier.fillMaxSize(),
        factory = { ctx ->
            (LayoutInflater.from(ctx).inflate(R.layout.rtsp_player_view, null) as PlayerView).apply {
                setKeepContentOnPlayerReset(true)
                this.player = player
            }
        },
        update = { view ->
            if (view.player !== player) {
                view.player = player
            }
            onSnapshotProviderReady {
                (view.videoSurfaceView as? TextureView)?.bitmap
            }
        },
    )
}
