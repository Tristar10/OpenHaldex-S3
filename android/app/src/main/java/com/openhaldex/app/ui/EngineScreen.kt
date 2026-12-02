package com.openhaldex.app.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.openhaldex.app.AppModel
import com.openhaldex.app.ble.EngineStatus
import com.openhaldex.app.ble.LinkState
import kotlin.math.roundToInt

/** Live powertrain data from the TT-Engine board (iOS EngineView). */
@Composable
fun EngineScreen(model: AppModel) {
    val state by model.engine.state.collectAsStateWithLifecycle()
    val name by model.engine.gatt.deviceName.collectAsStateWithLifecycle()
    val apiReady by model.engine.apiReady.collectAsStateWithLifecycle()
    val st by model.engine.status.collectAsStateWithLifecycle()
    var peakHp by remember { mutableIntStateOf(0) }
    LaunchedEffect(st?.estHp) {
        val s = st
        val hp = s?.estHp
        if (hp != null && s.powertrainFresh) peakHp = maxOf(peakHp, hp)
    }

    Screen {
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text("Engine", fontSize = 30.sp, fontWeight = FontWeight.Black, color = Color.White)
            ThemedCard {
                ValueRow("TT-Engine board", linkText(state, name), if (state == LinkState.Ready) Palette.cyan else Palette.secondary)
                val s = st
                if (state == LinkState.Ready && s != null && !s.powertrainFresh) {
                    Text("Connected, but no fresh powertrain frames. Check the board's CAN tap.", color = Palette.orange, fontSize = 13.sp)
                }
                if (state == LinkState.Ready && !apiReady) {
                    Text("This TT-Engine firmware has no settings API (v0.1.3+ needed).", color = Palette.orange, fontSize = 13.sp)
                }
                TextButton(onClick = { model.engine.gatt.reconnect() }) { Text("Reconnect", color = Palette.cyan) }
            }
            val s = st
            if (s == null) {
                Text(
                    "The app looks for the TT-Engine powertrain board alongside the OpenHaldex controller. It can share the link with RaceChrono.",
                    color = Palette.secondary, fontSize = 13.sp,
                )
                return@Column
            }
            ThemedCard { EngineCard(s) }
            SectionTitle("Torque")
            ThemedCard {
                ValueRow("Actual", nm(s.torqueNm))
                ValueRow("Requested", nm(s.torqueReqNm))
                ValueRow("Estimated power", s.estHp?.let { "$it hp (${(it * 1.01387).roundToInt()} PS)" } ?: DASH)
                ValueRow("Peak this session", if (peakHp > 0) "$peakHp hp" else DASH)
            }
            SectionTitle("Pressures")
            ThemedCard {
                ValueRow("Boost", s.boostMbar?.let { String.format("%+.2f bar", it / 1000.0) } ?: DASH)
                ValueRow("Relative MAP", s.mapRelMbar?.let { "$it mbar" } ?: DASH)
            }
            SectionTitle("Temperatures")
            ThemedCard {
                ValueRow("Coolant", deg(s.coolantC))
                ValueRow("Oil", deg(s.oilC))
                ValueRow("Intake", deg(s.intakeC))
            }
            SectionTitle("Ignition (OBD)")
            ThemedCard {
                ValueRow("Timing", s.timingDeg?.let { String.format("%.2f°", it) } ?: DASH)
                for (i in 0 until 4) {
                    ValueRow("Knock retard cyl ${i + 1}", s.knockDeg[i]?.let { String.format("%.1f°", it) } ?: DASH)
                }
            }
            SectionTitle("Driver")
            ThemedCard {
                ValueRow("Pedal", s.pedalPct?.let { String.format("%.1f %%", it) } ?: DASH)
                ValueRow("Gear", s.gearText ?: DASH)
                ValueRow("Gear / selector (raw)", "${s.gearRaw ?: DASH} / ${s.selector ?: DASH}")
            }
            SectionTitle("Board")
            ThemedCard {
                FlagRow("Ignition", if (s.ignitionKnown) (if (s.ignitionOn) "On" else "Off") else "Not on this bus", s.ignitionOn)
                FlagRow("OpenHaldex ESP-NOW", if (s.espNowLink) "Receiving" else "No data", s.espNowLink)
                FlagRow("Cockpit (MMI)", if (s.cockpitLink) "Linked" else "Not linked", s.cockpitLink)
                ValueRow("Powertrain frames/s", s.framesPerSec?.toString() ?: DASH)
                ValueRow("RPM frame age", s.rpmAgeMs?.let { "$it ms" } ?: DASH)
                ValueRow("Uptime", s.uptimeS?.let { "${it / 60} min ${it % 60} s" } ?: DASH)
            }
        }
    }
}

private fun nm(v: Int?) = v?.let { "$it Nm" } ?: DASH
private fun deg(v: Int?) = v?.let { "$it °C" } ?: DASH

/** Compact gauge block: rpm, boost, torque, gear; temps and est. hp; timing/knock. */
@Composable
fun EngineCard(s: EngineStatus) {
    Column(Modifier.alpha(if (s.powertrainFresh) 1f else 0.45f), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row {
            Stat(s.rpm?.toString() ?: DASH, "RPM", Palette.ice, Modifier.weight(1f))
            Stat(s.boostMbar?.let { String.format("%+.2f", it / 1000.0) } ?: DASH, "BOOST BAR",
                if ((s.boostMbar ?: 0) > 0) Palette.cyan else Palette.ice, Modifier.weight(1f))
            Stat(s.torqueNm?.toString() ?: DASH, "TORQUE NM", Palette.pink, Modifier.weight(1f))
            Stat(s.gearText ?: DASH, "GEAR", Palette.cyan, Modifier.weight(1f))
        }
        Row {
            Stat(s.coolantC?.let { "$it°" } ?: DASH, "COOLANT", Color.White, Modifier.weight(1f), big = false)
            Stat(s.oilC?.let { "$it°" } ?: DASH, "OIL", Color.White, Modifier.weight(1f), big = false)
            Stat(s.intakeC?.let { "$it°" } ?: DASH, "INTAKE", Color.White, Modifier.weight(1f), big = false)
            Stat(s.estHp?.toString() ?: DASH, "EST HP", Palette.pink, Modifier.weight(1f), big = false)
        }
        s.timingDeg?.let { t ->
            val k = s.worstKnockDeg
            val kColor = when {
                (k ?: 0.0) <= -2 -> Palette.pink
                (k ?: 0.0) < 0 -> Palette.orange
                else -> Palette.cyan
            }
            Row {
                Stat(String.format("%.1f°", t), "TIMING", Palette.ice, Modifier.weight(1f), big = false)
                Stat(k?.let { String.format("%.1f°", it) } ?: DASH, "WORST KNOCK", kColor, Modifier.weight(1f), big = false)
                Stat(s.knockDeg.joinToString(" ") { v -> v?.let { String.format("%.1f", it) } ?: DASH },
                    "CYL 1-4", Palette.secondary, Modifier.weight(1f), big = false)
            }
        }
    }
}
