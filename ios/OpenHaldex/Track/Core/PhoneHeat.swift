import Foundation

/// How hot iOS says the phone is, and what the app does about it. Recording runs always goes on.
enum PhoneHeat: Int, Comparable {
    case cool, warm, hot, critical
    static func < (a: PhoneHeat, b: PhoneHeat) -> Bool { a.rawValue < b.rawValue }

    /// Seconds without a touch until the page goes dark during a session.
    var darkAfter: Double { self == .cool ? 90 : self == .warm ? 60 : 30 }
    /// Time to read the advice after a run, however hot it is.
    static let readAfterRun = 90.0
    /// The camera's full files are several hundred MB and can wait. The small copy is what the coach needs.
    var getsFullVideos: Bool { self < .hot }
    var getsVideos: Bool { self < .critical }

    func warning(charging: Bool) -> String? {
        let help = (charging ? "Unplug the charger, take" : "Take") + " it out of the sun and put it in front of an AC vent."
        switch self {
        case .cool, .warm: return nil
        case .hot: return "The iPhone is hot. " + help + " Full-quality videos wait until it is cooler."
        case .critical: return "The iPhone is about to shut down from heat. " + help + " Runs are still recorded, videos wait."
        }
    }
}
