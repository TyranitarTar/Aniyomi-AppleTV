import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SwiftSoup
#if os(tvOS) || canImport(CommonCrypto)
import CommonCrypto
#endif

struct NativeCatalogue: Sendable {
    let provider: AnimeProvider
    private let http: SourceHTTP

    init(provider: AnimeProvider, session: URLSession = .shared) {
        self.provider = provider
        http = SourceHTTP(session: session)
    }

    private var base: URL {
        switch provider {
        case .animeKai: URL(string: "https://animekaitv.to/")!
        case .animePaheNG: URL(string: "https://animepahe.ng/")!
        case .animePahe: URL(string: "https://animepahe.pw/")!
        case .animeSama: URL(string: "https://anime-sama.tv/")!
        }
    }

    func listing(query: String = "", page: Int = 1, order: CatalogueSort = .latest) async throws -> SourcePage {
        switch provider {
        case .animeKai: try await kaiListing(query, page: page, order: order)
        case .animePaheNG: try await paheNGListing(query, page: page)
        case .animePahe: try await paheListing(query, page: page)
        case .animeSama: try await samaListing(query, page: page, order: order)
        }
    }

    func details(_ title: Series) async throws -> SeriesDetails {
        guard var page = safeURL(title.page?.currentCatalogueURL.absoluteString ?? "", relativeTo: base, sameHost: true) else {
            throw SourceFailure.changed
        }
        let doc: Document
        do {
            doc = try await http.document(page)
        } catch SourceFailure.http(404) where provider == .animePahe {
            let matches = try await paheListing(title.title, page: 1)
            guard let updated = matches.series.first(where: { $0.id == title.id })?.page, updated != page else {
                throw SourceFailure.http(404)
            }
            page = updated
            doc = try await http.document(page)
        }
        var series = title
        series.page = page
        let synopsis: String
        switch provider {
        case .animeKai: synopsis = ".synopsis .content, .anime-synopsis, #synopsis"
        case .animePaheNG: synopsis = ".synp .entry-content, [itemprop=description]:not(meta)"
        case .animePahe: synopsis = ".anime-summary, .anime-synopsis"
        case .animeSama: synopsis = "#synopsisText, #synopsis, .oe-synopsis p"
        }
        series.synopsis = try doc.text(synopsis) ?? title.synopsis
        if series.synopsis == nil, provider == .animeSama {
            series.synopsis = try doc.meta("description", attribute: "name")
        }
        series.backdrop = try doc.meta("og:image").flatMap { safeURL($0, relativeTo: page) } ?? title.backdrop
        if provider == .animeSama {
            return SeriesDetails(series: series, editions: try samaEditions(doc, page: page))
        }
        return SeriesDetails(series: series, editions: [Edition(name: "Episodes", language: .original, page: page)])
    }

    func episodes(in edition: Edition) async throws -> [SeriesEpisode] {
        switch provider {
        case .animeKai: return try await kaiEpisodes(edition)
        case .animePaheNG: return try await paheNGEpisodes(edition)
        case .animePahe: return try await paheEpisodes(edition)
        case .animeSama:
            let page = try await samaEpisodePage(edition.page)
            return page.slots.enumerated().map { index, _ in
                SeriesEpisode(edition: edition, key: String(index + 1), title: "Episode \(index + 1)",
                              page: edition.page, index: index)
            }.filter { episode in
                guard let index = episode.index else { return false }
                return !page.slots[index].isEmpty
            }
        }
    }

    func playback(for episode: SeriesEpisode) async throws -> [Playback] {
        let options: [MediaLink]
        switch provider {
        case .animeKai: options = try await kaiMedia(episode)
        case .animePaheNG: options = try await paheNGMedia(episode)
        case .animePahe: options = try await paheMedia(episode)
        case .animeSama: options = try await samaMedia(episode)
        }
        var seen = Set<URL>()
        let videos = options.sorted { $0.height > $1.height }.filter { seen.insert($0.url).inserted }
        guard !videos.isEmpty else { throw SourceFailure.noMedia }
        return videos.map {
            Playback(title: episode.title, url: $0.url, streamTitle: $0.label, subtitles: $0.subtitles,
                     requestHeaders: $0.headers, unwrapPNGSegments: $0.unwrapPNGSegments)
        }
    }

