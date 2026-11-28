import SwiftUI

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var favorites: [AnimeFavorite] = []
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var loadError: String?
    @Published private(set) var pending: Set<AnimeFavorite.Key> = []

    private var backend: Miwayomi?
    private var scope = UUID()
    private var loadRequest: UUID?
    private var mutationVersion = 0

    func configure(_ selected: Miwayomi?) {
        guard backend != selected else { return }
        backend = selected
        scope = UUID()
        loadRequest = nil
        favorites = []
        isLoading = false
        hasLoaded = false
        loadError = nil
        pending = []
    }

    func reload() async {
        guard let backend else { return }
        let request = UUID()
        let version = mutationVersion
        loadRequest = request
        isLoading = true
        loadError = nil
        defer {
            if loadRequest == request { isLoading = false }
        }

        do {
            let result = try await backend.favorites()
            guard loadRequest == request && version == mutationVersion && !Task.isCancelled else { return }
            favorites = result
            hasLoaded = true
        } catch {
            guard loadRequest == request && version == mutationVersion && !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }

    func contains(_ key: AnimeFavorite.Key) -> Bool {
        favorites.contains { $0.id == key }
    }

    func toggle(_ anime: Anime, source: AnimeSource) async throws {
        let key = AnimeFavorite.Key(sourceId: source.id, url: anime.url)
        if contains(key) {
            try await remove(key)
        } else {
            try await update(key) { backend in
                try await backend.addFavorite(anime, source: source)
            }
        }
    }

    func remove(_ key: AnimeFavorite.Key) async throws {
        try await update(key) { backend in
            try await backend.removeFavorite(key)
            return nil
        }
    }

    private func update(_ key: AnimeFavorite.Key, send: (Miwayomi) async throws -> AnimeFavorite?) async throws {
        guard let backend, pending.insert(key).inserted else { return }
        let requestScope = scope
        defer {
            if scope == requestScope { pending.remove(key) }
        }
        let result = try await send(backend)
        guard scope == requestScope else { return }
        mutationVersion += 1
        favorites.removeAll { $0.id == key }
        if let result { favorites.insert(result, at: 0) }
    }
}

struct LibraryView: View {
    let sources: [AnimeSource]
    let backend: Miwayomi?
    let openBrowse: () -> Void
    let openSettings: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @State private var refresh = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                HStack(spacing: 32) {
                    Text("Favorites").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    if backend != nil {
                        Button("Refresh", systemImage: "arrow.clockwise") { refresh += 1 }
                            .disabled(library.isLoading)
                    }
                }

                if let backend {
                    if let error = library.loadError {
                        Text(error).foregroundStyle(.secondary)
                    }
                    if !library.favorites.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 32)], spacing: 36) {
                            ForEach(library.favorites) { favorite in
                                let source = sources.first { $0.id == favorite.sourceId }
                                NavigationLink {
                                    if let source {
                                        AnimeDetailView(backend: backend, source: source, anime: favorite.anime)
                                    } else {
                                        MissingSourceView(favorite: favorite)
                                    }
                                } label: {
                                    AnimeCard(title: favorite.title,
                                              poster: backend.posterURL(for: favorite.anime, sourceID: favorite.sourceId),
                                              sourceName: source?.name)
                                }
                                .buttonStyle(.card)
                            }
                        }
                    } else if library.isLoading {
                        ProgressView("Loading favorites…")
                    } else if library.hasLoaded {
                        Text("Favorite a show from Browse to find it here.").foregroundStyle(.secondary)
                        Button("Browse Sources", systemImage: "rectangle.grid.2x2", action: openBrowse)
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    Text("Connect to Miwayomi to load your favorites.").foregroundStyle(.secondary)
                    Button("Connect Backend", systemImage: "network", action: openSettings)
                        .buttonStyle(.borderedProminent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(56)
        }
        .task(id: refresh) { await library.reload() }
    }
}

private struct MissingSourceView: View {
    let favorite: AnimeFavorite
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(favorite.title).font(.title)
            Text("This source is unavailable. Check its extension in Miwayomi and refresh Browse.")
                .foregroundStyle(.secondary)
            if let errorMessage { Text(errorMessage).foregroundStyle(.secondary) }
            Button("Remove Favorite", role: .destructive) {
                Task {
                    do {
                        try await library.remove(favorite.id)
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            .disabled(library.pending.contains(favorite.id))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(56)
    }
}
