import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum SubtitleLanguagePreference {
    static func isEnglish(_ label: String) -> Bool {
        let words = Set(normalize(label).split(separator: " "))
        return !words.isDisjoint(with: ["en", "eng", "english"])
            && words.isDisjoint(with: ["signs", "songs", "forced"])
    }

    static func preferredOrder(for labels: [String], languages: [String] = Locale.preferredLanguages) -> [Int] {
        let languageNames = (languages + ["en"]).map { language in
            let code = language.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? language
            return [code, Locale(identifier: "en").localizedString(forLanguageCode: code) ?? "",
                    Locale.current.localizedString(forLanguageCode: code) ?? ""]
                .map(normalize).filter { !$0.isEmpty }
        }

        return labels.enumerated().map { index, label in
            let text = normalize(label)
            let words = Set(text.split(separator: " "))
            let partial = !words.isDisjoint(with: ["signs", "songs", "forced"])
            let language = languageNames.firstIndex { names in
                names.contains { (" " + text + " ").contains(" " + $0 + " ") }
            } ?? languageNames.count
            return (index: index, partial: partial, language: language)
        }.sorted { lhs, rhs in
            if lhs.partial != rhs.partial { return !lhs.partial }
            if lhs.language != rhs.language { return lhs.language < rhs.language }
            return lhs.index < rhs.index
        }.map(\.index)
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }
}

struct SubtitleTimeline {
    let cues: [Cue]
    private let latestEnd: [Double]

    init(data: Data) throws {
        guard let source = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw SubtitleError.invalidTrack
        }
        let text = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
        let lines = text.components(separatedBy: "\n")
        let parsed = lines.contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == "[events]" }
            ? Self.assCues(lines) : Self.timedTextCues(lines)
        guard !parsed.isEmpty else { throw SubtitleError.invalidTrack }
        cues = parsed.sorted { $0.start < $1.start }
        var end: Double = 0
        latestEnd = cues.map { cue in
            end = max(end, cue.end)
            return end
        }
    }

    struct Caption: Equatable {
        let text: String
        let italic: Bool
        let top: Bool
    }

    func captions(at seconds: Double, translations: [Int: String] = [:], showOriginal: Bool = true) -> [Caption] {
        guard seconds.isFinite, seconds >= 0 else { return [] }
        var lower = 0
        var upper = cues.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if cues[middle].start <= seconds { lower = middle + 1 } else { upper = middle }
        }
        var index = lower - 1
        var visible: [Caption] = []
        while index >= 0 && latestEnd[index] > seconds {
            let cue = cues[index]
            if cue.end > seconds, let text = translations[index] ?? (showOriginal ? cue.text : nil) {
                visible.append(Caption(text: text, italic: cue.italic, top: cue.top))
            }
            index -= 1
        }
        return visible.reversed()
    }

    private static func timedTextCues(_ lines: [String]) -> [Cue] {
        lines.split { $0.trimmingCharacters(in: .whitespaces).isEmpty }.compactMap { block in
            if let first = block.first, first.hasPrefix("WEBVTT") || first.hasPrefix("NOTE") || first == "STYLE" || first == "REGION" {
                return nil
            }
            guard let timingLine = block.prefix(2).firstIndex(where: { $0.contains("-->") }) else { return nil }
            let timing = block[timingLine].components(separatedBy: "-->")
            guard timing.count == 2, let end = timing[1].split(whereSeparator: \.isWhitespace).first else { return nil }
            let raw = block.suffix(from: timingLine + 1).joined(separator: "\n")
            return cue(start: timing[0], end: String(end), text: plainText(raw),
                       italic: raw.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("<i>"),
                       top: raw.contains("\\an8") || timing[1].contains("line:0%"))
        }
    }

    private static func assCues(_ lines: [String]) -> [Cue] {
        var inEvents = false
        var columns: [String] = []
        var result: [Cue] = []
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inEvents = line.lowercased() == "[events]"
                continue
            }
            guard inEvents else { continue }
            let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { continue }
            let name = pair[0].lowercased()
            if name == "format" {
                columns = pair[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            } else if name == "dialogue", columns.last == "text",
                      let start = columns.firstIndex(of: "start"), let end = columns.firstIndex(of: "end") {
                let fields = pair[1].split(separator: ",", maxSplits: columns.count - 1, omittingEmptySubsequences: false)
                guard fields.count == columns.count, let value = fields.last,
                      value.range(of: #"\\p[1-9]\d*\b"#, options: .regularExpression) == nil else { continue }
                let text = value.replacingOccurrences(of: #"\{\\[^}]*\}"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: "\\N", with: "\n")
                    .replacingOccurrences(of: "\\n", with: "\n")
                    .replacingOccurrences(of: "\\h", with: "\u{00a0}")
                let style = columns.firstIndex(of: "style").map { fields[$0].lowercased() } ?? ""
                if let entry = cue(start: String(fields[start]), end: String(fields[end]), text: text,
                                   italic: style.contains("italic") || value.hasPrefix("{\\i1}"),
                                   top: style.hasSuffix("top") || value.contains("\\an8")) {
                    result.append(entry)
                }
            }
        }
        return result
    }

    private static func cue(start: String, end: String, text: String, italic: Bool, top: Bool) -> Cue? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let first = timestamp(start), let last = timestamp(end), last > first else { return nil }
        return Cue(start: first, end: last, text: text, italic: italic, top: top)
    }

    private static func timestamp(_ raw: String) -> Double? {
        let fields = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 2 || fields.count == 3,
              let seconds = Double(fields.last!), (0..<60).contains(seconds),
              let minutes = Int(fields[fields.count - 2]), (0..<60).contains(minutes) else { return nil }
        let hours = fields.count == 3 ? Int(fields[0]) : 0
        guard let hours, hours >= 0 else { return nil }
        return Double(hours) * 3600 + Double(minutes) * 60 + seconds
    }

    private static func plainText(_ text: String) -> String {
        let stripped = text.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\{\\[^}]*\}"#, with: "", options: .regularExpression)
        let entities = [("&nbsp;", "\u{00a0}"), ("&lrm;", "\u{200e}"), ("&rlm;", "\u{200f}"),
                        ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")]
        return entities.reduce(stripped) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    struct Cue {
        let start: Double
        let end: Double
        let text: String
        let italic: Bool
        let top: Bool
    }
}

