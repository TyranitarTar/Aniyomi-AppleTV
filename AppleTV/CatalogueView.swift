import SwiftUI

struct CatalogueView: View {
    let backend: Miwayomi
    let source: AnimeSource
    @State private var searchText = ""
    @State private var request = PageRequest()
    @State private var anime: [Anime] = []
    @State private var hasMore = false
    @State private var loading = true
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                HStack(spacing: 24) {
                    TextField("Search \(source.name)", text: $searchText)
                        .onSubmit { search(searchText) }
                    Button("Search", systemImage: "magnifyingglass") { search(searchText) }
                    if !request.query.isEmpty {
                        Button("Popular") {
                            searchText = ""
                            search("")
                        }
                    }
                }
                .focusSection()

                if !anime.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 32)], spacing: 36) {
                        ForEach(anime) { show in
                            NavigationLink {
                                AnimeDetailView(backend: backend, source: source, anime: show)
                            } label: {
                                AnimeCard(title: show.title, poster: backend.posterURL(for: show, source: source))
                            }
                            .buttonStyle(.card)
                            .accessibilityLabel(show.title)
                        }
                    }
                }

                if loading {
                    ProgressView("Loading titles…")
                } else if let errorMessage {
                    Text(errorMessage).foregroundStyle(.secondary)
                    Button("Retry") { request.revision += 1 }
                } else if anime.isEmpty {
                    Text(request.query.isEmpty ? "This source returned an empty catalogue." : "No matching titles.")
                        .foregroundStyle(.secondary)
                } else if hasMore {
                    Button("Load More") { request.page += 1 }
                }
            }
            .padding(52)
        }
        .navigationTitle(source.name)
        .task(id: request) { await load(request) }
    }

    private func search(_ text: String) {
        request = PageRequest(query: text.trimmingCharacters(in: .whitespacesAndNewlines), revision: request.revision + 1)
    }

    private func load(_ target: PageRequest) async {
        if target.page == 1 {
            anime = []
            hasMore = false
        }
        loading = true
        errorMessage = nil

        do {
            let page = try await backend.catalogue(source: source, query: target.query, page: target.page)
            try Task.checkCancellation()
            var ids = Set(anime.map(\.id))
            anime.append(contentsOf: page.animes.filter { ids.insert($0.id).inserted })
            hasMore = page.hasNextPage
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
        loading = false
    }

    private struct PageRequest: Equatable {
        var query = ""
        var page = 1
        var revision = 0
    }
}

struct AnimeDetailView: View {
    let backend: Miwayomi
    let source: AnimeSource
    let anime: Anime
    @EnvironmentObject private var library: LibraryStore
    @State private var detail: Anime?
    @State private var episodes: [Episode] = []
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var revision = 0
    @State private var favoriteError: String?

