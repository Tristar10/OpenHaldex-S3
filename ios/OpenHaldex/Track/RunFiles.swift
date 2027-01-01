import SwiftUI

/// Writes each run's CSV and the day's runs.csv next to the saved runs, and packs a day's logs into
/// one file to share, for example with AirDrop. Everything stays in the app until then.
enum RunFiles {
    private static let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Track", isDirectory: true)
    /// One after the other: two saves of a run must not pass each other.
    private static let queue = DispatchQueue(label: "run files", qos: .utility)

    /// `failed` is called on the main thread, only when the phone couldn't write them.
    static func write(_ r: SavedRun, to folder: URL, failed: @escaping @MainActor (String) -> Void) {
        queue.async {
            do { try writeNow(r, to: folder) } catch {
                let why = error.localizedDescription
                Task { @MainActor in failed("Couldn't write the run's CSV: \(why)") }
            }
        }
    }
    private static func writeNow(_ r: SavedRun, to folder: URL) throws {
        try r.raceChronoCSV().write(to: folder.appendingPathComponent("\(r.id).csv"), atomically: true, encoding: .utf8)
        try table(folder) { RunTable.updated($0, row: RunTable.row(r)) }
    }
    private static func table(_ folder: URL, _ change: (String) -> String) throws {
        let u = folder.appendingPathComponent("runs.csv")
        try change((try? String(contentsOf: u, encoding: .utf8)) ?? "").write(to: u, atomically: true, encoding: .utf8)
    }

    static func remove(_ id: String, from folder: URL) {
        queue.async {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(id).csv"))
            try? table(folder) { RunTable.updated($0, gone: id) }
        }
    }

    struct Day: Identifiable { var id: String, runs: Int }
    /// Newest first. A day on which the page was only opened has nothing to share.
    static func days() -> [Day] {
        let all = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return all.compactMap { u in
            let names = (try? FileManager.default.contentsOfDirectory(atPath: u.path)) ?? []
            return names.isEmpty ? nil : Day(id: u.lastPathComponent, runs: names.filter(isRun).count)
        }.sorted { $0.id > $1.id }
    }
    private static func isRun(_ name: String) -> Bool { name.hasPrefix("r") && name.hasSuffix(".json") }

    /// A zip with the day's CSVs, the course, the session logs and the runs as the app keeps them. No videos.
    static func zip(_ day: String) async throws -> URL {
        try await withCheckedThrowingContinuation { done in
            queue.async { done.resume(with: Result { try zipNow(day) }) }
        }
    }
    private static let about = """
    What is in this folder

    r<number>.csv        One timed run, 25 rows a second: position, speed, g, and every channel the car sent.
    runs.csv             One line per run: time, cones, top speed, peak g, temperatures, launch, video name.
                         These two exist only if a run got a time. Without them, look in the log for why.
    r<number>.json       The same run as the app keeps it.
    course.json          Start and finish line, the walked line, every cone with its side of the car (recorded: left or
                         right) and every cone wall. course_<id>.json is an earlier course of that day.
    walk_course_<id>.json  Every position of the course walk.
    log_<time>.txt       A whole session, also when no run started. Times are seconds since 1970, GPS clock.
        G  time, latitude, longitude, speed m/s, heading, accuracy m, satellites, 1 = valid position
        C  time, packet, values, raw: the packet's bytes. These are the packets RaceChrono gets, with every value in them.
           FFFF0001  speed km/h, rpm, throttle (accelerator pedal) %, Haldex lock and lockTarget %, mode
           FFFF0002  steer deg (right +), brake bar, clutchTemp C, gear, abs, esp, eds, reverse (1 = on)
           FFFF0003  the four wheel speeds, km/h
           FFFF0004  coolant, oil, intake, gearboxTemp C, oilPressure bar, gearboxTorque Nm (gearbox input)
           FFFF0005  engine torque Nm, boost bar (vacuum -), manifold mbar, selector (5 P, 6 R, 7 N, 8 D, 9 S)
           FFFF0006  ignition timing deg, knock retard deg: knock is the worst, knock1 to knock4 each cylinder
           1 to 4 come from OpenHaldex, 5 and 6 from TT-Engine. A value that always stays 0 may not be sent by the car.
        E  time, what happened: receivers connecting, runs starting, ending or not counted, the Osmo, downloads

    Videos are not in here. Share those from the run.
    """

    private static func zipNow(_ day: String) throws -> URL {
        let files = FileManager.default, from = root.appendingPathComponent(day, isDirectory: true)
        // Runs saved before there were CSVs.
        for name in try files.contentsOfDirectory(atPath: from.path) where isRun(name) {
            let csv = from.appendingPathComponent(name.dropLast(5) + ".csv")
            guard !files.fileExists(atPath: csv.path), let d = try? Data(contentsOf: from.appendingPathComponent(name)),
                  let r = try? JSONDecoder().decode(SavedRun.self, from: d) else { continue }
            try writeNow(r, to: from)
        }
        let work = files.temporaryDirectory.appendingPathComponent("logs/\(day)", isDirectory: true)
        try? files.removeItem(at: work)
        // The folder's name becomes the name of the folder in the zip.
        let pack = work.appendingPathComponent("Track \(day)", isDirectory: true)
        try files.createDirectory(at: pack, withIntermediateDirectories: true)
        for u in try files.contentsOfDirectory(at: from, includingPropertiesForKeys: nil) where ["csv", "json", "txt"].contains(u.pathExtension) {
            try files.copyItem(at: u, to: pack.appendingPathComponent(u.lastPathComponent))
        }
        try? about.write(to: pack.appendingPathComponent("READ ME.txt"), atomically: true, encoding: .utf8)
        let out = work.appendingPathComponent("Track \(day).zip")
        var refused: NSError?, failed: Error?
        // iOS zips a folder that is read "for uploading". Its zip is gone after the block.
        NSFileCoordinator().coordinate(readingItemAt: pack, options: .forUploading, error: &refused) { zipped in
            do { try files.copyItem(at: zipped, to: out) } catch { failed = error }
        }
        try? files.removeItem(at: pack)
        if let e = refused ?? failed { throw e }
        return out
    }
}

/// Every day with its logs, to share one as a zip.
struct TrackLogsView: View {
    @State private var days: [RunFiles.Day]?

    var body: some View {
        ThemedList {
            Section {
                ForEach(days ?? []) { LogDayRow(day: $0) }
                if days?.isEmpty == true { Text("No logs yet. They come with your first session.").foregroundStyle(.secondary) }
            } footer: {
                Text("Share a day to AirDrop it to your Mac. The zip holds a CSV per run, runs.csv with one line per run, the course and the full session log. CSVs open in Excel or Numbers. Videos aren't in it: share those from the run.")
            }
        }
        .navigationTitle("Logs")
        .onAppear { days = RunFiles.days() }
    }
}

private struct LogDayRow: View {
    let day: RunFiles.Day
    @State private var file: URL?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading) {
                    Text(day.id).monospacedDigit()
                    Text(day.runs == 1 ? "1 run" : "\(day.runs) runs").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let file { ShareLink("Share", item: file).buttonStyle(.bordered) } else if problem == nil { ProgressView() }
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(.yellow) }
        }
        // Again on every visit: a session may have added to it.
        .task {
            do { file = try await RunFiles.zip(day.id) } catch { problem = "Couldn't pack the logs: \(error.localizedDescription)" }
        }
    }
}
