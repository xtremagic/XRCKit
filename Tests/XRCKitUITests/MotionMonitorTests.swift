#if os(iOS)
import Testing
import XRCKit
@testable import XRCKitUI

@MainActor
struct MotionMonitorTests {
    private func settle() async {
        for _ in 0..<40 { await Task.yield() }
    }

    @Test func switchesAskXRCKitAndStopWithTheLastStream() async {
        let model = XRCDashboardModel(log: EventLog(capacity: 10))
        let monitor = model.motion
        #expect(monitor.accelerometerState == .off)
        // The Motion tab in use: its sensors run only then.
        model.activity.selectedTab = .motion
        model.activityChanged()
        #expect(monitor.isActive)

        monitor.isAccelerometerOn = true
        await settle()
        // No remote: XRCKit keeps the request and waits; nothing is shown as a reading.
        #expect(monitor.accelerometerState == .waiting)
        #expect(monitor.acceleration == nil)
        #expect(monitor.orientation == nil)
        #expect(monitor.accelerations.isEmpty)

        monitor.isAccelerometerOn = false
        await settle()
        #expect(monitor.accelerometerState == .off)
        #expect(monitor.gyroscopeState == .off)
    }
}
#endif
