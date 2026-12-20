import AppKit
import QuartzCore
import SwiftUI

enum TrafficPlot {
    private static let tiersKB: [Double] = [
        16, 32, 64, 128, 256, 512, 1024, 2048, 5120, 10240,
        25600, 51200, 102400, 256000, 512000, 1048576
    ]

    static func ceiling(_ samples: [TrafficSample]) -> Double {
        let peak = samples.reduce(Int64(0)) { max($0, $1.up, $1.down) }
        let target = Double(peak) * 1.15 / 1024
        return (tiersKB.first { $0 >= target } ?? target) * 1024
    }

    static func index(at x: CGFloat, width: CGFloat, count: Int) -> Int? {
        guard width > 0, count > 1, x >= 0, x <= width else { return nil }
        return Int((x / width * CGFloat(count - 1)).rounded())
    }

    /// Horizontal tangents at extrema prevent a smooth curve from suggesting phantom spikes.
    static func curve(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for index in 1..<points.count {
            let a = points[index - 1], b = points[index]
            let before = points[max(0, index - 2)], after = points[min(points.count - 1, index + 1)]
            let dx = (b.x - a.x) / 3
            let start = (a.y - before.y) * (b.y - a.y) > 0 ? (b.y - before.y) / 6 : 0
            let end = (after.y - b.y) * (b.y - a.y) > 0 ? (after.y - a.y) / 6 : 0
            let range = min(a.y, b.y)...max(a.y, b.y)
            path.addCurve(to: b,
                          control1: CGPoint(x: a.x + dx, y: min(range.upperBound, max(range.lowerBound, a.y + start))),
                          control2: CGPoint(x: b.x - dx, y: min(range.upperBound, max(range.lowerBound, b.y - end))))
        }
        return path
    }

    static func area(_ curve: Path, from start: CGFloat, to end: CGFloat, baseline: CGFloat) -> Path {
        var path = curve
        path.addLine(to: CGPoint(x: end, y: baseline))
        path.addLine(to: CGPoint(x: start, y: baseline))
        path.closeSubpath()
        return path
    }
}

struct FluidThroughputChart: View {
    let samples: [TrafficSample]
    let hoveredIndex: Int?
    let onHoverIndexChange: (Int?) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func label(_ value: Double) -> String {
        if value >= 1024 * 1024 {
            let mb = value / (1024 * 1024)
            return String(format: mb >= 10 ? "%.0f MB/s" : "%.1f MB/s", mb)
        }
        return String(format: "%.0f KB/s", value / 1024)
    }

    var body: some View {
        let scale = TrafficPlot.ceiling(samples)
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 66)
            let height = max(1, geometry.size.height - 16)
            ZStack(alignment: .topLeading) {
                ForEach(0..<3) { index in
                    let fraction = CGFloat(index) / 2
                    let y = fraction * height
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: width, y: y))
                    }
                    .stroke(.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 0.6, dash: index == 2 ? [] : [3, 4]))
                    Text(verbatim: label(scale * (1 - fraction)))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(width: 60, height: 16, alignment: .trailing)
                        .offset(x: width + 6, y: y - 8)
                }

                Waveform(samples: samples, ceiling: scale, animate: !reduceMotion && hoveredIndex == nil)
                    .frame(width: width, height: height)
                    .allowsHitTesting(false)

                if let index = hoveredIndex, samples.count > 1, samples.indices.contains(index) {
                    let sample = samples[index]
                    let x = width * CGFloat(index) / CGFloat(samples.count - 1)
                    Path { path in
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: height))
                    }
                    .stroke(.primary.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    marker(.indigo).position(x: x, y: height * (1 - Double(sample.up) / scale))
                    marker(.cyan).position(x: x, y: height * (1 - Double(sample.down) / scale))
                }
            }
            .frame(width: geometry.size.width, height: height, alignment: .topLeading)
            .padding(.vertical, 8)
            .contentShape(.rect)
            .onContinuousHover { phase in
                let index: Int?
                switch phase {
                case .active(let location):
                    index = TrafficPlot.index(at: location.x, width: width, count: samples.count)
                case .ended:
                    index = nil
                }
                if index != hoveredIndex { onHoverIndexChange(index) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("最近 60 秒上下行速度")
    }

    private func marker(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 7, height: 7)
            .background(Circle().fill(color.opacity(0.25)).padding(-3))
    }
}

private struct Waveform: NSViewRepresentable {
    let samples: [TrafficSample]
    let ceiling: Double
    let animate: Bool

