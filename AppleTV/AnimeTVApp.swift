import SwiftUI

@main
struct MizuyomiApp: App {
    var body: some Scene {
        WindowGroup {
            HomeView()
                .preferredColorScheme(.dark)
                .tint(Color(red: 0.39, green: 0.80, blue: 1))
        }
    }
}

private struct HomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var library = LibraryStore()
    @StateObject private var catalogue = CatalogueStore()
    @AppStorage("disabledProviders") private var disabledProviders = ""
    @State private var section = Section.home
    @State private var settings = false

    private var sources: [AnimeProvider] {
        let disabled = Set(disabledProviders.split(separator: ",").map(String.init))
        return AnimeProvider.allCases.filter { !disabled.contains($0.rawValue) }
    }

    var body: some View {
        TabView(selection: $section) {
            NavigationStack {
                HomeScreen(sources: sources, browse: { section = .browse }, search: { section = .search }) {
                    settings = true
                }
            }
            .tabItem { Label("Home", systemImage: "house") }.tag(Section.home)

            NavigationStack {
                BrowseScreen(sources: sources)
            }
            .tabItem { Label("Browse", systemImage: "rectangle.grid.2x2") }.tag(Section.browse)

            NavigationStack {
                SearchScreen(sources: sources)
            }
            .tabItem { Label("Search", systemImage: "magnifyingglass") }.tag(Section.search)

            NavigationStack {
                LibraryScreen(browse: { section = .browse })
            }
            .tabItem { Label("Library", systemImage: "heart") }.tag(Section.library)
        }
        .environmentObject(library)
        .environmentObject(catalogue)
        .alert("The favorites library is full.", isPresented: $library.favoriteError) {
            Button("OK", role: .cancel) {}
        }
        .task(id: sources) { await catalogue.refresh(sources) }
        .task(id: sources) { await library.refreshUpcoming(sources) }
        .onChange(of: section) { _, tab in
            if tab == .home || tab == .library { Task { await library.refreshUpcoming(sources) } }
            if tab == .home || tab == .browse { Task { await catalogue.refresh(sources) } }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await library.refreshUpcoming(sources) } }
            if phase == .active { Task { await catalogue.refresh(sources) } }
        }
        .sheet(isPresented: $settings) {
            SettingsScreen(disabledProviders: $disabledProviders)
        }
    }

    private enum Section: Hashable { case home, browse, search, library }
}

private struct HomeScreen: View {
    let sources: [AnimeProvider]
    let browse: () -> Void
    let search: () -> Void
    let settings: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var catalogue: CatalogueStore
    @State private var playback: EpisodeLaunch?
    @State private var details: Series?

    private var featured: Series? {
        library.continueWatching.first?.series
            ?? library.favorites.first
            ?? sources.lazy.compactMap { catalogue.shelves[$0]?.titles.first }.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                hero
                if !library.continueWatching.isEmpty {
                    ContinueShelf(details: $details) { playback = EpisodeLaunch(saved: $0) }
                }
                if !library.favorites.isEmpty {
                    SeriesShelf(title: "Favorites", shows: library.favorites)
                } else {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("Favorites").font(.title2.bold())
                        Text("Save a series to see it here.").foregroundStyle(.secondary)
                        HStack(spacing: 24) {
                            Button("Browse", action: browse)
                            Button("Search", action: search)
                        }
                    }
                    .focusSection()
                }
                ForEach(sources) { provider in
                    SourceShelf(provider: provider)
                }
            }
            .padding(.horizontal, 72)
            .padding(.bottom, 56)
        }
        .background { TVBackdrop() }
        .navigationDestination(item: $details) { SeriesScreen(series: $0) }
        .fullScreenCover(item: $playback) { launch in
            EpisodePlayer(launch: launch) { playback = nil }
        }
    }

    private var hero: some View {
        let resume = library.continueWatching.first
        return ZStack(alignment: .leading) {
            if let featured {
                Artwork(url: featured.backdrop ?? featured.poster, tint: featured.provider, fallback: featured.poster)
                    .overlay {
                        LinearGradient(stops: [.init(color: Color(red: 0.025, green: 0.055, blue: 0.12), location: 0),
                                               .init(color: .black.opacity(0.82), location: 0.35),
                                               .init(color: .black.opacity(0.12), location: 1)],
                                       startPoint: .leading, endPoint: .trailing)
                    }
            } else {
                LinearGradient(colors: [Color(red: 0.025, green: 0.06, blue: 0.15),
                                        Color(red: 0.07, green: 0.22, blue: 0.44)],
                               startPoint: .leading, endPoint: .trailing)
                    .overlay(alignment: .trailing) {
                        Image("FoxMark").resizable().scaledToFit()
                            .frame(width: 440, height: 300).padding(.trailing, 80)
                            .accessibilityHidden(true)
                    }
            }

            VStack(alignment: .leading, spacing: 18) {
                Text(featured?.title ?? "Find your next series").font(.largeTitle.bold()).lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                if let resume {
                    Text("\(resume.episode.title) · \(resume.series.provider.name)")
                        .font(.title3).foregroundStyle(.secondary)
                } else if let featured {
                    Text(featured.provider.name).font(.title3).foregroundStyle(.secondary)
                }
                HStack(spacing: 24) {
                    if let resume {
                        Button(resume.isUpNext ? "Play Next Episode" : "Resume Playing", systemImage: "play.fill") {
                            playback = EpisodeLaunch(saved: resume)
                        }
                        .buttonStyle(.borderedProminent)
                        .contextMenu {
                            ResumeActions(entry: resume) { details = resume.series }
                        }
                    }
                    if let featured {
                        NavigationLink {
                            SeriesScreen(series: featured)
                        } label: {
                            Text("Series Details")
                        }
                    } else {
                        Button("Browse Sources", systemImage: "square.grid.2x2", action: browse)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(52)
            .frame(maxWidth: 950, alignment: .leading)
        }
        .frame(height: 366)
        .clipShape(.rect(cornerRadius: 28))
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 18) {
                Text("Mizuyomi").font(.headline.bold()).shadow(radius: 4)
                Button(action: settings) { Image(systemName: "gearshape").accessibilityLabel("Settings") }
            }
            .padding(26)
        }
        .focusSection()
    }
}

