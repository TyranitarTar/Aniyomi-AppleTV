import SwiftUI

struct CatalogueShelf: Sendable {
    var titles: [Series] = []
    var error: String?
    var loading = false
}

@MainActor
final class CatalogueStore: ObservableObject {
    @Published private(set) var shelves: [AnimeProvider: CatalogueShelf] = [:]
    private var requests: [AnimeProvider: UUID] = [:]

    func refresh(_ providers: [AnimeProvider]) async {
        await withTaskGroup(of: Void.self) { group in
            for provider in providers {
                group.addTask { await self.refresh(provider) }
            }
        }
    }

    func refresh(_ provider: AnimeProvider) async {
        if shelves[provider]?.loading == true { return }
        let request = UUID()
        requests[provider] = request
        shelves[provider] = CatalogueShelf(titles: shelves[provider]?.titles ?? [], loading: true)
        defer {
            if requests[provider] == request { shelves[provider]?.loading = false }
        }
        do {
            let page = try await NativeCatalogue(provider: provider).listing()
            try Task.checkCancellation()
            guard requests[provider] == request else { return }
            shelves[provider] = CatalogueShelf(titles: Array(page.series.prefix(12)))
        } catch {
            guard !Task.isCancelled, requests[provider] == request else { return }
            shelves[provider]?.error = error.localizedDescription
        }
    }
}

struct BrowseScreen: View {
    let sources: [AnimeProvider]
    @EnvironmentObject private var catalogue: CatalogueStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                Text("Browse").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                if sources.isEmpty {
                    Text("Enable a source in Settings to browse its catalogue.").foregroundStyle(.secondary)
                }
                ForEach(sources) { provider in
                    SourceShelf(provider: provider)
                }
            }
            .padding(64)
        }
        .background { TVBackdrop() }
    }
}

struct SourceShelf: View {
    let provider: AnimeProvider
    @AppStorage("disabledProviders") private var disabledProviders = ""
    @EnvironmentObject private var catalogue: CatalogueStore

    var body: some View {
        let shelf = catalogue.shelves[provider] ?? CatalogueShelf(loading: true)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 24) {
                Text("Latest on \(provider.name)").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(provider.language).font(.caption).foregroundStyle(.secondary)
                Spacer()
                NavigationLink("See All") { ProviderGrid(provider: provider) }
                    .accessibilityLabel("See All on \(provider.name)")
            }
            if !shelf.titles.isEmpty {
                PosterRow(shows: shelf.titles)
            }
            if shelf.loading && shelf.titles.isEmpty {
                ProgressView("Loading \(provider.name)…")
            } else if let error = shelf.error {
                HStack(spacing: 24) {
                    Text(error).font(.callout).foregroundStyle(.secondary)
                    Button("Retry") { Task { await catalogue.refresh(provider) } }
                    if provider == .animePahe, !disabledProviders.split(separator: ",").contains("animePaheNG") {
                        NavigationLink("Browse AnimePahe.ng") { ProviderGrid(provider: .animePaheNG) }
                    }
                }
            } else if shelf.titles.isEmpty {
                Text("No titles available.").foregroundStyle(.secondary)
            }
        }
        .focusSection()
    }
}