    private func kaiListing(_ query: String, page: Int, order: CatalogueSort) async throws -> SourcePage {
        let path = query.isEmpty ? (order == .mostViewed ? "most-viewed/" : "latest-updated/") : "filter"
        var params = ["page": String(page)]
        if !query.isEmpty { params["keyword"] = query }
        let url = endpoint(path, params)
        let doc = try await http.document(url)
        let cards = try doc.select("div.ani.items > div.item")
        var seen = Set<String>()
        let titles = try cards.compactMap { card -> Series? in
            guard let name = try card.select("a.name").first(),
                  let link = safeURL(try name.attr("href"), relativeTo: base, sameHost: true),
                  link.pathComponents.count >= 3, link.pathComponents[1] == "watch" else { return nil }
            let key = link.pathComponents[2]
            guard seen.insert(key).inserted else { return nil }
            let image = try card.select(".poster img, img").first()
            return Series(provider: provider, key: key, title: try name.text(),
                          poster: try image.flatMap { try poster($0) },
                          page: base.appendingPathComponent("watch").appendingPathComponent(key))
        }
        if titles.isEmpty, try doc.select("div.ani.items").isEmpty(), query.isEmpty { throw SourceFailure.changed }
        return SourcePage(series: titles, hasMore: try !doc.select("a[rel=next], nav ul.pagination li.active ~ li a").isEmpty())
    }

    private func kaiEpisodes(_ edition: Edition) async throws -> [SeriesEpisode] {
        let doc = try await http.document(edition.page)
        guard let item = try doc.select("#watch-main[data-id], [data-id], [data-tip]").first() else {
            throw SourceFailure.changed
        }
        let id = try item.attr("data-id").nonempty ?? item.attr("data-tip")
        guard !id.isEmpty, !id.contains("/") else { throw SourceFailure.changed }
        let response: HTMLResult = try await http.json(endpoint("ajax/episode/list/\(id)", ["vrf": KaiQuery.encode(id)]),
                                                      headers: ajaxHeaders(edition.page))
        try response.checkStatus()
        let content = try SwiftSoup.parseBodyFragment(response.result)
        return try content.select("div.episodes ul > li > a, a[data-num][data-ids]").compactMap { link in
            let number = try link.attr("data-num")
            let servers = try link.attr("data-ids")
            guard !number.isEmpty, !servers.isEmpty else { return nil }
            let watch = edition.page.appendingPathComponent("ep-\(number)")
            return SeriesEpisode(edition: edition, key: number, title: "Episode \(number)",
                                 page: withQuery(watch, ["servers": servers]))
        }.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
    }

    private func kaiMedia(_ episode: SeriesEpisode) async throws -> [MediaLink] {
        guard var parts = URLComponents(url: episode.page, resolvingAgainstBaseURL: false),
              let servers = parts.queryItems?.first(where: { $0.name == "servers" })?.value else {
            throw SourceFailure.changed
        }
        parts.query = nil
        let referer = parts.url ?? episode.edition.page
        let response: HTMLResult = try await http.json(endpoint("ajax/server/list", ["servers": servers]),
                                                      headers: ajaxHeaders(referer))
        try response.checkStatus()
        let document = try SwiftSoup.parseBodyFragment(response.result)
        var options: [MediaLink] = []
        var requiresPlayer = false
        for server in try document.select("[data-link-id]:not(.download-icon)").prefix(8) {
            try Task.checkCancellation()
            let id = try server.attr("data-link-id")
            guard !id.isEmpty else { continue }
            let result: KaiServer? = try? await http.json(endpoint("ajax/server", ["get": id]), headers: ajaxHeaders(referer))
            guard let link = result.flatMap({ safeURL($0.result.url, relativeTo: base) }) else { continue }
            let name = try server.text().nonempty ?? "AnimeKai"
            do {
                options += try await embedMedia(link, referer: referer, label: name, kai: true)
            } catch SourceFailure.encodedPlayer {
                requiresPlayer = true
            } catch {
                try Task.checkCancellation()
            }
        }
        try Task.checkCancellation()
        if options.isEmpty, requiresPlayer { throw SourceFailure.encodedPlayer }
        return options
    }

    private func paheListing(_ query: String, page: Int) async throws -> SourcePage {
        var params = ["m": query.isEmpty ? "airing" : "search", "page": String(page)]
        if !query.isEmpty { params["q"] = query }
        let response: PahePage<PaheTitle> = try await http.json(endpoint("api", params),
                                                              headers: ["Referer": base.absoluteString])
        var seen = Set<Int>()
        let titles = response.data.compactMap { item -> Series? in
            guard seen.insert(item.id).inserted, !item.session.isEmpty else { return nil }
            return Series(provider: provider, key: String(item.id), title: item.title,
                          poster: safeURL(item.poster ?? item.snapshot ?? "", relativeTo: base),
                          page: base.appendingPathComponent("anime").appendingPathComponent(item.session))
        }
        return SourcePage(series: titles, hasMore: (response.lastPage ?? 1) > page)
    }

