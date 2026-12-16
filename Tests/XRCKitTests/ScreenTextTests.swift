import Foundation
import Testing
@_spi(XRCMaintenance) @testable import XRCKit

/// Screen text values: what the remote can draw, checked without altering anything.
@Suite("Screen text values")
struct ScreenTextValueTests {
    @Test("Plain ASCII, line breaks and suit symbols; encoded with the remote's suit tokens")
    func parsing() throws {
        let text = try XRCScreenText("A♥ 10♠\nQ♣♦")
        #expect(text.elements == [.text("A"), .suit(.hearts), .text(" 10"), .suit(.spades), .lineBreak,
                                  .text("Q"), .suit(.clubs), .suit(.diamonds)])
        #expect(text.encoded == Data("A{H} 10{S}\nQ{C}{D}".utf8))
        #expect(text.description == "A♥ 10♠\nQ♣♦")
        #expect(text.byteCount == 18)
        #expect(!text.isBlank)
    }

    @Test("Suit symbols with a presentation selector are suits")
    func emojiPresentation() throws {
        #expect(try XRCScreenText("7\u{2665}\u{FE0F}").elements == [.text("7"), .suit(.hearts)])
        #expect(try XRCScreenText("7\u{2663}\u{FE0E}").elements == [.text("7"), .suit(.clubs)])
    }

    @Test("Characters the remote can't draw are refused, never replaced",
          arguments: ["é", "😀", "\t", "\r\n", "\r", "{", "}", "{H}", "♡", "€", "\u{7F}"])
    func refused(_ string: String) {
        #expect(throws: XRCError.self) { try XRCScreenText("A" + string) }
    }

    @Test("49 bytes at most, a suit counting 3")
    func length() throws {
        let longest = String(repeating: "x", count: 49)
        #expect(try XRCScreenText(longest).byteCount == 49)
        #expect(throws: XRCError.self) { try XRCScreenText(longest + "y") }
        let suits = String(repeating: "♠", count: 16)   // 48 bytes
        #expect(try XRCScreenText(suits + "1").byteCount == 49)
        #expect(throws: XRCError.self) { try XRCScreenText(suits + "♠") }
    }

    @Test("The error says why")
    func messages() {
        #expect(throws: XRCError.invalidArgument("the text takes 50 bytes; the remote accepts 49, a suit counting 3")) {
            try XRCScreenText(String(repeating: "x", count: 50))
        }
        do {
            _ = try XRCScreenText("café")
            Issue.record("accepted an accent")
        } catch {
            #expect(error.description.contains("é"))
        }
    }

    @Test("Blank: nothing to draw, sent as one space")
    func blank() throws {
        #expect(XRCScreenText.blank.isBlank)
        #expect(try XRCScreenText("").isBlank)
        #expect(try XRCScreenText("") == .blank)
        #expect(XRCScreenText.blank.encoded == Data(" ".utf8))
        #expect(XRCScreenText.blank.description.isEmpty)
        #expect(XRCScreenText.blank.byteCount == 0)
        #expect(!(try XRCScreenText(" ").isBlank))   // a space is a text, drawn as nothing
    }

    @Test("Elements: adjacent texts merged, empty texts dropped, line breaks in text accepted")
    func elements() throws {
        let text = try XRCScreenText([.text("A"), .text(""), .text("B\nC"), .suit(.diamonds), .lineBreak])
        #expect(text.elements == [.text("AB"), .lineBreak, .text("C"), .suit(.diamonds), .lineBreak])
        #expect(text == (try XRCScreenText("AB\nC♦\n")))
        #expect(throws: XRCError.self) { try XRCScreenText([.text("A♥")]) }   // suits go in .suit
        #expect(throws: XRCError.self) { try XRCScreenText([.text("{S}")]) }
    }

    @Test("Conversion on request: accents, ligatures and typographic punctuation become ASCII",
          arguments: [
            ("Prédiction", "Prediction"), ("Élodie", "Elodie"), ("cœur", "coeur"), ("l’as", "l'as"),
            ("ÇA VA ?", "CA VA ?"), ("Straße", "Strasse"), ("Øre ﬁn", "Ore fin"), ("“A” «B» ‘C’", "\"A\" \"B\" 'C'"),
            ("1–2 — 3", "1-2 - 3"), ("Wait…", "Wait..."), ("e\u{301}", "e"), ("A\u{00A0}B\u{202F}C", "A B C"),
          ])
    func conversion(_ input: String, _ expected: String) throws {
        #expect(try XRCScreenText(converting: input).description == expected)
        #expect(throws: XRCError.self) { try XRCScreenText(input) }   // never converted by default
    }

    @Test("Conversion keeps the suits and line breaks; outlined suits and other separators become them")
    func conversionKeepsSuits() throws {
        let text = try XRCScreenText(converting: "Dame ♥ ♡\r\nRoi\u{2028}♣\u{FE0F}\t♤")
        #expect(text.elements == [.text("Dame "), .suit(.hearts), .text(" "), .suit(.hearts), .lineBreak,
                                  .text("Roi"), .lineBreak, .suit(.clubs), .text(" "), .suit(.spades)])
        #expect(try XRCScreenText(converting: "A♥ 10♠") == (try XRCScreenText("A♥ 10♠")))
    }

    @Test("Conversion still refuses characters without an ASCII equivalent",
          arguments: ["😀", "€", "{", "}", "{H}", "日本", "\u{7F}", "½"])
    func conversionRefused(_ string: String) {
        #expect(throws: XRCError.self) { try XRCScreenText(converting: "A" + string) }
    }

    @Test("The size is checked after the conversion")
    func conversionLength() throws {
        let fortySix = String(repeating: "x", count: 46)
        #expect(try XRCScreenText(converting: fortySix + "…").byteCount == 49)
        #expect(throws: XRCError.self) { try XRCScreenText(converting: fortySix + "œœ") }   // 50 bytes once spelled out
        do {
            _ = try XRCScreenText(converting: "A😀")
            Issue.record("accepted an emoji")
        } catch {
            #expect(error.description.contains("no ASCII equivalent"))
        }
    }

    @Test("Card suits: symbols and descriptions")
    func suits() {
        #expect(XRCCardSuit.allCases.map(\.symbol) == ["♠", "♥", "♦", "♣"])
        #expect(XRCCardSuit.allCases.map(\.description) == ["spades", "hearts", "diamonds", "clubs"])
    }
}

