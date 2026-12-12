import Foundation

/// Command matching needs the complete hypothesis. A CEA-608 viewer needs
/// only the words that have not already been displayed.
public struct Transcript: Sendable {
    public let text: String
    public let isFinal: Bool
    public let caption: String

    public init(text: String, isFinal: Bool, caption: String) {
        self.text = text
        self.isFinal = isFinal
        self.caption = caption
    }
}

struct CaptionProgress {
    private var previous: [String] = []
    private var previousEnd: TimeInterval = -.infinity
    private var displayed = 0

    mutating func update(_ text: String, through end: TimeInterval, final: Bool) -> Transcript {
        // Apple replaces the whole provisional phrase, sometimes several
        // times for the same audio. Only publish a prefix after it survives
        // another audio chunk, or when the phrase ends.
        defer { if final { self = CaptionProgress() } }
        let words = text.split(whereSeparator: \.isWhitespace)
        var through = 0
        if final || text.last.map({ ".!?".contains($0) }) == true {
            through = words.count
        } else {
            let current = words.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
            if end - previousEnd >= 0.25 {
                let same = zip(previous, current).prefix { $0 == $1 }.count
                let stable = min(same, words.count - 1)
                if stable - displayed >= 4 { through = stable }
                previousEnd = end
                previous = current
            } else if end == previousEnd {
                previous = current
            }
        }
        var caption = ""
        if through > displayed {
            caption = words[displayed..<through].joined(separator: " ")
            displayed = through
        }
        return Transcript(text: text, isFinal: final, caption: caption)
    }
}
