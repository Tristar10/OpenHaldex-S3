import Foundation

/// The files for other programs: one CSV per run and one line per run in the day's runs.csv.
extension SavedRun {
    /// Column name, unit and decimals. Names follow RaceChrono's where it has one.
    private static let columns: [(channel: CarChannel, name: String, unit: String, digits: Int)] = [
        (.throttle, "accelerator_pos", "%", 1), (.brake, "brake_pressure", "bar", 1), (.steer, "steering_angle", "deg", 1),
        (.speed, "vehicle_speed", "km/h", 2), (.rpm, "rpm", "rpm", 0), (.gear, "gear", "", 0),
        (.abs, "abs_active", "", 0), (.esp, "esp_active", "", 0), (.eds, "eds_active", "", 0),
        (.reverse, "reverse", "", 0), (.selector, "gear_selector", "", 0),
        (.lock, "haldex_lock", "%", 0), (.lockTarget, "haldex_target", "%", 0), (.mode, "haldex_mode", "", 0),
        (.wheelFL, "wheel_speed_fl", "km/h", 2), (.wheelFR, "wheel_speed_fr", "km/h", 2),
        (.wheelRL, "wheel_speed_rl", "km/h", 2), (.wheelRR, "wheel_speed_rr", "km/h", 2),
        (.torque, "engine_torque", "Nm", 0), (.boost, "boost", "bar", 3), (.manifold, "relative_manifold_pressure", "mbar", 0),
        (.gearboxTorque, "gearbox_input_torque", "Nm", 0), (.timing, "ignition_timing", "deg", 2),
        (.knock, "knock_retard", "deg", 1), (.knock1, "knock_retard_cyl1", "deg", 1), (.knock2, "knock_retard_cyl2", "deg", 1),
        (.knock3, "knock_retard_cyl3", "deg", 1), (.knock4, "knock_retard_cyl4", "deg", 1),
        (.coolant, "coolant_temp", "C", 0), (.oil, "engine_oil_temp", "C", 0), (.oilPressure, "oil_pressure", "bar", 1),
        (.intake, "intake_temp", "C", 0),
        (.gearboxTemp, "gearbox_temp", "C", 0), (.clutchTemp, "haldex_clutch_temp", "C", 0),
    ]
    /// Values that jump: halfway between 2nd and 3rd gear means nothing.
    private static let steps: Set<CarChannel> = [.gear, .mode, .abs, .esp, .eds, .reverse, .selector]

    /// Values at the times `q`, nil where no sample is near.
    static func sampled(_ q: [Double], _ x: [Double], _ y: [Double], hold: Bool = false, hole: Double) -> [Double?] {
        guard let x0 = x.first, let x1 = x.last else { return q.map { _ in nil } }
        var j = 0
        return q.map { v in
            if v < x0 - hole / 2 || v > x1 + hole / 2 { return nil }
            if v <= x0 { return y[0] }
            if v >= x1 { return y[y.count - 1] }
            while j < x.count - 2, x[j + 1] <= v { j += 1 }
            let d = x[j + 1] - x[j]
            if d > hole { return nil }
            return hold || d <= 0 ? y[j] : y[j] + (y[j + 1] - y[j]) * (v - x[j]) / d
        }
    }