    private var favoriteKey: AnimeFavorite.Key { .init(sourceId: source.id, url: anime.url) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                HStack(alignment: .top, spacing: 38) {
                    PosterView(url: backend.posterURL(for: detail ?? anime, source: source))
                        .frame(width: 230)
                    VStack(alignment: .leading, spacing: 18) {
                        Text(detail?.title ?? anime.title).font(.title).accessibilityAddTraits(.isHeader)
                        favoriteButton
                        if let summary = detail?.description ?? anime.description, !summary.isEmpty {
                            Text(summary).foregroundStyle(.secondary).lineLimit(8)
                        }
                    }
                }

                Text("Episodes").font(.title2).accessibilityAddTraits(.isHeader)

                if loading {
                    ProgressView("Loading episodes…")
                } else if let errorMessage {
                    Text(errorMessage).foregroundStyle(.secondary)
                    Button("Retry") { revision += 1 }
                } else if episodes.isEmpty {
                    Text("This source returned no episodes.").foregroundStyle(.secondary)
                } else {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(episodes) { episode in
                            NavigationLink {
                                EpisodeView(backend: backend, source: source, episode: episode)
                            } label: {
                                Text(episode.name).frame(maxWidth: 1000, alignment: .leading)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(52)
        }
        .task(id: revision) { await load() }
    }

    private var favoriteButton: some View {
        let saved = library.contains(favoriteKey)
        return VStack(alignment: .leading, spacing: 12) {
            Button(saved ? "Remove Favorite" : "Add to Favorites", systemImage: saved ? "heart.fill" : "heart") {
                favoriteError = nil
                let entry = Anime(url: anime.url, title: detail?.title ?? anime.title,
                                  description: nil, thumbnailURL: detail?.thumbnailURL ?? anime.thumbnailURL)
                Task {
                    do { try await library.toggle(entry, source: source) }
                    catch { favoriteError = error.localizedDescription }
                }
            }
            .disabled(!library.hasLoaded || library.pending.contains(favoriteKey))

            if let error = favoriteError ?? library.loadError {
                Text(error).foregroundStyle(.secondary)
                if !library.hasLoaded {
                    Button("Retry Favorites") { Task { await library.reload() } }
                        .disabled(library.isLoading)
                }
            }
        }
    }

    private func load() async {
        loading = true
        errorMessage = nil
        async let fetchedDetail = try? backend.details(for: anime, source: source)

        do {
            let result = try await backend.episodes(for: anime, source: source)
            try Task.checkCancellation()
            var ids = Set<String>()
            episodes = result.filter { ids.insert($0.id).inserted }
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
        loading = false
        let fetched = await fetchedDetail
        if !Task.isCancelled { detail = fetched }
    }
}

private struct EpisodeView: View {
    let backend: Miwayomi
    let source: AnimeSource
    let episode: Episode
    @State private var streams: [Stream] = []
    @State private var playback: Playback?
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var revision = 0
    @State private var startedPlayback = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(episode.name).font(.title).accessibilityAddTraits(.isHeader)
                if let summary = episode.summary, !summary.isEmpty {
                    Text(summary).foregroundStyle(.secondary)
                }

                if loading {
                    ProgressView("Resolving streams…")
                } else if let errorMessage {
                    Text(errorMessage).foregroundStyle(.secondary)
                    Button("Retry") { revision += 1 }
                } else if streams.isEmpty {
                    Text("This source returned no compatible video streams for the episode.")
                        .foregroundStyle(.secondary)
                    Button("Retry") { revision += 1 }
                } else {
                    ForEach(streams, id: \.self) { stream in
                        Button {
                            playback = backend.playback(for: stream, episode: episode, source: source)
                        } label: {
                            let title = stream.videoTitle.isEmpty ? "Play episode" : stream.videoTitle
                            Label(title, systemImage: "play.fill")
                                .frame(maxWidth: 1000, alignment: .leading)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(52)
        }
        .task(id: revision) { await load() }
        .fullScreenCover(item: $playback) { video in
            PlaybackView(video: video)
        }
    }

    private func load() async {
        loading = true
        errorMessage = nil
        do {
            let result = try await backend.streams(for: episode, source: source)
            try Task.checkCancellation()
            streams = Stream.highestQualityFirst(result)
            if !startedPlayback, let best = streams.first {
                startedPlayback = true
                playback = backend.playback(for: best, episode: episode, source: source)
            }
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
        loading = false
    }
}

struct AnimeCard: View {
    let title: String
    let poster: URL?
    var sourceName: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PosterView(url: poster)
            Text(title)
                .font(.callout.weight(.semibold))
                .lineLimit(2, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let sourceName {
                Text(sourceName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

private struct PosterView: View {
    let url: URL?

    var body: some View {
        Color.white.opacity(0.07)
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        GeometryReader { geometry in
                            image.resizable().scaledToFill()
                                .frame(width: geometry.size.width, height: geometry.size.height)
                                .clipped()
                        }
                    } else {
                        Image(systemName: "film").font(.title).foregroundStyle(.secondary)
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 18))
            .accessibilityHidden(true)
    }
}
