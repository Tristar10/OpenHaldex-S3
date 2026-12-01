import CoreBluetooth
import Foundation

/// Request/response framing shared with the firmware's ble_api.cpp, for a
/// peripheral other than the OpenHaldex board (TT-Engine uses the same wire
/// format on its own UUIDs). Each packet is [flags][bytes], flags bit0 = first,
/// bit1 = last. Request "<id> <METHOD> <path>\n<body>", reply
/// "<id> <code> <type>\n<body>". One request in flight at a time.
@MainActor
final class BLEJsonPipe {
    private var rxBuffer = Data()
    private var nextId = 1
    private var pending: [Int: CheckedContinuation<(Int, Data), Error>] = [:]
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func request(_ peripheral: CBPeripheral, write: CBCharacteristic, method: String, path: String,
                 query: [String: String] = [:], body: Any? = nil, timeout: TimeInterval = 20) async throws -> (Int, Data) {
        await acquire()
        defer { release() }

        var target = path
        if !query.isEmpty {
            var c = URLComponents()
            c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            target += "?" + (c.percentEncodedQuery ?? "")
        }
        var bodyData = Data()
        if let s = body as? String {
            bodyData = Data(s.utf8)
        } else if let body {
            bodyData = try JSONSerialization.data(withJSONObject: body)
        }

        let id = nextId
        nextId += 1
        var message = Data("\(id) \(method) \(target)\n".utf8)
        message.append(bodyData)

        let chunk = max(1, min(peripheral.maximumWriteValueLength(for: .withResponse), 512) - 1)
        var packets: [Data] = []
        var offset = 0
        repeat {
            let end = min(offset + chunk, message.count)
            var flags: UInt8 = offset == 0 ? 0x01 : 0
            if end >= message.count { flags |= 0x02 }
            var packet = Data([flags])
            packet.append(message.subdata(in: offset..<end))
            packets.append(packet)
            offset = end
        } while offset < message.count

        return try await withCheckedThrowingContinuation { cont in
            pending[id] = cont
            for packet in packets { peripheral.writeValue(packet, for: write, type: .withResponse) }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self.pending.removeValue(forKey: id)?.resume(throwing: BLEApi.ApiError(message: "Timed out"))
            }
        }
    }

    func handleFragment(_ data: Data) {
        guard let flags = data.first else { return }
        if flags & 0x01 != 0 { rxBuffer = Data() }
        rxBuffer.append(data.dropFirst())
        guard flags & 0x02 != 0 else { return }

        let message = rxBuffer
        rxBuffer = Data()
        guard let nl = message.firstIndex(of: 0x0A) else { return }
        let header = String(decoding: message[message.startIndex..<nl], as: UTF8.self)
        let body = message.subdata(in: (nl + 1)..<message.endIndex)
        let parts = header.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, let id = Int(parts[0]), let code = Int(parts[1]) else { return }
        pending.removeValue(forKey: id)?.resume(returning: (code, body))
    }

    func failAll(_ reason: String) {
        let conts = pending
        pending.removeAll()
        rxBuffer = Data()
        conts.values.forEach { $0.resume(throwing: BLEApi.ApiError(message: reason)) }
    }

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}
