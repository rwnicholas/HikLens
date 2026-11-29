package io.github.rwnicholas.hiklens.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.rwnicholas.hiklens.model.DvrConfig
import io.github.rwnicholas.hiklens.model.QualityMode
import io.github.rwnicholas.hiklens.model.VideoEngine
import io.github.rwnicholas.hiklens.model.ViewerSettings
import io.github.rwnicholas.hiklens.ui.theme.HikRed
import io.github.rwnicholas.hiklens.ui.theme.HikTextMuted

@Composable
fun SettingsDialog(
    config: DvrConfig,
    settings: ViewerSettings,
    onDismiss: () -> Unit,
    onSaveDvr: (DvrConfig) -> Unit,
    onEngineChange: (VideoEngine) -> Unit,
    onQualityChange: (QualityMode) -> Unit,
    onFpsChange: (Int) -> Unit,
    onAlertsEnabledChange: (Boolean) -> Unit,
    onAutoSaveChange: (Boolean) -> Unit,
) {
    var ip by remember { mutableStateOf(if (config.ip == "192.0.2.1") "" else config.ip) }
    var httpPort by remember { mutableStateOf(config.httpPort.toString()) }
    var rtspPort by remember { mutableStateOf(config.rtspPort.toString()) }
    var username by remember { mutableStateOf(config.username) }
    var password by remember { mutableStateOf(config.password) }
    var showPassword by remember { mutableStateOf(false) }
    var channelsText by remember { mutableStateOf(config.channels.joinToString(",")) }
    var errorMsg by remember { mutableStateOf<String?>(null) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("DVR & Stream Settings", fontWeight = FontWeight.SemiBold) },
        text = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                OutlinedTextField(
                    value = ip,
                    onValueChange = { ip = it; errorMsg = null },
                    label = { Text("DVR IP / Hostname") },
                    placeholder = { Text("192.168.1.100") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    OutlinedTextField(
                        value = httpPort,
                        onValueChange = { httpPort = it.filter(Char::isDigit); errorMsg = null },
                        label = { Text("HTTP Port") },
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                        modifier = Modifier.weight(1f),
                    )
                    OutlinedTextField(
                        value = rtspPort,
                        onValueChange = { rtspPort = it.filter(Char::isDigit); errorMsg = null },
                        label = { Text("RTSP Port") },
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                        modifier = Modifier.weight(1f),
                    )
                }

                OutlinedTextField(
                    value = username,
                    onValueChange = { username = it },
                    label = { Text("Username") },
                    placeholder = { Text("admin") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )

                OutlinedTextField(
                    value = password,
                    onValueChange = { password = it },
                    label = { Text("Password") },
                    singleLine = true,
                    visualTransformation = if (showPassword) VisualTransformation.None else PasswordVisualTransformation(),
                    trailingIcon = {
                        IconButton(onClick = { showPassword = !showPassword }) {
                            Icon(
                                imageVector = if (showPassword) Icons.Default.VisibilityOff else Icons.Default.Visibility,
                                contentDescription = "Toggle password visibility",
                            )
                        }
                    },
                    modifier = Modifier.fillMaxWidth(),
                )

                OutlinedTextField(
                    value = channelsText,
                    onValueChange = { channelsText = it; errorMsg = null },
                    label = { Text("Channels (comma-separated)") },
                    placeholder = { Text("1,2,3,4") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )

                if (errorMsg != null) {
                    Text(text = errorMsg!!, color = HikRed, fontSize = 12.sp)
                }

                HorizontalDivider(modifier = Modifier.padding(vertical = 4.dp))

                Text("Video Engine", style = MaterialTheme.typography.labelLarge)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    VideoEngine.entries.forEach { engine ->
                        FilterChip(
                            selected = settings.engine == engine,
                            onClick = { onEngineChange(engine) },
                            label = { Text(engine.shortLabel) },
                        )
                    }
                }
                Text(
                    text = "HTTP uses fast Digest snapshot polling; RTSP uses native Media3 hardware decode.",
                    color = HikTextMuted,
                    fontSize = 11.sp,
                )

                Text("Quality", style = MaterialTheme.typography.labelLarge)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    QualityMode.entries.forEach { mode ->
                        FilterChip(
                            selected = settings.qualityMode == mode,
                            onClick = { onQualityChange(mode) },
                            label = { Text(mode.shortLabel) },
                        )
                    }
                }

                if (settings.engine == VideoEngine.HTTP_FAST) {
                    Text("HTTP Target FPS", style = MaterialTheme.typography.labelLarge)
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        listOf(5, 10, 15, 30).forEach { fps ->
                            FilterChip(
                                selected = settings.targetFps == fps,
                                onClick = { onFpsChange(fps) },
                                label = { Text("$fps") },
                            )
                        }
                    }
                }

                HorizontalDivider(modifier = Modifier.padding(vertical = 4.dp))

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text("Motion AlertStream", style = MaterialTheme.typography.bodyMedium)
                        Text(
                            "Listen to ISAPI motion events",
                            color = HikTextMuted,
                            fontSize = 11.sp,
                        )
                    }
                    Switch(
                        checked = settings.alertsEnabled,
                        onCheckedChange = onAlertsEnabledChange,
                    )
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text("Save Snapshot on Motion", style = MaterialTheme.typography.bodyMedium)
                        Text(
                            "Auto-save to Pictures/HikLens",
                            color = HikTextMuted,
                            fontSize = 11.sp,
                        )
                    }
                    Switch(
                        checked = settings.autoSaveOnMotion,
                        onCheckedChange = onAutoSaveChange,
                    )
                }
            }
        },
        confirmButton = {
            Button(
                onClick = {
                    val trimmedIp = ip.trim()
                    val hPort = httpPort.toIntOrNull()
                    val rPort = rtspPort.toIntOrNull()
                    val parsedChannels = DvrConfig.parseChannels(channelsText)
                    when {
                        trimmedIp.isEmpty() -> errorMsg = "DVR IP address is required."
                        hPort == null || hPort !in 1..65535 -> errorMsg = "HTTP port must be 1–65535."
                        rPort == null || rPort !in 1..65535 -> errorMsg = "RTSP port must be 1–65535."
                        parsedChannels == null -> errorMsg = "Channels must be unique positive numbers (e.g. 1,2,3,4)."
                        else -> {
                            onSaveDvr(
                                DvrConfig(
                                    ip = trimmedIp,
                                    httpPort = hPort,
                                    rtspPort = rPort,
                                    username = username.trim(),
                                    password = password,
                                    channels = parsedChannels,
                                )
                            )
                            onDismiss()
                        }
                    }
                }
            ) {
                Text("Save")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text("Cancel")
            }
        },
    )
}
