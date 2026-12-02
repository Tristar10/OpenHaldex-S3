package com.openhaldex.app.log

import android.content.Context
import android.content.Intent
import androidx.core.content.FileProvider
import com.openhaldex.app.AppModel
import com.openhaldex.app.ble.EngineStatus
import com.openhaldex.app.ble.LiveStatus
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.launch
import java.io.File
import java.io.FileWriter
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * Records the OpenHaldex live channel (5 Hz) and the TT-Engine live packet
 * (10 Hz) into one CSV per session, in the app's files/Logs folder. A row is
 * written on every update from either board, carrying the latest values of
 * both (≈15 rows/s). Same columns as ios/OpenHaldex/DriveLogger.swift.
 * [LoggerService] keeps the process in the foreground while recording.
 */
class DriveLogger(private val ctx: Context, private val model: AppModel) {
    private val _recording = MutableStateFlow(false)
    val recording: StateFlow<Boolean> = _recording
    private val _rows = MutableStateFlow(0)
    val rows: StateFlow<Int> = _rows
    private val _startedAt = MutableStateFlow<Long?>(null)
    val startedAt: StateFlow<Long?> = _startedAt
    private val _files = MutableStateFlow<List<File>>(emptyList())
    val files: StateFlow<List<File>> = _files

    private var writer: FileWriter? = null
    private var current: File? = null
    private var job: Job? = null
    private val buffer = StringBuilder()
    private var lastFlush = 0L
    private var t0 = 0L

    val folder: File get() = File(ctx.filesDir, "Logs").apply { mkdirs() }

    init { refreshFiles() }

    fun start() {
        if (_recording.value) return
        val name = SimpleDateFormat("yyyy-MM-dd_HH-mm-ss", Locale.US).format(Date())
        val f = File(folder, "drive_$name.csv")
        val w = runCatching { FileWriter(f) }.getOrNull() ?: return
        w.write(HEADER + "\n")
        writer = w
        current = f
        t0 = System.currentTimeMillis()
        lastFlush = t0
        _startedAt.value = t0
        _rows.value = 0
        buffer.setLength(0)
        _recording.value = true
        job = model.scope.launch {
            merge(model.oh.ticks, model.engine.ticks).collect { writeRow() }
        }
        LoggerService.start(ctx)
        refreshFiles()
    }

    fun stop() {
        if (!_recording.value) return
        job?.cancel()
        job = null
        flush()
        runCatching { writer?.close() }
        writer = null
        _recording.value = false
        _startedAt.value = null
        LoggerService.stop(ctx)
        refreshFiles()
    }

    fun delete(f: File) {
        if (f == current && _recording.value) return
        f.delete()
        refreshFiles()
    }

    fun refreshFiles() {
        _files.value = (folder.listFiles() ?: emptyArray())
            .filter { it.extension == "csv" }
            .sortedByDescending { it.name }
    }

    /** Opens the system share sheet for [f]. */
    fun share(activity: Context, f: File) {
        val uri = FileProvider.getUriForFile(activity, activity.packageName + ".files", f)
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/csv"
            putExtra(Intent.EXTRA_STREAM, uri)
            putExtra(Intent.EXTRA_SUBJECT, f.name)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        activity.startActivity(Intent.createChooser(send, f.name))
    }

    private fun writeRow() {
        if (!_recording.value) return
        val now = System.currentTimeMillis()
        buffer.append(row(now - t0, now, model.oh.live.value, model.engine.status.value)).append('\n')
        _rows.value += 1
        if (now - lastFlush > 1000) flush()
    }

    private fun flush() {
        val w = writer ?: return
        if (buffer.isEmpty()) return
        runCatching { w.write(buffer.toString()); w.flush() }
        buffer.setLength(0)
        lastFlush = System.currentTimeMillis()
    }

    companion object {
        val HEADER = listOf(
            "t_s", "time",
            // OpenHaldex
            "mode", "effective_mode", "lock_target", "lock_actual", "speed_kmh", "throttle_pct", "oh_rpm",
            "brake_bar", "steering_deg", "clutch_temp_c", "reverse", "launch_state", "launch_ms", "preset",
            // TT-Engine
            "eng_rpm", "torque_nm", "torque_req_nm", "est_hp", "boost_mbar", "map_rel_mbar", "pedal_pct",
            "gear", "selector", "coolant_c", "oil_c", "intake_c", "timing_deg",
            "knock1_deg", "knock2_deg", "knock3_deg", "knock4_deg", "eng_fresh",
        ).joinToString(",")

        private fun iso(ms: Long): String =
            SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply { timeZone = TimeZone.getTimeZone("UTC") }
                .format(Date(ms))

        private fun d(v: Double?, p: Int = 1) = v?.let { String.format(Locale.US, "%.${p}f", it) } ?: ""
        private fun o(v: Any?) = v?.toString() ?: ""

        /** One CSV row (no newline). Pure, so it can be unit-tested. */
        fun row(elapsedMs: Long, nowMs: Long, l: LiveStatus?, e: EngineStatus?): String {
            val fresh = e?.powertrainFresh == true
            val eng: List<String> = if (fresh) listOf(
                o(e!!.rpm), o(e.torqueNm), o(e.torqueReqNm), o(e.estHp), o(e.boostMbar), o(e.mapRelMbar),
                d(e.pedalPct), e.gearText ?: "", o(e.selector), o(e.coolantC), o(e.oilC), o(e.intakeC),
                d(e.timingDeg, 2), d(e.knockDeg[0]), d(e.knockDeg[1]), d(e.knockDeg[2]), d(e.knockDeg[3]), "1",
            ) else List(17) { "" } + (if (e == null) "" else "0")
            val oh: List<String> = l?.let {
                listOf(
                    it.mode, it.effectiveMode, "${it.lockTarget}", "${it.lockActual}", "${it.speedKmh}", "${it.throttle}",
                    "${it.rpm}", d(it.brakeBar), d(it.steeringDeg), if (it.clutchTempValid) "${it.clutchTempC}" else "",
                    if (it.reverse) "1" else "0", "${it.launchState}", "${it.launchMs}", o(it.activePreset),
                )
            } ?: List(14) { "" }
            val t = String.format(Locale.US, "%.3f", elapsedMs / 1000.0)
            return (listOf(t, iso(nowMs)) + oh + eng).joinToString(",")
        }
    }
}
