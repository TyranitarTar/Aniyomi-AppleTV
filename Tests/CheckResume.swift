// swiftc AppleTV/{StandaloneModels,PlaybackModels}.swift Tests/CheckResume.swift -o /tmp/check && /tmp/check
import Foundation
@main struct CheckResume {
    static func main() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = Series(provider: .animeKai, key: "a", title: "Test")
        let b = Series(provider: .animeSama, key: "a", title: "Test")
        let page = URL(string: "https://example.com/")!
        let edition = Edition(name: "Original", language: .original, page: page)
        func episode(_ key: String) -> SeriesEpisode {
            SeriesEpisode(edition: edition, key: key, title: key, page: page)
        }
        var lib = LocalLibrary(defaults: defaults)
        precondition(lib.toggleFavorite(a))
        lib.record(a, episode: episode("1"), seconds: 17, duration: 100)
        lib.record(b, episode: episode("1"), seconds: 19, duration: 100)
        lib.record(a, episode: episode("2"), seconds: 34, duration: 100)
        precondition(!String(decoding: defaults.data(forKey: "standaloneLibrary")!, as: UTF8.self).contains("hiddenFromContinueWatching"))
        lib = LocalLibrary(defaults: defaults)
        precondition(lib.continueWatching.map(\.series.id) == [a.id, b.id])
        lib.setContinueWatching(false, for: a)
        lib = LocalLibrary(defaults: defaults)
        precondition(lib.continueWatching.map(\.series.id) == [b.id])
        precondition(lib.resumableEpisode(for: a)?.seconds == 34 && lib.data.favorites == [a])
        lib.setContinueWatching(true, for: a)
        precondition(lib.continueWatching.first?.episode.key == "2")
        lib.setContinueWatching(false, for: a)
        lib.record(a, episode: episode("2"), seconds: 35, duration: 100)
        precondition(lib.continueWatching.first?.seconds == 35)
        lib.record(a, episode: episode("2"), seconds: 80, duration: 100)
        precondition(lib.continueWatching.map(\.series.id) == [b.id])
        precondition(lib.resumableEpisode(for: a) == nil)
        let queue = ["1", "2", "3", "4"].map(episode)
        lib.updateQueue(queue, for: a)
        lib = LocalLibrary(defaults: defaults)
        precondition(lib.continueWatching.first?.episode.key == "3" && lib.continueWatching.first?.isUpNext == true)
        lib.setContinueWatching(false, for: a)
        lib.updateQueue(queue, for: a)
        precondition(lib.continueWatching.map(\.series.id) == [b.id])
        lib.setContinueWatching(true, for: a)
        lib.record(a, episode: episode("3"), seconds: 15, duration: 100, queue: queue)
        precondition(lib.continueWatching.first?.seconds == 15 && lib.continueWatching.first?.isUpNext == false)
        lib.record(a, episode: episode("3"), seconds: 80, duration: 100, queue: queue)
        precondition(lib.continueWatching.first?.episode.key == "4")
        lib.record(a, episode: episode("4"), seconds: 100, duration: 100, queue: queue)
        precondition(lib.continueWatching.map(\.series.id) == [b.id])
        lib.updateQueue(queue + [episode("5"), episode("6")], for: a)
        precondition(lib.continueWatching.first?.episode.key == "5")
        print("PASS caught up, new releases, hiding Up Next, progress, and chronological advancement")
        PlaybackSpeedPreference.remember(2.75, in: defaults)
        precondition(PlaybackSpeedPreference.availableRates(canFastForward: false).max() == 2)
        precondition(PlaybackSpeedPreference.availableRates(canFastForward: true).contains(2.75))
        precondition(PlaybackSpeedPreference.restore(from: defaults) == 2.75)
        print("PASS library persistence, legacy history, hiding, restoring, replay, watched, rate limits")
    }
}
