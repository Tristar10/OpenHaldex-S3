package com.openhaldex.app.ui

import android.text.format.Formatter
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.openhaldex.app.AppModel
import com.openhaldex.app.ble.LinkState
import kotlinx.coroutines.delay
import java.io.File

/** Drive logger controls and saved CSVs (iOS LoggerView). */
@Composable
fun LoggerScreen(model: AppModel) {
    val ctx = LocalContext.current
    val logger = model.logger
    val recording by logger.recording.collectAsStateWithLifecycle()
    val rows by logger.rows.collectAsStateWithLifecycle()
    val startedAt by logger.startedAt.collectAsStateWithLifecycle()
    val files by logger.files.collectAsStateWithLifecycle()
    val live by model.oh.live.collectAsStateWithLifecycle()
    val engState by model.engine.state.collectAsStateWithLifecycle()
    val eng by model.engine.status.collectAsStateWithLifecycle()
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    var confirmDelete by remember { mutableStateOf<File?>(null) }

    LaunchedEffect(recording) {
        logger.refreshFiles()
        while (recording) { now = System.currentTimeMillis(); delay(1000) }
    }

    Screen {
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text("Logger", fontSize = 30.sp, fontWeight = FontWeight.Black, color = Color.White)
            ThemedCard {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Dot(if (recording) Palette.pink else Color.White.copy(alpha = 0.2f), 10)
                    Spacer(Modifier.width(8.dp))
                    Text(if (recording) "Recording" else "Stopped", color = Color.White, fontWeight = FontWeight.Bold, fontSize = 17.sp)
                    Spacer(Modifier.weight(1f))
                    startedAt?.let { Text(elapsed((now - it) / 1000), color = Palette.secondary) }
                }
                if (recording) ValueRow("Rows", "$rows")
                ValueRow("OpenHaldex", if (live != null) "live" else "not connected")
                ValueRow(
                    "TT-Engine",
                    if (eng?.powertrainFresh == true) "live" else if (engState == LinkState.Ready) "connected, no engine data" else "not connected",
                )
                Button(
                    onClick = { if (recording) logger.stop() else logger.start() },
                    colors = ButtonDefaults.buttonColors(
                        containerColor = if (recording) Palette.pink else Palette.blue, contentColor = Color.White,
                    ),
                    modifier = Modifier.fillMaxWidth(),
                ) { Text(if (recording) "Stop recording" else "Start recording") }
                Text(
                    "Writes one CSV per session: Haldex mode and lock, speed, throttle, brake, steering, plus the TT-Engine values (rpm, torque, est. hp, boost, temps, gear, timing, knock). About 15 rows a second. Keeps recording with the screen off (a notification shows while it runs).",
                    color = Palette.secondary, fontSize = 12.sp,
                )
            }

            SectionTitle("Saved logs")
            ThemedCard {
                if (files.isEmpty()) Text("No logs yet.", color = Palette.secondary)
                files.forEach { f ->
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(f.nameWithoutExtension, color = Color.White, fontSize = 14.sp)
                            Text(Formatter.formatShortFileSize(ctx, f.length()), color = Palette.secondary, fontSize = 12.sp)
                        }
                        IconButton(onClick = { logger.share(ctx, f) }) {
                            Icon(Icons.Filled.Share, contentDescription = "Share", tint = Palette.cyan)
                        }
                        IconButton(onClick = { confirmDelete = f }) {
                            Icon(Icons.Filled.Delete, contentDescription = "Delete", tint = Palette.pink)
                        }
                    }
                }
            }
        }
    }

    confirmDelete?.let { f ->
        AlertDialog(
            onDismissRequest = { confirmDelete = null },
            title = { Text("Delete ${f.name}?") },
            text = { Text("This removes the log from the phone.") },
            confirmButton = {
                TextButton(onClick = { logger.delete(f); confirmDelete = null }) { Text("Delete", color = Palette.pink) }
            },
            dismissButton = { TextButton(onClick = { confirmDelete = null }) { Text("Cancel") } },
            containerColor = Palette.navyHigh,
        )
    }
}

private fun elapsed(s: Long) = String.format("%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
