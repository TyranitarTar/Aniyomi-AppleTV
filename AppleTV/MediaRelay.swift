import Foundation

enum HLSPlaylist {
    static func rewrite(_ text: String, base: URL, route: (URL, Bool) -> URL) -> String {
        let attributes = try! NSRegularExpression(pattern: #"\bURI="([^"]+)""#)
        func rewriteURI(_ raw: String, completeSegment: Bool = false) -> String {
            guard let url = sourceURL(raw, relativeTo: base) else { return raw }
            return route(url, completeSegment).absoluteString
        }
        var timedSegment = false
        var byteRange = false
        return text.components(separatedBy: .newlines).map { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return line }
            if !trimmed.hasPrefix("#") {
                let updated = rewriteURI(trimmed, completeSegment: timedSegment && !byteRange)
                timedSegment = false
                byteRange = false
                return updated
            }
            if trimmed.hasPrefix("#EXTINF:") { timedSegment = true }
            if trimmed.hasPrefix("#EXT-X-BYTERANGE:") { byteRange = true }
            var rewritten = line
            let matches = attributes.matches(in: line, range: NSRange(line.startIndex..., in: line))
            for match in matches.reversed() {
                guard let range = Range(match.range(at: 1), in: rewritten) else { continue }
                rewritten.replaceSubrange(range, with: rewriteURI(String(rewritten[range])))
            }
            return rewritten
        }.joined(separator: "\n")
    }
}

enum PNGTransportStream {
    static func packetOffset(in prefix: Data) -> Int? {
        let bytes = Array(prefix)
        func isPacketSequence(at index: Int) -> Bool {
            [index, index + 188, index + 376].allSatisfy {
                $0 + 3 < bytes.count && bytes[$0] == 0x47 && (bytes[$0 + 3] & 0x30) != 0
            }
        }
        if isPacketSequence(at: 0) { return 0 }
        guard bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return nil }
        var position = 8
        while position + 12 <= bytes.count {
            let length = bytes[position..<position + 4].reduce(0) { ($0 << 8) | Int($1) }
            guard length <= bytes.count - position - 12 else { return nil }
            let end = length == 0 && bytes[position + 4..<position + 8].elementsEqual([73, 69, 78, 68])
            position += length + 12
            if end { return (position..<bytes.count).first(where: isPacketSequence(at:)) }
        }
        return nil
    }
}

#if canImport(Network)
import Network

