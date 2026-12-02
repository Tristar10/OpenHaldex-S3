package com.openhaldex.app.ble

import android.content.Context
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import org.json.JSONObject
import java.util.UUID

private fun uuid(s: String): UUID = UUID.fromString(s)

/** Parses a reply as JSON and throws on a non-2xx code (iOS BLEApi.call). */
internal fun Reply.json(): JSONObject {
    val obj = runCatching { JSONObject(text) }.getOrNull()
    if (code !in 200..299) {
        val msg = obj?.optString("error")?.takeIf { it.isNotEmpty() } ?: text
        throw ApiException("HTTP $code $msg")
    }
    return obj ?: JSONObject().put("text", text)
}

/** The OpenHaldex controller's BLE JSON API and 5 Hz live channel (iOS BLEApi). */
class OpenHaldexLink(ctx: Context) {
    companion object {
        val ADVERTISED: UUID = GattLink.uuid16(0x1FF8)
        val SERVICE = uuid("4f480001-0000-4c44-8000-4f70656e4844")
        val RX = uuid("4f480002-0000-4c44-8000-4f70656e4844")
        val TX = uuid("4f480003-0000-4c44-8000-4f70656e4844")
        val LIVE = uuid("4f480004-0000-4c44-8000-4f70656e4844")
    }

    private val _live = MutableStateFlow<LiveStatus?>(null)
    val live: StateFlow<LiveStatus?> = _live
    private val _ticks = MutableSharedFlow<Unit>(extraBufferCapacity = 32)
    /** Fires on every live packet, even when the value repeats (drive logger). */
    val ticks: SharedFlow<Unit> = _ticks

    val gatt = GattLink(
        ctx, "OpenHaldex", SERVICE,
        // v1.1.25+ advertises the API service. Older firmware only advertised
        // 0x1FF8, which TT-Engine also uses for RaceChrono, so a 0x1FF8-only
        // device is accepted only by name.
        scanServices = listOf(SERVICE, ADVERTISED),
        accept = { r ->
            val uuids = r.scanRecord?.serviceUuids?.map { it.uuid } ?: emptyList()
            val name = r.scanRecord?.deviceName ?: runCatching { r.device.name }.getOrNull() ?: ""
            SERVICE in uuids || name.startsWith("OpenHaldex")
        },
        writeChar = RX, replyChar = TX, liveChar = LIVE,
        onLive = { d -> LiveStatus.decode(d)?.let { _live.value = it; _ticks.tryEmit(Unit) } },
        onLost = { _live.value = null },
    )

    val state get() = gatt.state

    suspend fun get(path: String): JSONObject = gatt.call("GET", path).json()
    suspend fun post(path: String, body: JSONObject? = null, timeoutMs: Long = 20_000): JSONObject =
        gatt.call("POST", path, body?.toString(), timeoutMs).json()
}

/** Second, independent link to the TT-Engine powertrain board (iOS EngineLink). */
class EngineLink(ctx: Context) {
    companion object {
        val SERVICE = uuid("4f480101-0000-4c44-8000-4f70656e4844")
        val RX = uuid("4f480102-0000-4c44-8000-4f70656e4844")
        val TX = uuid("4f480103-0000-4c44-8000-4f70656e4844")
        val LIVE = uuid("4f480104-0000-4c44-8000-4f70656e4844")
    }

    private val _status = MutableStateFlow<EngineStatus?>(null)
    val status: StateFlow<EngineStatus?> = _status
    private val _ticks = MutableSharedFlow<Unit>(extraBufferCapacity = 32)
    val ticks: SharedFlow<Unit> = _ticks

    val gatt = GattLink(
        ctx, "TT-Engine", SERVICE,
        // Only ever match the engine service, so TT-Engine can never be taken
        // for the OpenHaldex board (and vice versa).
        scanServices = listOf(SERVICE),
        accept = { true },
        writeChar = RX, replyChar = TX, liveChar = LIVE,
        // RaceChrono may already hold a link to TT-Engine; Android lets us share it.
        adoptNamePrefix = "TT-Engine",
        onLive = { d -> EngineStatus.decode(d)?.let { _status.value = it; _ticks.tryEmit(Unit) } },
        onLost = { _status.value = null },
    )

    val state get() = gatt.state
    val apiReady get() = gatt.apiReady

    suspend fun get(path: String): JSONObject = gatt.call("GET", path).json()
    suspend fun post(path: String, body: JSONObject? = null): JSONObject = gatt.call("POST", path, body?.toString()).json()
}
