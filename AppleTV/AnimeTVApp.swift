import SwiftUI

@main
struct AnimeTVApp: App {
    var body: some Scene {
        WindowGroup {
            HomeView()
                .preferredColorScheme(.dark)
                .tint(.blue)
        }
    }
}

struct HomeView: View {
    @AppStorage("backendAddress") private var address = Miwayomi.defaultAddress
    @StateObject private var library = LibraryStore()
    @State private var sources: [AnimeSource] = []
    @State private var sourceError: String?
    @State private var loading = false
    @State private var sourceRequest: UUID?
    @State private var refresh = 0
    @State private var tab = Section.browse
    @State private var playback: Playback?

    private var backend: Miwayomi? {
        address.isEmpty ? nil : try? Miwayomi(address: address)
    }

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                LibraryView(sources: sources, backend: backend, openBrowse: { tab = .browse },
                            openSettings: { tab = .settings })
            }
            .tabItem { Label("Library", systemImage: "heart") }
            .tag(Section.library)

            NavigationStack { browse }
                .tabItem { Label("Browse", systemImage: "rectangle.grid.2x2") }
                .tag(Section.browse)

            NavigationStack {
                BackendSettingsView(savedAddress: address, connected: acceptConnection) {
                    playback = .demo
                }
            }
            .tabItem { Label("Settings", systemImage: "gearshape") }
            .tag(Section.settings)
        }
        .environmentObject(library)
        .task(id: refresh) {
            library.configure(backend)
            await loadSources()
            await library.reload()
        }
        .fullScreenCover(item: $playback) { video in
            PlaybackView(videos: [video]) { playback = nil }
        }
    }

    private var browse: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                HStack(spacing: 32) {
                    Text("Anime Sources").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    if !address.isEmpty {
                        Button("Refresh", systemImage: "arrow.clockwise") { refresh += 1 }
                            .disabled(loading)
                    }
                }

                if address.isEmpty {
                    Text("Connect to Miwayomi to browse your anime extensions.")
                        .foregroundStyle(.secondary)
                    Button("Connect Backend", systemImage: "network") { tab = .settings }
                        .buttonStyle(.borderedProminent)
                } else if loading {
                    ProgressView("Loading anime sources…")
                } else if let sourceError {
                    Text(sourceError).foregroundStyle(.secondary)
                    Button("Backend Settings", systemImage: "gearshape") { tab = .settings }
                } else if sources.isEmpty {
                    Text("Install an anime extension in Miwayomi’s web interface, then refresh.")
                        .foregroundStyle(.secondary)
                } else if let backend {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 30)], spacing: 30) {
                        ForEach(sources) { source in
                            NavigationLink {
                                CatalogueView(backend: backend, source: source)
                            } label: {
                                VStack(alignment: .leading, spacing: 15) {
                                    Image(systemName: "play.rectangle.fill")
                                        .foregroundStyle(.blue)
                                    Text(source.name).font(.title3.bold()).lineLimit(2, reservesSpace: true)
                                    Text(source.lang.uppercased()).font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(28)
                                .background(Color.white.opacity(0.08), in: .rect(cornerRadius: 18))
                            }
                            .buttonStyle(.card)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(56)
        }
        .background {
            LinearGradient(colors: [Color(red: 0.06, green: 0.12, blue: 0.24), .black],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
        }
    }

    private func acceptConnection(_ value: String, _ loaded: [AnimeSource]) {
        sourceRequest = nil
        address = value
        sources = loaded
        loading = false
        sourceError = nil
        library.configure(backend)
        Task { await library.reload() }
        tab = .browse
    }

    private func loadSources() async {
        let requestedAddress = address
        guard !requestedAddress.isEmpty else { return }
        let request = UUID()
        sourceRequest = request
        sourceError = nil
        loading = true
        defer {
            if sourceRequest == request { loading = false }
        }
        do {
            let loaded = try await Miwayomi(address: requestedAddress).sources()
            guard sourceRequest == request && !Task.isCancelled else { return }
            sources = loaded
        } catch {
            guard sourceRequest == request && !Task.isCancelled else { return }
            sourceError = BackendError.connectionMessage(error, address: requestedAddress)
        }
    }

    private enum Section: Hashable { case library, browse, settings }
}

private struct BackendSettingsView: View {
    let savedAddress: String
    let connected: (String, [AnimeSource]) -> Void
    let playDemo: () -> Void
    @State private var address = ""
    @State private var errorMessage: String?
    @State private var connectionTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 25) {
                Text("Backend Settings").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text("Enter the address of the PC running Miwayomi.").foregroundStyle(.secondary)
                TextField(Miwayomi.defaultAddress, text: $address)
                    .accessibilityLabel("Miwayomi URL")
                    .disabled(connectionTask != nil)
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.secondary)
                }
                if connectionTask != nil {
                    ProgressView("Checking the connection…")
                }
                HStack(spacing: 24) {
                    Button("Save & Connect", action: connect)
                        .buttonStyle(.borderedProminent)
                        .disabled(connectionTask != nil)
                    if !savedAddress.isEmpty {
                        Button("Remove Backend", role: .destructive) { connected("", []) }
                            .disabled(connectionTask != nil)
                    }
                }
                Button("Play HLS Demo", systemImage: "play.fill", action: playDemo)
            }
            .frame(maxWidth: 1150, alignment: .leading)
            .padding(56)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { address = savedAddress }
        .onDisappear {
            connectionTask?.cancel()
            connectionTask = nil
        }
    }

    private func connect() {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        errorMessage = nil
        guard !value.isEmpty else {
            errorMessage = BackendError.invalidAddress.localizedDescription
            return
        }

        connectionTask = Task {
            do {
                let sources = try await Miwayomi(address: value).sources()
                guard !Task.isCancelled else { return }
                connectionTask = nil
                connected(value, sources)
            } catch {
                guard !Task.isCancelled else { return }
                connectionTask = nil
                errorMessage = BackendError.connectionMessage(error, address: value)
            }
        }
    }
}