enum SubtitleTranslationPreset: String, CaseIterable, Identifiable, Codable {
    case balanced, proofread, max

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum SubtitleTranslationPreference {
    static let defaultURL = "http://192.168.1.80:4567"
    static let urlKey = "subtitleTranslationURL"
    static let presetKey = "subtitleTranslationPreset"
    static let automaticKey = "translateSubtitlesAutomatically"
    static let englishFallbackKey = "showEnglishWhileTranslating"

    static var url: String { UserDefaults.standard.string(forKey: urlKey) ?? defaultURL }
    static var preset: SubtitleTranslationPreset {
        UserDefaults.standard.string(forKey: presetKey).flatMap(SubtitleTranslationPreset.init(rawValue:)) ?? .balanced
    }
    static var automatic: Bool { UserDefaults.standard.bool(forKey: automaticKey) }
    static var englishFallback: Bool { UserDefaults.standard.object(forKey: englishFallbackKey) as? Bool ?? true }
}

struct SubtitleTranslationService {
    let endpoint: URL

    init?(address: String) {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = input.contains("://") ? input : "http://" + input
        guard let components = URLComponents(string: base),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
              let url = components.url else { return nil }
        endpoint = url.appendingPathComponent("api/v1/subtitle-translation")
    }

    func isReady() async -> Bool {
        let request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    func translate(_ batch: SubtitleTranslationBuffer.Batch, preset: SubtitleTranslationPreset) async throws -> [String?] {
        var request = URLRequest(url: endpoint, timeoutInterval: 170)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Request(preset: preset, before: batch.before,
                                                           cues: batch.cues, after: batch.after))
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Failure.unavailable }
        if status == 429 { throw Failure.busy }
        guard status == 200 else { throw Failure.unavailable }
        let result = try JSONDecoder().decode(Response.self, from: data).cues
        guard result.count == batch.cues.count else { throw Failure.unavailable }
        return result
    }

    enum Failure: Error { case busy, unavailable }
    private struct Request: Encodable {
        let preset: SubtitleTranslationPreset
        let before: [String]
        let cues: [String]
        let after: [String]
    }
    private struct Response: Decodable { let cues: [String?] }
}

struct SubtitleTranslationBuffer {
    struct Batch {
        fileprivate let group: Int
        fileprivate let indices: [Int]
        let before: [String]
        let cues: [String]
        let after: [String]
    }

    private let timeline: SubtitleTimeline
    private let groups: [Batch]
    private var completed: Set<Int> = []
    private(set) var translations: [Int: String]

    init(timeline: SubtitleTimeline) {
        self.timeline = timeline
        var indices: [Int] = []
        var originals: [Int: String] = [:]
        for (index, cue) in timeline.cues.enumerated() {
            if cue.text.utf16.count <= 450 {
                indices.append(index)
            } else {
                originals[index] = cue.text
            }
        }
        func texts(_ range: Range<Int>) -> [String] {
            indices[range].map { timeline.cues[$0].text }
        }
        var batches: [Batch] = []
        var start = 0
        while start < indices.count {
            let end = min(start + (start == 0 ? 4 : 8), indices.count)
            batches.append(Batch(group: batches.count, indices: Array(indices[start..<end]),
                                 before: texts(max(0, start - 3)..<start), cues: texts(start..<end),
                                 after: texts(end..<min(end + 3, indices.count))))
            start = end
        }
        groups = batches
        translations = originals
    }

    func next(at seconds: Double) -> Batch? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        return groups.first { batch in
            guard !completed.contains(batch.group), let first = batch.indices.first,
                  timeline.cues[first].start <= seconds + 100 else { return false }
            return batch.indices.contains { timeline.cues[$0].end > seconds }
        }
    }

    mutating func accept(_ result: [String?], for batch: Batch) {
        for (index, translation) in zip(batch.indices, result) {
            let text = translation?.trimmingCharacters(in: .whitespacesAndNewlines)
            translations[index] = text.flatMap { $0.isEmpty ? nil : $0 } ?? timeline.cues[index].text
        }
        completed.insert(batch.group)
    }
}

enum SubtitleError: LocalizedError {
    case invalidTrack
    case downloadFailed

    var errorDescription: String? {
        switch self {
        case .invalidTrack: return "This track did not contain readable subtitles."
        case .downloadFailed: return "The selected subtitle track could not be downloaded."
        }
    }
}
