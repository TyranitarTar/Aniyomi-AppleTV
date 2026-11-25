import SwiftUI

@main
struct AnimeTVApp: App {
    var body: some Scene {
        WindowGroup {
            HomeView()
                .preferredColorScheme(.dark)
                .tint(.mint)
        }
    }
}

struct HomeView: View {
    @AppStorage("backendAddress") private var address = ""
    @State private var sources: [AnimeSource] = []
    @State private var sourceError: String?
    @State private var loading = false
    @State private var refresh = 0
    @State private var showingSettings = false
    @State private var playback: Playback?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 44) {
                    VStack(alignment: .leading, spacing: 22) {
                        Text("Anime TV")
                            .font(.system(size: 72, weight: .bold))
                            .accessibilityAddTraits(.isHeader)

                        HStack(spacing: 24) {
                            Button {
                                playback = .demo
                            } label: {
                                Label("Play HLS Demo", systemImage: "play.fill")
                            }
                            .buttonStyle(.borderedProminent)

                            Button {
                                showingSettings = true
                            } label: {
                                Label("Backend Settings", systemImage: "gearshape")
                            }
                        }
                    }

                    if !address.isEmpty {
                        sourceSection
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 72)
                .padding(.vertical, 42)
            }
            .background {
                LinearGradient(colors: [Color(red: 0.10, green: 0.20, blue: 0.23), .black],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .ignoresSafeArea()
            }
        }
        .task(id: SourceRequest(address: address, refresh: refresh)) {
            await loadSources()
        }
        .sheet(isPresented: $showingSettings) {
            BackendSettingsView(address: address) { value in
                address = value
                refresh += 1
            }
        }
        .fullScreenCover(item: $playback) { video in
            PlaybackView(video: video)
        }
    }

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 32) {
                Text("Anime Sources").font(.title2).accessibilityAddTraits(.isHeader)
                Button("Refresh", systemImage: "arrow.clockwise") { refresh += 1 }
                    .disabled(loading)
            }

            if loading {
                ProgressView("Connecting to Miwayomi…")
            } else if let sourceError {
                Text(sourceError).foregroundStyle(.secondary)
            } else if sources.isEmpty {
                Text("Install an anime extension in Miwayomi’s web interface, then refresh here.")
                    .foregroundStyle(.secondary)
            } else if let backend = try? Miwayomi(address: address) {
                ForEach(sources) { source in
                    NavigationLink {
                        CatalogueView(backend: backend, source: source)
                    } label: {
                        HStack {
                            Text(source.name)
                            Spacer()
                            Text(source.lang.uppercased()).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: 900)
                    }
                }
            }
        }
        .focusSection()
    }

    private func loadSources() async {
        sources = []
        sourceError = nil
        loading = !address.isEmpty
        guard !address.isEmpty else { return }

        do {
            let loaded = try await Miwayomi(address: address).sources()
            try Task.checkCancellation()
            sources = loaded
        } catch {
            guard !Task.isCancelled else { return }
            sourceError = error.localizedDescription
        }
        loading = false
    }

    private struct SourceRequest: Equatable {
        let address: String
        let refresh: Int
    }
}

private struct BackendSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State var address: String
    let save: (String) -> Void
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Backend Settings").font(.title)
            Text("Use the address of Miwayomi on your network.").foregroundStyle(.secondary)
            TextField("http://192.168.1.10:4567", text: $address)
                .accessibilityLabel("Miwayomi URL")
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.secondary)
            }
            HStack(spacing: 24) {
                Button("Save", action: saveAddress).buttonStyle(.borderedProminent)
                Button("Cancel") { dismiss() }
            }
        }
        .padding(72)
        .frame(maxWidth: 1100)
    }

    private func saveAddress() {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if !value.isEmpty { _ = try Miwayomi(address: value) }
            save(value)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
