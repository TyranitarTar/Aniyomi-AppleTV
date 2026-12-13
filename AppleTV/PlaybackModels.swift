import Foundation

struct PlaybackSubtitleTrack: Hashable {
    let title: String
    let url: URL
    var requestHeaders: [String: String] = [:]
}

struct Playback: Identifiable {
    let id = UUID()
    let title: String
    var url: URL
    var streamTitle = "Stream"
    var summary: String?
    var subtitles: [PlaybackSubtitleTrack] = []
    var requestHeaders: [String: String] = [:]
    var unwrapPNGSegments = false

    static let demo = Playback(
        title: "Apple HLS Demo",
        url: URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_ts/master.m3u8")!
    )
}

struct StartupMirrors {
    private var attempted: Set<Int> = []
    private(set) var isAutomatic = true

    mutating func stop() { isAutomatic = false }

    mutating func next(after index: Int, count: Int) -> Int? {
        guard isAutomatic, (0..<count).contains(index) else { return nil }
        attempted.insert(index)
        return (0..<count).first { !attempted.contains($0) }
    }
}

enum PlaybackSpeedPreference {
    static let rates: [Float] = [1, 1.25, 1.5, 1.75, 2, 2.25, 2.5, 2.75, 3]
    private static let key = "playbackSpeed"

    static func availableRates(canFastForward: Bool) -> [Float] {
        canFastForward ? rates : rates.filter { $0 <= 2 }
    }

    static func restore(from defaults: UserDefaults = .standard) -> Float {
        let rate = defaults.float(forKey: key)
        return rates.contains(rate) ? rate : 1
    }

    static func remember(_ rate: Float, in defaults: UserDefaults = .standard) {
        guard rates.contains(rate), defaults.float(forKey: key) != rate else { return }
        defaults.set(rate, forKey: key)
    }
}

enum PlaybackCaptionPreference {
    static var automatic: Bool { UserDefaults.standard.object(forKey: "showSubtitlesAutomatically") as? Bool ?? true }

    static var languages: [String] {
        let preferred = UserDefaults.standard.string(forKey: "subtitleLanguage")
        if let preferred, preferred == "en" || preferred == "fr" { return [preferred] }
        return Locale.preferredLanguages
    }
}
