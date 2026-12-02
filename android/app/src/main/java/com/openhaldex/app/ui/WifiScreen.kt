package com.openhaldex.app.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.openhaldex.app.AppModel
import com.openhaldex.app.ble.LinkState
import kotlinx.coroutines.delay
import org.json.JSONObject

/** MMI hotspot settings (iOS MoreView WifiView). */
@Composable
fun WifiScreen(model: AppModel) {
    val ohState by model.oh.state.collectAsStateWithLifecycle()
    val engState by model.engine.state.collectAsStateWithLifecycle()
    val engApi by model.engine.apiReady.collectAsStateWithLifecycle()

    var ssid by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var staEnabled by remember { mutableStateOf(true) }
    var alsoEngine by remember { mutableStateOf(true) }
    var mmiTarget by remember { mutableStateOf("") }
    var net by remember { mutableStateOf(JSONObject()) }
    var engineWifi by remember { mutableStateOf(JSONObject()) }

    LaunchedEffect(ohState) {
        if (ohState != LinkState.Ready) return@LaunchedEffect
        runCatching { model.oh.get("/api/wifi") }.getOrNull()?.let { j ->
            ssid = j.optString("ssid")
            staEnabled = j.optBoolean("staEnabled", true)
            mmiTarget = j.optString("mmiTarget")
        }
    }
    LaunchedEffect(Unit) {
        while (true) {
            if (model.oh.state.value == LinkState.Ready) runCatching { model.oh.get("/api/network") }.getOrNull()?.let { net = it }
            if (model.engine.apiReady.value) runCatching { model.engine.get("/api/wifi") }.getOrNull()?.let { engineWifi = it }
            delay(2000)
        }
    }

    Screen {
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text("Wi-Fi", fontSize = 30.sp, fontWeight = FontWeight.Black, color = Color.White)
            ThemedCard {
                SwitchRow("Join hotspot", staEnabled) { staEnabled = it }
                ThemedField(ssid, { ssid = it }, "Hotspot name (SSID)")
                ThemedField(password, { password = it }, "Password (leave blank to keep)", secret = true)
                if (engApi) SwitchRow("Also set on TT-Engine", alsoEngine) { alsoEngine = it }
                Button(
                    onClick = {
                        val body = JSONObject().put("ssid", ssid).put("staEnabled", staEnabled)
                        if (password.isNotEmpty()) body.put("password", password)
                        // TT-Engine needs the password every time (it is never read back).
                        val pushEngine = alsoEngine && engApi && staEnabled && ssid.isNotEmpty() && password.isNotEmpty()
                        val engineBody = JSONObject().put("ssid", ssid).put("pass", password).put("target", "")
                        model.perform(if (pushEngine) "Wi-Fi saved on both boards" else "Wi-Fi saved") {
                            model.oh.post("/api/wifi", body)
                            if (pushEngine) model.engine.post("/api/wifi", engineBody)
                        }
                        password = ""
                    },
                    enabled = ohState == LinkState.Ready,
                    colors = ButtonDefaults.buttonColors(containerColor = Palette.blue, contentColor = Color.White),
                    modifier = Modifier.fillMaxWidth(),
                ) { Text("Save") }
                Text(
                    if (engApi) "The controller joins the MMI's hotspot to feed the custom gauges. With the switch on, the same name and password go to the TT-Engine board over Bluetooth (type the password to send it)."
                    else "The controller joins the MMI's hotspot to feed the custom gauges.",
                    color = Palette.secondary, fontSize = 12.sp,
                )
            }

            SectionTitle("Hotspot")
            ThemedCard {
                val joined = net.optBoolean("staConnected")
                ValueRow("Joined", if (joined) net.optString("staSsid") else "no")
                if (joined) {
                    ValueRow("Signal", "${net.optInt("staRssi")} dBm")
                    ValueRow("IP", net.optString("staIp"))
                }
                if (engState == LinkState.Ready) {
                    val m = engineWifi.optJSONObject("mmi") ?: engineWifi
                    val eSsid = m.optString("ssid")
                    ValueRow("TT-Engine joined", if (m.optBoolean("staConnected")) eSsid else if (eSsid.isEmpty()) "not set" else "no")
                    ValueRow("TT-Engine head unit link", if (m.optBoolean("linked")) "up" else "down")
                }
            }

            SectionTitle("MMI gauge link")
            ThemedCard {
                val m = net.optJSONObject("mmi") ?: JSONObject()
                val gw = m.optString("gateway")
                val port = m.optInt("port")
                ValueRow("Link", if (m.optBoolean("linked")) "up" else if (net.optBoolean("staConnected")) "probing…" else "down")
                ValueRow("Head unit", if (gw.isEmpty()) DASH else gw + if (port > 0) ":$port" else "")
                ValueRow("Sent / acked", "${m.optInt("sent")} / ${m.optInt("acks")}")
                ValueRow("Round trip", "${m.optInt("rttMs")} ms (max ${m.optInt("rttMaxMs")})")
                ValueRow("Head unit received / lost", "${m.optInt("huRx")} / ${m.optInt("huLost")}")
            }

            SectionTitle("Bench test")
            ThemedCard {
                ThemedField(mmiTarget, { mmiTarget = it }, "Send to (blank = hotspot gateway)", keyboard = KeyboardType.Decimal)
                Button(
                    onClick = {
                        model.perform(if (mmiTarget.isEmpty()) "Target cleared" else "Target set") {
                            model.oh.post("/api/wifi", JSONObject().put("mmiTarget", mmiTarget))
                        }
                    },
                    enabled = ohState == LinkState.Ready,
                    colors = ButtonDefaults.buttonColors(containerColor = Palette.idle, contentColor = Palette.cyan),
                    modifier = Modifier.fillMaxWidth(),
                ) { Text("Save bench target") }
                Text(
                    "Only for testing without the car: send the gauge data to this IP instead of the hotspot's gateway. Leave blank in the car.",
                    color = Palette.secondary, fontSize = 12.sp,
                )
            }
        }
    }
}

@Composable
fun SwitchRow(label: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, color = Color.White, fontSize = 15.sp)
        Spacer(Modifier.weight(1f))
        Switch(
            checked = checked, onCheckedChange = onChange,
            colors = SwitchDefaults.colors(checkedTrackColor = Palette.blue, checkedThumbColor = Color.White),
        )
    }
}

@Composable
fun ThemedField(
    value: String,
    onChange: (String) -> Unit,
    label: String,
    secret: Boolean = false,
    keyboard: KeyboardType = KeyboardType.Text,
) {
    OutlinedTextField(
        value = value, onValueChange = onChange, label = { Text(label) }, singleLine = true,
        visualTransformation = if (secret) PasswordVisualTransformation() else androidx.compose.ui.text.input.VisualTransformation.None,
        keyboardOptions = KeyboardOptions(
            keyboardType = if (secret) KeyboardType.Password else keyboard, autoCorrectEnabled = false,
        ),
        colors = OutlinedTextFieldDefaults.colors(
            focusedBorderColor = Palette.cyan, unfocusedBorderColor = Palette.cardStroke,
            focusedLabelColor = Palette.cyan, cursorColor = Palette.cyan,
        ),
        modifier = Modifier.fillMaxWidth(),
    )
}
