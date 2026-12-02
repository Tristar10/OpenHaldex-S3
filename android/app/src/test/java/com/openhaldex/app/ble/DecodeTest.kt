package com.openhaldex.app.ble

import com.openhaldex.app.log.DriveLogger
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DecodeTest {
    private fun bytes(vararg v: Int) = ByteArray(v.size) { v[it].toByte() }

    @Test fun packetsSplitAndFlag() {
        val msg = "1 GET /api/status\n".toByteArray()
        val p = JsonPipe.packets(msg, 8)
        assertEquals(3, p.size)
        assertEquals(0x01, p[0][0].toInt())
        assertEquals(0x00, p[1][0].toInt())
        assertEquals(0x02, p[2][0].toInt())
        val joined = p.flatMap { it.drop(1) }.toByteArray()
        assertArrayEquals(msg, joined)
        // Single packet carries both flags.
        assertEquals(0x03, JsonPipe.packets(msg, 100).single()[0].toInt())
    }

    @Test fun parseReplyHeader() {
        val (id, r) = JsonPipe.parseReply("7 200 application/json\n{\"ok\":true}".toByteArray())!!
        assertEquals(7, id)
        assertEquals(200, r.code)
        assertEquals("{\"ok\":true}", r.text)
    }

    @Test fun liveStatus27() {
        val d = bytes(
            1, 2, 3, 50, 47, 0x41, 0x2C, 0x01, 5, 0, 0x10, 0, 0x20, 0, 0x07,
            0x9C, 0xFF, 255, 2, 0xE8, 0x03, 80, 120, 0xB8, 0x0B, 0x7B, 0x00,
        )
        val s = LiveStatus.decode(d)!!
        assertEquals("5050", s.mode)
        assertEquals("6040", s.effectiveMode)
        assertEquals(50, s.lockTarget)
        assertEquals(47, s.lockActual)
        assertTrue(s.canReady && s.clutchTempValid)
        assertEquals(300, s.clutchTempC)
        assertEquals(16, s.chassisAgeMs)
        assertTrue(s.reverse)
        assertEquals(-10.0, s.steeringDeg!!, 1e-9)
        assertNull(s.activePreset)
        assertEquals(1000, s.launchMs)
        assertEquals(3000, s.rpm)
        assertEquals(12.3, s.brakeBar, 1e-9)
    }

    @Test fun engineStatus31() {
        val d = ByteArray(31)
        val v = intArrayOf(
            1, 0x1F, 0x7A, 0x0D, 0x38, 0x01, 0x4A, 0x01, 0xD8, 0x04, 0xC0, 0x08, 145, 3,
            131, 144, 74, 38, 0x9C, 0x01, 12, 0, 0x2A, 0x07, 8, 0x91, 0x05, 0, 0xF1, 0x7F, 0xF8,
        )
        v.forEachIndexed { i, x -> d[i] = x.toByte() }
        val s = EngineStatus.decode(d)!!
        assertEquals(3450, s.rpm)
        assertEquals(312, s.torqueNm)
        assertEquals(1240, s.boostMbar)
        assertEquals(72.5, s.pedalPct!!, 1e-9)
        assertEquals(91, s.coolantC)
        assertEquals("D3", s.gearText)
        assertEquals(151, s.estHp) // 312 × 3450 / 7121
        assertEquals(14.25, s.timingDeg!!, 1e-9)
        assertEquals(listOf(0.0, -1.5, null, -0.8), s.knockDeg)
        assertEquals(-1.5, s.worstKnockDeg!!, 1e-9)
    }

    @Test fun missingValuesDecodeToNull() {
        val d = ByteArray(24) { 0xFF.toByte() }
        d[0] = 1
        d[1] = 0
        d[4] = 0xFF.toByte(); d[5] = 0x7F
        val s = EngineStatus.decode(d)!!
        assertNull(s.rpm)
        assertNull(s.torqueNm)
        assertNull(s.estHp)
        assertNull(s.gearText)
    }

    @Test fun csvColumnsMatchHeader() {
        val header = DriveLogger.HEADER.split(",").size
        assertEquals(header, DriveLogger.row(1234, 0, null, null).split(",").size)
        assertEquals(header, DriveLogger.row(1234, 0, LiveStatus(), EngineStatus(powertrainFresh = true)).split(",").size)
    }
}
