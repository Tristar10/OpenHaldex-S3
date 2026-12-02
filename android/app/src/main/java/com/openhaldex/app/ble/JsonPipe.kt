package com.openhaldex.app.ble

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import java.io.ByteArrayOutputStream
import java.util.concurrent.ConcurrentHashMap

class ApiException(message: String) : Exception(message)

/** Reply from the board: HTTP-style status code and the raw body. */
class Reply(val code: Int, val body: ByteArray) {
    val text: String get() = body.toString(Charsets.UTF_8)
}

/**
 * Request/response framing shared with the firmware's ble_api.cpp (same as
 * ios/OpenHaldex/BLEJsonPipe.swift). Each packet is [flags][bytes], flags
 * bit0 = first, bit1 = last. Request "<id> <METHOD> <path>\n<body>", reply
 * "<id> <code> <type>\n<body>". One request in flight at a time.
 */
class JsonPipe {
    private val mutex = Mutex()
    private var nextId = 1
    private val pending = ConcurrentHashMap<Int, CompletableDeferred<Reply>>()
    private val rx = ByteArrayOutputStream()
    private val rxLock = Any()

    /**
     * Sends one request. [chunk] is the payload bytes per packet excluding the
     * flags byte; [write] writes one packet (with response) and suspends until
     * the stack accepted it.
     */
    suspend fun request(
        chunk: Int,
        write: suspend (ByteArray) -> Unit,
        method: String,
        path: String,
        body: String? = null,
        timeoutMs: Long = 20_000,
    ): Reply = mutex.withLock {
        val id = nextId++
        val message = "$id $method $path\n".toByteArray(Charsets.UTF_8) + (body?.toByteArray(Charsets.UTF_8) ?: ByteArray(0))
        val reply = CompletableDeferred<Reply>()
        // Register before sending so a fast reply can't be missed.
        pending[id] = reply
        try {
            for (p in packets(message, chunk)) write(p)
            withTimeoutOrNull(timeoutMs) { reply.await() } ?: throw ApiException("Timed out")
        } finally {
            pending.remove(id)
        }
    }

    fun handleFragment(data: ByteArray) {
        if (data.isEmpty()) return
        val message: ByteArray
        synchronized(rxLock) {
            val flags = data[0].toInt() and 0xFF
            if (flags and FLAG_FIRST != 0) rx.reset()
            rx.write(data, 1, data.size - 1)
            if (flags and FLAG_LAST == 0) return
            message = rx.toByteArray()
            rx.reset()
        }
        val parsed = parseReply(message) ?: return
        pending.remove(parsed.first)?.complete(parsed.second)
    }

    fun failAll(reason: String) {
        synchronized(rxLock) { rx.reset() }
        val all = pending.values.toList()
        pending.clear()
        all.forEach { it.completeExceptionally(ApiException(reason)) }
    }

    companion object {
        const val FLAG_FIRST = 0x01
        const val FLAG_LAST = 0x02

        /** Splits [message] into [flags][up to chunk bytes] packets. */
        fun packets(message: ByteArray, chunk: Int): List<ByteArray> {
            val size = chunk.coerceAtLeast(1)
            val out = ArrayList<ByteArray>()
            var offset = 0
            do {
                val end = minOf(offset + size, message.size)
                var flags = if (offset == 0) FLAG_FIRST else 0
                if (end >= message.size) flags = flags or FLAG_LAST
                out += byteArrayOf(flags.toByte()) + message.copyOfRange(offset, end)
                offset = end
            } while (offset < message.size)
            return out
        }

        /** "<id> <code> <type>\n<body>" → (id, Reply). */
        fun parseReply(message: ByteArray): Pair<Int, Reply>? {
            val nl = message.indexOf(0x0A.toByte())
            if (nl < 0) return null
            val header = message.copyOfRange(0, nl).toString(Charsets.UTF_8)
            val parts = header.split(' ', limit = 3)
            if (parts.size < 2) return null
            val id = parts[0].toIntOrNull() ?: return null
            val code = parts[1].toIntOrNull() ?: return null
            return id to Reply(code, message.copyOfRange(nl + 1, message.size))
        }
    }
}
