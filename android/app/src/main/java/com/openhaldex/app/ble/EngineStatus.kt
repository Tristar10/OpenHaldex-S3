package com.openhaldex.app.ble

import kotlin.math.roundToInt

/**
 * TT-Engine live packet v1, little-endian, 10 Hz (iOS EngineStatus).
 * Missing values are u8 0xFF / u16 0xFFFF / s16 0x7FFF and decode to null.
 */
data class EngineStatus(
    val powertrainFresh: Boolean = false,
    val espNowLink: Boolean = false,
    val cockpitLink: Boolean = false,
    val ignitionOn: Boolean = false,
    val ignitionKnown: Boolean = false,
    val rpm: Int? = null,
    val torqueNm: Int? = null,
    val torqueReqNm: Int? = null,
    /** Boost gauge pressure, mbar (negative = vacuum). */
    val boostMbar: Int? = null,
    val mapRelMbar: Int? = null,
    val pedalPct: Double? = null,
    /** GE_Zielgang: 0 P/N, 1-7, 8 R. */
    val gearRaw: Int? = null,
    /** GE_Fahrstufe: 5 P, 6 R, 7 N, 8 D, 9 S, 14 M. */
    val selector: Int? = null,
    val timingDeg: Double? = null,
    val knockDeg: List<Double?> = listOf(null, null, null, null),
    val coolantC: Int? = null,
    val oilC: Int? = null,
    val intakeC: Int? = null,
    val oilPressureBar: Double? = null,
    val framesPerSec: Int? = null,
    val rpmAgeMs: Int? = null,
    val uptimeS: Int? = null,
) {
    /** Most negative (worst) knock retard of the four. */
    val worstKnockDeg: Double? get() = knockDeg.filterNotNull().minOrNull()

    /** "D3", "S2", "R", "P", "N"; null when nothing is known. */
    val gearText: String?
        get() {
            val letter = when (selector) {
                5 -> "P"; 6 -> "R"; 7 -> "N"; 8 -> "D"; 9 -> "S"; 14 -> "M"
                else -> null
            }
            if (letter == "R" || gearRaw == 8) return "R"
            if (letter != null) {
                if (letter == "P" || letter == "N") return letter
                val g = gearRaw
                if (g != null && g in 1..7) return letter + g
                return letter
            }
            val g = gearRaw ?: return null
            return if (g == 0) "P/N" else g.toString()
        }

    /** Estimated crank power from the ECU's actual torque: hp = Nm × rpm / 7121. */
    val estHp: Int?
        get() {
            val t = torqueNm
            val r = rpm
            if (t == null || r == null) return null
            if (t <= 0) return 0
            return (t.toDouble() * r / 7121).roundToInt()
        }

    companion object {
        fun decode(b: ByteArray): EngineStatus? {
            if (b.size < 24 || b[0].toInt() != 1) return null
            fun raw(i: Int) = b[i].toInt() and 0xFF
            fun u8(i: Int): Int? = raw(i).takeIf { it != 0xFF }
            fun u16(i: Int): Int? = (raw(i) or (raw(i + 1) shl 8)).takeIf { it != 0xFFFF }
            fun s16(i: Int): Int? = (raw(i) or (raw(i + 1) shl 8)).toShort().toInt().takeIf { it != 0x7FFF }
            val f = raw(1)
            var s = EngineStatus(
                powertrainFresh = f and 0x01 != 0,
                espNowLink = f and 0x02 != 0,
                cockpitLink = f and 0x04 != 0,
                ignitionOn = f and 0x08 != 0,
                ignitionKnown = f and 0x10 != 0,
                rpm = u16(2),
                torqueNm = s16(4),
                torqueReqNm = s16(6),
                boostMbar = s16(8),
                mapRelMbar = u16(10),
                pedalPct = u8(12)?.let { it / 2.0 },
                gearRaw = u8(13),
                coolantC = u8(14)?.let { it - 40 },
                oilC = u8(15)?.let { it - 40 },
                intakeC = u8(16)?.let { it - 40 },
                oilPressureBar = u8(17)?.let { it / 10.0 },
                framesPerSec = u16(18),
                rpmAgeMs = u16(20),
                uptimeS = u16(22),
            )
            if (b.size >= 25) s = s.copy(selector = u8(24))
            if (b.size >= 31) {
                s = s.copy(
                    timingDeg = s16(25)?.let { it / 100.0 },
                    knockDeg = (27..30).map { i -> if (raw(i) == 0x7F) null else b[i].toInt() / 10.0 },
                )
            }
            return s
        }
    }
}
