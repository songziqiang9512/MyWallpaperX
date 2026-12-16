//
//  SystemAudioOverlaySpectrumAnalyzer.swift
//  MyWallpaperX
//

import Foundation

/// Video/overlay 的 typed projection。
///
/// 只投影共享分析器已完成分贝响应与平滑的最终高度；不持有FFT、自动增益
/// 或第二套包络。Web共用显示尺度，灵敏度是Video绘制的静态风格。
nonisolated final class SystemAudioOverlaySpectrumAnalyzer {
    private let barCount: Int
    private let projection: [Bar]
    private var gain: Float = 1

    init(barCount: Int) {
        precondition(barCount > 0)
        self.barCount = barCount
        let count = SystemAudioSceneSpectrumAnalyzer.extendedBandCount
        projection = Self.prepareBars(inputCount: count, barCount: barCount, width: Double(count) / Double(barCount))
    }

    func updateConfiguration(
        style: SystemAudioSpectrumStyle,
        sensitivity: SystemAudioSpectrumSensitivity
    ) {
        let sensitivityGain: Float
        switch sensitivity {
        case .soft: sensitivityGain = style == .balanced ? 0.86 : 0.88
        case .normal: sensitivityGain = 1
        case .lively: sensitivityGain = style == .balanced ? 1.16 : 1.18
        }
        let gain = sensitivityGain * (style == .balanced ? 1 : 1.05)
        self.gain = gain
    }

    @discardableResult
    func reset() -> [Float] {
        // Kept as an endpoint reset for the shared capture service. The overlay
        // projection is stateless, so no previous frame can leak into the next
        // typed snapshot.
        return Array(repeating: 0, count: barCount)
    }

    func analyze(_ levels: SystemAudioSceneSpectrumAnalyzer.Levels) -> [Float] {
        let count = levels.left64.count
        guard count > 0 else { return reset() }
        let width = Double(count) / Double(barCount)
        let bars = count == SystemAudioSceneSpectrumAnalyzer.extendedBandCount
            ? projection : Self.prepareBars(inputCount: count, barCount: barCount, width: width)
        func stereo(_ index: Int) -> Float { (levels.left64[index] + levels.right64[index]) * 0.5 }
        let gain = self.gain
        return bars.map { bar in
            let value: Float
            if bar.first == bar.last {
                value = stereo(bar.first)
            } else {
                // Preserve the Float stereo mean and the original left-to-right
                // Double sum, including the final Float conversion before gain.
                var total: Double = 0
                total += Double(stereo(bar.first)) * bar.firstWeight
                for sample in (bar.first + 1)..<bar.last { total += Double(stereo(sample)) }
                total += Double(stereo(bar.last)) * bar.lastWeight
                value = Float(total / width)
            }
            return gain == 1 ? value : gain * value / (1 + (gain - 1) * value)
        }
    }

    private struct Bar {
        let first, last: Int
        let firstWeight, lastWeight: Double
    }

    private static func prepareBars(inputCount: Int, barCount: Int, width: Double) -> [Bar] {
        (0..<barCount).map { index in
            if barCount >= inputCount {
                let sample = min(inputCount - 1, index * inputCount / barCount)
                return Bar(first: sample, last: sample, firstWeight: 1, lastWeight: 1)
            }
            let lower = Double(index) * width
            let upper = min(Double(inputCount), Double(index + 1) * width)
            let first = Int(lower)
            let last = Int(upper.rounded(.up)) - 1
            return Bar(first: first, last: last,
                       firstWeight: Double(first + 1) - lower, lastWeight: upper - Double(last))
        }
    }
}
