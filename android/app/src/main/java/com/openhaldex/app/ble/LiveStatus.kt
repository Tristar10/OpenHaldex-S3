package com.openhaldex.app.ble

/** Decodes the controller's live status (firmware ble_api.cpp sendLive; iOS LiveStatus). */
data class LiveStatus(
    val mode: String = "STOCK",
    val effectiveMode: String = "STOCK",
    val lockTarget: Int = 0,
    val lockActual: Int = 0,
    val canReady: Boolean = false,
    val busFailure: Boolean = false,
    val tempProtection: Boolean = false,
    val couplingOpen: Boolean = false,
    val controllerDisabled: Boolean = false,
    val captureActive: Boolean = false,
    val clutchTempValid: Boolean = false,
    val learning: Boolean = false,
    val clutchTempC: Int = 0,
    val generation: Int = 0,
    val learnProgress: Int = 0,
    val chassisAgeMs: Int = 0,
    val haldexAgeMs: Int = 0,
    val chassisSeen: Boolean = false,
    val haldexSeen: Boolean = false,
    val reverse: Boolean = false,
    /** Steering wheel angle in degrees (null on firmware without it). */
    val steeringDeg: Double? = null,
    /** Active preset id (null = none / older firmware). */
    val activePreset: Int? = null,
    /** 0 idle, 1 armed, 2 running, 3 done, 4 aborted. */
    val launchState: Int = 0,
    val launchMs: Int = 0,
    val throttle: Int = 0,
    val speedKmh: Int = 0,
    val rpm: Int = 0,
    val brakeBar: Double = 0.0,
) {
    companion object {
        /** Firmware `openhaldex_mode_t` order. */
        val modeNames = listOf("STOCK", "FWD", "5050", "6040", "7030", "8020", "9010", "SPEED", "THROTTLE", "MAP", "RPM", "MANUAL")

        fun decode(d: ByteArray): LiveStatus? {
            if (d.size < 15 || d[0].toInt() != 1) return null
            fun u(i: Int) = d[i].toInt() and 0xFF
            fun u16(i: Int) = u(i) or (u(i + 1) shl 8)
            fun s16(i: Int) = u16(i).toShort().toInt()
            fun name(i: Int) = modeNames.getOrElse(u(i)) { "STOCK" }
            val a = u(5)
            val b = u(14)
            var s = LiveStatus(
                mode = name(1),
                effectiveMode = name(2),
                lockTarget = u(3),
                lockActual = u(4),
                canReady = a and 0x01 != 0,
                busFailure = a and 0x02 != 0,
                tempProtection = a and 0x04 != 0,
                couplingOpen = a and 0x08 != 0,
                controllerDisabled = a and 0x10 != 0,
                captureActive = a and 0x20 != 0,
                clutchTempValid = a and 0x40 != 0,
                learning = a and 0x80 != 0,
                clutchTempC = s16(6),
                generation = u(8),
                learnProgress = u(9),
                chassisAgeMs = u16(10),
                haldexAgeMs = u16(12),
                chassisSeen = b and 0x01 != 0,
                haldexSeen = b and 0x02 != 0,
                reverse = b and 0x04 != 0,
            )
            if (d.size >= 17) s = s.copy(steeringDeg = s16(15) / 10.0)
            if (d.size >= 18 && u(17) != 255) s = s.copy(activePreset = u(17))
            if (d.size >= 27) {
                s = s.copy(
                    launchState = u(18),
                    launchMs = u16(19),
                    throttle = u(21),
                    speedKmh = u(22),
                    rpm = u16(23),
                    brakeBar = s16(25) / 10.0,
                )
            }
            return s
        }
    }
}

fun modeLabel(m: String): String = when (m) {
    "5050" -> "50:50"
    "6040" -> "60:40"
    "7030" -> "70:30"
    "8020" -> "80:20"
    "9010" -> "90:10"
    "FWD", "RPM" -> m
    "MAP" -> "Map"
    "STOCK" -> "Stock"
    "MANUAL" -> "Manual (MMI)"
    else -> m.lowercase().replaceFirstChar { it.uppercase() }
}