    private func paheEpisodes(_ edition: Edition) async throws -> [SeriesEpisode] {
        let session = edition.page.lastPathComponent
        var episodes: [SeriesEpisode] = []
        var page = 1
        while page <= 50 {
            let response: PahePage<PaheEpisode> = try await http.json(
                endpoint("api", ["m": "release", "id": session, "sort": "episode_asc", "page": String(page)]),
                headers: ["Referer": edition.page.absoluteString]
            )
            for entry in response.data where !entry.session.isEmpty {
                let url = base.appendingPathComponent("play").appendingPathComponent(session).appendingPathComponent(entry.session)
                episodes.append(SeriesEpisode(edition: edition, key: entry.session, title: "Episode \(entry.episode)", page: url))
            }
            if page >= (response.lastPage ?? 1) { break }
            page += 1
        }
        return episodes
    }

    private func paheMedia(_ episode: SeriesEpisode) async throws -> [MediaLink] {
        let doc = try await http.document(episode.page, headers: ["Referer": base.absoluteString])
        var result = try directMedia(doc, page: episode.page, label: "AnimePahe")
        for button in try doc.select("#resolutionMenu button[data-src]").prefix(8) {
            try Task.checkCancellation()
            guard let url = safeURL(try button.attr("data-src"), relativeTo: episode.page) else { continue }
            let label = try button.text()
            result += (try? await embedMedia(url, referer: episode.page, label: label)) ?? []
        }
        try Task.checkCancellation()
        return result
    }

    private func paheNGListing(_ query: String, page: Int) async throws -> SourcePage {
        let url = query.isEmpty
            ? endpoint("series/", ["page": String(page), "status": "", "type": "", "order": "update"])
            : endpoint(page > 1 ? "page/\(page)/" : "", ["s": query])
        let doc = try await http.document(url)
        let cards = try doc.select(".listupd article.bs .bsx > a[href]")
        var seen = Set<String>()
        let titles = try cards.compactMap { card -> Series? in
            guard let page = safeURL(try card.attr("href"), relativeTo: base, sameHost: true),
                  page.pathComponents.count == 3, page.pathComponents[1] == "series",
                  let title = try card.attr("title").nonempty ?? card.text("h2"),
                  seen.insert(page.lastPathComponent).inserted else { return nil }
            let image = try card.select("img").first()
            return Series(provider: provider, key: page.lastPathComponent, title: title,
                          poster: try image.flatMap { try poster($0) }, page: page)
        }
        if query.isEmpty, titles.isEmpty { throw SourceFailure.changed }
        let next = query.isEmpty ? ".hpage a.r" : ".pagination a.next"
        return SourcePage(series: titles, hasMore: try !doc.select(next).isEmpty())
    }

    private func paheNGEpisodes(_ edition: Edition) async throws -> [SeriesEpisode] {
        let doc = try await http.document(edition.page)
        return try doc.select(".eplister li > a[href]").reversed().compactMap { item in
            guard let page = safeURL(try item.attr("href"), relativeTo: base, sameHost: true),
                  page.pathComponents.count == 2, let number = try item.text(".epl-num") else { return nil }
            return SeriesEpisode(edition: edition, key: page.lastPathComponent, title: "Episode \(number)", page: page)
        }
    }

    private func paheNGMedia(_ episode: SeriesEpisode) async throws -> [MediaLink] {
        let doc = try await http.document(episode.page)
        let direct = try directMedia(doc, page: episode.page, label: provider.name)
        if !direct.isEmpty { return direct }
        var frames = try doc.select("#pembed iframe[src]").map { try $0.attr("src") }
        for option in try doc.select("select option[value]").prefix(12) {
            guard let html = Data(base64Encoded: try option.attr("value")), html.count < 8192,
                  let snippet = String(data: html, encoding: .utf8),
                  let src = try SwiftSoup.parseBodyFragment(snippet).select("iframe[src]").first()?.attr("src") else { continue }
            frames.append(src)
        }
        var seen = Set<URL>()
        for raw in frames {
            guard let embed = safeURL(raw, relativeTo: episode.page), seen.insert(embed).inserted else { continue }
            try Task.checkCancellation()
            if embed.host == "www.blogger.com", embed.path == "/video.g" {
                if let links = try? await bloggerMedia(embed, episode: episode), !links.isEmpty { return links }
            } else if embed.host == "fembed.co", embed.path.hasPrefix("/embed/") {
                if let links = try? await embedMedia(embed, referer: episode.page, label: provider.name),
                   !links.isEmpty { return links }
            }
        }
        try Task.checkCancellation()
        throw SourceFailure.unsupportedPahePlayer
    }

