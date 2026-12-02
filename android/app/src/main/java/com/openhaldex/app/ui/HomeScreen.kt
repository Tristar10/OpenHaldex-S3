package com.openhaldex.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.openhaldex.app.AppModel
import com.openhaldex.app.ble.LinkState
import com.openhaldex.app.ble.LiveStatus
import com.openhaldex.app.ble.modeLabel

/** Mode buttons: (firmware mode, label). Lock ratios are rear share in %. */
private val modeButtons = listOf(
    "STOCK" to "Off", "FWD" to "FWD", "5050" to "50:50", "6040" to "60:40",
    "7030" to "70:30", "8020" to "80:20", "9010" to "90:10", "SPEED" to "Speed",
    "THROTTLE" to "Throttle", "RPM" to "RPM", "MAP" to "Map",
)

fun linkText(state: LinkState, name: String) = when (state) {
    LinkState.NoPermission -> "Bluetooth permission needed"
    LinkState.BluetoothOff -> "Bluetooth off"
    LinkState.Scanning -> "Searching…"
    LinkState.Connecting -> "Connecting…"
    LinkState.Ready -> name
}

@Composable
fun HomeScreen(model: AppModel) {
    val state by model.oh.state.collectAsStateWithLifecycle()
    val name by model.oh.gatt.deviceName.collectAsStateWithLifecycle()
    val live by model.oh.live.collectAsStateWithLifecycle()
    val engState by model.engine.state.collectAsStateWithLifecycle()
    val eng by model.engine.status.collectAsStateWithLifecycle()
    val presets by model.presets.collectAsStateWithLifecycle()
    val presetActive by model.presetActive.collectAsStateWithLifecycle()
    val l = live

    Screen {
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Text("OpenHaldex", fontSize = 30.sp, fontWeight = FontWeight.Black, color = Color.White)
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Pill(linkText(state, name), ok = state == LinkState.Ready)
                if (l != null) {
                    val canOk = l.canReady && !l.busFailure
                    Pill(if (canOk) "CAN OK" else if (l.busFailure) "CAN bus failure" else "CAN not ready", ok = canOk, warn = l.busFailure)
                    if (l.tempProtection) Pill("Temp protection", ok = false, warn = true)
                }
                Pill(if (engState == LinkState.Ready) "TT-Engine" else "TT-Engine: " + linkText(engState, "").lowercase(), ok = eng?.powertrainFresh == true)
            }

            // Mode and lock
            ThemedCard {
                Row(verticalAlignment = Alignment.Bottom) {
                    Column(Modifier.weight(1f)) {
                        Text("MODE", color = Palette.secondary, fontSize = 11.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.4.sp)
                        Text(l?.let { modeLabel(it.mode).uppercase() } ?: DASH, color = Color.White, fontSize = 32.sp, fontWeight = FontWeight.Black)
                        if (l != null && l.effectiveMode != l.mode) {
                            Text("Effective: ${modeLabel(l.effectiveMode)}", color = Palette.secondary, fontSize = 13.sp)
                        }
                    }
                    Stat(l?.let { "${it.lockActual}%" } ?: DASH, "ACTUAL", Palette.cyan)
                    Spacer(Modifier.width(16.dp))
                    Stat(l?.let { "${it.lockTarget}%" } ?: DASH, "TARGET", Palette.pink)
                }
                LockBar(l?.lockActual ?: 0, l?.lockTarget ?: 0, live = l != null)
            }

            // Driving
            ThemedCard {
                Row {
                    Stat(l?.speedKmh?.toString() ?: DASH, "KM/H", Palette.ice, Modifier.weight(1f))
                    Stat(l?.let { "${it.throttle}%" } ?: DASH, "THROTTLE", Palette.cyan, Modifier.weight(1f))
                    Stat(l?.rpm?.toString() ?: DASH, "RPM", Palette.ice, Modifier.weight(1f))
                }
                Row {
                    Stat(l?.let { if (it.clutchTempValid) "${it.clutchTempC}°" else DASH } ?: DASH, "CLUTCH",
                        if (l?.tempProtection == true) Palette.pink else Palette.cyan, Modifier.weight(1f), big = false)
                    Stat(l?.let { String.format("%.1f", it.brakeBar) } ?: DASH, "BRAKE BAR", Palette.ice, Modifier.weight(1f), big = false)
                    Stat(l?.steeringDeg?.let { String.format("%+.0f°", it) } ?: DASH, "STEER", Palette.ice, Modifier.weight(1f), big = false)
                }
            }

            if (presets.isNotEmpty()) {
                SectionTitle("Presets")
                Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    val active = l?.activePreset ?: presetActive
                    presets.forEach { p ->
                        ChoiceTile(p.name, p.summary, selected = p.id == active, modifier = Modifier.width(140.dp)) {
                            model.applyPreset(p)
                        }
                    }
                }
            }

            SectionTitle("Mode")
            modeButtons.chunked(4).forEach { row ->
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    row.forEach { (mode, label) ->
                        ChoiceTile(label, null, selected = l?.mode == mode, modifier = Modifier.weight(1f)) {
                            model.setMode(mode)
                        }
                    }
                    repeat(4 - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }

            eng?.let { e ->
                SectionTitle("Engine")
                ThemedCard { EngineCard(e) }
            }

            SectionTitle("CAN")
            ThemedCard { CanRows(l) }

            if (l?.captureActive == true) {
                Text("CAN View capture is active — controller held in safe state", color = Color.Yellow, fontSize = 13.sp)
            }
            if (state != LinkState.Ready) {
                Text(
                    "Looking for the OpenHaldex controller over Bluetooth. Keep the board powered and nearby.",
                    color = Palette.secondary, fontSize = 13.sp,
                )
            }
        }
    }
}

