package com.shaazifi.app.feature.devices

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.shaazifi.app.feature.router.ChangeController
import com.shaazifi.app.feature.router.submit
import com.shaazifi.app.ui.components.Note
import java.time.Instant
import kotlinx.coroutines.delay

@Composable
internal fun timerExpired(timer: InternetTimer?): Boolean {
    var expired by remember(timer) { mutableStateOf(timer != null && timer.end <= Instant.now()) }
    LaunchedEffect(timer) {
        if (timer != null && !expired) {
            delay((timer.end.toEpochMilli() - System.currentTimeMillis()).coerceAtLeast(0))
            expired = true
        }
    }
    return expired
}

@Composable
internal fun TimerControls(device: Device, list: DeviceList, changes: ChangeController) {
    val rules = list.accessRules ?: return
    val timer = device.timer
    val expired = timerExpired(timer)
    var open by remember(device.mac, timer) { mutableStateOf(false) }
    var error by remember(device.mac, timer) { mutableStateOf<String?>(null) }
    if (timer != null && !expired) {
        val cutoff = formatTimerCutoff(timer.end)
        Note("Internet pauses at $cutoff (phone time).")
        TextButton(onClick = { error = changes.submit(cancelTimer(timer, device)) }) { Text("Cancel timer") }
    }
    val familyPaused = rules.any { it.mac == device.mac && it.enabled && !it.scheduled && it.family != null }
    val zone = list.zone
    if (!familyPaused && (device.network?.sourceZone ?: "lan") == "lan") {
        if (zone == null) {
            Note("Internet timers require a readable router time zone.")
        } else {
            OutlinedButton(onClick = { open = true }) {
                Text(if (timer == null || expired) "Allow internet for…" else "Replace timer")
            }
        }
    }
    error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
    if (!open) return
    var hours by remember { mutableStateOf("") }
    var minutes by remember { mutableStateOf("") }
    val mins = minutes.toIntOrNull() ?: 0
    val total = (hours.toIntOrNull() ?: 0) * 60 + mins
    AlertDialog(
        onDismissRequest = { open = false },
        title = { Text("Allow internet for ${device.name}") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("Choose 1 minute to 7 days. Time counts down even when the device is offline. Internet pauses when time runs out.")
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(hours, { if (it.length <= 3 && it.all(Char::isDigit)) hours = it },
                        Modifier.weight(1f), singleLine = true, label = { Text("Hours") },
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number))
                    OutlinedTextField(minutes, { if (it.length <= 2 && it.all(Char::isDigit)) minutes = it },
                        Modifier.weight(1f), singleLine = true, label = { Text("Minutes") }, isError = mins > 59,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number))
                }
                if (mins > 59) Text("Enter 0–59 minutes.")
                if (total > 10080) Text("Maximum duration is 168 hours.")
            }
        },
        confirmButton = {
            Button(enabled = total in 1..10080 && mins < 60, onClick = {
                open = false
                error = changes.submit(allowFor(device, rules, total, zone))
            }) { Text("Review") }
        },
        dismissButton = { TextButton(onClick = { open = false }) { Text("Cancel") } }
    )
}