    private func bloggerMedia(_ embed: URL, episode: SeriesEpisode) async throws -> [MediaLink] {
        let player = try await http.document(embed, headers: ["Referer": episode.page.absoluteString])
        guard let wizard = try player.select("c-wiz[data-p]").first(),
              let formats = try BloggerMedia.formats(in: wizard.attr("data-p")) else { return [] }
        return formats.compactMap { format in
            guard format.mimeType.hasPrefix("video/mp4"),
                  let url = safeURL(format.url, relativeTo: embed),
                  url.host?.hasSuffix(".googlevideo.com") == true, url.path == "/videoplayback" else { return nil }
            return MediaLink(url: url, label: format.qualityLabel, headers: [:])
        }
    }

    private func samaListing(_ query: String, page: Int, order: CatalogueSort) async throws -> SourcePage {
        if query.isEmpty, order == .latest {
            guard page == 1 else { return SourcePage(series: [], hasMore: false) }
            let doc = try await http.document(base)
            guard let updates = try doc.select("#containerAjoutsAnimes").first() else { throw SourceFailure.changed }
            let titles = try samaCards(updates.select(".as-carte[data-url]"))
            return SourcePage(series: titles, hasMore: false)
        }

        var params = ["search": query, "page": String(page), "type[]": "Anime"]
        if query.isEmpty { params["tri"] = order == .topRated ? "note" : "titre" }
        let url = endpoint("catalogue/", params)
        let doc = try await http.document(url)
        let titles = try samaCards(doc.select("#list_catalog .as-carte[data-url]"))
        return SourcePage(series: titles, hasMore: try !doc.select("#list_pagination a[rel=next]").isEmpty())
    }

    private func samaCards(_ cards: Elements) throws -> [Series] {
        var seen = Set<String>()
        return try cards.compactMap { card -> Series? in
            guard let link = safeURL(try card.attr("data-url"), relativeTo: base, sameHost: true),
                  link.pathComponents.count == 3, link.pathComponents[1] == "catalogue",
                  let title = try card.attr("data-nom").nonempty,
                  seen.insert(link.lastPathComponent).inserted else { return nil }
            let image = try card.select(".as-carte-image img").first()
            return Series(provider: provider, key: link.lastPathComponent, title: title,
                          poster: try image.flatMap { try poster($0) }, page: link)
        }
    }