    func makeNSView(context: Context) -> PlotView { PlotView() }

    func updateNSView(_ view: PlotView, context: Context) {
        view.update(samples, ceiling: ceiling, animate: animate,
                    down: Color.cyan.resolve(in: context.environment).cgColor,
                    up: Color.indigo.resolve(in: context.environment).cgColor)
    }

    /// Only the two paths and their masks change once per sample. Core Animation handles
    /// interpolation without asking SwiftUI to lay out text or rebuild a Canvas every frame.
    final class PlotView: NSView {
        private let down = Series(dashed: false)
        private let up = Series(dashed: true)
        private var samples: [TrafficSample] = []
        private var ceiling: Double = 1
        private var renderedSize: CGSize = .zero
        override var isFlipped: Bool { true }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            for series in [up, down] {
                layer?.addSublayer(series.fill)
                layer?.addSublayer(series.stroke)
            }
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            if bounds.size != renderedSize { drawSeries(animate: false) }
        }

        func update(_ newSamples: [TrafficSample], ceiling: Double, animate: Bool, down: CGColor, up: CGColor) {
            self.down.setColor(down)
            self.up.setColor(up)
            if !animate {
                self.down.stop()
                self.up.stop()
            }
            guard newSamples.last?.id != samples.last?.id || self.ceiling != ceiling else { return }
            let consecutive = newSamples.count > 1 && newSamples.count == samples.count
                && newSamples[newSamples.count - 2].id == samples.last?.id
            self.samples = newSamples
            self.ceiling = ceiling
            drawSeries(animate: animate && consecutive && window?.occlusionState.contains(.visible) == true)
        }

        private func drawSeries(animate: Bool) {
            renderedSize = bounds.size
            guard !bounds.isEmpty, samples.count > 1 else { return }
            let step = bounds.width / CGFloat(samples.count - 1)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (series, key) in [(down, \TrafficSample.down), (up, \TrafficSample.up)] {
                let points = samples.enumerated().map { index, sample in
                    CGPoint(x: CGFloat(index) * step, y: bounds.height * (1 - Double(sample[keyPath: key]) / ceiling))
                }
                series.draw(points, in: bounds, animate: animate)
            }
            CATransaction.commit()
        }
    }

    @MainActor
    private final class Series {
        let stroke = CAShapeLayer()
        let fill = CAGradientLayer()
        private let mask = CAShapeLayer()
        private var previous: [CGPoint] = []

        init(dashed: Bool) {
            stroke.fillColor = nil
            stroke.lineWidth = dashed ? 1.6 : 2.1
            stroke.lineCap = .round
            stroke.lineJoin = .round
            if dashed { stroke.lineDashPattern = [4, 3] }
            fill.mask = mask
            fill.opacity = dashed ? 0.14 : 0.32
        }

        func setColor(_ color: CGColor) {
            guard stroke.strokeColor != color else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            stroke.strokeColor = color
            fill.colors = [color, color.copy(alpha: 0)!]
            CATransaction.commit()
        }

        func stop() {
            stroke.removeAnimation(forKey: "slide")
            mask.removeAnimation(forKey: "slide")
        }

        func draw(_ points: [CGPoint], in bounds: CGRect, animate: Bool) {
            fill.frame = bounds
            mask.frame = bounds
            stroke.frame = bounds
            stop()
            let line = TrafficPlot.curve(points)
            stroke.path = line.cgPath
            mask.path = TrafficPlot.area(line, from: 0, to: bounds.width, baseline: bounds.height).cgPath

            if animate, previous.count == points.count, let first = previous.first, let last = previous.last {
                // Match the path element counts. Slide the oldest sample off the left edge
                // while the newest segment grows from the previous endpoint.
                let start = TrafficPlot.curve(previous + [last])
                let left = CGPoint(x: -points[1].x, y: first.y)
                let end = TrafficPlot.curve([left] + points)
                slide(stroke, from: start, to: end)
                slide(mask, from: TrafficPlot.area(start, from: 0, to: bounds.width, baseline: bounds.height),
                      to: TrafficPlot.area(end, from: left.x, to: bounds.width, baseline: bounds.height))
            }
            previous = points
        }

        private func slide(_ layer: CAShapeLayer, from: Path, to: Path) {
            let animation = CABasicAnimation(keyPath: "path")
            animation.fromValue = from.cgPath
            animation.toValue = to.cgPath
            animation.duration = 0.32
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(animation, forKey: "slide")
        }
    }
}
