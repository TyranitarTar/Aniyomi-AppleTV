import Foundation

struct AnimeSource: Decodable, Identifiable {
    let id: String
    let name: String
    let lang: String
    let pkg: String?
}

struct Anime: Decodable, Identifiable {
    let url: String
    let title: String
    let description: String?
    let thumbnailURL: String?

    var id: String { url }

    enum CodingKeys: String, CodingKey {
        case url, title, description
        case thumbnailURL = "thumbnail_url"
    }
}

struct Episode: Decodable, Identifiable {
    let url: String
    let name: String
    let summary: String?

    var id: String { url }
}

struct Stream: Decodable, Hashable {
    let videoUrl: String
    let videoTitle: String
    let resolution: Int?
    let preferred: Bool
    let headers: [String: String]?
}

struct AnimePage: Decodable {
    let animes: [Anime]
    let hasNextPage: Bool
}

struct Playback: Identifiable {
    let id = UUID()
    let title: String
    let url: URL

    static let demo = Playback(
        title: "Apple HLS Demo",
        url: URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_ts/master.m3u8")!
    )
}

struct Miwayomi {
    private let baseURL: URL

    init(address: String) throws {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.contains("://") ? trimmed : "http://\(trimmed)"

        guard var parts = URLComponents(string: candidate),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil else {
            throw BackendError.invalidAddress
        }

        while parts.path.hasSuffix("/") {
            parts.path.removeLast()
        }
        if !parts.path.hasSuffix("/api/v1") {
            parts.path += "/api/v1"
        }
        guard let url = parts.url else { throw BackendError.invalidAddress }
        baseURL = url
    }

    func sources() async throws -> [AnimeSource] {
        let result: SourceList = try await get(["sources"])
        return result.anime.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func catalogue(source: AnimeSource, query: String, page: Int) async throws -> AnimePage {
        var parameters = [URLQueryItem(name: "page", value: String(page))]
        if !query.isEmpty {
            parameters.append(URLQueryItem(name: "query", value: query))
        }
        return try await get(["anime", source.id, query.isEmpty ? "popular" : "search"], parameters)
    }

    func details(for anime: Anime, source: AnimeSource) async throws -> Anime {
        try await get(["anime", source.id, "details"], [URLQueryItem(name: "url", value: anime.url)])
    }

    func episodes(for anime: Anime, source: AnimeSource) async throws -> [Episode] {
        let result: EpisodeList = try await get(
            ["anime", source.id, "episodes"], [URLQueryItem(name: "url", value: anime.url)]
        )
        return result.episodes
    }

    func streams(for episode: Episode, source: AnimeSource) async throws -> [Stream] {
        let result: VideoList = try await get(
            ["anime", source.id, "videos"], [URLQueryItem(name: "url", value: episode.url)]
        )
        var seen = Set<Stream>()
        return result.videos.filter { stream in
            guard let url = URL(string: stream.videoUrl), let scheme = url.scheme?.lowercased(),
                  ["https", "http"].contains(scheme), url.host != nil,
                  !["mpd", "mkv", "webm"].contains(url.pathExtension.lowercased()) else { return false }
            return seen.insert(stream).inserted
        }
    }

    func playback(for stream: Stream, episode: Episode, source: AnimeSource) -> Playback {
        let fileExtension = URL(string: stream.videoUrl)?.pathExtension.lowercased() ?? ""
        let route = ["mp4", "m4v", "mov"].contains(fileExtension) ? "proxy" : "hls"
        var parameters = [
            URLQueryItem(name: "url", value: stream.videoUrl),
            URLQueryItem(name: "sourceId", value: source.id)
        ]

        let headers = (stream.headers ?? [:]).sorted { $0.key < $1.key }.compactMap { name, value in
            guard !name.contains(":"), !name.contains(where: \.isNewline),
                  !value.contains(where: \.isNewline) else { return nil as String? }
            return "\(name): \(value)"
        }
        if !headers.isEmpty {
            parameters.append(URLQueryItem(name: "headers", value: headers.joined(separator: "\n")))
        }
        return Playback(title: episode.name, url: endpoint([route], parameters))
    }

    func posterURL(for anime: Anime, source: AnimeSource) -> URL? {
        guard let value = anime.thumbnailURL, let url = URL(string: value),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host != nil else { return nil }
        return endpoint(["proxy"], [
            URLQueryItem(name: "url", value: value), URLQueryItem(name: "sourceId", value: source.id)
        ])
    }

    private func endpoint(_ path: [String], _ query: [URLQueryItem]) -> URL {
        let url = path.reduce(baseURL) { $0.appendingPathComponent($1) }
        guard !query.isEmpty else { return url }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = query
        // Ktor reads query parameters as form data, where a literal plus represents a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    private func get<T: Decodable>(_ path: [String], _ query: [URLQueryItem] = []) async throws -> T {
        var request = URLRequest(url: endpoint(path, query), timeoutInterval: 45)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw BackendError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error
            throw BackendError.http(http.statusCode, message)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw BackendError.invalidResponse
        }
    }

    private struct SourceList: Decodable { let anime: [AnimeSource] }
    private struct EpisodeList: Decodable { let episodes: [Episode] }
    private struct VideoList: Decodable { let videos: [Stream] }
    private struct ErrorBody: Decodable { let error: String }
}

enum BackendError: LocalizedError {
    case invalidAddress
    case invalidResponse
    case http(Int, String?)

    var errorDescription: String? {
        switch self {
        case .invalidAddress:
            return "Enter a Miwayomi URL such as http://192.168.1.10:4567."
        case .invalidResponse:
            return "The server returned an unexpected response. Check that the address points to Miwayomi."
        case let .http(status, message):
            return message.map { "Miwayomi returned \(status). \($0)" } ?? "Miwayomi returned HTTP \(status)."
        }
    }
}