/// One loopback listener per playback session. Only URLs registered by the app are routable.
final class MediaRelay: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "app.aniyomiviewer.media")
    private let registry = RelayRegistry()
    private let client = URLSession(configuration: .ephemeral, delegate: RedirectPolicy(), delegateQueue: nil)

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            Task { await self.serve(connection) }
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.listener.stateUpdateHandler = nil
                    ready.resume()
                case .failed(let error), .waiting(let error):
                    self?.listener.stateUpdateHandler = nil
                    ready.resume(throwing: error)
                case .cancelled:
                    self?.listener.stateUpdateHandler = nil
                    ready.resume(throwing: CancellationError())
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func prepare(_ videos: [Playback]) async -> [Playback] {
        guard let port = listener.port?.rawValue else { return videos }
        var result: [Playback] = []
        for video in videos {
            var video = video
            if !video.requestHeaders.isEmpty {
                let route = Route(url: video.url, headers: video.requestHeaders,
                                  unwrapPNGSegments: video.unwrapPNGSegments, completeSegment: false)
                video.url = await registry.url(for: route, port: port)
            }
            result.append(video)
        }
        return result
    }

    deinit {
        listener.cancel()
        client.invalidateAndCancel()
    }

    private func serve(_ connection: NWConnection) async {
        defer { connection.cancel() }
        var started = false
        do {
            guard let incoming = try await request(on: connection),
                  let route = await registry.route(for: incoming.path) else {
                try await send(Data("HTTP/1.1 404 Not Found\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8),
                               on: connection)
                return
            }
            var outgoing = URLRequest(url: route.url, timeoutInterval: 30)
            outgoing.httpMethod = incoming.method
            outgoing.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            route.headers.forEach { outgoing.setValue($0.value, forHTTPHeaderField: $0.key) }
            let prepareTransportStream = route.unwrapPNGSegments && route.completeSegment
            if !prepareTransportStream, let range = incoming.range {
                outgoing.setValue(range, forHTTPHeaderField: "Range")
            }
            let (bytes, response) = try await client.bytes(for: outgoing)
            guard let response = response as? HTTPURLResponse else { throw SourceFailure.changed }
            let mime = response.mimeType?.lowercased() ?? ""
            let playlist = route.url.pathExtension.lowercased() == "m3u8" || mime.contains("mpegurl")
            if (200..<300).contains(response.statusCode), incoming.method == "GET", playlist {
                var data = Data()
                for try await byte in bytes {
                    if data.count >= 2_000_000 { throw SourceFailure.changed }
                    data.append(byte)
                }
                guard let text = String(data: data, encoding: .utf8), text.hasPrefix("#EXTM3U"),
                      let port = listener.port?.rawValue else { throw SourceFailure.changed }
                let base = response.url ?? route.url
                let rewritten = await registry.playlist(text, at: base, route: route, port: port)
                let body = Data(rewritten.utf8)
                let header = "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\n"
                    + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                started = true
                try await send(Data(header.utf8) + body, on: connection)
                return
            }
            let status = response.statusCode
            let isWrapped = prepareTransportStream && status == 200 && mime == "image/png"
            var iterator = bytes.makeAsyncIterator()
            var initial = Data()
            var originalOffset = 0
            if isWrapped, incoming.method == "GET" {
                while initial.count < 4096, let byte = try await iterator.next() { initial.append(byte) }
                guard let offset = PNGTransportStream.packetOffset(in: initial) else { throw SourceFailure.changed }
                originalOffset = offset
                initial.removeFirst(offset)
            }
            var header = "HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status))\r\nConnection: close\r\n"
            for name in ["Content-Length", "Content-Type", "Content-Range", "Accept-Ranges"] {
                if let value = response.value(forHTTPHeaderField: name), !value.contains(where: \.isNewline) {
                    if isWrapped {
                        if name == "Content-Type" { header += "Content-Type: video/mp2t\r\n" }
                        if name == "Content-Length", incoming.method == "GET", let length = Int64(value),
                           length > Int64(originalOffset) {
                            header += "Content-Length: \(length - Int64(originalOffset))\r\n"
                        }
                        continue
                    }
                    header += "\(name): \(value)\r\n"
                }
            }
            started = true
            try await send(Data((header + "\r\n").utf8), on: connection)
            if incoming.method == "HEAD" { return }
            var chunk = initial
            chunk.reserveCapacity(65_536)
            while let byte = try await iterator.next() {
                chunk.append(byte)
                if chunk.count >= 65_536 {
                    try await send(chunk, on: connection)
                    chunk.removeAll(keepingCapacity: true)
                }
            }
            if !chunk.isEmpty { try await send(chunk, on: connection) }
        } catch {
            if !started {
                try? await send(Data("HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8),
                                on: connection)
            }
        }
    }

    private func request(on connection: NWConnection) async throws -> Incoming? {
        var received = Data()
        let delimiter = Data("\r\n\r\n".utf8)
        while received.count < 8192 {
            let data = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: data ?? Data()) }
                }
            }
            guard !data.isEmpty else { return nil }
            received.append(data)
            guard let end = received.range(of: delimiter)?.lowerBound, end < 8192 else { continue }
            let lines = String(decoding: received[..<end], as: UTF8.self).components(separatedBy: "\r\n")
            guard let first = lines.first?.split(separator: " "), first.count == 3,
                  first[0] == "GET" || first[0] == "HEAD" else { return nil }
            let range = lines.first { $0.lowercased().hasPrefix("range: bytes=") }
                .map { $0.dropFirst(7).trimmingCharacters(in: .whitespaces) }
            return Incoming(method: String(first[0]), path: String(first[1]), range: range)
        }
        return nil
    }

    private func send(_ bytes: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: bytes, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }

    private struct Incoming {
        let method: String
        let path: String
        let range: String?
    }
}

private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, sourceURL(url.absoluteString, relativeTo: url) != nil else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

private struct Route: Hashable, Sendable {
    let url: URL
    let headers: [String: String]
    let unwrapPNGSegments: Bool
    let completeSegment: Bool
}

private actor RelayRegistry {
    private var routes: [String: Route] = [:]
    private var addresses: [Route: URL] = [:]

    func route(for path: String) -> Route? { routes[path] }

    func url(for route: Route, port: UInt16) -> URL {
        if let existing = addresses[route] { return existing }
        let suffix = route.unwrapPNGSegments && route.completeSegment ? "ts" : route.url.pathExtension.lowercased()
        let ext = ["m3u8", "mp4", "m4v", "mov", "m4s", "ts", "aac", "vtt"].contains(suffix) ? ".\(suffix)" : ""
        let path = "/media/\(UUID().uuidString)\(ext)"
        let local = URL(string: "http://127.0.0.1:\(port)\(path)")!
        routes[path] = route
        addresses[route] = local
        return local
    }

    func playlist(_ text: String, at base: URL, route: Route, port: UInt16) -> String {
        HLSPlaylist.rewrite(text, base: base) { child, completeSegment in
            url(for: Route(url: child, headers: route.headers, unwrapPNGSegments: route.unwrapPNGSegments,
                           completeSegment: completeSegment), port: port)
        }
    }
}
#endif
