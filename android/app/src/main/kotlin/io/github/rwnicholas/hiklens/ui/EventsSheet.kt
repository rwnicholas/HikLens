package io.github.rwnicholas.hiklens.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.rwnicholas.hiklens.model.ActivityLogEntry
import io.github.rwnicholas.hiklens.ui.theme.HikAmber
import io.github.rwnicholas.hiklens.ui.theme.HikRed
import io.github.rwnicholas.hiklens.ui.theme.HikSky
import io.github.rwnicholas.hiklens.ui.theme.HikTextMuted
import io.github.rwnicholas.hiklens.ui.theme.HikTextPrimary

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun EventsSheet(
    alertStatus: String,
    logs: List<ActivityLogEntry>,
    onClear: () -> Unit,
    onDismiss: () -> Unit,
) {
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column {
                    Text(
                        text = "Activity & Motion Events",
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                    )
                    Text(
                        text = alertStatus,
                        color = HikSky,
                        fontSize = 12.sp,
                    )
                }
                TextButton(onClick = onClear, enabled = logs.isNotEmpty()) {
                    Text("Clear")
                }
            }

            HorizontalDivider()

            if (logs.isEmpty()) {
                Text(
                    text = "No events recorded yet.",
                    color = HikTextMuted,
                    modifier = Modifier.padding(vertical = 24.dp),
                )
            } else {
                LazyColumn(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(max = 360.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    items(logs, key = { it.id }) { entry ->
                        val color = when (entry.level) {
                            "motion" -> HikRed
                            "error" -> HikAmber
                            else -> HikTextPrimary
                        }
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                text = entry.timestamp,
                                color = HikTextMuted,
                                fontSize = 12.sp,
                            )
                            Text(
                                text = entry.message,
                                color = color,
                                fontSize = 13.sp,
                            )
                        }
                    }
                }
            }
        }
    }
}
