import Foundation
import Testing
@testable import XRCDemo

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

    @Test func instantsMapToDates() {
        let now = ContinuousClock.now
        let nowDate = Date(timeIntervalSince1970: 1_000)
        let earlier = now - .milliseconds(250)
        #expect(abs(earlier.date(now: now, nowDate: nowDate).timeIntervalSince1970 - 999.75) < 0.000_1)
        #expect(Duration.milliseconds(1499).milliseconds == 1499)
    }
}
