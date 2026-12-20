#if os(iOS)
import Charts
import SwiftUI
import XRCKit

/// X, Y and Z over the last seconds. Reads its sensor's frame itself: a new frame (at most 10 per second)
/// redraws this chart only.
struct MotionChart: View {
    let history: MotionChartHistory
    let sensor: MotionChartHistory.Sensor
    let unit: String

    var body: some View {
        let frame = history.frame(sensor)
        Chart {
            // One vectorized plot for the three series (iOS 18): drawn like a line mark per reading, for less work.
            LinePlot(Sample.all(frame), x: .value("Time", \.time), y: .value(unit, \.value),
                     series: .value("Axis", \.axis))
                .foregroundStyle(by: .value("Axis", \.axis))
                .interpolationMethod(.linear)
        }
        .chartForegroundStyleScale(["X": Color.red, "Y": Color.green, "Z": Color.blue])
        .chartXScale(domain: 0...MotionMonitor.window)
        .chartXAxis {
            AxisMarks(values: .stride(by: 2)) { value in
                AxisGridLine()
                AxisValueLabel { if let seconds = value.as(Double.self) { Text("\(Int(seconds)) s") } }
            }
        }
        .chartYAxisLabel(unit)
        .chartPlotStyle { $0.clipped() }
        .chartLegend(position: .top, alignment: .leading)
        .accessibilityLabel("Chart of X, Y and Z over the last \(Int(MotionMonitor.window)) seconds")
    }

    enum Axis: CaseIterable {
        case x, y, z
        var name: String { self == .x ? "X" : self == .y ? "Y" : "Z" }
        func value(of vector: XRCMotionVector) -> Double { self == .x ? vector.x : self == .y ? vector.y : vector.z }
    }

    /// One value of one axis, its time from the start of the window: X's readings, then Y's, then Z's.
    struct Sample {
        let time: Double
        let value: Double
        let axis: String

        static func all(_ frame: MotionChartHistory.Frame) -> [Sample] {
            var samples: [Sample] = []
            samples.reserveCapacity(frame.points.count * Axis.allCases.count)
            for axis in Axis.allCases {
                let name = axis.name
                for point in frame.points {
                    samples.append(Sample(time: point.time - frame.start, value: axis.value(of: point.value),
                                          axis: name))
                }
            }
            return samples
        }
    }
}
#endif