private struct SettingsScreen: View {
    @Binding var disabledProviders: String
    @AppStorage("frenchEdition") private var frenchEdition = LanguageVersion.vostfr.rawValue
    @AppStorage("autoplayNextEpisode") private var autoplay = false
    @AppStorage("subtitleLanguage") private var subtitleLanguage = "device"
    @AppStorage("showSubtitlesAutomatically") private var automaticSubtitles = true
    @AppStorage("captionEdge") private var captionEdge = CaptionEdge.bottom
    @AppStorage(SubtitleTranslationPreference.urlKey) private var translationAddress = SubtitleTranslationPreference.defaultURL
    @AppStorage(SubtitleTranslationPreference.presetKey) private var translationPreset = SubtitleTranslationPreset.balanced
    @AppStorage(SubtitleTranslationPreference.automaticKey) private var translateAutomatically = false
    @AppStorage(SubtitleTranslationPreference.englishFallbackKey) private var showEnglishWhileWaiting = true
    @Environment(\.dismiss) private var dismiss
    @State private var demo = false
    @State private var translationStatus: String?
    @State private var checkingTranslation = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Text("Settings").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text("Sources").font(.title2.bold())
                ForEach(AnimeProvider.allCases) { provider in
                    Toggle(provider.name, isOn: sourceBinding(provider))
                }
                Picker("Preferred French edition", selection: $frenchEdition) {
                    Text("VOSTFR").tag(LanguageVersion.vostfr.rawValue)
                    Text("VF").tag(LanguageVersion.vf.rawValue)
                }
                Text("Playback").font(.title2.bold())
                Toggle("Automatically play the next episode", isOn: $autoplay)
                Text("Speeds above 2× are experimental. Some streams stop at 2× or lose audio at higher speeds.")
                    .font(.callout).foregroundStyle(.secondary)
                Text("Subtitles").font(.title2.bold())
                Toggle("Show subtitles automatically", isOn: $automaticSubtitles)
                Picker("Subtitle position", selection: $captionEdge) {
                    ForEach(CaptionEdge.allCases, id: \.self) { edge in
                        Text(edge.title).tag(edge)
                    }
                }
                Picker("Preferred subtitle language", selection: $subtitleLanguage) {
                    Text("Device Language").tag("device")
                    Text("English").tag("en")
                    Text("French").tag("fr")
                }
                Text("Danish Translation").font(.title2.bold())
                TextField("Translation server URL", text: $translationAddress)
                    .accessibilityLabel("Translation server URL")
                    .onChange(of: translationAddress) { _, _ in translationStatus = nil }
                HStack(spacing: 24) {
                    Button("Check Translator", action: checkTranslator)
                        .disabled(checkingTranslation)
                    if let translationStatus {
                        Text(translationStatus).foregroundStyle(.secondary)
                    }
                }
                Picker("Default translation preset", selection: $translationPreset) {
                    ForEach(SubtitleTranslationPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                Toggle("Automatically translate English subtitles to Danish", isOn: $translateAutomatically)
                Toggle("Show English while translation catches up", isOn: $showEnglishWhileWaiting)
                HStack(spacing: 24) {
                    Button("Play HLS Demo", systemImage: "play.fill") { demo = true }
                    Button("Done") { dismiss() }
                }
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text("Mizuyomi \(version)").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 900, alignment: .leading)
            .padding(64)
        }
        .background { TVBackdrop() }
        .fullScreenCover(isPresented: $demo) {
            PlaybackView(videos: [.demo], close: { demo = false })
        }
    }

    private func checkTranslator() {
        guard let service = SubtitleTranslationService(address: translationAddress) else {
            translationStatus = "Enter a valid server URL."
            return
        }
        let address = translationAddress
        translationStatus = "Checking…"
        checkingTranslation = true
        Task {
            let ready = await service.isReady()
            checkingTranslation = false
            if address == translationAddress {
                translationStatus = ready ? "Local Hy-MT3 translator ready." : "Translator unavailable."
            }
        }
    }

    private func sourceBinding(_ source: AnimeProvider) -> Binding<Bool> {
        Binding {
            !disabledProviders.split(separator: ",").contains(Substring(source.rawValue))
        } set: { enabled in
            var disabled = Set(disabledProviders.split(separator: ",").map(String.init))
            if enabled { disabled.remove(source.rawValue) } else { disabled.insert(source.rawValue) }
            disabledProviders = disabled.sorted().joined(separator: ",")
        }
    }
}

struct TVBackdrop: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.05, green: 0.10, blue: 0.21), Color(red: 0.015, green: 0.025, blue: 0.06)],
                       startPoint: .topTrailing, endPoint: .bottomLeading)
            .ignoresSafeArea()
    }
}
