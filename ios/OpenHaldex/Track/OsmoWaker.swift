import Foundation

/// Wakes a sleeping Osmo Action. The camera listens for a broadcast that iOS can't send, from a
/// fixed Bluetooth address, which an iPhone doesn't have. The car's board (TT-Engine, firmware
/// 0.1.39 or later) sends it instead. The camera wakes only for a remote that was connected to it
/// recently (DJI), so the board also puts it to sleep. See docs/TRACK.md.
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

    /// Why the board couldn't put it to sleep.
    private(set) static var problem: String?

    /// The camera is connected to the phone again if it stays awake.
    static func sleep(_ camera: OsmoLink, by way: Way, board: EngineLink?) async -> Bool {
        problem = nil
        if way == .phone { return await camera.sleep() }
        guard let board, let address, camera.state == .ready, !camera.recording else { return false }
        // It has room for one remote.
        camera.stop()
        _ = await camera.wait(2) { false }
        do {
            guard !Task.isCancelled else { throw CancellationError() }
            // The camera may ask on its screen the first time, for up to 30 s.
            let answer = try await ask(board, "/api/camera/sleep", ["address": address], timeout: 60)
            LinkLog.shared.add("board", "connected to the camera in \(answer["ms"].int ?? 0) ms, asleep")
            camera.sleepsByBoard()
            return true
        } catch {
            problem = words(error)
            LinkLog.shared.add("board", "sleep: \(words(error))")
            if !Task.isCancelled { camera.start() }
            return false
        }
    }

    /// Whether the camera is awake and connected to the phone. Up to 4 tries, a minute.
    static func wake(_ camera: OsmoLink, by way: Way, board: EngineLink?) async -> Bool {
        if way == .phone { return await camera.wakeByFileLink() }
        guard let board, let address else { return false }
        for n in 1...4 where camera.asleep && !Task.isCancelled {
            // The phone may not try to connect during the broadcast.
            camera.stop()
            var awake = false, linked = false
            do {
                // Twice over the connection the board still has, then without it.
                let answer = try await ask(board, "/api/camera/wake", ["address": address, "keep": n < 3])
                awake = answer["awake"].bool ?? false
                linked = answer["linked"].bool ?? false
                LinkLog.shared.add("board", "wake signal \(n) sent, fixed address \(answer["public"].bool ?? false), connected \(linked), awake \(awake), camera came \(answer["came"].bool ?? false)")
            } catch { LinkLog.shared.add("board", "wake signal \(n): \(words(error))") }
            // Connected to the board and silent: asleep, and not free for the phone.
            if Task.isCancelled || linked && !awake { continue }
            camera.start()
            _ = await camera.wait(awake ? 20 : 11) { !camera.asleep }
        }
        // Also notices when someone taps the camera.
        if !Task.isCancelled { camera.start() }
        return !camera.asleep
    }

    private static func ask(_ board: EngineLink, _ path: String, _ body: [String: Any], timeout: TimeInterval = 20) async throws -> JSON {
        do { return try await board.call("POST", path, body: body, timeout: timeout) } catch {
            if words(error) == "HTTP 404 not found" { throw BLEApi.ApiError(message: "The car's board needs new firmware (0.1.39 or later).") }
            throw error
        }
    }
    static func words(_ e: Error) -> String { (e as? BLEApi.ApiError)?.message ?? e.localizedDescription }
}
