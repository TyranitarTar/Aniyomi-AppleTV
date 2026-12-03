import SwiftUI

@MainActor
final class LibraryStore: ObservableObject {
    @Published private var library = LocalLibrary()
    private let editionStorageKey = "standaloneEditions"

    var favorites: [Series] { library.data.favorites }
    var continueWatching: [SavedEpisode] {
        var seen = Set<String>()
        return library.data.history.filter { !$0.watched && $0.seconds >= 5 && seen.insert($0.series.id).inserted }
    }

    func isFavorite(_ series: Series) -> Bool { favorites.contains { $0.id == series.id } }

    func toggleFavorite(_ series: Series) -> Bool { library.toggleFavorite(series) }

    func progress(_ series: Series, _ episode: SeriesEpisode) -> SavedEpisode? {
        library.data.history.first { $0.series.id == series.id && $0.episode.id == episode.id }
    }

    func record(_ series: Series, _ episode: SeriesEpisode, seconds: Double, duration: Double?, watched: Bool? = nil) {
        library.record(series, episode: episode, seconds: seconds, duration: duration, watched: watched)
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

struct LibraryScreen: View {
    let browse: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @State private var playback: EpisodeLaunch?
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
                    ContinueShelf { playback = EpisodeLaunch(saved: $0) }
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
        .fullScreenCover(item: $playback) { launch in
            EpisodePlayer(launch: launch) { playback = nil }
        }
    }
}

struct ContinueShelf: View {
    let play: (SavedEpisode) -> Void
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Continue Watching").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 30) {
                    ForEach(library.continueWatching) { entry in
                        Button { play(entry) } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                Artwork(url: entry.series.backdrop ?? entry.series.poster, tint: entry.series.provider)
                                    .frame(width: 350, height: 190)
                                    .overlay(alignment: .bottom) {
                                        if let fraction = entry.fraction {
                                            ProgressView(value: fraction).tint(.cyan).padding(10)
                                        }
                                    }
                                    .clipShape(.rect(cornerRadius: 16))
                                Text(entry.series.title).font(.headline).lineLimit(1)
                                Text(episodeCaption(entry))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(width: 350, alignment: .leading)
                        }
                        .buttonStyle(.card)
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
