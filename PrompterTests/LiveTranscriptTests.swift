import Foundation
import Testing
@testable import Prompter

struct LiveTranscriptTests {
    let now = Date(timeIntervalSince1970: 0)

    @Test func volatileIsReplacedAndClearedByFinal() {
        var transcript = LiveTranscript()
        transcript.apply(speaker: .me, text: "We need", isFinal: false, at: now)
        transcript.apply(speaker: .me, text: "We need to", isFinal: false, at: now)
        #expect(transcript.volatile[.me] == "We need to")
        #expect(transcript.lines.isEmpty)

        transcript.apply(speaker: .me, text: "We need to talk.", isFinal: true, at: now)
        #expect(transcript.volatile[.me] == nil)
        #expect(transcript.lines.map(\.text) == ["We need to talk."])
    }

    @Test func currentUtteranceStopsAtOtherSpeaker() {
        var transcript = LiveTranscript()
        transcript.apply(speaker: .me, text: "Old line.", isFinal: true, at: now)
        transcript.apply(speaker: .partner, text: "What about the release?", isFinal: true, at: now)
        transcript.apply(speaker: .me, text: "The release is", isFinal: true, at: now)
        transcript.apply(speaker: .me, text: "blocked by", isFinal: false, at: now)
        #expect(transcript.currentUtterance(of: .me) == "The release is blocked by")
        #expect(transcript.currentUtterance(of: .partner).isEmpty)
    }

    @Test func recentContextRendersSpeakersAndTrims() {
        var transcript = LiveTranscript()
        for index in 0..<50 {
            transcript.apply(speaker: index.isMultiple(of: 2) ? .me : .partner, text: "Line number \(index).", isFinal: true, at: now)
        }
        let context = transcript.recentContext(maxCharacters: 100)
        #expect(context.count <= 100)
        #expect(context.hasSuffix("Partner: Line number 49."))
        #expect(context.contains("Me: Line number 48."))
    }

    @Test func partnerNameGoesToLinesAndContext() {
        var transcript = LiveTranscript()
        transcript.apply(speaker: .partner, text: "What about mobile?", isFinal: false, at: now, name: "Kier Klimov")
        #expect(transcript.volatileNames[.partner] == "Kier Klimov")
        #expect(transcript.recentContext() == "Kier Klimov (partner): What about mobile?")

        transcript.apply(speaker: .partner, text: "What about mobile?", isFinal: true, at: now, name: "Kier Klimov")
        #expect(transcript.volatileNames[.partner] == nil)
        #expect(transcript.lines.last?.displayName == "Kier Klimov")

        transcript.apply(speaker: .me, text: "It works on mobile too.", isFinal: true, at: now)
        #expect(transcript.lines.last?.displayName == "Я")
        #expect(transcript.recentContext() == "Kier Klimov (partner): What about mobile?\nMe: It works on mobile too.")
    }

    @Test func linesOfOldSessionsDecodeWithoutName() throws {
        let json = #"{"id":"2F1C7B8E-6E1D-4C8B-9D7A-0B8E6B1C2D3E","speaker":"partner","text":"Hello","date":0}"#
        let line = try JSONDecoder().decode(TranscriptLine.self, from: Data(json.utf8))
        #expect(line.name == nil)
        #expect(line.displayName == "Собеседник")
    }

    @Test func emptyFinalIsIgnored() {
        var transcript = LiveTranscript()
        transcript.apply(speaker: .partner, text: "  ", isFinal: true, at: now)
        #expect(transcript.lines.isEmpty)
    }

    @Test func tailDoesNotStartMidWord() {
        #expect(LiveTranscript.tail("alpha beta gamma", maxCharacters: 8) == "gamma")
        #expect(LiveTranscript.tail("short", maxCharacters: 10) == "short")
    }
}