struct SearchScreen: View {
    let sources: [AnimeProvider]
    var initialTitle: String = ""
    @State private var entered = ""
    @State private var request = Request()
    @State private var results: [AnimeProvider: CatalogueShelf] = [:]
    @State private var filter: AnimeProvider?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Text("Search").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                HStack(spacing: 24) {
                    TextField("Anime title", text: $entered).onSubmit { search() }
                    Button("Search", systemImage: "magnifyingglass", action: search)
                        .disabled(entered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if sources.isEmpty {
                    Text("Enable a source in Settings to search.").foregroundStyle(.secondary)
                } else if !request.query.isEmpty {
                    Picker("Source", selection: $filter) {
                        Text("All Sources").tag(Optional<AnimeProvider>.none)
                        ForEach(sources) { provider in Text(provider.name).tag(Optional(provider)) }
                    }
                    ForEach(sources.filter { filter == nil || filter == $0 }) { provider in
                        let shelf = results[provider] ?? CatalogueShelf(loading: true)
                        VStack(alignment: .leading, spacing: 12) {
                            Text(provider.name).font(.title2.bold())
                            if shelf.loading {
                                ProgressView()
                            } else if let error = shelf.error {
                                HStack(spacing: 20) {
                                    Text(error).foregroundStyle(.secondary)
                                    Button("Retry") { Task { await refresh(provider, request: request) } }
                                }
                            } else if shelf.titles.isEmpty {
                                Text("No matching titles.").foregroundStyle(.secondary)
                            } else {
                                PosterRow(shows: shelf.titles)
                            }
                        }
                        .focusSection()
                    }
                }
            }
            .padding(64)
        }
        .background { TVBackdrop() }
        .onAppear {
            if !initialTitle.isEmpty, request.query.isEmpty {
                entered = initialTitle
                search()
            }
        }
        .onChange(of: sources) { _, available in
            if let filter, !available.contains(filter) { self.filter = nil }
            if !request.query.isEmpty { search() }
        }
        .task(id: request) {
            let current = request
            guard !current.query.isEmpty else { return }
            await withTaskGroup(of: SearchResult.self) { group in
                for provider in sources {
                    group.addTask { await Self.fetch(provider, query: current.query) }
                }
                for await result in group {
                    guard !Task.isCancelled, request == current else { return }
                    results[result.provider] = result.shelf
                }
            }
        }
    }

    private func search() {
        let query = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        results = [:]
        request = Request(query: query)
    }

    private func refresh(_ provider: AnimeProvider, request current: Request) async {
        results[provider] = CatalogueShelf(loading: true)
        let result = await Self.fetch(provider, query: current.query)
        guard !Task.isCancelled, request == current else { return }
        results[provider] = result.shelf
    }

    private nonisolated static func fetch(_ provider: AnimeProvider, query: String) async -> SearchResult {
        let shelf: CatalogueShelf
        do {
            let result = try await NativeCatalogue(provider: provider).listing(query: query)
            shelf = CatalogueShelf(titles: result.series)
        } catch {
            shelf = CatalogueShelf(error: error.localizedDescription)
        }
        return SearchResult(provider: provider, shelf: shelf)
    }

    private struct Request: Equatable {
        var query = ""
        let id = UUID()
    }

    private struct SearchResult: Sendable {
        let provider: AnimeProvider
        let shelf: CatalogueShelf
    }
}

private struct OtherSourcesButton: View {
    let series: Series
    @AppStorage("disabledProviders") private var disabledProviders = ""
    @State private var searching = false

    var body: some View {
        let disabled = Set(disabledProviders.split(separator: ",").map(String.init))
        let others = AnimeProvider.allCases.filter { $0 != series.provider && !disabled.contains($0.rawValue) }
        if !others.isEmpty {
            Button("Find on Other Sources", systemImage: "magnifyingglass") { searching = true }
                .fullScreenCover(isPresented: $searching) {
                    NavigationStack {
                        SearchScreen(sources: others, initialTitle: series.title)
                            .onExitCommand { searching = false }
                    }
                }
        }
    }
}

private struct ProviderGrid: View {
    let provider: AnimeProvider
    @State private var shows: [Series] = []
    @State private var page = 1
    @State private var hasMore = true
    @State private var loading = true
    @State private var error: String?
    @State private var revision = 0
    @State private var sort = CatalogueSort.latest

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                HStack(spacing: 30) {
                    Text(provider.name).font(.largeTitle.bold())
                    Spacer()
                    if provider.catalogueSorts.count > 1 {
                        Picker("Sort", selection: $sort) {
                            ForEach(provider.catalogueSorts, id: \.self) { option in
                                Text(option.label).tag(option)
                            }
                        }
                    } else {
                        Text(sort.label).foregroundStyle(.secondary)
                    }
                }
                SeriesGrid(shows: shows)
                if loading {
                    ProgressView("Loading…")
                } else if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("Retry") { revision += 1 }
                } else if hasMore {
                    Button("Load More") {
                        page += 1
                        revision += 1
                    }
                } else if shows.isEmpty {
                    Text("No titles available.").foregroundStyle(.secondary)
                }
            }
            .padding(64)
        }
        .background { TVBackdrop() }
        .onChange(of: sort) {
            shows = []
            page = 1
            hasMore = true
            revision += 1
        }
        .task(id: revision) { await load() }
    }

    private func load() async {
        let requestedSort = sort
        loading = true
        error = nil
        do {
            let results = try await NativeCatalogue(provider: provider).listing(page: page, order: requestedSort)
            try Task.checkCancellation()
            guard sort == requestedSort else { return }
            if page == 1 { shows = [] }
            var ids = Set(shows.map(\.id))
            shows += results.series.filter { ids.insert($0.id).inserted }
            hasMore = results.hasMore
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }
}