    /// RaceChrono's CSV v3 layout, 25 rows a second, with every channel the car sent. Opens in spreadsheets, in
    /// the web coach and in tools that read RaceChrono's exports. Rows before the start line and after
    /// the finish have no lap number, as in RaceChrono's. An empty cell means no data at that moment.
    func raceChronoCSV() -> String {
        guard let first = fixes.first?.time, let last = fixes.last?.time, finish > start else { return "" }
        let hz = 25.0
        // The launch belongs to the run, a long wait in grid doesn't.
        let a = Int(((max(first, start - 20) - start) * hz).rounded(.up)), b = Int(((min(last, finish + 5) - start) * hz).rounded(.down))
        guard a < b else { return "" }
        var grid = (a...b).map { start + Double($0) / hz }
        let t = fixes.map(\.time)
        let known = Self.sampled(grid, t, t, hole: 0.5), m = motion(grid)
        func gps(_ v: [Double]) -> [Double?] { zip(known, v).map { $0 == nil ? nil : $1 } }
        var cols: [(name: String, unit: String, from: String, digits: Int, v: [Double?])] = [
            ("latitude", "deg", "100: gps", 7, gps(Self.interp(grid, t, fixes.map(\.lat)))),
            ("longitude", "deg", "100: gps", 7, gps(Self.interp(grid, t, fixes.map(\.lon)))),
            ("speed", "m/s", "100: gps", 3, gps(m.v)),
            ("accuracy", "m", "100: gps", 2, gps(Self.interp(grid, t, fixes.map(\.hAcc)))),
            ("longitudinal_acc", "G", "calc", 3, gps(m.ax)),
            ("lateral_acc", "G", "calc", 3, gps(m.ay)),
        ]
        for c in Self.columns {
            guard let s = car[c.channel.rawValue], !s.t.isEmpty else { continue }
            let v = Self.sampled(grid, s.t, s.v, hold: Self.steps.contains(c.channel), hole: 1.5)
            guard v.contains(where: { $0 != nil }) else { continue }
            cols.append((c.name, c.unit, "200: canbus", c.digits, v))
        }
        // A row at the finish line itself, so that the lap time is exact.
        let end = grid.firstIndex { $0 >= finish - 0.0005 } ?? grid.count
        if end > 0, end == grid.count || grid[end] > finish + 0.0005 {
            grid.insert(finish, at: end)
            for i in cols.indices { cols[i].v.insert(cols[i].v[end - 1], at: end) }
        }
        let inside = fixes.filter { $0.time >= start && $0.time <= finish }.count, rate = String(format: "%.0f", Double(inside) / time)
        var out = "This file is created by OpenHaldex\nFormat,3\nTrack name,\(courseId)\n\n"
        out += (["timestamp", "fragment_id", "lap_number", "elapsed_time", "device_update_rate"] + cols.map(\.name)).joined(separator: ",") + "\n"
        out += (["unix time", "", "", "s", "Hz"] + cols.map(\.unit)).joined(separator: ",") + "\n"
        out += (["", "", "", "", "100: gps"] + cols.map(\.from)).joined(separator: ",") + "\n"
        for (i, at) in grid.enumerated() {
            var row = [String(format: "%.3f", at), "0", at > start - 0.0005 && at < finish + 0.0005 ? "1" : "", String(format: "%.3f", at - start), rate]
            for c in cols { row.append(c.v[i].map { String(format: "%.\(c.digits)f", $0) } ?? "") }
            out += row.joined(separator: ",") + "\n"
        }
        return out
    }
}

/// A day's runs, one line each, sorted by time. Lines are replaced by the run's file name.
enum RunTable {
    static let header = ["file", "date", "start_time", "course", "time_s", "cones", "time_with_cones_s", "left_out",
                         "top_speed_mph", "max_lateral_g", "max_braking_g", "max_accel_g", "max_brake_bar", "max_rpm", "max_boost_bar",
                         "max_coolant_c", "max_oil_c", "max_gearbox_c", "launch_to_line_s", "launch_rpm", "gps", "gps_hz", "video"]

    static func row(_ r: SavedRun, zone: TimeZone = .current) -> [String] {
        func n(_ v: Double?, _ d: Int) -> String { v.map { String(format: "%.\(d)f", $0) } ?? "" }
        func text(_ s: String) -> String { s.map { ",\"\r\n".contains($0) ? " " : String($0) }.joined() }
        func most(_ c: CarChannel) -> Double? {
            guard let s = r.car[c.rawValue] else { return nil }
            return zip(s.t, s.v).filter { $0.0 >= r.start && $0.0 <= r.finish }.map(\.1).max()
        }
        let grid = stride(from: r.start, to: r.finish, by: 0.04).map { $0 }, m = r.motion(grid)
        // Over a fifth of a second, or the GPS noise wins.
        func peak(_ a: [Double]) -> Double? { a.count < 5 ? nil : (0...(a.count - 5)).map { i in a[i..<(i + 5)].reduce(0, +) / 5 }.max() }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "HH:mm:ss"
        let at = Date(timeIntervalSince1970: r.start), s = r.staging
        let inside = r.fixes.filter { $0.time >= r.start && $0.time <= r.finish }.count
        return [r.id + ".csv", r.day, f.string(from: at), text(r.courseId), n(r.time, 3), String(r.cones), n(r.scored, 3),
                r.skip ? "yes" : "no", n((m.v.max() ?? 0) * 2.23694, 1), n(peak(m.ay.map(abs)), 2), n(peak(m.ax.map { -$0 }), 2), n(peak(m.ax), 2),
                n(most(.brake), 1), n(most(.rpm), 0), n(most(.boost), 2), n(most(.coolant), 0), n(most(.oil), 0), n(most(.gearboxTemp), 0),
                n(s?.seconds, 2), n(s?.heldRPM, 0), text(r.gpsName), n(Double(inside) / max(r.time, 0.1), 0), r.clip == nil ? "" : r.id + ".mp4"]
    }

    /// `old` is the file as it is, `row` the run to add or replace, `gone` the id of a deleted run.
    static func updated(_ old: String, row: [String]? = nil, gone: String? = nil) -> String {
        var lines = old.split(whereSeparator: \.isNewline).dropFirst().map(String.init)
        for file in [row?.first, gone.map { $0 + ".csv" }].compactMap({ $0 }) { lines.removeAll { $0.hasPrefix(file + ",") } }
        if let row { lines.append(row.joined(separator: ",")) }
        // The names hold the start in milliseconds, so they sort by time.
        return ([header.joined(separator: ",")] + lines.sorted()).joined(separator: "\n") + "\n"
    }
}
