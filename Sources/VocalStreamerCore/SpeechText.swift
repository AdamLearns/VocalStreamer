import Foundation

public enum VoiceCommand: Equatable, Sendable {
    case privacy
    case resume
    case bot(String)
}

/// Consumes finalized speech once, keeping only a short window for split phrases.
public struct CommandMatcher: Sendable {
    private static let phrases: [([String], VoiceCommand)] = [
        (["im", "back"], .resume),
        (["engage", "privacy"], .privacy),  // Includes "engage privacy mode".
        (["engaged", "privacy", "mode"], .privacy),
        (["activate", "privacy"], .privacy),
        (["chat", "please", "look", "away", "for", "a", "second"], .privacy),
        (["chat", "please", "look", "away", "for", "a", "2nd"], .privacy),
    ]
    private static let botPrefix = ["check", "out", "the"]
    private static let queryLimit = 75
    // At most 38 one-letter words separated by spaces, plus the prefix and "command".
    private static let windowSize = (queryLimit + 1) / 2 + botPrefix.count + 1

    private var words: [(word: String, time: TimeInterval)] = []
    private var recent: [(command: VoiceCommand, time: TimeInterval)] = []

    public init() {}

    public mutating func consume(_ text: String, at time: TimeInterval) -> [VoiceCommand] {
        words.removeAll { time - $0.time > 4 }
        recent.removeAll { time - $0.time >= 4 }
        let normalized = text.lowercased().filter { !"'’‘ʼ".contains($0) }
        var result: [VoiceCommand] = []

        for token in normalized.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" }) {
            guard token.count <= Self.queryLimit else {
                words.removeAll()
                continue
            }
            if words.count == Self.windowSize { words.removeFirst() }
            words.append((String(token), time))
            let command = completedCommand()
            if command != nil || token == "command" { words.removeAll(keepingCapacity: true) }
            guard let command, !recent.contains(where: { $0.command == command }) else { continue }
            // Bound bursts of distinct queries without blocking scene commands.
            if case .bot = command, recent.count >= 8 { continue }
            recent.append((command, time))
            result.append(command)
        }
        return result
    }

    private func completedCommand() -> VoiceCommand? {
        for (phrase, command) in Self.phrases {
            if words.suffix(phrase.count).elementsEqual(phrase, by: { $0.word == $1 }) {
                return command
            }
        }
        guard words.last?.word == "command" else { return nil }
        let preceding = words.dropLast().map(\.word)
        for start in preceding.indices.reversed() where preceding[start...].starts(with: Self.botPrefix) {
            let query = preceding[(start + Self.botPrefix.count)...].joined(separator: " ")
            guard !query.isEmpty, query.count <= Self.queryLimit else { return nil }
            return .bot(query)
        }
        return nil
    }
}

public enum CaptionFormatter {
    /// OBS encodes CEA-608 captions in 32-column rows. Prefer word boundaries,
    /// falling back to a hard wrap for identifiers and other long strings.
    public static func lines(_ text: String) -> [String] {
        let width = 32
        var printable = ""
        for character in text.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil) {
            switch character {
            case "’", "‘", "ʼ", "`": printable += "'"
            case "“", "”": printable += "\""
            case "…": printable += "..."
            case "—", "–", "‑", "−": printable += "-"
            default:
                if let ascii = character.asciiValue, (32...126).contains(ascii) {
                    printable.append(character)
                } else {
                    printable += " "
                }
            }
        }

        var rows: [String] = []
        var row = ""
        for var word in printable.split(separator: " ") {
            if !row.isEmpty && row.count + 1 + word.count > width {
                rows.append(row)
                row = ""
            }
            while word.utf8.count > width {
                rows.append(String(word.prefix(width)))
                word = word.dropFirst(width)
            }
            if !row.isEmpty { row += " " }
            row += word
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }
}