struct SeriesScreen: View {
    let series: Series
    @EnvironmentObject private var library: LibraryStore
    @AppStorage("frenchEdition") private var frenchEdition = LanguageVersion.vostfr.rawValue
    @State private var details: SeriesDetails?
    @State private var edition: Edition?
    @State private var episodes: [SeriesEpisode] = []
    @State private var detailError: String?
    @State private var episodeError: String?
    @State private var detailRevision = 0
    @State private var episodeRevision = 0
    @State private var loadingEpisodes = false
    @State private var launch: EpisodeLaunch?
    @State private var lastEpisodeID: String?
    @State private var expanded = false
    @FocusState private var episodeFocus: String?

    private var shown: Series { details?.series ?? series }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack(alignment: .top, spacing: 44) {
                    Artwork(url: shown.poster, tint: series.provider)
                        .frame(width: 218, height: 314)
                        .clipShape(.rect(cornerRadius: 16))
                    VStack(alignment: .leading, spacing: 16) {
                        Text(shown.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                        Text(series.provider.name).foregroundStyle(.secondary)
                        FavoriteAction(series: shown)
                        if let entry = library.resumableEpisode(for: shown), entry.hiddenFromContinueWatching == true {
                            ContinueWatchingAction(entry: entry)
                        }
                        if let summary = shown.synopsis {
                            Text(summary).foregroundStyle(.secondary).lineLimit(expanded ? nil : 4)
                                .fixedSize(horizontal: false, vertical: true)
                            if summary.count > 180 {
                                Button(expanded ? "Show Less" : "Full Description") { expanded.toggle() }
                            }
                        }
                    }
                }
                if let details, details.editions.count > 1 {
                    Picker("Season and Edition", selection: $edition) {
                        ForEach(details.editions) { option in
                            Text("\(option.name) · \(option.language.label)").tag(Optional(option))
                        }
                    }
                    .onChange(of: edition) { _, selected in
                        if let selected { library.rememberEdition(selected, for: series) }
                    }
                }
                Text("Episodes").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                episodeList
            }
            .padding(64)
        }
        .background { TVBackdrop() }
        .task(id: detailRevision) { if details == nil { await loadDetails() } }
        .task(id: EpisodeRequest(edition: edition, revision: episodeRevision)) { await loadEpisodes(edition) }
        .fullScreenCover(item: $launch, onDismiss: { episodeFocus = lastEpisodeID }) { selected in
            EpisodePlayer(launch: selected) { launch = nil }
        }
    }

    @ViewBuilder private var episodeList: some View {
        if let detailError {
            Text(detailError).foregroundStyle(.secondary)
            Button("Retry") { detailRevision += 1 }
            OtherSourcesButton(series: shown)
        } else if details == nil || loadingEpisodes {
            ProgressView("Loading episodes…")
        } else if let episodeError {
            Text(episodeError).foregroundStyle(.secondary)
            Button("Retry") { episodeRevision += 1 }
            OtherSourcesButton(series: shown)
        } else if episodes.isEmpty {
            Text("No episodes are available.").foregroundStyle(.secondary)
            OtherSourcesButton(series: shown)
        } else {
            LazyVStack(alignment: .leading, spacing: 12) {
                // Keep the playback queue chronological even when browsing newest first.
                ForEach(episodes.reversed()) { episode in
                    let state = library.progress(series, episode)
                    HStack(spacing: 18) {
                        Button {
                            lastEpisodeID = episode.id
                            launch = EpisodeLaunch(series: shown, episode: episode, queue: episodes)
                        } label: {
                            HStack {
                                Text(episode.title)
                                Spacer()
                                if state?.watched == true {
                                    Label("Watched", systemImage: "checkmark.circle.fill")
                                } else if let fraction = state?.fraction {
                                    ProgressView(value: fraction).frame(width: 125)
                                }
                            }
                            .frame(maxWidth: 1050)
                        }
                        .focused($episodeFocus, equals: episode.id)
                        .contextMenu { watchAction(episode, state: state) }
                        Menu {
                            watchAction(episode, state: state)
                        } label: {
                            Image(systemName: "ellipsis").accessibilityLabel("Options for \(episode.title)")
                        }
                    }
                }
            }
            .focusSection()
        }
    }

    @ViewBuilder private func watchAction(_ episode: SeriesEpisode, state: SavedEpisode?) -> some View {
        Button(state?.watched == true ? "Mark Unwatched" : "Mark Watched",
               systemImage: state?.watched == true ? "arrow.uturn.backward" : "checkmark.circle") {
            let finished = state?.watched != true
            library.record(shown, episode, seconds: finished ? (state?.seconds ?? 0) : 0,
                           duration: state?.duration, watched: finished, queue: episodes)
        }
        if let state, library.resumableEpisode(for: shown)?.id == state.id {
            ContinueWatchingAction(entry: state)
        }
    }

    private func loadDetails() async {
        detailError = nil
        do {
            let result = try await NativeCatalogue(provider: series.provider).details(series)
            try Task.checkCancellation()
            details = result
            let remembered = library.edition(for: series)
            edition = result.editions.first { $0.id == remembered }
                ?? result.editions.first { $0.language.rawValue == frenchEdition }
                ?? result.editions.first
        } catch {
            guard !Task.isCancelled else { return }
            detailError = error.localizedDescription
        }
    }

    private func loadEpisodes(_ selected: Edition?) async {
        guard let selected else { return }
        if episodes.first?.edition == selected, episodeError == nil { return }
        loadingEpisodes = true
        episodeError = nil
        episodes = []
        do {
            let result = try await NativeCatalogue(provider: series.provider).episodes(in: selected)
            try Task.checkCancellation()
            guard edition == selected else { return }
            var ids = Set<String>()
            episodes = result.filter { ids.insert($0.id).inserted }
            library.updateQueue(episodes, for: shown)
        } catch {
            guard !Task.isCancelled, edition == selected else { return }
            episodeError = error.localizedDescription
        }
        loadingEpisodes = false
    }

    private struct EpisodeRequest: Equatable {
        let edition: Edition?
        let revision: Int
    }
}

