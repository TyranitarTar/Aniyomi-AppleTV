import Foundation

extension URL {
    var currentCatalogueURL: URL {
        guard host == "anime-sama.to", scheme == "https",
              var parts = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        parts.host = "anime-sama.tv"
        return parts.url ?? self
    }
}

enum AnimeProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case animeKai, animePaheNG, animePahe, animeSama

    var id: String { rawValue }
    var name: String {
        switch self {
        case .animeKai: "AnimeKai"
        case .animePaheNG: "AnimePahe.ng"
        case .animePahe: "AnimePahe"
        case .animeSama: "Anime-Sama"
        }
    }

    var language: String { self == .animeSama ? "VF / VOSTFR" : "English subtitles" }

    var catalogueSorts: [CatalogueSort] {
        switch self {
        case .animeKai: [.latest, .mostViewed]
        case .animePahe, .animePaheNG: [.latest]
        case .animeSama: [.latest, .alphabetical, .topRated]
        }
    }
}

enum CatalogueSort: String, Hashable, Sendable {
    case latest, mostViewed, alphabetical, topRated

    var label: String {
        switch self {
        case .latest: "Latest Episodes"
        case .mostViewed: "Most Viewed"
        case .alphabetical: "Title A–Z"
        case .topRated: "Top Rated"
        }
    }
}

struct Series: Codable, Hashable, Identifiable, Sendable {
    let provider: AnimeProvider
    let key: String
    let title: String
    var poster: URL?
    var backdrop: URL?
    var synopsis: String?
    var page: URL?

    var id: String { "\(provider.rawValue):\(key)" }
}

struct Edition: Codable, Hashable, Identifiable, Sendable {
    let name: String
    let language: LanguageVersion
    let page: URL

    // Keep previous edition choices and episode history across the domain move.
    var id: String { page.currentCatalogueURL.absoluteString.replacingOccurrences(of: "https://anime-sama.tv/", with: "https://anime-sama.to/") }
}

enum LanguageVersion: String, Codable, CaseIterable, Sendable {
    case original, vostfr, vf

    var label: String {
        switch self {
        case .original: "Original"
        case .vostfr: "VOSTFR"
        case .vf: "VF"
        }
    }
}

struct SeriesDetails: Sendable {
    let series: Series
    let editions: [Edition]
}

struct SeriesEpisode: Codable, Hashable, Identifiable, Sendable {
    let edition: Edition
    let key: String
    let title: String
    let page: URL
    var index: Int?

    var id: String { "\(edition.id)#\(key)" }
}

struct SourcePage: Sendable {
    let series: [Series]
    let hasMore: Bool
}

struct SavedEpisode: Codable, Identifiable {
    let series: Series
    let episode: SeriesEpisode
    var seconds: Double
    var duration: Double?
    var watched: Bool
    var updated: Date
    var hiddenFromContinueWatching: Bool?
    var nextEpisode: SeriesEpisode?
    var isUpNext: Bool { !watched && seconds == 0 }
    var canResume: Bool { !watched && seconds >= 5 }

    var id: String { "\(series.id):\(episode.id)" }

    var fraction: Double? {
        guard let duration, duration > 0 else { return nil }
        return min(1, max(0, seconds / duration))
    }
}

struct LocalLibrary {
    private let defaults: UserDefaults
    private let key = "standaloneLibrary"
    private let byteLimit = 350_000
    private let historyLimit = 180
    private(set) var data: Contents

    struct Contents: Codable {
        var favorites: [Series] = []
        var history: [SavedEpisode] = []
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        data = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Contents.self, from: $0) } ?? Contents()
        for index in data.history.indices where (data.history[index].fraction ?? 0) >= 0.8 {
            data.history[index].watched = true
        }
    }

    var latestEntries: [SavedEpisode] {
        var seen = Set<String>()
        return data.history.filter { seen.insert($0.series.id).inserted }
    }

    var continueWatching: [SavedEpisode] {
        latestEntries.compactMap { entry in
            guard entry.hiddenFromContinueWatching != true else { return nil }
            return suggestion(entry)
        }
    }

    private func suggestion(_ entry: SavedEpisode) -> SavedEpisode? {
        if entry.canResume { return entry }
        guard entry.watched, let next = entry.nextEpisode else { return nil }
        let previous = data.history.first { $0.series.id == entry.series.id && $0.episode.id == next.id }
        guard previous?.watched != true else { return nil }
        return SavedEpisode(series: entry.series, episode: next, seconds: previous?.seconds ?? 0,
                            duration: previous?.duration, watched: false, updated: entry.updated,
                            hiddenFromContinueWatching: entry.hiddenFromContinueWatching)
    }

    func resumableEpisode(for series: Series) -> SavedEpisode? {
        data.history.first { $0.series.id == series.id }.flatMap(suggestion)
    }

    mutating func updateQueue(_ queue: [SeriesEpisode], for series: Series) {
        guard let index = data.history.firstIndex(where: { $0.series.id == series.id }) else { return }
        let entry = data.history[index]
        guard entry.hiddenFromContinueWatching != true,
              let current = queue.firstIndex(where: { $0.id == entry.episode.id }) else { return }
        let watched = Set(data.history.filter { $0.series.id == series.id && $0.watched }.map { $0.episode.id })
        let upcoming = queue.dropFirst(current + 1).first { !watched.contains($0.id) }
        guard upcoming != entry.nextEpisode else { return }
        var next = data
        next.history[index].nextEpisode = upcoming
        _ = save(next)
    }

    mutating func setContinueWatching(_ visible: Bool, for series: Series) {
        var next = data
        for index in next.history.indices where next.history[index].series.id == series.id {
            next.history[index].hiddenFromContinueWatching = visible ? nil : true
        }
        _ = save(next)
    }

    mutating func toggleFavorite(_ series: Series) -> Bool {
        var next = data
        if next.favorites.contains(where: { $0.id == series.id }) {
            next.favorites.removeAll { $0.id == series.id }
        } else {
            next.favorites.insert(compact(series), at: 0)
        }
        return save(next)
    }

    mutating func record(_ series: Series, episode: SeriesEpisode, seconds: Double,
                         duration: Double?, watched: Bool? = nil, queue: [SeriesEpisode] = []) {
        guard seconds.isFinite, seconds >= 0 else { return }
        let previous = data.history.first { $0.series.id == series.id && $0.episode.id == episode.id }
        let length = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? previous?.duration
        let reachedEnd = length.map { seconds >= $0 * 0.8 } ?? false
        let isWatched = watched ?? (previous?.watched == true || reachedEnd)
        guard seconds >= 5 || previous != nil || watched != nil || reachedEnd else { return }
        let entry = SavedEpisode(series: compact(series), episode: episode, seconds: seconds,
                                 duration: length, watched: isWatched, updated: Date(), nextEpisode: previous?.nextEpisode)
        var next = data
        next.history.removeAll { $0.id == entry.id }
        next.history.insert(entry, at: 0)
        if next.history.count > historyLimit { next.history.removeLast(next.history.count - historyLimit) }
        _ = save(next)
        if !queue.isEmpty { updateQueue(queue, for: series) }
    }

    private func compact(_ series: Series) -> Series {
        var result = series
        result.synopsis = nil
        return result
    }

    private mutating func save(_ value: Contents) -> Bool {
        var value = value
        let encoder = JSONEncoder()
        while let encoded = try? encoder.encode(value) {
            if encoded.count <= byteLimit {
                defaults.set(encoded, forKey: key)
                data = value
                return true
            }
            guard !value.history.isEmpty else { return false }
            value.history.removeLast()
        }
        return false
    }
}
