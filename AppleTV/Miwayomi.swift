import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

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
    let subtitleTracks: [SourceSubtitleTrack]?
}

struct SourceSubtitleTrack: Decodable, Hashable {
    let url: String
    let lang: String
}

struct PlaybackSubtitleTrack: Hashable {
    let title: String
    let url: URL
}

struct AnimePage: Decodable {
    let animes: [Anime]
    let hasNextPage: Bool
}

struct AnimeFavorite: Decodable, Identifiable {
    let sourceId: String
    let url: String
    let title: String
    let thumbnailUrl: String?
    let type: String

    var id: Key { Key(sourceId: sourceId, url: url) }
    var anime: Anime { Anime(url: url, title: title, description: nil, thumbnailURL: thumbnailUrl) }

    struct Key: Hashable {
        let sourceId: String
        let url: String
    }
}

struct Playback: Identifiable {
    let id = UUID()
    let title: String
    let url: URL
    var subtitles: [PlaybackSubtitleTrack] = []

    static let demo = Playback(
        title: "Apple HLS Demo",
        url: URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_ts/master.m3u8")!
    )
}

struct Miwayomi: Equatable {
    static let defaultAddress = "http://192.168.1.80:4567"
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
        if parts.path.hasSuffix("/index.html") {
            parts.path.removeLast("/index.html".count)
        }
        if !parts.path.hasSuffix("/api/v1") {
            parts.path += "/api/v1"
        }
        guard let url = parts.url else { throw BackendError.invalidAddress }
        baseURL = url
    }

    func sources() async throws -> [AnimeSource] {
        let result: SourceList = try await get(["sources"], timeout: 12)
        return result.anime.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func favorites() async throws -> [AnimeFavorite] {
        let result: [AnimeFavorite] = try await get(["favorites"], timeout: 12)
        return result.filter { $0.type == "anime" }
    }

    func addFavorite(_ anime: Anime, source: AnimeSource) async throws -> AnimeFavorite {
        var request = URLRequest(url: endpoint(["favorites"], []), timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(FavoriteInput(
            sourceId: source.id, url: anime.url, title: anime.title, thumbnailUrl: anime.thumbnailURL
        ))
        let result: FavoriteResult = try await send(request)
        guard result.ok, let favorite = result.favorite else { throw BackendError.invalidResponse }
        return favorite
    }

    func removeFavorite(_ key: AnimeFavorite.Key) async throws {
        let url = endpoint(["favorites"], [
            URLQueryItem(name: "sourceId", value: key.sourceId), URLQueryItem(name: "url", value: key.url)
        ])
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = "DELETE"
        let result: FavoriteResult = try await send(request)
        guard result.ok else { throw BackendError.invalidResponse }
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
                  !["mkv", "webm"].contains(url.pathExtension.lowercased()) else { return false }
            return seen.insert(stream).inserted
        }
    }

    func playback(for stream: Stream, episode: Episode, source: AnimeSource) -> Playback {
        let media = URL(string: stream.videoUrl)
        let fileExtension = media?.pathExtension.lowercased() ?? ""
        let route: [String]
        switch fileExtension {
        case "mpd": route = ["dash-hls", "master.m3u8"]
        case "mp4", "m4v", "mov": route = ["media", "video.\(fileExtension)"]
        default: route = ["hls"]
        }
        let headers = (stream.headers ?? [:]).sorted { $0.key < $1.key }.compactMap { name, value in
            guard !name.contains(":"), !name.contains(where: \.isNewline),
                  !value.contains(where: \.isNewline) else { return nil as String? }
            return "\(name): \(value)"
        }
        func parameters(_ url: String) -> [URLQueryItem] {
            var result = [URLQueryItem(name: "url", value: url), URLQueryItem(name: "sourceId", value: source.id)]
            if !headers.isEmpty { result.append(URLQueryItem(name: "headers", value: headers.joined(separator: "\n"))) }
            return result
        }
        var seen = Set<URL>()
        let subtitles = (stream.subtitleTracks ?? []).enumerated().compactMap { index, track -> PlaybackSubtitleTrack? in
            guard let url = URL(string: track.url, relativeTo: media)?.absoluteURL,
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  url.host != nil, seen.insert(url).inserted else { return nil }
            let name = track.lang.trimmingCharacters(in: .whitespacesAndNewlines)
            return PlaybackSubtitleTrack(title: name.isEmpty ? "Track \(index + 1)" : name,
                                         url: endpoint(["proxy"], parameters(url.absoluteString)))
        }
        return Playback(title: episode.name, url: endpoint(route, parameters(stream.videoUrl)), subtitles: subtitles)
    }

    func posterURL(for anime: Anime, source: AnimeSource) -> URL? {
        posterURL(for: anime, sourceID: source.id)
    }

    func posterURL(for anime: Anime, sourceID: String) -> URL? {
        guard let value = anime.thumbnailURL, let url = URL(string: value),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host != nil else { return nil }
        return endpoint(["proxy"], [
            URLQueryItem(name: "url", value: value), URLQueryItem(name: "sourceId", value: sourceID)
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

    private func get<T: Decodable>(_ path: [String], _ query: [URLQueryItem] = [], timeout: TimeInterval = 45) async throws -> T {
        try await send(URLRequest(url: endpoint(path, query), timeoutInterval: timeout))
    }

    private func send<T: Decodable>(_ original: URLRequest) async throws -> T {
        var request = original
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
    private struct FavoriteResult: Decodable {
        let ok: Bool
        let favorite: AnimeFavorite?
    }
    private struct FavoriteInput: Encodable {
        let sourceId: String
        let url: String
        let title: String
        let thumbnailUrl: String?
        let type = "anime"
    }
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

    static func connectionMessage(_ error: Error, address: String) -> String {
        guard let error = error as? URLError else { return error.localizedDescription }
        switch error.code {
        case .appTransportSecurityRequiresSecureConnection:
            return "Apple TV blocked the HTTP connection to \(address)."
        case .timedOut, .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet:
            return "Couldn’t reach \(address). Check that Miwayomi is running and reachable from your home network. (\(error.code.rawValue))"
        default:
            return "\(error.localizedDescription) (\(error.code.rawValue))"
        }
    }
}