    private func samaEditions(_ doc: Document, page: URL) throws -> [Edition] {
        var editions: [Edition] = []
        var known = Set<String>()
        let body = try doc.scriptText().replacingOccurrences(of: #"(?s)/\*.*?\*/"#, with: "", options: .regularExpression)
        let calls = captures(#"panneauAnime\(\s*["']([^"']+)["']\s*,\s*["']([^"']+)["']\s*\)"#, in: body)
        for call in calls {
            let path = call[2]
            guard !path.hasPrefix("/"), !path.contains(".."),
                  let language = LanguageVersion(rawValue: String(path.split(separator: "/").last ?? "").lowercased()),
                  language != .original,
                  let url = safeURL(path + "/", relativeTo: page, sameHost: true) else { continue }
            let edition = Edition(name: call[1], language: language, page: url)
            if known.insert(edition.id).inserted { editions.append(edition) }
        }
        for anchor in try doc.select("a[href]") {
            guard let url = safeURL(try anchor.attr("href"), relativeTo: page, sameHost: true),
                  url.pathComponents.count == 5, url.pathComponents[1] == "catalogue",
                  url.pathComponents[2] == page.lastPathComponent,
                  let language = LanguageVersion(rawValue: url.lastPathComponent), language != .original else { continue }
            let season = url.pathComponents[3]
            let existing = editions.first { $0.page.pathComponents.dropLast() == url.pathComponents.dropLast() }
            let name = existing?.name ?? season.replacingOccurrences(of: #"^saison(\d+)$"#, with: "Saison $1",
                                                                      options: .regularExpression).capitalized
            let edition = Edition(name: name, language: language, page: url)
            if known.insert(edition.id).inserted { editions.append(edition) }
        }
        return editions
    }

    private func samaEpisodePage(_ url: URL) async throws -> SamaEpisodePage {
        let doc = try await http.document(url.currentCatalogueURL)
        let script = try doc.scriptText()
        let groups = captures(#"\bvar\s+eps\d+\s*=\s*(\[[^\]]*\])"#, in: script).compactMap {
            try? JSONDecoder().decode([String].self, from: Data($0[1].utf8))
        }
        let count = groups.map(\.count).max() ?? 0
        let slots = (0..<count).map { index in
            groups.compactMap { $0.indices.contains(index) ? $0[index].nonempty : nil }
        }
        let ticket = captures(#"\bvar\s+epsJeton\s*=\s*["']([^"']+)["']"#, in: script).first?[1]
        return SamaEpisodePage(slots: slots, ticket: ticket)
    }

    private func samaMedia(_ episode: SeriesEpisode) async throws -> [MediaLink] {
        let page = try await samaEpisodePage(episode.page)
        guard let index = episode.index, page.slots.indices.contains(index) else { throw SourceFailure.changed }
        var result: [MediaLink] = []
        for value in page.slots[index].prefix(6) {
            try Task.checkCancellation()
            let address: String
            if value.hasPrefix("lien:"), let ticket = page.ticket {
                let response: SamaLink? = try? await http.json(
                    endpoint("api/lien.php", ["j": ticket, "l": String(value.dropFirst(5))]),
                    headers: ["Referer": episode.page.currentCatalogueURL.absoluteString]
                )
                guard let response else { continue }
                address = response.u
            } else {
                address = value
            }
            guard let url = safeURL(address, relativeTo: base) else { continue }
            result += (try? await embedMedia(url, referer: episode.page.currentCatalogueURL,
                                             label: "\(episode.edition.language.label) · \(url.host ?? "Anime-Sama")")) ?? []
        }
        try Task.checkCancellation()
        return result
    }

    private func embedMedia(_ url: URL, referer: URL, label: String, kai: Bool = false) async throws -> [MediaLink] {
        if MediaLink.isPlayable(url) { return [MediaLink(url: url, label: label, headers: mediaHeaders(referer))] }
        let doc = try await http.document(url, headers: ["Referer": referer.absoluteString])
        let links = try directMedia(doc, page: url, label: label)
        guard links.isEmpty, kai, url.path.contains("/stream/") else { return links }
        let script = try doc.scriptText()
        let player = try doc.select("[data-id]").first()
        guard let id = try player?.attr("data-id").nonempty
                ?? captures(#"(?i)\bfile\s+(\d+)"#, in: try doc.title()).first?[1]
                ?? captures(#"\b(?:fileId|mediaId)\s*[:=]\s*['"]([^'"]+)['"]"#, in: script).first?[1],
              let source = URL(string: "/stream/getSources", relativeTo: url)?.absoluteURL else { return [] }
        var query = ["id": id, "st": "other"]
        if let selector = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "s" })?.value {
            query["s"] = selector
        }
        let payload: KaiMedia = try await http.json(withQuery(source, query), headers: ajaxHeaders(url))
        var playlists = payload.sources.compactMap { safeURL($0, relativeTo: url) }.filter(MediaLink.isPlayable)
        if playlists.isEmpty, let envelope = payload.envelope,
           let file = KaiMediaEnvelope.playlist(in: envelope),
           let playlist = safeURL(file, relativeTo: url), MediaLink.isPlayable(playlist) {
            playlists = [playlist]
        }
        if playlists.isEmpty {
            if payload.envelope != nil { throw SourceFailure.encodedPlayer }
            return []
        }
        let candidates = (payload.tracks ?? []).compactMap { track -> PlaybackSubtitleTrack? in
            guard track.kind?.lowercased() != "thumbnails", let path = track.file ?? track.src,
                  let file = safeURL(path, relativeTo: url) else { return nil }
            let title = track.label?.nonempty ?? track.srclang?.nonempty ?? track.lang?.nonempty ?? "Subtitles"
            return PlaybackSubtitleTrack(title: title, url: file, requestHeaders: mediaHeaders(url))
        }
        var languages = Set<String>()
        let tracks = candidates.sorted { subtitleFormat($0.url) < subtitleFormat($1.url) }
            .filter { languages.insert($0.title.lowercased()).inserted }
        return playlists.map {
            MediaLink(url: $0, label: label, headers: mediaHeaders(url), subtitles: tracks, unwrapPNGSegments: true)
        }
    }

    private func subtitleFormat(_ url: URL) -> Int {
        switch url.pathExtension.lowercased() {
        case "vtt", "srt": 0
        case "ass", "ssa": 1
        default: 2
        }
    }

    private func directMedia(_ doc: Document, page: URL, label: String) throws -> [MediaLink] {
        let script = try doc.scriptText()
        let sources = script + "\n" + unpackPlayerScript(script).joined(separator: "\n")
        var candidates = try doc.select("video[src], video source[src]").map { try $0.attr("src") }
        candidates += captures(#"(?i)["']([^"'<>\s]+\.(?:m3u8|mp4|m4v|mov)(?:\?[^"'<>\s]*)?)["']"#,
                               in: sources.replacingOccurrences(of: #"\/"#, with: "/")).map { $0[1] }
        let subtitles = try doc.select("track[src]").compactMap { track -> PlaybackSubtitleTrack? in
            guard let url = safeURL(try track.attr("src"), relativeTo: page) else { return nil }
            let name = try track.attr("label").nonempty ?? track.attr("srclang").nonempty ?? "Subtitles"
            return PlaybackSubtitleTrack(title: name, url: url, requestHeaders: mediaHeaders(page))
        }
        return candidates.compactMap { raw in
            guard let url = safeURL(raw, relativeTo: page), MediaLink.isPlayable(url) else { return nil }
            return MediaLink(url: url, label: label, headers: mediaHeaders(page), subtitles: subtitles)
        }
    }

    private func poster(_ image: Element) throws -> URL? {
        safeURL(try image.attr("data-src").nonempty ?? image.attr("src"), relativeTo: base)
    }

    private func endpoint(_ path: String, _ query: [String: String] = [:]) -> URL {
        withQuery(path.isEmpty ? base : URL(string: path, relativeTo: base)!.absoluteURL, query)
    }
}

private struct SourceHTTP: Sendable {
    let session: URLSession

    func document(_ url: URL, headers: [String: String] = [:]) async throws -> Document {
        let data = try await get(url, headers: headers)
        guard let html = String(data: data, encoding: .utf8) else { throw SourceFailure.changed }
        return try SwiftSoup.parse(html, url.absoluteString)
    }

    func json<T: Decodable>(_ url: URL, headers: [String: String] = [:]) async throws -> T {
        let data = try await get(url, headers: headers.merging(["Accept": "application/json"]) { first, _ in first })
        guard let value = try? JSONDecoder().decode(T.self, from: data) else { throw SourceFailure.changed }
        return value
    }

    private func get(_ url: URL, headers: [String: String]) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SourceFailure.changed }
        if http.statusCode == 403, http.mimeType == "text/html",
           http.value(forHTTPHeaderField: "cf-mitigated") == "challenge"
                || data.prefix(16_384).range(of: Data("data-translate=\"block_headline\"".utf8)) != nil {
            throw SourceFailure.accessBlocked
        }
        guard (200..<300).contains(http.statusCode) else { throw SourceFailure.http(http.statusCode) }
        guard data.count <= 5_000_000 else { throw SourceFailure.changed }
        return data
    }
}

enum SourceFailure: LocalizedError {
    case changed
    case noMedia
    case encodedPlayer
    case accessBlocked
    case unsupportedPahePlayer
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .changed: "The source returned an unexpected response. Try again later."
        case .noMedia: "The source did not return a stream this version can play."
        case .encodedPlayer: "AnimeKai returned a player response this version could not read."
        case .accessBlocked: "The source’s access protection blocked this request (HTTP 403)."
        case .unsupportedPahePlayer: "This AnimePahe.ng episode has no compatible video server. Try another source."
        case .http(403): "The source refused the request (HTTP 403)."
        case .http(429): "This source is busy. Wait before retrying."
        case .http(let status): "The source returned HTTP \(status). Try again later."
        }
    }
}

private struct MediaLink {
    let url: URL
    let label: String
    let headers: [String: String]
    var subtitles: [PlaybackSubtitleTrack] = []
    var unwrapPNGSegments = false

