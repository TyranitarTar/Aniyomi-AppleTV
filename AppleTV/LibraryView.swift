import SwiftUI

@MainActor
final class LibraryStore: ObservableObject {
    @Published private var library = LocalLibrary()
    private let editionStorageKey = "standaloneEditions"

    var favorites: [Series] { library.data.favorites }
    var continueWatching: [SavedEpisode] { library.continueWatching }
    @Published var favoriteError = false
    private var lastChecked: [String: Date] = [:]
    private var checking = Set<String>()

    func refreshUpcoming(_ sources: [AnimeProvider]) async {
        let entries = library.latestEntries.filter {
            $0.watched && $0.hiddenFromContinueWatching != true && $0.nextEpisode == nil
                && sources.contains($0.series.provider)
        }
        await withTaskGroup(of: Void.self) { group in
            for provider in sources {
                let pending = entries.filter { $0.series.provider == provider }
                group.addTask {
                    for entry in pending {
                        guard !Task.isCancelled else { return }
                        await self.checkUpcoming(entry)
                    }
                }
            }
        }
    }

    private func checkUpcoming(_ entry: SavedEpisode) async {
        guard lastChecked[entry.id].map({ Date().timeIntervalSince($0) >= 900 }) ?? true,
              checking.insert(entry.id).inserted else { return }
        defer { checking.remove(entry.id) }
        do {
            let queue = try await NativeCatalogue(provider: entry.series.provider).episodes(in: entry.episode.edition)
            try Task.checkCancellation()
            guard library.data.history.first(where: { $0.series.id == entry.series.id })?.id == entry.id else { return }
            library.updateQueue(queue, for: entry.series)
            lastChecked[entry.id] = Date()
        } catch { /* Leave progress intact and retry on the next visit. */ }
    }

    func updateQueue(_ queue: [SeriesEpisode], for series: Series) {
        library.updateQueue(queue, for: series)
    }

    func resumableEpisode(for series: Series) -> SavedEpisode? { library.resumableEpisode(for: series) }

    func setContinueWatching(_ visible: Bool, for series: Series) {
        library.setContinueWatching(visible, for: series)
    }

    func isFavorite(_ series: Series) -> Bool { favorites.contains { $0.id == series.id } }

    func toggleFavorite(_ series: Series) { favoriteError = !library.toggleFavorite(series) }

    func progress(_ series: Series, _ episode: SeriesEpisode) -> SavedEpisode? {
        library.data.history.first { $0.series.id == series.id && $0.episode.id == episode.id }
    }

    func record(_ series: Series, _ episode: SeriesEpisode, seconds: Double, duration: Double?, watched: Bool? = nil,
                queue: [SeriesEpisode] = []) {
        library.record(series, episode: episode, seconds: seconds, duration: duration, watched: watched, queue: queue)
        if watched == true && queue.isEmpty, let entry = library.data.history.first, entry.nextEpisode == nil {
            Task { await checkUpcoming(entry) }
        }
    }

    func edition(for series: Series) -> String? {
        editions[series.id]
    }

    func rememberEdition(_ edition: Edition, for series: Series) {
        var values = editions
        if values.count >= 100, values[series.id] == nil { return }
        values[series.id] = edition.id
        if let data = try? JSONEncoder().encode(values), data.count < 45_000 {
            UserDefaults.standard.set(data, forKey: editionStorageKey)
        }
    }

    private var editions: [String: String] {
        guard let data = UserDefaults.standard.data(forKey: editionStorageKey) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }
}

struct FavoriteAction: View {
    let series: Series
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        let saved = library.isFavorite(series)
        Button(saved ? "Remove from Favorites" : "Add to Favorites",
               systemImage: saved ? "heart.slash" : "heart") {
            library.toggleFavorite(series)
        }
    }
}

struct ContinueWatchingAction: View {
    let entry: SavedEpisode
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        let hidden = entry.hiddenFromContinueWatching == true
        Button(hidden ? "Restore to Resume Playing" : "Remove from Resume Playing",
               systemImage: hidden ? "plus.circle" : "minus.circle") {
            library.setContinueWatching(hidden, for: entry.series)
        }
    }
}

struct ResumeActions: View {
    let entry: SavedEpisode
    let showDetails: () -> Void
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        Button("Series Details", systemImage: "info.circle", action: showDetails)
        FavoriteAction(series: entry.series)
        Button("Mark Episode Watched", systemImage: "checkmark.circle") {
            library.record(entry.series, entry.episode, seconds: entry.seconds, duration: entry.duration, watched: true)
        }
        ContinueWatchingAction(entry: entry)
    }
}

struct LibraryScreen: View {
    let browse: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @State private var playback: EpisodeLaunch?
    @State private var details: Series?
    @State private var alphabetical = false

    private var favorites: [Series] {
        if alphabetical {
            return library.favorites.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        return library.favorites
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                Text("Library").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                if !library.continueWatching.isEmpty {
                    ContinueShelf(details: $details) { playback = EpisodeLaunch(saved: $0) }
                }
                HStack(spacing: 24) {
                    Text("Favorites").font(.title2.bold())
                    Spacer()
                    if !favorites.isEmpty {
                        Button(alphabetical ? "Sort by Recently Added" : "Sort by Title", systemImage: "arrow.up.arrow.down") {
                            alphabetical.toggle()
                        }
                    }
                }
                if favorites.isEmpty {
                    Text("Your saved shows appear here.").foregroundStyle(.secondary)
                    Button("Browse", action: browse).buttonStyle(.borderedProminent)
                } else {
                    SeriesGrid(shows: favorites)
                }
            }
            .padding(64)
        }
        .background { TVBackdrop() }
        .navigationDestination(item: $details) { SeriesScreen(series: $0) }
        .fullScreenCover(item: $playback) { launch in
            EpisodePlayer(launch: launch) { playback = nil }
        }
    }
}

struct ContinueShelf: View {
    @Binding var details: Series?
    let play: (SavedEpisode) -> Void
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Resume Playing").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 30) {
                    ForEach(library.continueWatching) { entry in
                        Button { play(entry) } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                Artwork(url: entry.series.backdrop ?? entry.series.poster, tint: entry.series.provider,
                                        fallback: entry.series.poster)
                                    .frame(width: 350, height: 190)
                                    .overlay(alignment: .bottom) {
                                        if let fraction = entry.fraction {
                                            ProgressView(value: fraction).tint(.cyan).padding(10)
                                        }
                                    }
                                    .clipShape(.rect(cornerRadius: 16))
                                Text(entry.series.title).font(.headline).lineLimit(1)
                                Text((entry.isUpNext ? "Up Next · " : "") + episodeCaption(entry))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(width: 350, alignment: .leading)
                        }
                        .buttonStyle(.card)
                        .contextMenu {
                            ResumeActions(entry: entry) { details = entry.series }
                        }
                    }
                }
                .padding(.vertical, 16)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }

    private func episodeCaption(_ entry: SavedEpisode) -> String {
        if entry.episode.edition.language != .original {
            return "\(entry.episode.title) · \(entry.episode.edition.language.label)"
        }
        return entry.episode.title
    }
}
