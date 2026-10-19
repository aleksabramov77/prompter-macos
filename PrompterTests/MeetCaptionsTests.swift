import Foundation
import Testing
@testable import Prompter

struct MeetCaptionAssemblerTests {
    let t0 = Date(timeIntervalSince1970: 1_000)

    private func caption(_ id: String, _ speaker: String, _ text: String, isSelf: Bool = false) -> MeetCaption {
        MeetCaption(id: id, speaker: speaker, text: text, isSelf: isSelf)
    }

    @Test func growingBlockStaysVolatileUntilQuiet() {
        var assembler = MeetCaptionAssembler()
        #expect(assembler.receive(caption("c1", "Kier Klimov", "So what"), at: t0)
            == [.volatile(name: "Kier Klimov", text: "So what")])
        #expect(assembler.receive(caption("c1", "Kier Klimov", "So what happens when"), at: t0.addingTimeInterval(0.5))
            == [.volatile(name: "Kier Klimov", text: "So what happens when")])
        #expect(assembler.tick(now: t0.addingTimeInterval(1.0)).isEmpty)
        #expect(assembler.tick(now: t0.addingTimeInterval(2.1))
            == [.final(name: "Kier Klimov", text: "So what happens when"), .clearVolatile])
        #expect(assembler.tick(now: t0.addingTimeInterval(5)).isEmpty)
    }

    @Test func unchangedTextGivesNoOutput() {
        var assembler = MeetCaptionAssembler()
        _ = assembler.receive(caption("c1", "Darya", "Let me show"), at: t0)
        #expect(assembler.receive(caption("c1", "Darya", "Let me  show"), at: t0.addingTimeInterval(0.3)).isEmpty)
    }

    @Test func continuationCommitsOnlyNewWords() {
        var assembler = MeetCaptionAssembler()
        _ = assembler.receive(caption("c1", "Darya", "We tested it"), at: t0)
        #expect(assembler.tick(now: t0.addingTimeInterval(2)) == [.final(name: "Darya", text: "We tested it"), .clearVolatile])

        #expect(assembler.receive(caption("c1", "Darya", "We tested it on staging"), at: t0.addingTimeInterval(3))
            == [.volatile(name: "Darya", text: "on staging")])
        #expect(assembler.tick(now: t0.addingTimeInterval(5)) == [.final(name: "Darya", text: "on staging"), .clearVolatile])
    }

    @Test func ownCaptionsAreIgnored() {
        var assembler = MeetCaptionAssembler()
        #expect(assembler.receive(caption("c1", "You", "The chip is locked", isSelf: true), at: t0).isEmpty)
        #expect(assembler.tick(now: t0.addingTimeInterval(5)).isEmpty)
        #expect(assembler.flush().isEmpty)
    }

    @Test func removedBlockIsCommittedAtOnce() {
        var assembler = MeetCaptionAssembler()
        _ = assembler.receive(caption("c1", "Kier Klimov", "Thanks, Darya"), at: t0)
        #expect(assembler.end(id: "c1") == [.final(name: "Kier Klimov", text: "Thanks, Darya"), .clearVolatile])
        #expect(assembler.end(id: "c1").isEmpty)
    }

    @Test func twoSpeakersCommitSeparatelyInOrder() {
        var assembler = MeetCaptionAssembler()
        _ = assembler.receive(caption("c1", "Kier Klimov", "Can you show mobile"), at: t0)
        #expect(assembler.receive(caption("c2", "Darya", "Sure, one second"), at: t0.addingTimeInterval(0.5))
            == [.volatile(name: "Darya", text: "Sure, one second")])

        #expect(assembler.tick(now: t0.addingTimeInterval(1.6))
            == [.final(name: "Kier Klimov", text: "Can you show mobile"), .volatile(name: "Darya", text: "Sure, one second")])
        #expect(assembler.tick(now: t0.addingTimeInterval(2.1))
            == [.final(name: "Darya", text: "Sure, one second"), .clearVolatile])
    }

    @Test func missingSpeakerNameIsNil() {
        var assembler = MeetCaptionAssembler()
        #expect(assembler.receive(caption("c1", "  ", "Hello everyone"), at: t0) == [.volatile(name: nil, text: "Hello everyone")])
    }

    @Test func shorterRewriteAfterCommitAddsNothing() {
        var assembler = MeetCaptionAssembler()
        _ = assembler.receive(caption("c1", "Kier Klimov", "one two three"), at: t0)
        _ = assembler.tick(now: t0.addingTimeInterval(2))
        #expect(assembler.receive(caption("c1", "Kier Klimov", "one two"), at: t0.addingTimeInterval(3)) == [.clearVolatile])
        #expect(assembler.tick(now: t0.addingTimeInterval(6)).isEmpty)
    }

    @Test func flushCommitsEverythingPending() {
        var assembler = MeetCaptionAssembler()
        _ = assembler.receive(caption("c1", "Kier Klimov", "First question"), at: t0)
        _ = assembler.receive(caption("c2", "Darya", "Second part"), at: t0.addingTimeInterval(0.2))
        #expect(assembler.flush() == [
            .final(name: "Kier Klimov", text: "First question"),
            .final(name: "Darya", text: "Second part"),
            .clearVolatile,
        ])
        #expect(assembler.flush().isEmpty)
    }
}