    var height: Int { captures(#"(?i)\b(\d{3,4})p\b"#, in: label).first.flatMap { Int($0[1]) } ?? 0 }

    static func isPlayable(_ url: URL) -> Bool {
        ["m3u8", "mp4", "m4v", "mov"].contains(url.pathExtension.lowercased())
    }
}

private struct HTMLResult: Decodable {
    let result: String
    let status: Int?

    func checkStatus() throws {
        if let status, status >= 400 { throw SourceFailure.http(status) }
    }
}
private struct KaiServer: Decodable {
    let result: Link
    struct Link: Decodable { let url: String }
}
private struct KaiMedia: Decodable {
    let sources: [String]
    let envelope: String?
    let tracks: [Track]?
    enum CodingKeys: String, CodingKey { case sources, tracks, enc }

    init(from decoder: Decoder) throws {
        let payload = try decoder.container(keyedBy: CodingKeys.self)
        if let source = try? payload.decode(String.self, forKey: .sources) {
            sources = [source]
        } else if let entries = try? payload.decode([Source].self, forKey: .sources) {
            sources = entries.compactMap(\.file)
        } else {
            sources = []
        }
        envelope = (try? payload.decode(String.self, forKey: .enc)).flatMap(\.nonempty)
        tracks = try? payload.decode([Track].self, forKey: .tracks)
    }

    private struct Source: Decodable { let file: String? }

    struct Track: Decodable {
        let file: String?
        let src: String?
        let srclang: String?
        let lang: String?
        let label: String?
        let kind: String?
    }
}
// Decode the playlist embedded in the provider's player response.
// Based on Yuzono's AnikotoExtractor, covered by ThirdPartyLicenses.txt.
private enum KaiMediaEnvelope {
    static func playlist(in envelope: String) -> String? {
        #if os(tvOS) || canImport(CommonCrypto)
        guard envelope.utf8.count <= 64_000 else { return nil }
        var base64 = envelope.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        let blockSize = Int(kCCBlockSizeAES128)
        guard let input = Data(base64Encoded: base64), !input.isEmpty,
              input.count.isMultiple(of: blockSize) else { return nil }
        let keyText = Data("i?LMTAx0Q6,:}50U".utf8)
        let key = keyText + Data(count: Int(kCCKeySizeAES256) - keyText.count)
        let iv = Data("W0;27ToaUpl_P%'c".utf8)
        let capacity = input.count + blockSize
        var output = Data(count: capacity)
        var length = 0
        let result = output.withUnsafeMutableBytes { destination in
            input.withUnsafeBytes { source in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyBytes.baseAddress, key.count, ivBytes.baseAddress,
                                source.baseAddress, input.count, destination.baseAddress, capacity, &length)
                    }
                }
            }
        }
        guard result == CCCryptorStatus(kCCSuccess) else { return nil }
        return (try? JSONDecoder().decode(Payload.self, from: output.prefix(length)))?.file
        #else
        return nil
        #endif
    }