/// Screen commands on simulated remotes, with the world's manual clock for the spacing between texts.
@MainActor
@Suite("Screen commands")
struct ScreenCommandTests {
    private func connected(_ firmware: SimulatedFirmware = .v22()) async throws -> (Harness, SimulatedRemote) {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: firmware)
        let h = Harness(world: world)
        h.remote.identifyPulseInterval = .milliseconds(5)
        h.remote.identifyDisplayDuration = .milliseconds(30)
        try await h.select(a)
        return (h, a)
    }

    private func screenWrites(_ h: Harness) -> [String] {
        h.central.writes.filter { $0.attribute == GATT.screenText }.map { String(decoding: $0.data, as: UTF8.self) }
    }

    /// Starts `showText` in its own task; the result is nil on success.
    private func show(_ text: XRCScreenText, on remote: XRCRemote) -> Task<XRCError?, Never> {
        Task { @MainActor () -> XRCError? in
            do throws(XRCError) { try await remote.showText(text); return nil } catch { return error }
        }
    }

    @Test("A text is written with suit tokens, on 2.1.x and 2.2 alike; clearing writes one space",
          arguments: [SimulatedFirmware.v22(), .legacy212])
    func showAndClear(firmware: SimulatedFirmware) async throws {
        let (h, _) = try await connected(firmware)
        #expect(h.remote.lastScreenText == nil)
        let text = try XRCScreenText("A♥\n10♣")
        try await h.remote.showText(text)
        #expect(screenWrites(h) == ["A{H}\n10{C}"])
        #expect(h.remote.lastScreenText == text)
        await h.advance(.milliseconds(200))
        try await h.remote.clearScreen()
        #expect(screenWrites(h) == ["A{H}\n10{C}", " "])
        #expect(h.remote.lastScreenText == .blank)
    }

    @Test("Refused without a selection, a connection or a screen")
    func refusals() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .v22(features: SimulatedFirmware.allFeatures & ~CapabilitiesRecord.screenText))
        let h = Harness(world: world)
        await #expect(throws: XRCError.noSelection) { try await h.remote.showText(.blank) }
        try await h.select(a)
        await #expect(throws: XRCError.unsupported(.screenText)) { try await h.remote.showText(.blank) }
        a.leaveRange()
        await h.settle()
        await #expect(throws: XRCError.notConnected) { try await h.remote.clearScreen() }
        #expect(screenWrites(h).isEmpty)
    }

    @Test("Texts are written at least 200 ms apart")
    func spacing() async throws {
        let (h, _) = try await connected()
        try await h.remote.showText(XRCScreenText("1"))
        let second = show(try XRCScreenText("2"), on: h.remote)
        await h.settle()
        #expect(screenWrites(h) == ["1"])
        await h.advance(.milliseconds(199))
        #expect(screenWrites(h) == ["1"])
        await h.advance(.milliseconds(1))
        #expect(screenWrites(h) == ["1", "2"])
        #expect(await second.value == nil)
        #expect(h.remote.lastScreenText == (try XRCScreenText("2")))
    }

    @Test("The latest waiting text wins; the one it replaces throws superseded")
    func latestWins() async throws {
        let (h, _) = try await connected()
        try await h.remote.showText(XRCScreenText("A"))
        let b = show(try XRCScreenText("B"), on: h.remote)
        await h.settle()
        let c = show(try XRCScreenText("C"), on: h.remote)
        await h.settle()
        #expect(await b.value == .superseded)
        let d = show(try XRCScreenText("D"), on: h.remote)
        await h.settle()
        #expect(await c.value == .superseded)
        await h.advance(.milliseconds(200))
        #expect(await d.value == nil)
        #expect(screenWrites(h) == ["A", "D"])
        #expect(h.remote.lastScreenText == (try XRCScreenText("D")))
    }

    @Test("A disconnection fails the waiting text; nothing is replayed after reconnection")
    func disconnection() async throws {
        let (h, a) = try await connected()
        try await h.remote.showText(XRCScreenText("A"))
        let waiting = show(try XRCScreenText("B"), on: h.remote)
        await h.settle()
        a.leaveRange()
        await h.settle()
        #expect(await waiting.value == .notConnected)
        #expect(h.remote.lastScreenText == nil)
        a.returnToRange()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        await h.advance(.seconds(1))
        #expect(screenWrites(h) == ["A"])
        #expect(h.remote.lastScreenText == nil)
        // The new connection writes at once: the spacing belongs to the old one.
        try await h.remote.showText(XRCScreenText("C"))
        #expect(screenWrites(h) == ["A", "C"])
    }

    @Test("Cancelling the calling task withdraws a waiting text")
    func cancellation() async throws {
        let (h, _) = try await connected()
        try await h.remote.showText(XRCScreenText("A"))
        let waiting = show(try XRCScreenText("B"), on: h.remote)
        await h.settle()
        waiting.cancel()
        #expect(await waiting.value == .cancelled)
        await h.advance(.milliseconds(400))
        #expect(screenWrites(h) == ["A"])
        #expect(h.remote.lastScreenText == (try XRCScreenText("A")))
    }

    @Test("A failed write throws and keeps the last accepted text")
    func failure() async throws {
        let (h, a) = try await connected()
        try await h.remote.showText(XRCScreenText("A"))
        await h.advance(.milliseconds(200))
        a.nextWriteError = .communicationFailed("ATT error 14")
        await #expect(throws: XRCError.communicationFailed("ATT error 14")) {
            try await h.remote.showText(XRCScreenText("B"))
        }
        #expect(h.remote.lastScreenText == (try XRCScreenText("A")))
        await h.advance(.milliseconds(200))
        try await h.remote.showText(XRCScreenText("B"))
        #expect(h.remote.lastScreenText == (try XRCScreenText("B")))
    }

    @Test("identify() shows the name, then clears it; lastScreenText follows")
    func identify() async throws {
        let (h, a) = try await connected()
        a.finishesVibrationsAutomatically = true
        try await h.remote.identify()
        #expect(h.remote.lastScreenText == (try XRCScreenText("XRC-0001")))
        try await Task.sleep(for: .milliseconds(300))
        await h.settle()
        #expect(screenWrites(h) == ["XRC-0001", " "])
        #expect(h.remote.lastScreenText == .blank)
    }

    @Test("A text sent after identify() keeps its place: the name isn't cleared over it")
    func textAfterIdentify() async throws {
        let (h, a) = try await connected()
        a.finishesVibrationsAutomatically = true
        try await h.remote.identify()
        let text = show(try XRCScreenText("7♥"), on: h.remote)
        try await Task.sleep(for: .milliseconds(300))   // identify's clear is due, a text is waiting
        await h.advance(.milliseconds(500))             // the spacing and identify's three pulses
        #expect(await text.value == nil)
        try await Task.sleep(for: .milliseconds(60))
        await h.settle()
        #expect(screenWrites(h) == ["XRC-0001", "7{H}"])
        #expect(h.remote.lastScreenText == (try XRCScreenText("7♥")))
    }

    @Test("A text waits for the end of a vibration requested through XRCKit, as the remote reports it")
    func vibrationHoldsText() async throws {
        let (h, a) = try await connected()
        try await h.remote.vibrate(XRCVibration(duration: .milliseconds(600)))
        let text = show(try XRCScreenText("K♠"), on: h.remote)
        await h.advance(.milliseconds(700))
        #expect(screenWrites(h).isEmpty)
        a.finishVibration()
        await h.settle()
        #expect(await text.value == nil)
        #expect(screenWrites(h) == ["K{S}"])
        // A vibration requested while a text waits for its spacing holds it too.
        let next = show(try XRCScreenText("Q♦"), on: h.remote)
        await h.advance(.milliseconds(100))
        try await h.remote.vibrate(XRCVibration(duration: .milliseconds(400)))
        await h.advance(.milliseconds(400))
        #expect(screenWrites(h) == ["K{S}"])
        a.finishVibration()
        await h.settle()
        #expect(await next.value == nil)
        #expect(screenWrites(h) == ["K{S}", "Q{D}"])
    }

    @Test("Without an end report, a text waits until XRCKit's time limit")
    func textAfterTimeLimit() async throws {
        let (h, a) = try await connected()
        a.reportsPlaybackEnd = false
        try await h.remote.vibrate(XRCVibration(duration: .milliseconds(600)))
        let text = show(try XRCScreenText("K♠"), on: h.remote)
        // 600 ms, the 20 ms final pulse of a remote without silent pauses, and the 1 s margin.
        await h.advance(.milliseconds(1619))
        #expect(screenWrites(h).isEmpty)
        await h.advance(.milliseconds(1))
        #expect(await text.value == nil)
        #expect(screenWrites(h) == ["K{S}"])
        #expect(h.remote.haptics.lastPlayback?.end == .notReported)
    }

    @Test("A maintenance session refuses texts; its own screen writes make lastScreenText unknown")
    func maintenance() async throws {
        let (h, _) = try await connected()
        try await h.remote.showText(XRCScreenText("A"))
        let waiting = show(try XRCScreenText("B"), on: h.remote)
        await h.settle()
        let session = try await h.remote.beginMaintenanceSession()
        await h.advance(.milliseconds(200))
        #expect(await waiting.value == .busy)
        await #expect(throws: XRCError.busy) { try await h.remote.showText(XRCScreenText("C")) }
        try await session.write(Data("X".utf8), to: GATT.screenText)
        #expect(h.remote.lastScreenText == nil)
        session.end()
        await h.settle()
        #expect(screenWrites(h) == ["A", "X"])
    }

    @Test("A remote released while a text waits: the call ends, nothing leaks")
    func release() async throws {
        var h: Harness? = try await connected().0
        try await h!.remote.showText(XRCScreenText("A"))
        let waiting = show(try XRCScreenText("B"), on: h!.remote)
        await h!.settle()
        h!.remote.disconnect()
        await h!.settle()
        #expect(await waiting.value == .notConnected)
        weak let remote = h!.remote
        let clock = h!.world.clock
        h = nil
        await Task.yield()
        #expect(remote == nil)
        #expect(clock.sleeperCount == 0)
    }
}