@Composable
private fun CanRows(l: LiveStatus?) {
    if (l == null) { Text("Not connected", color = Palette.secondary); return }
    FlagRow("CAN", if (l.busFailure) "Bus failure" else if (l.canReady) "Ready" else "Not ready", l.canReady && !l.busFailure)
    FlagRow("Chassis bus", if (l.chassisSeen) "${l.chassisAgeMs} ms ago" else "Not seen", l.chassisSeen && l.chassisAgeMs < 1000)
    FlagRow("Haldex bus", if (l.haldexSeen) "${l.haldexAgeMs} ms ago" else "Not seen", l.haldexSeen && l.haldexAgeMs < 1000)
    ValueRow("Haldex generation", if (l.generation > 0) "Gen ${l.generation}" else DASH)
    if (l.learning) ValueRow("Learning", "${l.learnProgress}")
    if (l.couplingOpen) FlagRow("Coupling", "Open", false)
    if (l.controllerDisabled) FlagRow("Controller", "Disabled", false)
    if (l.reverse) ValueRow("Reverse", "Engaged")
}

/** Horizontal lock bar: gradient fill for actual, pink tick for target. */
@Composable
fun LockBar(actual: Int, target: Int, live: Boolean) {
    Box(Modifier.fillMaxWidth().height(14.dp).clip(RoundedCornerShape(7.dp)).background(Palette.idle)) {
        if (live) {
            Box(
                Modifier.fillMaxHeight().fillMaxWidth(actual.coerceIn(0, 100) / 100f)
                    .clip(RoundedCornerShape(7.dp)).background(Palette.lock),
            )
        }
    }
    if (live) {
        Box(Modifier.fillMaxWidth()) {
            Row(Modifier.fillMaxWidth()) {
                Spacer(Modifier.weight(target.coerceIn(1, 99).toFloat()))
                Box(Modifier.width(3.dp).height(8.dp).offset(y = (-4).dp).background(Palette.pink))
                Spacer(Modifier.weight((100 - target.coerceIn(1, 99)).toFloat()))
            }
        }
    }
}

@Composable
fun ChoiceTile(title: String, subtitle: String?, selected: Boolean, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val shape = RoundedCornerShape(12.dp)
    Column(
        modifier.clip(shape)
            .then(if (selected) Modifier.background(Palette.active) else Modifier.background(Palette.idle))
            .border(1.dp, if (selected) Palette.cyan.copy(alpha = 0.6f) else Palette.cardStroke, shape)
            .clickable(onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 12.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(title, color = Color.White, fontWeight = FontWeight.Bold, fontSize = 14.sp, maxLines = 1, textAlign = TextAlign.Center)
        if (subtitle != null) {
            Text(subtitle, color = Palette.secondary, fontSize = 11.sp, maxLines = 1, textAlign = TextAlign.Center)
        }
    }
}
