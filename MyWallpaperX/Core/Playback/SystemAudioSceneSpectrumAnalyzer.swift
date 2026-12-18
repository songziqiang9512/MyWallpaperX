//
//  SystemAudioSceneSpectrumAnalyzer.swift
//  MyWallpaperX
//

import Accelerate
import Foundation

/// Serial analysis of shared capture snapshots. Video and Web consume display
/// heights; Scene consumes author bands before shader or script styling.
nonisolated final class SystemAudioSceneSpectrumAnalyzer {
    static let bandCount = SceneAudioSpectrumSnapshot.bandCount
    static let mediumBandCount = SceneAudioSpectrumSnapshot.mediumBandCount
    static let extendedBandCount = SceneAudioSpectrumSnapshot.extendedBandCount
    static let maximumFrameCount = 16_384

    struct Levels {
        let left64: [Float]
        let right64: [Float]
    }

    struct AuthorLevels {
        let left64: [Float]
        let right64: [Float]
        let left32: [Float]
        let right32: [Float]
        let left: [Float]
        let right: [Float]

        init(left64: [Float], right64: [Float]? = nil) {
            self.left64 = left64
            self.right64 = right64 ?? left64
            left32 = Self.pairPeaks(left64)
            right32 = right64.map(Self.pairPeaks) ?? left32
            left = Self.pairPeaks(left32)
            right = right64 == nil ? left : Self.pairPeaks(right32)
        }

        static let silence = AuthorLevels(left64: zeroBands)

        private static func pairPeaks(_ bands: [Float]) -> [Float] {
            stride(from: 0, to: bands.count, by: 2).map { max(bands[$0], bands[$0 + 1]) }
        }
    }

    /// Fixed acoustic dynamic range. Standard dB compression gives weak musical
    /// detail visible travel without a moving strongest-band denominator.
    static func displayLevels(_ amplitudes: [Float]) -> [Float] {
        amplitudes.map { amplitude in
            // Below the fixed -100 dB floor the response is already zero.
            guard amplitude >= 1e-5 else { return 0 }
            let decibels = 20 * log10(Double(amplitude))
            let unit = min(1, max(0, (decibels + 100) / 90))
            return Float(0.96 * unit * unit * (3 - 2 * unit))
        }
    }

    private static let minimumFrequency: Float = 32
    private static let maximumFrequency: Float = 16_000
    private static let attackSeconds: Float = 0.030
    private static let releaseSeconds: Float = 0.140
    private let fftSetup: FFTSetup
    private var analysisSampleRate: Float = 0
    private var analysisChannelCount = 0
    private var window: [Float] = []
    private var fftSize = 0
    private var displayFFTExponent: vDSP_Length = 0
    // The capture worker serializes this analyzer. Scratch never escapes into
    // published Levels, and each transform overwrites both split-complex arrays.
    private var fftInput: [Float] = []
    private var fftReal: [Float] = []
    private var fftImaginary: [Float] = []
    private var amplitudeScale: Float = 0
    private struct DisplayBand {
        let firstBin: Int
        let coverage: [Double]
        let width, gain: Double
    }
    private var displayBands: [DisplayBand] = []
    private var leftEnvelope = Array(repeating: Float(0), count: extendedBandCount)
    private var rightEnvelope = Array(repeating: Float(0), count: extendedBandCount)
    private var lastTimestamp: TimeInterval?
    private var author = AuthorAnalysis()

    init?() {
        guard let setup = vDSP_create_fftsetup(14, FFTRadix(kFFTRadix2)) else { return nil }
        fftSetup = setup
    }

    deinit { vDSP_destroy_fftsetup(fftSetup) }

    func reset() {
        resetDisplay()
        resetAuthor()
    }

    func resetDisplay() {
        analysisSampleRate = 0
        analysisChannelCount = 0
        leftEnvelope = Self.zeroBands
        rightEnvelope = Self.zeroBands
        lastTimestamp = nil
    }

    func resetAuthor() {
        author.reset()
    }

    func analyzeAuthor(
        _ frame: SystemAudioCapturedFrame,
        sampleRate: Float,
        timestamp: TimeInterval? = nil
    ) -> AuthorLevels {
        author.analyze(frame, sampleRate: sampleRate, timestamp: timestamp, fftSetup: fftSetup)
    }

    func analyze(
        _ frame: SystemAudioCapturedFrame,
        sampleRate: Float,
        timestamp: TimeInterval? = nil
    ) -> Levels {
        // Reject late captures before a different format can reset the clock,
        // FFT preparation or height envelopes of the current stream.
        if let timestamp, timestamp.isFinite, let lastTimestamp, timestamp <= lastTimestamp {
            return levelsFromEnvelopes()
        }
        guard sampleRate.isFinite, sampleRate > 0,
              let first = frame.signedChannels.first, !first.isEmpty else {
            resetDisplay()
            return Self.zeroLevels
        }
        // CaptureBuffer owns raw validation and the complete worker snapshot.
        // The serial service hands this analyzer the current whole window.
        let inputs = frame.signedChannels.prefix(2)
        let windowCount = Self.analysisWindowCount(sampleRate: sampleRate)
        if analysisSampleRate != sampleRate || analysisChannelCount != inputs.count {
            resetDisplay()
            analysisSampleRate = sampleRate
            analysisChannelCount = inputs.count
            prepareAnalysis(windowCount: windowCount, sampleRate: sampleRate)
        }
        guard displayBands.count == Self.extendedBandCount else { return Self.zeroLevels }
        // Capture time, rather than worker scheduling, owns envelope advancement.
        // Callers without a clock are deterministic offline 30 Hz analyses.
        let elapsed: Float
        if let timestamp, timestamp.isFinite {
            elapsed = Float(min(1, max(0, timestamp - (lastTimestamp ?? (timestamp - 1 / 30)))))
            lastTimestamp = timestamp
        } else {
            elapsed = 1 / 30
        }
        let attack = 1 - exp(-elapsed / Self.attackSeconds)
        let release = 1 - exp(-elapsed / Self.releaseSeconds)
        let left = Self.displayLevels(frequencyAmplitudes(inputs[0]))
        updateEnvelope(&leftEnvelope, heights: left, attack: attack, release: release)
        if inputs.count == 1 {
            rightEnvelope = leftEnvelope
        } else {
            let right = Self.displayLevels(frequencyAmplitudes(inputs[1]))
            updateEnvelope(&rightEnvelope, heights: right, attack: attack, release: release)
        }
        return levelsFromEnvelopes()
    }

    static func analysisWindowCount(sampleRate: Float) -> Int {
        guard sampleRate.isFinite, sampleRate > 0 else { return 0 }
        return Int(min(Float(maximumFrameCount), max(2, (sampleRate * (4096 / 48_000)).rounded())))
    }

    private func prepareAnalysis(windowCount: Int, sampleRate: Float) {
        // analysisWindowCount returns 2...maximumFrameCount for valid rates.
        let exponent = Int.bitWidth - max(1, windowCount - 1).leadingZeroBitCount
        fftSize = 1 << exponent
        displayFFTExponent = vDSP_Length(exponent)
        if fftInput.count != fftSize {
            fftInput = Array(repeating: 0, count: fftSize)
            fftReal = Array(repeating: 0, count: fftSize / 2)
            fftImaginary = Array(repeating: 0, count: fftSize / 2)
        }
        window = (0..<windowCount).map { index in
            let phase = 2 * Double.pi * Double(index) / Double(windowCount - 1)
            return Float(0.5 - 0.5 * cos(phase))
        }
        // vDSP real forward FFT is 2*DFT. Dividing magnitudes by the
        // unpadded sample count gives the conventional 2/N spectrum, retaining
        // the Hann attenuation consistently at every capture sample rate.
        amplitudeScale = 1 / Float(windowCount)
        let binWidth = sampleRate / Float(fftSize)
        let upper = min(Self.maximumFrequency / binWidth, Float(fftSize / 2 - 1))
        let lower = max(1, Self.minimumFrequency / binWidth)
        displayBands = []
        guard upper > lower else { return }
        func perceptual(_ hz: Float) -> Float { log(1 + hz / Self.minimumFrequency) }
        let start = perceptual(lower * binWidth)
        let span = perceptual(upper * binWidth) - start
        // Limit dense low-frequency FFT-grid coverage. This does not create
        // resolution beyond the finite window or guarantee disjoint main lobes.
        // Very low sample rates remain bounded.
        let minimumWidth = min(2, (upper - lower) / Float(Self.extendedBandCount))
        var edge = lower
        for band in 0..<Self.extendedBandCount {
            let desired = Self.minimumFrequency * (exp(start + span * Float(band + 1) / Float(Self.extendedBandCount)) - 1) / binWidth
            let remaining = Float(Self.extendedBandCount - band - 1)
            let next = min(upper - remaining * minimumWidth, max(edge + minimumWidth, desired))
            var weights: [Double] = []
            var startBin = 0
            var width: Double = 0
            let firstBin = max(1, Int((edge - 0.5).rounded(.up)))
            let lastBin = min(fftSize / 2 - 1, Int((next + 0.5).rounded(.down)))
            if firstBin <= lastBin {
                // Bin cells partition this interval. Only the outer cells can
                // have zero overlap, so positive weights have no internal gaps.
                for bin in firstBin...lastBin {
                    let coverage = max(0, min(next, Float(bin) + 0.5) - max(edge, Float(bin) - 0.5))
                    if coverage > 0 {
                        if weights.isEmpty { startBin = bin }
                        let weight = Double(coverage)
                        weights.append(weight)
                        width += weight
                    }
                }
            }
            let center = sqrt(edge * next) * binWidth
            // A fixed 6 dB/octave tilt balances common music spectral rolloff.
            // It never follows a band's current peak or amplifies silence.
            let gain = min(16, max(0.06, center / 1000))
            displayBands.append(.init(firstBin: startBin, coverage: weights, width: max(1, width), gain: Double(gain)))
            edge = next
        }
    }

    private func frequencyAmplitudes(_ samples: [Float]) -> [Float] {
        // Accumulate DC in Double: a repeated finite Float must subtract to
        // exact zero, rather than leak a Float summation residual into low bars.
        let mean = Float(samples.reduce(0.0) { $0 + Double($1) } / Double(samples.count))
        let count = fftSize
        fftInput.withUnsafeMutableBufferPointer { source in
            for index in samples.indices { source[index] = (samples[index] - mean) * window[index] }
            // A new rate can shrink the unpadded window without changing count.
            // Clear padding on every channel so old samples cannot enter its FFT.
            for index in samples.count..<count { source[index] = 0 }
            fftReal.withUnsafeMutableBufferPointer { r in
                fftImaginary.withUnsafeMutableBufferPointer { i in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    source.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: count / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(count / 2))
                    }
                    vDSP_fft_zrip(fftSetup, &split, 1, displayFFTExponent, FFTDirection(FFT_FORWARD))
                }
            }
        }
        return displayAmplitudes()
    }

    private func displayAmplitudes() -> [Float] {
        let scale = Double(amplitudeScale)
        return fftReal.withUnsafeBufferPointer { real in
            fftImaginary.withUnsafeBufferPointer { imaginary in
                displayBands.map { band in
                    var magnitude: Double = 0
                    for (offset, coverage) in band.coverage.enumerated() {
                        let index = band.firstBin + offset
                        magnitude += hypot(Double(real[index]), Double(imaginary[index])) * coverage
                    }
                    let amplitude = magnitude * scale * band.gain / band.width
                    return amplitude.isFinite ? Float(min(Double(Float.greatestFiniteMagnitude), amplitude)) : 0
                }
            }
        }
    }

    private func updateEnvelope(_ state: inout [Float], heights: [Float], attack: Float, release: Float) {
        for index in state.indices {
            let target = heights[index]
            let factor = target > state[index] ? attack : release
            state[index] += (target - state[index]) * factor
            if state[index] < 1e-7 { state[index] = 0 }
        }
    }

    private func levelsFromEnvelopes() -> Levels {
        Levels(left64: leftEnvelope, right64: rightEnvelope)
    }

    private static var zeroBands: [Float] { Array(repeating: 0, count: extendedBandCount) }
    private static var zeroLevels: Levels {
        Levels(left64: zeroBands, right64: zeroBands)
    }
}

