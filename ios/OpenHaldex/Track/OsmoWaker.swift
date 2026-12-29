import Foundation

/// Wakes a sleeping Osmo Action. The camera listens for a broadcast that iOS can't send, from a
/// fixed Bluetooth address, which an iPhone doesn't have. The car's board (TT-Engine, firmware
/// 0.1.38 or later) sends it instead. See docs/TRACK.md.
@MainActor
enum OsmoWaker {
    enum Way: String { case phone, board }

    /// What woke this camera in the test. Sessions let it sleep only then.
    static var proven: Way? {
        get { UserDefaults.standard.string(forKey: "osmoWakesBy").flatMap(Way.init) }
        set { UserDefaults.standard.set(newValue?.rawValue, forKey: "osmoWakesBy") }
    }
    /// The camera's Bluetooth address. iOS hides it, so the board has to find it.
    static var address: String? {
        get { UserDefaults.standard.string(forKey: "osmoAddress") }
        set { UserDefaults.standard.set(newValue, forKey: "osmoAddress") }
    }

    /// The camera must be on, and connected to nothing. Takes up to 9 s.
    static func find(_ name: String, with board: EngineLink) async throws {
        let answer = try await ask(board, "/api/camera/find", ["name": name])
        guard let a = answer["address"].string else { throw BLEApi.ApiError(message: "The board gave no address.") }
        address = a
        LinkLog.shared.add("board", "found \(answer["name"].string ?? ""), signal \(answer["rssi"].int ?? 0)")
    }

    /// Whether the camera reported that it is awake. Up to 3 tries, half a minute.
    static func wake(_ camera: OsmoLink, by way: Way, board: EngineLink?) async -> Bool {
        if way == .phone { return await camera.wakeByFileLink() }
        guard let board, let address else { return false }
        for n in 1...3 where camera.asleep && !Task.isCancelled {
            do {
                let answer = try await ask(board, "/api/camera/wake", ["address": address])
                LinkLog.shared.add("board", "wake signal \(n) sent, fixed address \(answer["public"].bool ?? false)")
            } catch { LinkLog.shared.add("board", "wake signal \(n): \(words(error))") }
            // Without a kept connection it takes the phone up to 11 s to notice.
            _ = await camera.wait(camera.state == .ready ? 4 : 11) { !camera.asleep }
        }
        return !camera.asleep
    }

    private static func ask(_ board: EngineLink, _ path: String, _ body: [String: String]) async throws -> JSON {
        do { return try await board.call("POST", path, body: body) } catch {
            if words(error) == "HTTP 404 not found" { throw BLEApi.ApiError(message: "The car's board needs new firmware (0.1.38 or later).") }
            throw error
        }
    }
    static func words(_ e: Error) -> String { (e as? BLEApi.ApiError)?.message ?? e.localizedDescription }
}
