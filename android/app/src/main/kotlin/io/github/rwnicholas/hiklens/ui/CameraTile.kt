package io.github.rwnicholas.hiklens.ui

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.rememberTransformableState
import androidx.compose.foundation.gestures.transformable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.rwnicholas.hiklens.model.DvrConfig
import io.github.rwnicholas.hiklens.model.QualityMode
import io.github.rwnicholas.hiklens.model.VideoEngine
import io.github.rwnicholas.hiklens.model.effectiveRtspStream
import io.github.rwnicholas.hiklens.ui.theme.HikAmber
import io.github.rwnicholas.hiklens.ui.theme.HikBorder
import io.github.rwnicholas.hiklens.ui.theme.HikGreen
import io.github.rwnicholas.hiklens.ui.theme.HikRed
import io.github.rwnicholas.hiklens.ui.theme.HikSky
import io.github.rwnicholas.hiklens.ui.theme.HikSurface
import io.github.rwnicholas.hiklens.ui.theme.HikTextMuted
import io.github.rwnicholas.hiklens.ui.theme.HikTextPrimary

@Composable
fun CameraTile(
    tile: CameraTileState,
    config: DvrConfig,
    engine: VideoEngine,
    qualityMode: QualityMode,
    paused: Boolean,
    isFocused: Boolean,
    onClick: (() -> Unit)?,
    onRtspStatus: (status: String, online: Boolean, w: Int, h: Int) -> Unit,
    onRtspSnapshotProvider: ((() -> Bitmap?)?) -> Unit,
    modifier: Modifier = Modifier,
) {
    val borderColor = if (tile.motionActive) HikRed else HikBorder
    val borderWidth = if (tile.motionActive) 2.5.dp else 1.dp

    var scale by remember(tile.channel, isFocused) { mutableFloatStateOf(1f) }
    var offset by remember(tile.channel, isFocused) { mutableStateOf(Offset.Zero) }
    val transformState = rememberTransformableState { zoomChange, panChange, _ ->
        val nextScale = (scale * zoomChange).coerceIn(1f, 4f)
        scale = nextScale
        offset = if (nextScale > 1f) {
            Offset(
                x = (offset.x + panChange.x).coerceIn(-600f, 600f),
                y = (offset.y + panChange.y).coerceIn(-400f, 400f),
            )
        } else {
            Offset.Zero
        }
    }

    val shape = RoundedCornerShape(10.dp)
    val baseModifier = modifier
        .clip(shape)
        .background(HikSurface)
        .border(borderWidth, borderColor, shape)
        .let { m -> if (!isFocused) m.aspectRatio(16f / 9f) else m }
        .let { m -> if (onClick != null) m.clickable(onClick = onClick) else m }

    Box(modifier = baseModifier) {
        if (engine == VideoEngine.RTSP && config.isConfigured) {
            val stream = effectiveRtspStream(qualityMode, isFocused)
            val rtspUrl = config.rtspUrl(tile.channel, stream)
            RtspCameraSurface(
                rtspUrl = rtspUrl,
                paused = paused,
                onStatusChanged = onRtspStatus,
                onSnapshotProviderReady = onRtspSnapshotProvider,
                modifier = Modifier.fillMaxSize(),
            )
        } else {
            val bmp = tile.bitmap
            if (bmp != null) {
                Image(
                    bitmap = bmp.asImageBitmap(),
                    contentDescription = "Camera ${tile.channel}",
                    contentScale = ContentScale.Fit,
                    modifier = Modifier
                        .fillMaxSize()
                        .let { m ->
                            if (isFocused) {
                                m
                                    .transformable(state = transformState)
                                    .graphicsLayer(
                                        scaleX = scale,
                                        scaleY = scale,
                                        translationX = offset.x,
                                        translationY = offset.y,
                                    )
                            } else {
                                m
                            }
                        },
                )
            } else {
                Column(
                    modifier = Modifier.fillMaxSize(),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center,
                ) {
                    Text(
                        text = "Cam ${tile.channel}",
                        color = HikTextPrimary,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                    Text(
                        text = if (paused) "Paused" else tile.status,
                        color = HikTextMuted,
                        fontSize = 12.sp,
                    )
                }
            }
        }

        // Top overlay bar: Cam badge + status dot on left, resolution + FPS on right
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .align(Alignment.TopCenter)
                .padding(6.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                modifier = Modifier
                    .background(Color(0xB30B0E14), RoundedCornerShape(6.dp))
                    .padding(horizontal = 7.dp, vertical = 3.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                val dotColor = when {
                    paused -> HikAmber
                    tile.isOnline -> HikGreen
                    tile.status.startsWith("Connecting") -> HikAmber
                    else -> HikRed
                }
                Box(
                    modifier = Modifier
                        .size(7.dp)
                        .clip(CircleShape)
                        .background(dotColor),
                )
                Text(
                    text = "Cam ${tile.channel}",
                    color = HikTextPrimary,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                if (tile.motionActive) {
                    Text(
                        text = "MOTION",
                        color = Color.White,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier
                            .background(HikRed, RoundedCornerShape(4.dp))
                            .padding(horizontal = 4.dp, vertical = 1.dp),
                    )
                }
            }

            Row(
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (tile.width > 0 && tile.height > 0) {
                    Text(
                        text = "${tile.width}x${tile.height}",
                        color = HikSky,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Medium,
                        modifier = Modifier
                            .background(Color(0xB30B0E14), RoundedCornerShape(6.dp))
                            .padding(horizontal = 6.dp, vertical = 3.dp),
                    )
                }
                val rateBadge = when {
                    paused -> "PAUSED"
                    engine == VideoEngine.RTSP -> "RTSP"
                    tile.fps > 0f -> "${"%.1f".format(tile.fps)} fps"
                    else -> null
                }
                if (rateBadge != null) {
                    Text(
                        text = rateBadge,
                        color = HikTextPrimary,
                        fontSize = 10.sp,
                        modifier = Modifier
                            .background(Color(0xB30B0E14), RoundedCornerShape(6.dp))
                            .padding(horizontal = 6.dp, vertical = 3.dp),
                    )
                }
            }
        }

        // Bottom status strip when offline or error
        if (!tile.isOnline && tile.bitmap != null && !paused) {
            Text(
                text = tile.status,
                color = Color.White,
                fontSize = 11.sp,
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .padding(6.dp)
                    .background(Color(0xCC991B1B), RoundedCornerShape(6.dp))
                    .padding(horizontal = 6.dp, vertical = 2.dp),
            )
        }
    }
}