    private struct Payload: Decodable { let file: String }
}
private struct PahePage<T: Decodable>: Decodable {
    let data: [T]
    let lastPage: Int?
    enum CodingKeys: String, CodingKey { case data; case lastPage = "last_page" }
}
private struct PaheTitle: Decodable {
    let id: Int
    let title: String
    let session: String
    let poster: String?
    let snapshot: String?

    private enum CodingKeys: String, CodingKey {
        case id, title, session, poster, snapshot
        case animeID = "anime_id"
        case animeTitle = "anime_title"
        case animeSession = "anime_session"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decodeIfPresent(Int.self, forKey: .animeID) ?? fields.decode(Int.self, forKey: .id)
        title = try fields.decodeIfPresent(String.self, forKey: .animeTitle) ?? fields.decode(String.self, forKey: .title)
        session = try fields.decodeIfPresent(String.self, forKey: .animeSession) ?? fields.decode(String.self, forKey: .session)
        poster = try fields.decodeIfPresent(String.self, forKey: .poster)
        snapshot = try fields.decodeIfPresent(String.self, forKey: .snapshot)
    }
}
private struct PaheEpisode: Decodable {
    let session: String
    let episode: String
    enum CodingKeys: CodingKey { case session, episode }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        session = try values.decode(String.self, forKey: .session)
        episode = (try? values.decode(String.self, forKey: .episode))
            ?? (try? values.decode(Int.self, forKey: .episode)).map(String.init)
            ?? (try? values.decode(Double.self, forKey: .episode)).map { String($0) }
            ?? ""
    }
}
private struct BloggerMedia: Decodable {
    struct Format: Decodable {
        let mimeType: String
        let qualityLabel: String
        let url: String
    }

    private struct StreamingData: Decodable { let formats: [Format] }
    private let streamingData: StreamingData

    static func formats(in data: String) throws -> [Format]? {
        guard data.hasPrefix("%.@.") else { return nil }
        // Blogger's data-p starts with a marker in place of the outer JSON array's opening bracket.
        let json = Data(("[" + data.dropFirst(4)).utf8)
        guard let fields = try JSONSerialization.jsonObject(with: json) as? [Any],
              fields.indices.contains(7), let player = fields[7] as? [Any], player.indices.contains(7),
              let payload = player[7] as? String else { return nil }
        return try JSONDecoder().decode(Self.self, from: Data(payload.utf8)).streamingData.formats
    }
}
private struct SamaEpisodePage {
    let slots: [[String]]
    let ticket: String?
}
private struct SamaLink: Decodable { let u: String }

func sourceURL(_ value: String, relativeTo base: URL) -> URL? {
    safeURL(value, relativeTo: base)
}

