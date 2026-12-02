package com.openhaldex.app.ble

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothStatusCodes
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.ParcelUuid
import android.util.Log
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import java.util.UUID

enum class LinkState { NoPermission, BluetoothOff, Scanning, Connecting, Ready }

/** Bluetooth runtime permissions this app needs on the running Android version. */
fun blePermissions(): Array<String> =
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
    } else {
        arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
    }

fun hasBlePermissions(ctx: Context) = blePermissions().all {
    ContextCompat.checkSelfPermission(ctx, it) == PackageManager.PERMISSION_GRANTED
}

/**
 * One GATT central link with a serialized operation queue (Android allows one
 * outstanding GATT operation at a time). Scans, connects, raises the MTU,
 * subscribes to [notifyChars] and reconnects on loss. JSON API requests go
 * through [call] with the shared [JsonPipe] framing.
 */
@SuppressLint("MissingPermission")
class GattLink(
    private val ctx: Context,
    private val tag: String,
    private val service: UUID,
    private val scanServices: List<UUID>,
    /** Final say on a scan result (e.g. name checks). */
    private val accept: (ScanResult) -> Boolean,
    private val writeChar: UUID,
    private val replyChar: UUID,
    private val liveChar: UUID,
    /** Name prefix of an already-connected device to adopt (shared with another app), or null. */
    private val adoptNamePrefix: String? = null,
    private val onLive: (ByteArray) -> Unit,
    private val onLost: () -> Unit,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val manager = ctx.getSystemService(BluetoothManager::class.java)
    private val adapter: BluetoothAdapter? get() = manager?.adapter

    private val _state = MutableStateFlow(LinkState.NoPermission)
    val state: StateFlow<LinkState> = _state
    private val _deviceName = MutableStateFlow("")
    val deviceName: StateFlow<String> = _deviceName
    /** The board's JSON API is reachable (write char present, replies subscribed). */
    private val _apiReady = MutableStateFlow(false)
    val apiReady: StateFlow<Boolean> = _apiReady

    private var gatt: BluetoothGatt? = null
    private var mtu = 23
    private var scanning = false
    private var started = false
    private var setupJob: Job? = null
    private val opMutex = Mutex()
    @Volatile private var pendingOp: CompletableDeferred<Int>? = null
    private val pipe = JsonPipe()

    private val btReceiver = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) {
            when (i.getIntExtra(BluetoothAdapter.EXTRA_STATE, -1)) {
                BluetoothAdapter.STATE_ON -> scope.launch { begin() }
                BluetoothAdapter.STATE_OFF -> scope.launch { teardown(); _state.value = LinkState.BluetoothOff }
            }
        }
    }

    /** Call once permissions are granted. Safe to call repeatedly. */
    fun start() {
        if (!started) {
            started = true
            ContextCompat.registerReceiver(
                ctx, btReceiver, IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED), ContextCompat.RECEIVER_NOT_EXPORTED,
            )
        }
        begin()
    }

    fun reconnect() {
        teardown()
        begin()
    }

    private fun begin() {
        if (!hasBlePermissions(ctx)) { _state.value = LinkState.NoPermission; return }
        val a = adapter
        if (a == null || !a.isEnabled) { _state.value = LinkState.BluetoothOff; return }
        if (gatt != null) return
        adoptNamePrefix?.let { prefix ->
            val connected = manager.getConnectedDevices(BluetoothProfile.GATT)
            connected.firstOrNull { (it.name ?: "").startsWith(prefix) }?.let { connect(it); return }
        }
        startScan()
    }

    private fun startScan() {
        val scanner = adapter?.bluetoothLeScanner ?: return
        if (scanning) return
        val filters = scanServices.map { ScanFilter.Builder().setServiceUuid(ParcelUuid(it)).build() }
        val settings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build()
        try {
            scanner.startScan(filters, settings, scanCallback)
            scanning = true
            _state.value = LinkState.Scanning
        } catch (e: Exception) {
            Log.w(tag, "scan failed", e)
        }
    }

    private fun stopScan() {
        if (!scanning) return
        scanning = false
        try { adapter?.bluetoothLeScanner?.stopScan(scanCallback) } catch (_: Exception) {}
    }

    private val scanCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            scope.launch {
                if (gatt != null || !accept(result)) return@launch
                stopScan()
                connect(result.device)
            }
        }

        override fun onScanFailed(errorCode: Int) {
            Log.w(tag, "scan error $errorCode")
            scanning = false
            scope.launch { delay(2000); begin() }
        }
    }

    private fun connect(device: BluetoothDevice) {
        _deviceName.value = device.name ?: tag
        _state.value = LinkState.Connecting
        mtu = 23
        gatt = device.connectGatt(ctx, false, callback, BluetoothDevice.TRANSPORT_LE)
    }

    private fun teardown() {
        stopScan()
        setupJob?.cancel()
        gatt?.let { it.disconnect(); it.close() }
        gatt = null
        pendingOp?.completeExceptionally(ApiException("Disconnected"))
        pendingOp = null
        pipe.failAll("Disconnected")
        _apiReady.value = false
        onLost()
    }

    private fun lost() {
        teardown()
        scope.launch { delay(1000); begin() }
    }

    // ---- Serialized GATT operations ----

    private suspend fun runOp(timeoutMs: Long = 5000, issue: (BluetoothGatt) -> Boolean): Int = opMutex.withLock {
        val g = gatt ?: throw ApiException("Not connected")
        val d = CompletableDeferred<Int>()
        pendingOp = d
        if (!issue(g)) {
            pendingOp = null
            throw ApiException("Bluetooth busy")
        }
        val r = withTimeoutOrNull(timeoutMs) { d.await() }
        pendingOp = null
        r ?: throw ApiException("Bluetooth timeout")
    }

    private fun finishOp(status: Int) {
        pendingOp?.complete(status)
    }

    @Suppress("DEPRECATION")
    private suspend fun write(c: BluetoothGattCharacteristic, value: ByteArray) {
        val status = runOp { g ->
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                g.writeCharacteristic(c, value, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT) == BluetoothStatusCodes.SUCCESS
            } else {
                c.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
                c.value = value
                g.writeCharacteristic(c)
            }
        }
        if (status != BluetoothGatt.GATT_SUCCESS) throw ApiException("Write failed ($status)")
    }

    @Suppress("DEPRECATION")
    private suspend fun subscribe(c: BluetoothGattCharacteristic): Boolean {
        val g = gatt ?: return false
        g.setCharacteristicNotification(c, true)
        val cccd = c.getDescriptor(CCCD) ?: return false
        val v = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
        val status = runOp { gg ->
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                gg.writeDescriptor(cccd, v) == BluetoothStatusCodes.SUCCESS
            } else {
                cccd.value = v
                gg.writeDescriptor(cccd)
            }
        }
        return status == BluetoothGatt.GATT_SUCCESS
    }

    private suspend fun setup() {
        try {
            runCatching { runOp { it.requestMtu(517) } }
            val st = runOp(10_000) { it.discoverServices() }
            if (st != BluetoothGatt.GATT_SUCCESS) throw ApiException("Service discovery failed")
            val s = gatt?.getService(service)
            if (s == null) {
                Log.w(tag, "service missing (old firmware?)")
                return  // Stay "connecting", like the iOS app does for old firmware.
            }
            s.getCharacteristic(liveChar)?.let { c ->
                // Reading an encrypted characteristic triggers pairing up front.
                runCatching { runOp(15_000) { it.readCharacteristic(c) } }
                subscribe(c)
            }
            val replies = s.getCharacteristic(replyChar)?.let { subscribe(it) } ?: false
            _apiReady.value = replies && s.getCharacteristic(writeChar) != null
            _state.value = LinkState.Ready
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(tag, "setup failed", e)
            lost()
        }
    }

    // ---- JSON API ----

    /** One request; returns the raw reply (any status code). */
    suspend fun call(method: String, path: String, body: String? = null, timeoutMs: Long = 20_000): Reply {
        if (_state.value != LinkState.Ready || !_apiReady.value) throw ApiException("Not connected")
        val c = gatt?.getService(service)?.getCharacteristic(writeChar) ?: throw ApiException("Not connected")
        val chunk = minOf(mtu - 3, 512) - 1
        return pipe.request(chunk, { write(c, it) }, method, path, body, timeoutMs)
    }

    // ---- Callbacks (binder thread) ----

    private val callback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) {
            scope.launch {
                if (g != gatt) { g.close(); return@launch }
                if (newState == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS) {
                    setupJob = scope.launch { setup() }
                } else if (newState == BluetoothProfile.STATE_DISCONNECTED || status != BluetoothGatt.GATT_SUCCESS) {
                    _state.value = LinkState.Scanning
                    lost()
                }
            }
        }

        override fun onMtuChanged(g: BluetoothGatt, newMtu: Int, status: Int) {
            if (status == BluetoothGatt.GATT_SUCCESS) mtu = newMtu
            finishOp(status)
        }

        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) = finishOp(status)
        override fun onCharacteristicWrite(g: BluetoothGatt, c: BluetoothGattCharacteristic, status: Int) = finishOp(status)
        override fun onDescriptorWrite(g: BluetoothGatt, d: BluetoothGattDescriptor, status: Int) = finishOp(status)

        override fun onCharacteristicRead(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray, status: Int) {
            if (status == BluetoothGatt.GATT_SUCCESS) deliver(c.uuid, value)
            finishOp(status)
        }

        @Deprecated("Deprecated in Java")
        @Suppress("DEPRECATION")
        override fun onCharacteristicRead(g: BluetoothGatt, c: BluetoothGattCharacteristic, status: Int) {
            if (status == BluetoothGatt.GATT_SUCCESS) c.value?.let { deliver(c.uuid, it) }
            finishOp(status)
        }

        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray) =
            deliver(c.uuid, value)

        @Deprecated("Deprecated in Java")
        @Suppress("DEPRECATION")
        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic) {
            c.value?.let { deliver(c.uuid, it.copyOf()) }
        }
    }

    private fun deliver(uuid: UUID, value: ByteArray) {
        when (uuid) {
            replyChar -> pipe.handleFragment(value)
            liveChar -> scope.launch { onLive(value) }
        }
    }

    companion object {
        val CCCD: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
        fun uuid16(short: Int): UUID = UUID.fromString(String.format("%08x-0000-1000-8000-00805f9b34fb", short))
    }
}