struct MeetCaptionsStatusTests {
    let t0 = Date(timeIntervalSince1970: 1_000)

    @Test func activeOnlyWithFreshHeartbeatAndCaptionsOn() {
        var status = MeetCaptionsStatus()
        #expect(!status.isConnected(now: t0))
        #expect(!status.isActive(now: t0))

        status.heartbeat(captionsOn: false, at: t0)
        #expect(status.isConnected(now: t0.addingTimeInterval(1)))
        #expect(!status.isActive(now: t0.addingTimeInterval(1)))

        status.heartbeat(captionsOn: true, at: t0)
        #expect(status.isActive(now: t0.addingTimeInterval(11)))
        #expect(!status.isActive(now: t0.addingTimeInterval(13)))
        #expect(!status.isConnected(now: t0.addingTimeInterval(13)))
    }

    @Test func captionCountsAsHeartbeatAndRemembersSpeaker() {
        var status = MeetCaptionsStatus()
        status.caption(from: "Kier Klimov", at: t0)
        #expect(status.isActive(now: t0.addingTimeInterval(1)))
        #expect(status.lastSpeaker == "Kier Klimov")
        status.caption(from: " ", at: t0)
        #expect(status.lastSpeaker == "Kier Klimov")
    }
}

struct MeetCaptionMessageTests {
    private func decode(_ json: String) -> MeetCaptionMessage? {
        MeetCaptionMessage.decode(Data(json.utf8))
    }

    @Test func decodesCaption() {
        #expect(decode(#"{"type":"caption","id":"c3","speaker":"Kier Klimov","text":"Hi all","self":false}"#)
            == .caption(MeetCaption(id: "c3", speaker: "Kier Klimov", text: "Hi all", isSelf: false)))
        #expect(decode(#"{"type":"caption","id":"c4","speaker":"Вы","text":"Привет","self":true}"#)
            == .caption(MeetCaption(id: "c4", speaker: "Вы", text: "Привет", isSelf: true)))
    }

    @Test func decodesEndAndStatus() {
        #expect(decode(#"{"type":"captionEnd","id":"c3"}"#) == .captionEnd(id: "c3"))
        #expect(decode(#"{"type":"status","captions":true}"#) == .status(captionsOn: true))
        #expect(decode(#"{"type":"status"}"#) == .status(captionsOn: false))
    }

    @Test func rejectsBrokenOrUnknownMessages() {
        #expect(decode("not json") == nil)
        #expect(decode("{}") == nil)
        #expect(decode(#"{"type":"caption","text":"no id"}"#) == nil)
        #expect(decode(#"{"type":"captionEnd"}"#) == nil)
        #expect(decode(#"{"type":"hello"}"#) == nil)
    }
}