private func safeURL(_ value: String, relativeTo base: URL, sameHost: Bool = false) -> URL? {
    guard let value = value.nonempty, let url = URL(string: value, relativeTo: base)?.absoluteURL,
          url.scheme == "https", url.user == nil, url.password == nil, let host = url.host?.lowercased(),
          host.contains("."), host.last?.isLetter == true, !host.hasSuffix(".local"),
          !sameHost || host == base.host?.lowercased() else { return nil }
    return url
}

private func withQuery(_ base: URL, _ params: [String: String]) -> URL {
    guard !params.isEmpty, var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return base }
    parts.queryItems = params.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
    parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    return parts.url ?? base
}

private func ajaxHeaders(_ referer: URL) -> [String: String] {
    ["Referer": referer.absoluteString, "X-Requested-With": "XMLHttpRequest"]
}

private func mediaHeaders(_ referer: URL) -> [String: String] {
    guard let host = referer.host else { return [:] }
    let origin = "https://\(host)"
    return ["Referer": origin + "/", "Origin": origin]
}

private func captures(_ pattern: String, in text: String) -> [[String]] {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
        (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }
}

// Expand the literal dictionary used by packed player scripts without running site JavaScript.
private func unpackPlayerScript(_ text: String) -> [String] {
    let pattern = #"(?s)\}\s*\(\s*'((?:\\.|[^'\\])*)'\s*,\s*(\d+)\s*,\s*\d+\s*,\s*'((?:\\.|[^'\\])*)'\.split\('\|'\)"#
    let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
    let words = try! NSRegularExpression(pattern: #"\b[0-9A-Za-z]+\b"#)
    return captures(pattern, in: text).prefix(4).compactMap { groups in
        guard let radix = Int(groups[2]), (2...62).contains(radix), groups[1].count < 350_000 else { return nil }
        let table = groups[3].components(separatedBy: "|")
        let payload = groups[1].replacingOccurrences(of: #"\'"#, with: "'")
        var result = payload
        for token in words.matches(in: payload, range: NSRange(payload.startIndex..., in: payload)).reversed() {
            guard let range = Range(token.range, in: result), result[range].count < 7 else { continue }
            var index = 0
            var valid = true
            for character in result[range] {
                guard let digit = alphabet.firstIndex(of: character), digit < radix else { valid = false; break }
                index = index * radix + digit
            }
            if valid, table.indices.contains(index), !table[index].isEmpty {
                result.replaceSubrange(range, with: table[index])
            }
        }
        return result
    }
}

private extension Element {
    func text(_ selector: String) throws -> String? { try select(selector).first()?.text().nonempty }
}

private extension Document {
    func meta(_ property: String, attribute: String = "property") throws -> String? {
        try select("meta[\(attribute)=\(property)]").first()?.attr("content").nonempty
    }
    func scriptText() throws -> String { try select("script").map { $0.data() }.joined(separator: "\n") }
}

private extension String {
    var nonempty: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

// Implements the AnimeKai episode query encoding used by AnikotoTheme.
// Reference: https://github.com/yuzono/anime-extensions/tree/master/lib-multisrc/anikototheme
private enum KaiQuery {
    static func encode(_ input: String) -> String {
        var value = substitute(input, from: "AP6GeR8H0lwUz1", to: "UAz8Gwl10P6ReH")
        value = encode(value, with: "ItFKjuWokn4ZpB")
        value = encode(value, with: "fOyt97QWFB3")
        value = substitute(value, from: "1majSlPQd2M5", to: "da1l2jSmP5QM")
        value = substitute(value, from: "CPYvHj09Au3", to: "0jHA9CPYu3v")
        return base64(Data(encode(String(value.reversed()), with: "736y1uTJpBLUX").utf8))
    }

    private static func substitute(_ value: String, from: String, to: String) -> String {
        let mapping = Dictionary(uniqueKeysWithValues: zip(from, to))
        return String(value.map { mapping[$0] ?? $0 })
    }

    private static func encode(_ value: String, with key: String) -> String {
        let key = Array(key.utf8)
        var permutation = (0..<256).map(UInt8.init)
        var j = 0
        for i in permutation.indices {
            j = (j + Int(permutation[i]) + Int(key[i % key.count])) % 256
            permutation.swapAt(i, j)
        }
        var i = 0
        j = 0
        let encoded = value.utf8.map { byte in
            i = (i + 1) % 256
            j = (j + Int(permutation[i])) % 256
            permutation.swapAt(i, j)
            return byte ^ permutation[(Int(permutation[i]) + Int(permutation[j])) % 256]
        }
        return base64(Data(encoded))
    }

    private static func base64(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }
}