struct EpisodeLaunch: Identifiable {
    let id = UUID()
    let series: Series
    let episode: SeriesEpisode
    var queue: [SeriesEpisode] = []

    init(series: Series, episode: SeriesEpisode, queue: [SeriesEpisode] = []) {
        self.series = series
        self.episode = episode
        self.queue = queue
    }

    init(saved: SavedEpisode) { self.init(series: saved.series, episode: saved.episode) }
}

struct EpisodePlayer: View {
    let launch: EpisodeLaunch
    let close: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @AppStorage("autoplayNextEpisode") private var autoplay = false
    @State private var current: SeriesEpisode?
    @State private var queue: [SeriesEpisode] = []
    @State private var videos: [Playback] = []
    @State private var relay: MediaRelay?
    @State private var error: String?
    @State private var end = false
    @State private var revision = 0
    @State private var resumeAt: Double = 0

    private var episode: SeriesEpisode { current ?? launch.episode }
    private var next: SeriesEpisode? {
        guard let index = queue.firstIndex(where: { $0.id == episode.id }), index + 1 < queue.count else { return nil }
        return queue[index + 1]
    }

    var body: some View {
        ZStack {
            if videos.isEmpty || end {
                VStack(spacing: 26) {
                    Text(episode.title).font(.title.bold())
                    if let error {
                        Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("Retry") { revision += 1 }
                        OtherSourcesButton(series: launch.series)
                    } else if end {
                        Text("Episode finished").foregroundStyle(.secondary)
                        if let next { Button("Play Next Episode") { advance(to: next) }.buttonStyle(.borderedProminent) }
                    } else {
                        ProgressView("Resolving streams…")
                    }
                    Button("Close", action: close)
                }
                .padding(56)
                .frame(maxWidth: 980)
                .onExitCommand(perform: close)
            } else {
                let playing = episode
                PlaybackView(videos: videos, close: close, startAt: resumeAt,
                             progress: { seconds, duration, finished in
                    library.record(launch.series, playing, seconds: seconds, duration: duration,
                                   watched: finished ? true : nil, queue: queue)
                }, ended: {
                    if autoplay, let next { advance(to: next) } else { end = true }
                })
                .id(playing.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .task(id: revision) { await load() }
        .task {
            if launch.queue.isEmpty {
                queue = (try? await NativeCatalogue(provider: launch.series.provider).episodes(in: launch.episode.edition)) ?? []
            } else {
                queue = launch.queue
            }
        }
    }

    private func advance(to next: SeriesEpisode) {
        videos = []
        current = next
        end = false
        revision += 1
    }

    private func load() async {
        error = nil
        let requested = episode
        do {
            let result = try await NativeCatalogue(provider: launch.series.provider).playback(for: requested)
            try Task.checkCancellation()
            guard episode.id == requested.id else { return }
            let saved = library.progress(launch.series, requested)
            resumeAt = saved?.watched == true ? 0 : saved?.seconds ?? 0
            if result.contains(where: { !$0.requestHeaders.isEmpty }) {
                let session = try MediaRelay()
                try await session.start()
                let local = await session.prepare(result)
                try Task.checkCancellation()
                guard episode.id == requested.id else { return }
                relay = session
                videos = local
            } else {
                relay = nil
                videos = result
            }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

struct SeriesShelf: View {
    let title: String
    let shows: [Series]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            PosterRow(shows: shows)
        }
        .focusSection()
    }
}

struct PosterRow: View {
    let shows: [Series]

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 30) {
                ForEach(shows) { show in
                    SeriesLink(series: show, posterWidth: 205).frame(width: 205)
                }
            }
            .padding(.vertical, 16)
        }
        .scrollClipDisabled()
    }
}

struct SeriesGrid: View {
    let shows: [Series]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 205), spacing: 34)], spacing: 36) {
            ForEach(shows) { show in SeriesLink(series: show) }
        }
    }
}

