#if os(iOS)
import Foundation
import Testing
import XRCKit
@testable import XRCKitUI

@MainActor
struct EventLogTests {
    @Test func keepsTheNewestEntries() {
        let log = EventLog(capacity: 3)
        for index in 1...5 { log.append(.event, "Tap \(index)") }
        #expect(log.entries.map(\.title) == ["Tap 3", "Tap 4", "Tap 5"])
        #expect(log.droppedCount == 2)
        #expect(Set(log.entries.map(\.id)).count == 3)
    }

    @Test func clearEmptiesTheLog() {
        let log = EventLog(capacity: 3)
        log.append(.connection, "Connected")
        log.clear()
        #expect(log.entries.isEmpty)
        #expect(log.droppedCount == 0)
    }

    @Test func textSaysTimesAreReceptionTimes() {
        let log = EventLog(capacity: 10)
        let date = Date(timeIntervalSince1970: 0)
        log.append(.event, "Button pressed", details: ["#4"], date: date)
        let text = log.text(header: ["XRCDemo test"])
        #expect(text.hasPrefix("XRCDemo test\nTimes are reception times"))
        #expect(text.contains("Button pressed  ·  #4"))
    }

    @Test func tapModeIsExclusiveByDefaultAndChangesAreLogged() {
        let model = XRCDashboardModel(log: EventLog(capacity: 10))
        #expect(model.tapMode == .exclusive)
        model.tapMode = .immediate
        model.tapMode = .immediate   // no change, no entry
        #expect(model.log.entries.filter { $0.title.hasPrefix("Tap mode") }.map(\.title) == ["Tap mode: Immediate"])
        #expect(XRCTapMode.allCases.allSatisfy { !$0.summary.isEmpty })
    }

    @Test func instantsMapToDates() {
        let now = ContinuousClock.now
        let nowDate = Date(timeIntervalSince1970: 1_000)
        let earlier = now - .milliseconds(250)
        #expect(abs(earlier.date(now: now, nowDate: nowDate).timeIntervalSince1970 - 999.75) < 0.000_1)
        #expect(Duration.milliseconds(1499).milliseconds == 1499)
    }
}

@MainActor
struct ScreenDraftTests {
    @Test func draftIsCheckedNotAltered() {
        let model = XRCDashboardModel()
        model.screenDraft = "A"
        model.insertSuit(.hearts)
        model.insertLineBreak()
        model.screenDraft += "10"
        model.insertSuit(.clubs)
        #expect(model.screenDraft == "A♥\n10♣")
        #expect(model.draftScreenText?.byteCount == 10)
        #expect(model.draftProblem == nil)

        model.screenDraft = "Café"
        #expect(model.draftScreenText == nil)
        #expect(model.draftProblem?.contains("é") == true)
        #expect(model.screenDraft == "Café")
    }

    @Test func conversionIsExplicit() {
        let model = XRCDashboardModel()
        model.screenDraft = "Élodie’s cœur ♥"
        #expect(model.draftScreenText == nil)
        #expect(!model.draftWasConverted)
        model.convertsScreenDraft = true
        #expect(model.draftScreenText?.description == "Elodie's coeur ♥")
        #expect(model.draftWasConverted)
        #expect(model.screenDraft == "Élodie’s cœur ♥")   // the typed text is kept
        model.screenDraft = "A😀"
        #expect(model.draftScreenText == nil)
        #expect(model.draftProblem?.contains("no ASCII equivalent") == true)
    }

    @Test func textWithoutARemoteIsLoggedAsFailed() async {
        let model = XRCDashboardModel()
        model.screenDraft = "7♦"
        await model.showDraft()
        #expect(model.requestedScreenContent == .text(try! XRCScreenText("7♦")))
        #expect(model.log.entries.last?.title == "Text failed")
        #expect(model.log.entries.last?.details.first == "\u{201C}7♦\u{201D}")
        #expect(model.commandError != nil)
    }

    @Test func imageWithoutARemoteIsLoggedAsFailed() async throws {
        let model = XRCDashboardModel()
        await model.screenImageEditor.waitForPreparation()
        let image = try #require(model.screenImageEditor.image)
        await model.sendImage()
        #expect(model.requestedScreenContent == .image(image))
        #expect(model.log.entries.last?.title == "Image failed")
        #expect(model.log.entries.last?.details.first == "Playing Card")
        #expect(model.commandError != nil)
    }
}

@MainActor
struct ScreenConversionPreviewTests {
    @Test func previewSaysConvertedOnlyWhenTheTextChanged() {
        let model = XRCDashboardModel(log: EventLog(capacity: 10))
        model.convertsScreenDraft = true
        model.screenDraft = "A\u{2665}\u{FE0F}"
        #expect(model.draftScreenText != nil)
        #expect(!model.draftWasConverted)
        model.screenDraft = "\u{C9}LODIE"
        #expect(model.draftWasConverted)
    }
}
#endif
