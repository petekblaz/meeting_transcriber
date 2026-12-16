import Foundation
import Observation

/// Builds readable transcript segments from the two token streams (me + others).
@MainActor @Observable
final class LiveTranscript {
    private(set) var segments: [TranscriptSegment] = []
    /// Words that are still being recognised (may change), per source.
    private(set) var partial: [AudioSource: String] = [:]

    /// The segment each source is currently appending to.
    private var openSegment: [AudioSource: UUID] = [:]
    private let maxGapMs = 1500

    init(segments: [TranscriptSegment] = []) {
        self.segments = segments
    }

    func apply(final tokens: [SonioxSession.Token], partial partialTokens: [SonioxSession.Token], source: AudioSource) {
        for token in tokens {
            if token.text == "<end>" {
                openSegment[source] = nil
                continue
            }
            if let id = openSegment[source], let index = segments.firstIndex(where: { $0.id == id }),
               segments[index].speaker == token.speaker,
               token.startMs - segments[index].endMs < maxGapMs {
                segments[index].text += token.text
                segments[index].endMs = token.endMs
            } else {
                let text = token.text.drop(while: \.isWhitespace)
                guard !text.isEmpty else { continue }
                let segment = TranscriptSegment(source: source, speaker: token.speaker,
                                                startMs: token.startMs, endMs: token.endMs,
                                                text: String(text), language: token.language)
                // Keep segments in time order; new ones are almost always at the end.
                var insertAt = segments.endIndex
                while insertAt > 0, segments[insertAt - 1].startMs > segment.startMs { insertAt -= 1 }
                segments.insert(segment, at: insertAt)
                openSegment[source] = segment.id
            }
        }
        partial[source] = partialTokens.filter { $0.text != "<end>" }.map(\.text).joined()
            .trimmingCharacters(in: .whitespaces)
    }

    func clearPartial() { partial = [:] }
}

extension [TranscriptSegment] {
    /// Plain-text transcript used for the LLM and transcript.md.
    func formatted(myName: String) -> String {
        map { "[\($0.startMs.timestampString)] \($0.speakerName(myName: myName)): \($0.text.trimmingCharacters(in: .whitespaces))" }
            .joined(separator: "\n")
    }
}