private struct SeriesLink: View {
    let series: Series
    @EnvironmentObject private var library: LibraryStore
    var posterWidth: CGFloat?

    var body: some View {
        NavigationLink {
            SeriesScreen(series: series)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Artwork(url: series.poster ?? series.backdrop, tint: series.provider, fallback: series.backdrop)
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .frame(width: posterWidth, height: posterWidth.map { $0 * 1.5 })
                    .clipShape(.rect(cornerRadius: 16))
                Text(series.title).font(.callout.bold()).lineLimit(2, reservesSpace: true)
                Text(series.provider.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.card)
        .contextMenu {
            FavoriteAction(series: series)
            if let entry = library.resumableEpisode(for: series) {
                ContinueWatchingAction(entry: entry)
            }
        }
    }
}

struct Artwork: View {
    let url: URL?
    let tint: AnimeProvider
    var fallback: URL?
    @State private var poster: UIImage?
    private static let cache: NSCache<NSURL, UIImage> = {
        let images = NSCache<NSURL, UIImage>()
        images.totalCostLimit = 48 * 1024 * 1024
        return images
    }()

    var body: some View {
        GeometryReader { frame in
            ZStack {
                LinearGradient(colors: [color.opacity(0.65), Color(red: 0.045, green: 0.065, blue: 0.13)],
                               startPoint: .topTrailing, endPoint: .bottomLeading)
                if let poster {
                    Image(uiImage: poster).resizable().scaledToFill()
                        .frame(width: frame.size.width, height: frame.size.height)
                        .clipped()
                } else {
                    Image(systemName: "film").font(.title).foregroundStyle(.white.opacity(0.35))
                }
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .task(id: [url, fallback]) {
            poster = nil
            for candidate in [url, fallback].compactMap({ $0 }) {
                if let cached = Self.cache.object(forKey: candidate as NSURL) {
                    poster = cached
                    return
                }
                var request = URLRequest(url: candidate, timeoutInterval: 12)
                if tint == .animeKai { request.setValue("https://animekaitv.to/", forHTTPHeaderField: "Referer") }
                guard let (data, response) = try? await URLSession.shared.data(for: request),
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let image = UIImage(data: data), !Task.isCancelled else { continue }
                Self.cache.setObject(image, forKey: candidate as NSURL,
                                     cost: Int(image.size.width * image.size.height * 4))
                poster = image
                return
            }
        }
    }

    private var color: Color {
        switch tint {
        case .animeKai: .blue
        case .animePahe, .animePaheNG: .indigo
        case .animeSama: .purple
        }
    }
}