private nonisolated extension SystemAudioSceneSpectrumAnalyzer {
    struct AuthorAnalysis {
        private static let onsetDenominator: Float = 0.1144
        private static let quietPeak: Float = 0.00002
        private static let minimumDenominator: Float = 0.000113
        private static let reentryDelay = 0.5
        private static let groupCount = extendedBandCount / 8

        private var window: AuthorWindow?
        private var channelCount = 0
        private var lastTimestamp: TimeInterval?
        private var quietDuration: TimeInterval = 0
        private var denominators = Array(repeating: onsetDenominator, count: 2 * groupCount)
        private var lastActiveLevels: AuthorLevels?

        mutating func reset() {
            lastTimestamp = nil
            quietDuration = 0
            seedOnset()
            lastActiveLevels = nil
        }

        mutating func analyze(
            _ frame: SystemAudioCapturedFrame,
            sampleRate: Float,
            timestamp: TimeInterval?,
            fftSetup: FFTSetup
        ) -> AuthorLevels {
            let time = timestamp.flatMap { $0.isFinite ? $0 : nil }
            if let time, let lastTimestamp, time <= lastTimestamp {
                return quietDuration > 0 ? .silence : lastActiveLevels ?? .silence
            }
            guard let first = frame.signedChannels.first, sampleRate.isFinite, sampleRate > 0 else {
                reset()
                return .silence
            }
            let formatChanged = window?.sampleRate != sampleRate
            if formatChanged {
                window = AuthorWindow(sampleRate: sampleRate, fftSetup: fftSetup)
            }
            let channels = min(2, frame.signedChannels.count)
            if formatChanged || channels != channelCount {
                channelCount = channels
                reset()
            }
            guard let window, first.count >= window.sampleCount else { return .silence }

            let elapsed = time.flatMap { time in lastTimestamp.map { min(1, time - $0) } } ?? 1 / 30
            lastTimestamp = time
            var left = window.bands(first, fftSetup: fftSetup)
            var right = channels == 2 ? window.bands(frame.signedChannels[1], fftSetup: fftSetup) : nil
            let peak = max(left.max() ?? 0, right?.max() ?? 0)
            guard peak.isFinite else {
                lastActiveLevels = nil
                return .silence
            }
            let dt = Float(elapsed)
            let fall = 0.05634 * dt
            if peak < Self.quietPeak {
                if quietDuration < Self.reentryDelay {
                    quietDuration += elapsed
                    if quietDuration >= Self.reentryDelay {
                        seedOnset()
                    } else {
                        for index in denominators.indices {
                            denominators[index] = max(0, denominators[index] - fall)
                        }
                    }
                }
                return .silence
            }

            let previous = lastActiveLevels ?? .silence
            let historyWeight: Float = lastActiveLevels == nil || quietDuration > 0
                ? 0 : pow(0.2, dt / 0.04)
            quietDuration = 0
            let sharedTarget = max(peak / 3, Self.minimumDenominator)
            let rise = 0.12 * dt
            let release = 1 - exp2(-dt / 0.04)
            normalize(&left, previousBands: previous.left64,
                      channelOffset: 0, sharedTarget: sharedTarget, rise: rise, fall: fall, release: release,
                      historyWeight: historyWeight)
            if right != nil {
                normalize(&right!, previousBands: previous.right64,
                          channelOffset: Self.groupCount, sharedTarget: sharedTarget, rise: rise, fall: fall, release: release,
                          historyWeight: historyWeight)
            }
            let levels = AuthorLevels(left64: left, right64: right)
            lastActiveLevels = levels
            return levels
        }

        private mutating func seedOnset() {
            for index in denominators.indices { denominators[index] = Self.onsetDenominator }
        }

        private mutating func normalize(
            _ bands: inout [Float],
            previousBands: [Float],
            channelOffset: Int,
            sharedTarget: Float,
            rise: Float,
            fall: Float,
            release: Float,
            historyWeight: Float
        ) {
            for group in 0..<Self.groupCount {
                let samples = (group * 8)..<((group + 1) * 8)
                let target = max(sharedTarget, bands[samples].max()!)
                let index = channelOffset + group
                let previous = denominators[index]
                let delta = target - previous
                let change = delta < 0 ? max(-fall, delta * release) : min(rise, delta)
                let next = max(Self.minimumDenominator, previous + change)
                denominators[index] = next
                for band in samples {
                    let normalized = bands[band] / next
                    let previousValue = previousBands[band]
                    let filtered = normalized + (previousValue - normalized) * historyWeight
                    bands[band] = min(previousValue + 1, max(previousValue - 1, filtered))
                }
            }
        }
    }

    final class AuthorWindow {
        let sampleRate: Float
        let sampleCount: Int
        private let fftExponent: vDSP_Length
        private let chirpReal: [Float]
        private let chirpImaginary: [Float]
        private let kernelReal: [Float]
        private let kernelImaginary: [Float]
        private let binGains: [Float]
        private let bandEnds: [Int]
        private var real: [Float]
        private var imaginary: [Float]

        init?(sampleRate: Float, fftSetup: FFTSetup) {
            let highestBin = 639
            let gridPeriod = Double(sampleRate) * (2089 / 48_000.0)
            let binCount = Int(min(Double(highestBin), gridPeriod / 2))
            guard binCount > 0 else { return nil }
            self.sampleRate = sampleRate
            sampleCount = Int(min(Float(maximumFrameCount - highestBin), max(2, (sampleRate * 0.029).rounded())))
            // Only lags from -(sampleCount - 1) through binCount affect the output.
            let exponent = Int.bitWidth - (sampleCount + binCount - 1).leadingZeroBitCount
            fftExponent = vDSP_Length(exponent)
            let fftCount = 1 << exponent
            func angle(_ index: Int) -> Double { .pi * Double(index * index) / gridPeriod }
            let phases = (0..<sampleCount).map(angle)
            chirpReal = phases.map { Float(cos($0)) }
            chirpImaginary = phases.map { -Float(sin($0)) }

            var kernelReal = Array(repeating: Float(0), count: fftCount)
            var kernelImaginary = kernelReal
            for lag in (1 - sampleCount)...binCount {
                let index = lag < 0 ? fftCount + lag : lag
                let phase = angle(lag)
                kernelReal[index] = Float(cos(phase))
                kernelImaginary[index] = Float(sin(phase))
            }
            kernelReal.withUnsafeMutableBufferPointer { real in
                kernelImaginary.withUnsafeMutableBufferPointer { imaginary in
                    var kernel = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                    vDSP_fft_zip(fftSetup, &kernel, 1, vDSP_Length(exponent), FFTDirection(FFT_FORWARD))
                }
            }
            self.kernelReal = kernelReal
            self.kernelImaginary = kernelImaginary

            func weight(_ bin: Int) -> Double {
                let curve = sin(.pi * Double(bin - 1) / 1278)
                return sqrt(1 + 500 * curve * curve)
            }
            let scale = 2 / (Double(sampleCount) * Double(fftCount) * weight(65))
            binGains = [0] + (1...binCount).map { Float(weight($0) * scale) }
            bandEnds = (1...extendedBandCount).map { band in
                let fraction = Double(band) / Double(extendedBandCount)
                let edge = Int((Double(highestBin) * pow(fraction, 4)).rounded(.up))
                return min(binCount, max(band, edge))
            }
            real = Array(repeating: 0, count: fftCount)
            imaginary = real
        }

        func bands(_ samples: [Float], fftSetup: FFTSetup) -> [Float] {
            real.withUnsafeMutableBufferPointer { real in
                imaginary.withUnsafeMutableBufferPointer { imaginary in
                    let offset = samples.count - sampleCount
                    for index in 0..<sampleCount {
                        let value = samples[offset + index]
                        real[index] = value * chirpReal[index]
                        imaginary[index] = value * chirpImaginary[index]
                    }
                    let padding = vDSP_Length(real.count - sampleCount)
                    vDSP_vclr(real.baseAddress! + sampleCount, 1, padding)
                    vDSP_vclr(imaginary.baseAddress! + sampleCount, 1, padding)
                    var signal = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                    vDSP_fft_zip(fftSetup, &signal, 1, fftExponent, FFTDirection(FFT_FORWARD))
                    for index in real.indices {
                        let r = real[index]
                        let i = imaginary[index]
                        real[index] = r * kernelReal[index] - i * kernelImaginary[index]
                        imaginary[index] = r * kernelImaginary[index] + i * kernelReal[index]
                    }
                    vDSP_fft_zip(fftSetup, &signal, 1, fftExponent, FFTDirection(FFT_INVERSE))
                }
            }
            var lower = 1
            return bandEnds.map { upper in
                var peak: Float = 0
                while lower <= upper {
                    // The final output chirp is unit magnitude; only its norm is consumed.
                    let r = real[lower]
                    let i = imaginary[lower]
                    peak = max(peak, (r * r + i * i).squareRoot() * binGains[lower])
                    lower += 1
                }
                return peak
            }
        }
    }
}
