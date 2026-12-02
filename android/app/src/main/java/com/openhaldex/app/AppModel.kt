package com.openhaldex.app

import android.content.Context
import com.openhaldex.app.ble.EngineLink
import com.openhaldex.app.ble.LinkState
import com.openhaldex.app.ble.OpenHaldexLink
import com.openhaldex.app.ble.modeLabel
import com.openhaldex.app.log.DriveLogger
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import org.json.JSONObject

/** Preset catalog entry as the firmware reports it (/api/presets). */
data class Preset(val id: Int, val name: String, val mode: String, val map: String, val mapLoaded: Boolean) {
    val summary: String
        get() {
            val parts = mutableListOf(modeLabel(mode))
            if (mode == "MAP" && map.isNotEmpty()) parts += map.substringAfterLast('/')
            if (!mapLoaded && map.isNotEmpty()) parts += "map missing"
            return parts.joinToString(" · ")
        }
}

/** App-wide state: both BLE links, presets, the drive logger and toasts. Lives as long as the process. */
class AppModel(ctx: Context) {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    val oh = OpenHaldexLink(ctx)
    val engine = EngineLink(ctx)
    val logger = DriveLogger(ctx.applicationContext, this)

    private val _presets = MutableStateFlow<List<Preset>>(emptyList())
    val presets: StateFlow<List<Preset>> = _presets
    private var presetVersion = 0
    private val _presetActive = MutableStateFlow<Int?>(null)
    val presetActive: StateFlow<Int?> = _presetActive

    private val _toast = MutableStateFlow<String?>(null)
    val toast: StateFlow<String?> = _toast

    init {
        scope.launch {
            oh.state.collect { if (it == LinkState.Ready) loadPresets() }
        }
    }

    fun startLinks() {
        oh.gatt.start()
        engine.gatt.start()
    }

    fun showToast(msg: String) {
        _toast.value = msg
        scope.launch {
            delay(2500)
            if (_toast.value == msg) _toast.value = null
        }
    }

    /** Runs [work] and reports "<label> ✓" or the error as a toast. */
    fun perform(label: String, work: suspend () -> Unit) {
        scope.launch {
            try {
                work()
                showToast("$label ✓")
            } catch (e: Exception) {
                showToast("$label failed: ${e.message}")
            }
        }
    }

    fun setMode(mode: String) = perform("Mode ${modeLabel(mode)}") {
        oh.post("/api/mode", JSONObject().put("mode", mode))
    }

    suspend fun loadPresets() {
        val j = runCatching { oh.get("/api/presets") }.getOrNull() ?: return
        val arr = j.optJSONArray("presets")
        _presets.value = (0 until (arr?.length() ?: 0)).map { i ->
            val p = arr!!.getJSONObject(i)
            Preset(
                id = p.optInt("id"),
                name = p.optString("name"),
                mode = p.optString("mode", "STOCK"),
                map = p.optString("map"),
                mapLoaded = p.optBoolean("mapLoaded", true),
            )
        }
        presetVersion = j.optInt("version")
        _presetActive.value = j.optInt("active", 255).takeIf { it != 255 }
    }

    fun applyPreset(p: Preset) = perform(p.name) {
        oh.post("/api/presets/apply", JSONObject().put("id", p.id).put("version", presetVersion))
        loadPresets()
    }
}
