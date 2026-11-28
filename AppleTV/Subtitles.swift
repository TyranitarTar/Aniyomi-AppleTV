import Foundation

enum SubtitleLanguagePreference {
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
    private let cues: [Cue]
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

    func text(at seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        var lower = 0
        var upper = cues.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if cues[middle].start <= seconds { lower = middle + 1 } else { upper = middle }
        }
        var index = lower - 1
        var visible: [String] = []
        while index >= 0 && latestEnd[index] > seconds {
            if cues[index].end > seconds { visible.append(cues[index].text) }
            index -= 1
        }
        guard !visible.isEmpty else { return nil }
        return visible.reversed().joined(separator: "\n")
    }

    private static func timedTextCues(_ lines: [String]) -> [Cue] {
        lines.split { $0.trimmingCharacters(in: .whitespaces).isEmpty }.compactMap { block in
            if let first = block.first, first.hasPrefix("WEBVTT") || first.hasPrefix("NOTE") || first == "STYLE" || first == "REGION" {
                return nil
            }
            guard let timingLine = block.prefix(2).firstIndex(where: { $0.contains("-->") }) else { return nil }
            let timing = block[timingLine].components(separatedBy: "-->")
            guard timing.count == 2, let end = timing[1].split(whereSeparator: \.isWhitespace).first else { return nil }
            return cue(start: timing[0], end: String(end), text: plainText(block.suffix(from: timingLine + 1).joined(separator: "\n")))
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
                if let entry = cue(start: String(fields[start]), end: String(fields[end]), text: text) { result.append(entry) }
            }
        }
        return result
    }

    private static func cue(start: String, end: String, text: String) -> Cue? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let first = timestamp(start), let last = timestamp(end), last > first else { return nil }
        return Cue(start: first, end: last, text: text)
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

    private struct Cue {
        let start: Double
        let end: Double
        let text: String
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
