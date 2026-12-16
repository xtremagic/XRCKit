import Foundation
@testable import XRCKit

/// Motion readings of a simulated remote. Values are given in the remote's axes; like the firmware, the
/// remote sends them in its sensor chip's axes.
extension SimulatedRemote {
    func sendAcceleration(_ value: XRCMotionVector) {
        send(MotionCodec.encode(MotionAxes.sensorAxes(from: value)), from: GATT.accelerometer)
    }

    func sendAcceleration(x: Double, y: Double, z: Double) {
        sendAcceleration(XRCMotionVector(x: x, y: y, z: z))
    }

    func sendRotationRate(x: Double, y: Double, z: Double) {
        send(MotionCodec.encode(MotionAxes.sensorAxes(from: XRCMotionVector(x: x, y: y, z: z))), from: GATT.gyroscope)
    }

    /// At rest in `position`: 1 g away from the ground.
    func rest(_ position: XRCOrientation.Position) {
        sendAcceleration(OrientationEstimator.axis(of: position) ?? .zero)
    }
}

extension SimulatedCentral {
    /// Times notifications of `attribute` were turned on or off.
    func notificationChanges(_ attribute: UUID, enabled: Bool) -> Int {
        notificationRequests.filter { $0.attribute == attribute && $0.enabled == enabled }.count
    }

    func isNotifying(_ attribute: UUID, on id: UUID) -> Bool {
        notifying[id]?.contains(attribute) == true
    }
}

/// Collects the values of one stream in the background.
@MainActor
final class StreamRecorder<Value: Sendable> {
    private(set) var received: [Value] = []
    private(set) var finished = false
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<Value>) {
        task = Task { @MainActor [weak self] in
            for await value in stream { self?.received.append(value) }
            self?.finished = true
        }
    }

    func cancel() { task?.cancel() }
}
