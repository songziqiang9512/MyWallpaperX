from __future__ import annotations

import shutil
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
SPECTRUM_SOURCES = [
    ROOT / "MyWallpaperX/Core/Playback/SystemAudioCaptureBuffer.swift",
    ROOT / "MyWallpaperX/Core/Playback/SystemAudioSceneSpectrumAnalyzer.swift",
    ROOT / "MyWallpaperX/Core/Playback/SystemAudioOverlaySpectrumAnalyzer.swift",
    ROOT / "MyWallpaperX/Core/Playback/SystemAudioWebSpectrumAnalyzer.swift",
    ROOT / "script/tests/fixtures/shared/SystemAudioSpectrumTestCapture.swift",
]
SERVICE_SOURCE = ROOT / "MyWallpaperX/Core/Playback/SystemAudioSpectrumService.swift"
ENGINE_SOURCE = ROOT / "MyWallpaperX/Core/Playback/WallpaperEngine+SystemAudioSpectrum.swift"


class SystemAudioSpectrumTests(unittest.TestCase):
    def test_web_listener_preserves_author_spikes_and_clears_silence(self) -> None:
        node = shutil.which("node")
        if node is None:
            self.skipTest("node is unavailable")
        source = (ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Host/DedicatedWebWallpaperHostCompatibilityScript+HostBridge.swift").read_text()
        start = source.index("  window.__myWallpaperPushAudioSpectrum = function(levels) {")
        end = source.index("  window.__myWallpaperSetGlobalVolume", start)
        bridge = source[start:end]
        for name in ("webAudioSpectrumDeliveryDiagnostic", "webAudioSpectrumErrorDiagnostic"):
            declaration = f'private let {name} = #"""\n'
            start = source.index(declaration) + len(declaration)
            diagnostic = source[start:source.index('\n"""#', start)]
            bridge = bridge.replace(r"\#(" + name + ")", diagnostic)
        harness = """
const assert = require('node:assert/strict');
const received = [];
const events = [];
const window = { dispatchEvent: event => events.push(event.detail) };
class CustomEvent { constructor(name, options) { this.detail = options.detail; } }
const audioListeners = [() => { throw Error('author callback failure'); }, levels => received.push(levels)];
let hasLoggedAudioSpectrumDelivery = false, hasLoggedAudioSpectrumChange = false;
let firstDeliveredAudioSpectrum = [];
let failedAudioListeners = new WeakSet();
const loggedEvents = [];
const hostLogger = { post(name) { loggedEvents.push(name); } };
""" + bridge + """
window.__myWallpaperPushAudioSpectrum([0.2, 1.5, -1, NaN, Infinity]);
assert.deepEqual(received[0], [0.2, 1.5, 0, 0, 0]);
window.__myWallpaperPushAudioSpectrum([0, 0, 0, 0, 0]);
assert.deepEqual(received[1], [0, 0, 0, 0, 0]);
assert.deepEqual(events, received);
assert.equal(loggedEvents.filter(name => name === 'audio.listener.error').length, 1);
"""
        subprocess.run([node, "-e", harness], check=True, capture_output=True, text=True)

    def test_production_capture_and_analyzers(self) -> None:
        swiftc = shutil.which("swiftc")
        if swiftc is None:
            self.skipTest("swiftc is unavailable")

        harness = textwrap.dedent(
            r'''
            import AudioToolbox
            import CoreAudio
            import Foundation

            enum SystemAudioSpectrumStyle {
                case balanced
                case banded
            }

            enum SystemAudioSpectrumSensitivity {
                case soft
                case normal
                case lively
            }

            struct SceneAudioSpectrumSnapshot {
                static let bandCount = 16
                static let mediumBandCount = 32
                static let extendedBandCount = 64
            }

            func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
                guard condition() else {
                    FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
                    exit(1)
                }
            }

            func expectNear(_ actual: Float, _ expected: Float, tolerance: Float, _ message: String) {
                expect(abs(actual - expected) <= tolerance, "\(message): \(actual) != \(expected)")
            }

            func expectArrayNear(
                _ actual: [Float],
                _ expected: [Float],
                tolerance: Float,
                _ message: String
            ) {
                expect(actual.count == expected.count, "\(message): count mismatch")
                for index in actual.indices {
                    expectNear(actual[index], expected[index], tolerance: tolerance, "\(message)[\(index)]")
                }
            }

            func format(
                flags: AudioFormatFlags,
                bits: UInt32,
                channelCount: Int,
                interleaved: Bool
            ) -> AudioStreamBasicDescription {
                let bytesPerSample = bits / 8
                let bytesPerFrame = bytesPerSample * UInt32(interleaved ? channelCount : 1)
                var resolvedFlags = flags | kAudioFormatFlagIsPacked
                if !interleaved {
                    resolvedFlags |= kAudioFormatFlagIsNonInterleaved
                }
                return AudioStreamBasicDescription(
                    mSampleRate: 48_000,
                    mFormatID: kAudioFormatLinearPCM,
                    mFormatFlags: resolvedFlags,
                    mBytesPerPacket: bytesPerFrame,
                    mFramesPerPacket: 1,
                    mBytesPerFrame: bytesPerFrame,
                    mChannelsPerFrame: UInt32(channelCount),
                    mBitsPerChannel: bits,
                    mReserved: 0
                )
            }

            func capturedFloatInterleaved(_ source: [Float], channelCount: Int) -> SystemAudioCapturedFrame {
                var samples = source
                let list = AudioBufferList.allocate(maximumBuffers: 1)
                defer { list.unsafeMutablePointer.deallocate() }
                list.count = 1
                let capture = SystemAudioCaptureBuffer(maximumFrameCount: source.count / channelCount)
                let didCapture = samples.withUnsafeMutableBufferPointer { pointer in
                    list[0] = AudioBuffer(
                        mNumberChannels: UInt32(channelCount),
                        mDataByteSize: UInt32(pointer.count * MemoryLayout<Float>.stride),
                        mData: pointer.baseAddress
                    )
                    return capture.append(
                        list.unsafePointer,
                        streamDescription: format(
                            flags: kAudioFormatFlagIsFloat,
                            bits: 32,
                            channelCount: channelCount,
                            interleaved: true
                        )
                    )
                }
                expect(didCapture, "Float32 interleaved capture should succeed")
                return capture.decodedFrame!
            }

            func capturedFloatNoninterleaved(
                left sourceLeft: [Float],
                right sourceRight: [Float]
            ) -> SystemAudioCapturedFrame {
                var left = sourceLeft
                var right = sourceRight
                let list = AudioBufferList.allocate(maximumBuffers: 2)
                defer { list.unsafeMutablePointer.deallocate() }
                list.count = 2
                let capture = SystemAudioCaptureBuffer(maximumFrameCount: min(left.count, right.count))
                let didCapture = left.withUnsafeMutableBufferPointer { leftPointer in
                    right.withUnsafeMutableBufferPointer { rightPointer in
                        list[0] = AudioBuffer(
                            mNumberChannels: 1,
                            mDataByteSize: UInt32(leftPointer.count * MemoryLayout<Float>.stride),
                            mData: leftPointer.baseAddress
                        )
                        list[1] = AudioBuffer(
                            mNumberChannels: 1,
                            mDataByteSize: UInt32(rightPointer.count * MemoryLayout<Float>.stride),
                            mData: rightPointer.baseAddress
                        )
                        return capture.append(
                            list.unsafePointer,
                            streamDescription: format(
                                flags: kAudioFormatFlagIsFloat,
                                bits: 32,
                                channelCount: 2,
                                interleaved: false
                            )
                        )
                    }
                }
                expect(didCapture, "Float32 noninterleaved capture should succeed")
                return capture.decodedFrame!
            }

            func capturedInt16Interleaved(_ source: [Int16], channelCount: Int) -> SystemAudioCapturedFrame {
                var samples = source
                let list = AudioBufferList.allocate(maximumBuffers: 1)
                defer { list.unsafeMutablePointer.deallocate() }
                list.count = 1
                let capture = SystemAudioCaptureBuffer(maximumFrameCount: source.count / channelCount)
                let didCapture = samples.withUnsafeMutableBufferPointer { pointer in
                    list[0] = AudioBuffer(
                        mNumberChannels: UInt32(channelCount),
                        mDataByteSize: UInt32(pointer.count * MemoryLayout<Int16>.stride),
                        mData: pointer.baseAddress
                    )
                    return capture.append(
                        list.unsafePointer,
                        streamDescription: format(
                            flags: kAudioFormatFlagIsSignedInteger,
                            bits: 16,
                            channelCount: channelCount,
                            interleaved: true
                        )
                    )
                }
                expect(didCapture, "Int16 interleaved capture should succeed")
                return capture.decodedFrame!
            }

            func capturedInt32Interleaved(_ source: [Int32], channelCount: Int) -> SystemAudioCapturedFrame {
                var samples = source
                let list = AudioBufferList.allocate(maximumBuffers: 1)
                defer { list.unsafeMutablePointer.deallocate() }
                list.count = 1
                let capture = SystemAudioCaptureBuffer(maximumFrameCount: source.count / channelCount)
                let didCapture = samples.withUnsafeMutableBufferPointer { pointer in
                    list[0] = AudioBuffer(
                        mNumberChannels: UInt32(channelCount),
                        mDataByteSize: UInt32(pointer.count * MemoryLayout<Int32>.stride),
                        mData: pointer.baseAddress
                    )
                    return capture.append(
                        list.unsafePointer,
                        streamDescription: format(
                            flags: kAudioFormatFlagIsSignedInteger,
                            bits: 32,
                            channelCount: channelCount,
                            interleaved: true
                        )
                    )
                }
                expect(didCapture, "Int32 interleaved capture should succeed")
                return capture.decodedFrame!
            }

            let left: [Float] = [0.25, -0.25, 0.75, -0.75]
            let right: [Float] = [-0.5, 0.5, -0.5, 0.5]
            let interleaved = zip(left, right).flatMap { [$0.0, $0.1] }
            let floatInterleaved = capturedFloatInterleaved(interleaved, channelCount: 2)
            expect(floatInterleaved.signedChannels.count == 2, "capture retains both signed channels")
            expectArrayNear(floatInterleaved.signedChannels[0], left, tolerance: 0, "Float32 left")
            expectArrayNear(floatInterleaved.signedChannels[1], right, tolerance: 0, "Float32 right")

            let floatNoninterleaved = capturedFloatNoninterleaved(left: left, right: right)
            expectArrayNear(
                floatNoninterleaved.signedChannels[0],
                floatInterleaved.signedChannels[0],
                tolerance: 0,
                "Float32 layouts left"
            )
            expectArrayNear(
                floatNoninterleaved.signedChannels[1],
                floatInterleaved.signedChannels[1],
                tolerance: 0,
                "Float32 layouts right"
            )

            let int16 = interleaved.map { Int16(($0 * 32_768).rounded()) }
            let int32 = interleaved.map { Int32(($0 * 2_147_483_648).rounded()) }
            let decodedInt16 = capturedInt16Interleaved(int16, channelCount: 2)
            let decodedInt32 = capturedInt32Interleaved(int32, channelCount: 2)
            for channelIndex in 0..<2 {
                expectArrayNear(
                    decodedInt16.signedChannels[channelIndex],
                    floatInterleaved.signedChannels[channelIndex],
                    tolerance: 0.000_04,
                    "Int16 equivalence"
                )
                expectArrayNear(
                    decodedInt32.signedChannels[channelIndex],
                    floatInterleaved.signedChannels[channelIndex],
                    tolerance: 0.000_001,
                    "Int32 equivalence"
                )
            }

            do {
                var padded: [Float] = [0.25, -0.5, 99, -.zero, .nan, 99, 1.5, 0.75, 99]
                let capture = SystemAudioCaptureBuffer(maximumFrameCount: 3)
                var layout = format(flags: kAudioFormatFlagIsFloat, bits: 32, channelCount: 2, interleaved: true)
                layout.mBytesPerFrame = 12
                layout.mBytesPerPacket = 12
                let list = AudioBufferList.allocate(maximumBuffers: 1)
                defer { list.unsafeMutablePointer.deallocate() }
                list.count = 1
                let accepted = padded.withUnsafeMutableBufferPointer { values in
                    list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 36, mData: values.baseAddress)
                    return capture.append(list.unsafePointer, streamDescription: layout)
                }
                expect(accepted, "padded stereo accepted")
                let channels = capture.decodedFrame!.signedChannels
                expect(channels[0].map(\.bitPattern) == [Float(0.25), -.zero, 1.5].map(\.bitPattern)
                    && channels[1] == [-0.5, 0, 0.75], "padded stereo skips padding and sanitizes only nonfinite input")
            }

            let invalidPCM = capturedFloatInterleaved([Float.nan, Float.infinity], channelCount: 1)
            expect(invalidPCM.signedChannels[0] == [0, 0], "capture should sanitize non-finite PCM")
            let signedEdges = capturedFloatInterleaved([-Float.zero, -1, 1, -.infinity], channelCount: 1)
            expect(signedEdges.signedChannels[0].map(\.bitPattern)
                == [-Float.zero, -1, 1, Float.zero].map(\.bitPattern),
                "finite signed samples and negative zero retain their exact bits")
            let int16Edges = capturedInt16Interleaved([.min, .max, -1, 0], channelCount: 1)
            expect(int16Edges.signedChannels[0] == [-1, Float(Int16.max) / 32_768, Float(-1) / 32_768, 0],
                "Int16 signed endpoints retain their exact normalization")
            let int32Edges = capturedInt32Interleaved([.min, .max, -1, 0], channelCount: 1)
            expect(int32Edges.signedChannels[0] == [-1, Float(Int32.max) / 2_147_483_648, Float(-1) / 2_147_483_648, 0],
                "Int32 signed endpoints retain their exact normalization")

            let sampleRate: Float = 48_000
            let sampleCount = 4096
            // Bounded ring copy preserves exact chronological PCM and makes
            // a worker snapshot independent of subsequent callback writes.
            let history = SystemAudioCaptureBuffer(maximumFrameCount:8)
            let windowCopy = SystemAudioCaptureBuffer(maximumFrameCount:8)
            func appendPlanar(_ start: Int, _ count: Int, rate: Double = 48_000) -> Bool {
                var left = (start..<(start+count)).map { Int16($0*100) }
                var right = left.map { -$0 }
                let list = AudioBufferList.allocate(maximumBuffers:2)
                defer { list.unsafeMutablePointer.deallocate() }
                list.count = 2
                var description = format(flags:kAudioFormatFlagIsSignedInteger,bits:16,channelCount:2,interleaved:false)
                description.mSampleRate = rate
                return left.withUnsafeMutableBufferPointer { l in
                    right.withUnsafeMutableBufferPointer { r in
                        list[0] = AudioBuffer(mNumberChannels:1,mDataByteSize:UInt32(count*2),mData:l.baseAddress)
                        list[1] = AudioBuffer(mNumberChannels:1,mDataByteSize:UInt32(count*2),mData:r.baseAddress)
                        return history.append(list.unsafePointer,streamDescription:description)
                    }
                }
            }
            expect(appendPlanar(1,3),"first callback accepted")
            expect(!history.copyLatestFrames(5,to:windowCopy),"incomplete window refused")
            expect(appendPlanar(4,4),"second callback accepted")
            expect(history.copyLatestFrames(5,to:windowCopy),"complete window copied")
            let saved = windowCopy.decodedFrame!.signedChannels
            expect(saved[0] == (3...7).map { Float($0*100)/32768 },"copy has exact latest samples")
            expect(saved[1] == saved[0].map { -$0 },"planar stereo stays aligned")
            expect(appendPlanar(8,6),"wrapped callback accepted")
            let wrapped = history.decodedFrame!.signedChannels
            expect(wrapped[0] == (6...13).map { Float($0*100)/32768 }
                && wrapped[1] == wrapped[0].map { -$0 }, "direct ring decoding preserves both sides of the wrap")
            expect(windowCopy.decodedFrame!.signedChannels == saved,"pending snapshot immutable")
            expect(history.copyLatestFrames(8,to:windowCopy),"wrapped window copied")
            expect(windowCopy.decodedFrame!.signedChannels == wrapped, "linear worker copy matches the wrapped ring")
            expect(windowCopy.decodedFrame!.signedChannels[0] == (6...13).map { Float($0*100)/32768 },"ring reads chronologically")
            expect(appendPlanar(14,20),"oversized callback keeps bounded tail")
            expect(history.copyLatestFrames(8,to:windowCopy),"oversized tail copied")
            expect(windowCopy.decodedFrame!.signedChannels[0] == (26...33).map { Float($0*100)/32768 },"oversized tail is newest contiguous PCM")
            expect(appendPlanar(40,3,rate:44_100),"format switch accepted")
            expect(!history.copyLatestFrames(5,to:windowCopy),"format switch discards old-rate history")
            expect(appendPlanar(43,2,rate:44_100),"new-rate suffix accepted")
            expect(history.copyLatestFrames(5,to:windowCopy),"new-rate window complete")
            expect(windowCopy.decodedFrame!.signedChannels[0] == (40...44).map { Float($0*100)/32768 },"new rate contains no old samples")
            history.reset()
            expect(!history.copyLatestFrames(1,to:windowCopy),"teardown clears incomplete history")
            expect(!windowCopy.copyLatestFrames(1,to:windowCopy),"self-copy refused")

            // A small copied window can hold a larger source stride even
            // when that stride is not legal for future appends to the target.
            // The copy's capacity check owns this exact extent, not its ring's
            // per-frame default. Failed later copies retain the same bytes.
            do {
                let input = SystemAudioCaptureBuffer(maximumFrameCount: 4)
                let target = SystemAudioCaptureBuffer(maximumFrameCount: 8, maximumBytesPerFrame: 2)
                let insufficient = SystemAudioCaptureBuffer(maximumFrameCount: 8, maximumBytesPerFrame: 1)
                let list = AudioBufferList.allocate(maximumBuffers: 1)
                defer { list.unsafeMutablePointer.deallocate() }
                list.count = 1
                var layout = format(flags: kAudioFormatFlagIsFloat, bits: 32, channelCount: 2, interleaved: true)
                layout.mBytesPerFrame = 12
                layout.mBytesPerPacket = 12
                func append(_ source: [Float], reportedBytes: UInt32) -> Bool {
                    var data = source
                    return data.withUnsafeMutableBufferPointer { buffer in
                        list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: reportedBytes, mData: buffer.baseAddress)
                        return input.append(list.unsafePointer, streamDescription: layout)
                    }
                }
                expect(append([.infinity, 0.75, 99, -.zero, -1.5, 77, 0.5, .nan, 66], reportedBytes: 35),
                       "partial padded frame is never admitted as a sample")
                expect(input.decodedFrame!.signedChannels.map { $0.map(\.bitPattern) } ==
                    [[Float.zero, -.zero].map(\.bitPattern), [Float(0.75), -1.5].map(\.bitPattern)], "partial frame does not bleed")
                expect(input.copyLatestFrames(1, to: target), "one padded frame fits the byte capacity")
                let bits = [[(-Float.zero).bitPattern], [(-Float(1.5)).bitPattern]]
                expect(target.decodedFrame!.signedChannels.map { $0.map(\.bitPattern) } == bits,
                       "copied padded frame preserves Float sign and channel identity")
                expect(!input.copyLatestFrames(2, to: target) && !input.copyLatestFrames(1, to: insufficient),
                       "larger PCM payloads respect the destination allocation")
                expect(target.decodedFrame!.signedChannels.map { $0.map(\.bitPattern) } == bits && insufficient.decodedFrame == nil,
                       "failed padded transfer cannot change worker bytes")
            }

            func sine(frequency: Float, amplitude: Float = 0.8, phase: Float = 0) -> [Float] {
                (0..<sampleCount).map { index in
                    amplitude * sin(2 * .pi * frequency * Float(index) / sampleRate + phase)
                }
            }

            func arrays(_ levels: SystemAudioSceneSpectrumAnalyzer.Levels) -> [[Float]] {
                [levels.left64, levels.right64]
            }
            let pcmLeft = sine(frequency: 750)
            let pcmRight = sine(frequency: 4_000, phase: .pi)
            let pcmStereo = zip(pcmLeft, pcmRight).flatMap { [$0.0, $0.1] }
            let fullInt16 = pcmStereo.map { Int16(($0 * 32_768).rounded()) }
            let fullInt32 = pcmStereo.map { Int32(($0 * 2_147_483_648).rounded()) }
            let decodedFormats = [
                capturedFloatInterleaved(pcmStereo, channelCount: 2),
                capturedFloatNoninterleaved(left: pcmLeft, right: pcmRight),
                capturedInt16Interleaved(fullInt16, channelCount: 2),
                capturedInt32Interleaved(fullInt32, channelCount: 2),
            ]
            let expectedFormats = [
                [pcmLeft, pcmRight], [pcmLeft, pcmRight],
                (0..<2).map { channel in stride(from: channel, to: fullInt16.count, by: 2)
                    .map { Float(fullInt16[$0]) / 32_768 } },
                (0..<2).map { channel in stride(from: channel, to: fullInt32.count, by: 2)
                    .map { Float(fullInt32[$0]) / 2_147_483_648 } },
            ]
            var sixBandBits: [[[UInt32]]] = []
            for (frame, expected) in zip(decodedFormats, expectedFormats) {
                expect(frame.signedChannels.map { $0.map(\.bitPattern) }
                    == expected.map { $0.map(\.bitPattern) }, "full-window signed PCM bits")
                let actual = SystemAudioSceneSpectrumAnalyzer()!.analyze(frame, sampleRate: sampleRate, timestamp: 1)
                let reference = SystemAudioSceneSpectrumAnalyzer()!.analyze(SystemAudioSpectrumTestCapture.frame(expected, sampleRate: sampleRate), sampleRate: sampleRate, timestamp: 1)
                expect(arrays(actual) == arrays(reference), "all six spectra consume the exact signed PCM")
                sixBandBits.append(arrays(actual).map { $0.map(\.bitPattern) })
            }

            func peakIndex(_ levels: [Float], channel: Int) -> Int {
                let start = channel * SystemAudioWebSpectrumAnalyzer.channelBandCount
                let end = start + SystemAudioWebSpectrumAnalyzer.channelBandCount
                return levels[start..<end].enumerated().max { $0.element < $1.element }!.offset
            }

            let canonicalAnalyzer = SystemAudioSceneSpectrumAnalyzer()!
            let webAnalyzer = SystemAudioWebSpectrumAnalyzer()
            func webLevels(_ channels: [[Float]]) -> [Float] {
                canonicalAnalyzer.reset()
                return webAnalyzer.analyze(
                    canonicalAnalyzer.analyze(SystemAudioSpectrumTestCapture.frame(channels, sampleRate: sampleRate), sampleRate: sampleRate)
                )
            }

            let silence = webLevels([[Float](repeating: 0, count: sampleCount)])
            expect(silence.count == 128, "Web output must contain 128 levels")
            expect(silence.allSatisfy { $0 == 0 }, "silence must stay silent")
            expect(Array(silence[0..<64]) == Array(silence[64..<128]), "mono must duplicate L/R")

            let toneFrequencies: [Float] = [125, 500, 2_000, 8_000]
            let tonePeaks = toneFrequencies.map { frequency in
                let levels = webLevels([sine(frequency: frequency)])
                let peak = peakIndex(levels, channel: 0)
                return peak
            }
            expect(zip(tonePeaks, tonePeaks.dropFirst()).allSatisfy(<), "tone peak bins must increase with frequency")
            expect(tonePeaks.first! >= 0 && tonePeaks.last! < 64, "tone peaks must stay within the 64-band axis")

            // A continuous frequency sweep must be able to excite every band.
            // Narrow log bands may share FFT support; they must not be permanently
            // dead just because no discrete FFT center is assigned to that band.
            for rate: Float in [8_000, 44_100, 48_000, 96_000, 192_000] {
                let sweepAnalyzer = SystemAudioSceneSpectrumAnalyzer()!
                var maxima = [Float](repeating: 0, count: 64)
                var frequency: Float = 32
                while frequency <= min(16_000, rate * 0.5) {
                    let pcm = (0..<SystemAudioSceneSpectrumAnalyzer.analysisWindowCount(sampleRate: rate)).map { index in
                        Float(0.8) * sin(2 * .pi * frequency * Float(index) / rate)
                    }
                    sweepAnalyzer.reset()
                    let levels = sweepAnalyzer.analyze(SystemAudioSpectrumTestCapture.frame([pcm], sampleRate: rate), sampleRate: rate)
                    maxima = zip(maxima, levels.left64).map(max)
                    frequency *= 1.04
                }
                let dead = maxima.indices.filter { maxima[$0] < 0.01 }
                expect(dead.isEmpty, "PCM sweep must reach every band at \(rate) Hz; dead=\(dead)")
            }

            // Equal-amplitude narrow tones must not be diluted simply because
            // the treble bands span more FFT bins. These frequencies share the
            // new bounded tilt curve; higher bands may be stronger, but must not be diluted.
            for rate: Float in [44_100, 48_000, 96_000] {
                let analyzer = SystemAudioSceneSpectrumAnalyzer()!
                var peaks: [Float] = []
                for frequency: Float in [2_000, 4_000, 8_000, 12_000, 15_000] {
                    analyzer.reset()
                    let pcm = (0..<SystemAudioSceneSpectrumAnalyzer.analysisWindowCount(sampleRate: rate)).map { index in
                        Float(0.02) * sin(2 * .pi * frequency * Float(index) / rate)
                    }
                    let bands = analyzer.analyze(SystemAudioSpectrumTestCapture.frame([pcm], sampleRate: rate), sampleRate: rate)
                    peaks.append(bands.left64.max()!)
                }
                expect(peaks.dropFirst().min()! > peaks.first! * 0.85,
                    "wide treble bands must preserve equal-amplitude narrow tones at \(rate) Hz")
            }

            let audibleBass = webLevels([sine(frequency: 55, amplitude: 0.2)])
            expect(audibleBass.prefix(8).contains { $0 > 0.001 },
                "audible low bass must reach low-band consumers above the shared noise floor")
            let belowFloor = webLevels([sine(frequency: 55, amplitude: 0.000_1)])
            expect(belowFloor.allSatisfy { $0 < 0.06 }, "near-silent bass stays small without a hard per-band gate")
            for frequency: Float in [32, 55, 120, 249, 251] {
                let peaks = [Float(0.02), 0.2, 0.8].map { amplitude in
                    webLevels([sine(frequency: frequency, amplitude: amplitude)]).prefix(64).max()!
                }
                expect(peaks.allSatisfy { $0 > 0 && $0 < 0.96 } && peaks[0] < peaks[1] && peaks[1] < peaks[2],
                    "fixed decibel response must retain low-band volume changes at \(frequency) Hz")
            }
            let noiseAnalyzer = SystemAudioSceneSpectrumAnalyzer()!
            let noiseCapture = SystemAudioSpectrumTestCapture()
            var noiseSeed: UInt32 = 17
            var noiseWindowCount = 0
            for block in 0..<24 {
                let noise: [Float] = (0..<400).map { _ in
                    noiseSeed = noiseSeed &* 1_664_525 &+ 1_013_904_223
                    return (Float(noiseSeed >> 8) / Float(0x00ff_ffff) * 2 - 1) * 0.000_5
                }
                expect(noiseCapture.append([noise], sampleRate: sampleRate), "noise callback must enter the real ring")
                guard let frame = noiseCapture.latestFrame(sampleRate: sampleRate) else {
                    expect((block + 1) * noise.count < sampleCount, "only an incomplete noise window may lack a snapshot")
                    continue
                }
                noiseWindowCount += 1
                let levels = noiseAnalyzer.analyze(frame, sampleRate: sampleRate)
                expect(levels.left64.allSatisfy { $0 < 0.15 },
                    "bounded low-level broadband noise must remain visually small; peak=\(levels.left64.max()!)")
            }
            expect(noiseWindowCount == 14, "all fourteen complete noise windows must be analyzed")
            let dc = webLevels([[Float](repeating: 0.7, count: sampleCount)])
            expect(dc.allSatisfy { $0 == 0 }, "constant DC must not excite positive-frequency bands")
            let zeroPCM = [Float](repeating: 0, count: sampleCount)
            let leftOnly = webLevels([sine(frequency: 55), zeroPCM])
            let rightOnly = webLevels([zeroPCM, sine(frequency: 55)])
            expect(leftOnly.prefix(64).max()! > 0 && leftOnly.suffix(64).allSatisfy { $0 == 0 },
                "low-frequency response must not leak left into right")
            expect(rightOnly.suffix(64).max()! > 0 && rightOnly.prefix(64).allSatisfy { $0 == 0 },
                "low-frequency response must not leak right into left")
            for frequency: Float in [31.9, 32, 32.1, 35.1, 35.2, 46.8, 46.9, 15_999, 16_000] {
                let levels = webLevels([sine(frequency: frequency)])
                expect(levels.prefix(64).max()! > 0.01,
                    "band and FFT endpoints must retain audible tone response at \(frequency)")
            }
            var previousLowBands: [Float]? = nil
            for step in 0...160 {
                let frequency = Float(32) + Float(step) * 0.4
                let levels = Array(webLevels([sine(frequency: frequency, amplitude: 0.004)]).prefix(16))
                expect(levels.max()! > 0.01, "low-frequency sweep cannot fall into a sampling hole")
                if let previousLowBands {
                    let change = zip(levels, previousLowBands).map { abs($0 - $1) }.max()!
                    expect(change < 0.08, "adjacent tones must interpolate continuously f=\(frequency) delta=\(change) levels=\(levels) prev=\(previousLowBands)")
                }
                previousLowBands = levels
            }

            let isolatedTone = webLevels([sine(frequency: 1_000)])
            let isolatedLeft = Array(isolatedTone.prefix(64))
            let isolatedPeak = isolatedLeft.max()!
            let quietBandCount = isolatedLeft.filter { $0 < isolatedPeak * 0.25 }.count
            expect(
                quietBandCount >= 56,
                "an isolated tone must not lift unrelated bars into a broadband floor"
            )

            let lowTonePeak = webLevels([sine(frequency: 125)]).prefix(64).max()!
            let highTonePeak = webLevels([sine(frequency: 8_000)]).prefix(64).max()!
            expect(
                highTonePeak > lowTonePeak * 0.45,
                "frequency compensation must keep the high end from collapsing"
            )

            let tone750 = sine(frequency: 750)
            let opposite750 = tone750.map(-)
            let antiPhase = webLevels([tone750, opposite750])
            let left750Peak = peakIndex(antiPhase, channel: 0)
            let right750Peak = peakIndex(antiPhase, channel: 1)
            expect(left750Peak == right750Peak, "anti-phase 750 Hz must retain the same frequency identity")
            expect(
                left750Peak > tonePeaks[1] && left750Peak < tonePeaks[2],
                "750 Hz must remain between 500 Hz and 2 kHz, not rectify to another band"
            )

            let stereo = webLevels([sine(frequency: 250), sine(frequency: 4_000)])
            expect(
                peakIndex(stereo, channel: 0) < peakIndex(stereo, channel: 1),
                "stereo channels must retain independent low-to-high frequency order"
            )

            canonicalAnalyzer.reset()
            let canonicalAttack = canonicalAnalyzer.analyze(SystemAudioSpectrumTestCapture.frame([sine(frequency: 1_000, amplitude: 0.8)], sampleRate: sampleRate),
                sampleRate: sampleRate
            )
            expect(
                canonicalAttack.left64.count == 64 && canonicalAttack.right64.count == 64,
                "Display analysis must supply independent 64-band heights to Video and Web"
            )
            expect(
                (canonicalAttack.left64 + canonicalAttack.right64)
                    .allSatisfy { $0.isFinite && $0 >= 0 },
                "Display heights must remain finite and nonnegative"
            )
            // Project final heights with fractional area means, preserving
            // the scale even at non-divisor Video bar counts.
            let ramp = (0..<64).map { Float($0) / 63 }
            let stereoRamp = SystemAudioSceneSpectrumAnalyzer.Levels(left64: ramp, right64: ramp)
            for count in [16, 28, 32, 48] {
                let projected = SystemAudioOverlaySpectrumAnalyzer(barCount: count).analyze(stereoRamp)
                expect(projected.count == count, "projection count")
                expectNear(projected.reduce(0,+) / Float(count), ramp.reduce(0,+) / 64, tolerance: 0.0001,
                           "projection preserves mean height at \(count) bars")
            }
            let ramp96 = SystemAudioOverlaySpectrumAnalyzer(barCount: 96).analyze(stereoRamp)
            expectNear(ramp96[0], 0, tolerance: 0.000001, "upsampling retains source identity")
            expectNear(ramp96[95], 1, tolerance: 0.000001, "upsampling retains last source identity")
            let canonicalRelease = canonicalAnalyzer.analyze(SystemAudioSpectrumTestCapture.frame([[Float](repeating: 0, count: sampleCount)], sampleRate: sampleRate),
                sampleRate: sampleRate
            )
            expect(
                canonicalRelease.left64.max()! > 0
                    && canonicalRelease.left64.max()! < canonicalAttack.left64.max()!,
                "Producer release should remain visible while decaying"
            )
            var releaseTail = canonicalRelease.left64.max()!
            for _ in 0..<3 {
                releaseTail = canonicalAnalyzer.analyze(SystemAudioSpectrumTestCapture.frame([[Float](repeating: 0, count: sampleCount)], sampleRate: sampleRate),
                    sampleRate: sampleRate
                ).left64.max()!
            }
            expect(
                releaseTail < canonicalAttack.left64.max()! * 0.50,
                "release should not leave a long wave-like tail"
            )

            let amplitudes: [Float] = [0.05, 0.2, 0.8]
            let amplitudeLevels = amplitudes.map { amplitude in
                webLevels([sine(frequency: 1_000, amplitude: amplitude)]).prefix(64).max()!
            }
            expect(amplitudeLevels.allSatisfy { $0 > 0 && $0 < 0.96 }
                && amplitudeLevels[2] - amplitudeLevels[0] > 0.1,
                "fixed decibel response must retain listening volume and reserve headroom")

            var nonFiniteTone = sine(frequency: 500)
            nonFiniteTone[10] = .nan
            nonFiniteTone[20] = .infinity
            nonFiniteTone[30] = -.infinity
            let finiteLevels = webLevels([nonFiniteTone])
            expect(
                finiteLevels.allSatisfy { $0.isFinite && $0 >= 0 },
                "Web levels must contain only finite positive values"
            )

            func completedLevels(left: [Float], right: [Float]) -> SystemAudioSceneSpectrumAnalyzer.Levels {
                precondition(left.count == right.count && 64.isMultiple(of: left.count))
                return .init(left64: left.flatMap { Array(repeating: $0, count: 64 / left.count) },
                             right64: right.flatMap { Array(repeating: $0, count: 64 / right.count) })
            }
            let overlay = SystemAudioOverlaySpectrumAnalyzer(barCount: 16)
            canonicalAnalyzer.reset()
            let overlayLevels = canonicalAnalyzer.analyze(SystemAudioSpectrumTestCapture.frame([sine(frequency: 750, amplitude: 0.4)], sampleRate: sampleRate),
                sampleRate: sampleRate
            )
            let balanced = overlay.analyze(overlayLevels)
            expect(balanced.count == 16, "Overlay must preserve configured bar count")
            let sourceBars = overlayLevels.left64
            for bar in balanced.indices {
                let source = sourceBars[(bar * 4)..<((bar + 1) * 4)]
                expectNear(balanced[bar], source.reduce(0, +) / 4, tolerance: 0.000001,
                           "Default mono Video retains the mean of four exactly covered bands")
            }
            expect(balanced.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 }, "balanced overlay range")
            let shapedInput = [Float](repeating: 0.1, count: 16)
                + [Float](repeating: 0.3, count: 16)
                + [Float](repeating: 0.7, count: 16)
                + [Float](repeating: 0.2, count: 16)
            let freshOverlay = SystemAudioOverlaySpectrumAnalyzer(barCount: 16)
            let shaped = freshOverlay.analyze(completedLevels(left: shapedInput, right: shapedInput))
            expect(shaped[0] < shaped[4], "Overlay must retain a rising low-to-mid band")
            expect(shaped[4] < shaped[8], "Overlay must retain the stronger upper band")
            expect(shaped[12] < shaped[8], "Overlay must retain a falling right band")
            expect(
                shaped.max()! - shaped.min()! > 0.1,
                "A fresh loud frame must not clip every bar to the same height"
            )
            _ = freshOverlay.reset()
            let alternatingInput = (0..<16).map { Float($0.isMultiple(of: 2) ? 0.7 : 0) }
            let alternating = freshOverlay.analyze(completedLevels(left: alternatingInput, right: alternatingInput))
            expect(
                alternating.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 }
                    && alternating[0] > alternating[1] * 3,
                "Overlay must preserve independent neighboring bars"
            )
            overlay.updateConfiguration(style: .banded, sensitivity: .normal)
            let banded = overlay.analyze(overlayLevels)
            let repeatedBanded = overlay.analyze(overlayLevels)
            expectArrayNear(
                repeatedBanded,
                banded,
                tolerance: 0,
                "Overlay projection must not add a second temporal envelope"
            )
            overlay.updateConfiguration(style: .banded, sensitivity: .lively)
            let hot = overlay.analyze(completedLevels(left: [0.8], right: [0.8]))[0]
            let hotter = overlay.analyze(completedLevels(left: [0.9], right: [0.9]))[0]
            expect(hot < hotter && hotter < 1, "lively overlay must preserve strong-input headroom")
            overlay.updateConfiguration(style: .balanced, sensitivity: .normal)
            let moderate = overlay.analyze(completedLevels(left: [0.4], right: [0.4]))[0]
            let strong = overlay.analyze(completedLevels(left: [0.6], right: [0.6]))[0]
            expect((strong - moderate) * 82 > 4,
                "canonical height changes must remain visible by at least four native pixels")
            // Native styling must preserve the shared height-domain release,
            // including compensated loud high-frequency input in lively mode.
            let nativeDecayAnalyzer = SystemAudioSceneSpectrumAnalyzer()!
            let nativeDecayOverlay = SystemAudioOverlaySpectrumAnalyzer(barCount: 12)
            nativeDecayOverlay.updateConfiguration(style: .banded, sensitivity: .lively)
            let loudHigh = sine(frequency: 8_000, amplitude: 1)
            var nativeStart: Float = 0
            for tick in 0...30 {
                let level = nativeDecayAnalyzer.analyze(SystemAudioSpectrumTestCapture.frame([loudHigh], sampleRate: sampleRate), sampleRate: sampleRate, timestamp: Double(tick) / 30)
                nativeStart = nativeDecayOverlay.analyze(level).max()!
            }
            var nativeTail: Float = 0
            for tick in 1...12 {
                let level = nativeDecayAnalyzer.analyze(SystemAudioSpectrumTestCapture.frame([zeroPCM], sampleRate: sampleRate), sampleRate: sampleRate, timestamp: 1 + Double(tick) / 30)
                nativeTail = nativeDecayOverlay.analyze(level).max()!
            }
            expect(nativeTail / nativeStart < 0.1, "native compensated loud tone must visibly release within 400ms")
            let silentOverlay = overlay.analyze(completedLevels(left: [Float](repeating: 0, count: 64), right: [Float](repeating: 0, count: 64)))
            expect(silentOverlay.allSatisfy { $0 == 0 }, "Overlay silence must clear immediately")
            expect(overlay.reset().allSatisfy { $0 == 0 }, "Overlay reset must return silence")

            // Frozen oracle from the old stereo mean + area projection + gain path.
            let asymmetric28 = SystemAudioSceneSpectrumAnalyzer.Levels(
                left64: (0..<64).map { Float(($0 * 17 + 11) % 61) / 67 },
                right64: (0..<64).map { Float(($0 * 23 + 7) % 59) / 63 })
            let prepared28 = SystemAudioOverlaySpectrumAnalyzer(barCount: 28)
            prepared28.updateConfiguration(style: .banded, sensitivity: .lively)
            let expected28: [UInt32] = [1053627837, 1055558035, 1057153378, 1057845058]
            for input in [asymmetric28, .init(left64: [], right64: []), asymmetric28] {
                let output = prepared28.analyze(input)
                let bits = [0, 3, 12, 27].map { output[$0].bitPattern }
                expect(bits == (input.left64.isEmpty ? [0, 0, 0, 0] : expected28),
                       "nondivisor stereo, post-shape rounding, and missing-input silence")
            }

            let matrixOverlay = SystemAudioOverlaySpectrumAnalyzer(barCount: 16)
            let asymmetricLevels = completedLevels(left: [0, 0.2, 0.6, 1], right: [0, 0.8, 0.1, 1])
            let defaultOverlayBits = matrixOverlay.analyze(asymmetricLevels).map(\.bitPattern)
            var overlayConfigurationBits: [String: [UInt32]] = ["default": defaultOverlayBits]
            let styles: [(String, SystemAudioSpectrumStyle)] = [("balanced", .balanced), ("banded", .banded)]
            let sensitivities: [(String, SystemAudioSpectrumSensitivity)] = [("soft", .soft), ("normal", .normal), ("lively", .lively)]
            for (styleName, style) in styles {
                for (sensitivityName, sensitivity) in sensitivities {
                    let name = styleName + "-" + sensitivityName
                    matrixOverlay.updateConfiguration(style: style, sensitivity: sensitivity)
                    let projected = matrixOverlay.analyze(asymmetricLevels)
                    let bits = projected.map(\.bitPattern)
                    expect(projected.count == 16 && projected.first == 0 && projected.last == 1
                        && projected.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 },
                        "Every overlay configuration must preserve endpoints and finite bounded heights: \(name)")
                    expect(matrixOverlay.analyze(asymmetricLevels).map(\.bitPattern) == bits,
                        "Repeated projection must keep the exact configuration result: \(name)")
                    expect(matrixOverlay.reset().allSatisfy { $0 == 0 }, "Configuration reset must output silence: \(name)")
                    expect(matrixOverlay.analyze(asymmetricLevels).map(\.bitPattern) == bits,
                        "Reset must retain the selected overlay configuration: \(name)")
                    if name == "balanced-normal" {
                        expect(bits == defaultOverlayBits, "The unconfigured default must remain balanced/normal")
                    }
                    overlayConfigurationBits[name] = bits
                }
            }
            let beforeEmptyBits = matrixOverlay.analyze(asymmetricLevels).map(\.bitPattern)
            let emptyProjection = matrixOverlay.analyze(.init(left64: [], right64: []))
            expect(emptyProjection.count == 16 && emptyProjection.allSatisfy { $0 == 0 },
                "Empty completed levels must project silence")
            expect(matrixOverlay.analyze(asymmetricLevels).map(\.bitPattern) == beforeEmptyBits,
                "An empty projection must not replace the selected configuration")

            let proof: [String: Any] = [
                "signedPCM": decodedFormats.map { $0.signedChannels.map { $0.map(\.bitPattern) } },
                "sixBandBits": sixBandBits,
                "overlayConfigurationBits": overlayConfigurationBits,
                "continuousWindow": windowCopy.decodedFrame!.signedChannels.map { $0.map(\.bitPattern) },
                "signedEdges": signedEdges.signedChannels[0].map(\.bitPattern),
            ]
            print("System audio spectrum tests passed")
            print(String(decoding: try JSONSerialization.data(withJSONObject: proof, options: [.sortedKeys]), as: UTF8.self))
            '''
        )

        with tempfile.TemporaryDirectory(prefix="mwx-system-audio-tests-") as directory:
            temporary = Path(directory)
            harness_path = temporary / "main.swift"
            harness_path.write_text(harness, encoding="utf-8")
            reports = {}
            for configuration, flags in (("debug", ["-D", "DEBUG"]), ("release", [])):
                with self.subTest(configuration=configuration):
                    binary_path = temporary / f"SystemAudioSpectrumTests-{configuration}"
                    compiled = subprocess.run(
                        [swiftc, *flags, *(str(path) for path in SPECTRUM_SOURCES), str(harness_path), "-o", str(binary_path)],
                        cwd=ROOT, capture_output=True, text=True,
                    )
                    self.assertEqual(compiled.returncode, 0, compiled.stdout + compiled.stderr)
                    completed = subprocess.run([str(binary_path)], cwd=ROOT, capture_output=True, text=True)
                    self.assertEqual(completed.returncode, 0, completed.stdout + completed.stderr)
                    self.assertIn("tests passed", completed.stdout)
                    reports[configuration] = completed.stdout
            self.assertEqual(reports["debug"], reports["release"],
                             "Both configurations must preserve every signed sample and all six spectra")

    def test_scene_frames_preserve_capture_generation_and_scope(self) -> None:
        source = SERVICE_SOURCE.read_text(encoding="utf-8")
        callback_declaration = source[
            source.index("typealias SceneLevelsHandler") : source.index("private let onSceneLevels:")
        ]
        self.assertIn("_ token: SceneAudioSpectrumCaptureToken", callback_declaration)
        self.assertIn("@Sendable", callback_declaration)

        start_capture = source[
            source.index("private func startCaptureIfNeeded(")
            : source.index("private func reconcileCaptureState()")
        ]
        self.assertIn("let resourceGeneration = captureResourceGeneration", start_capture)
        self.assertIn("let captureProcessScope = processScope", start_capture)
        self.assertIn("let captureToken = SceneAudioSpectrumCaptureToken(", start_capture)
        self.assertIn("resourceGeneration: resourceGeneration", start_capture)
        self.assertIn("token: captureToken", start_capture)

        process_frame_start = source.index("func processCapturedAudio()")  # 拆分批(3079ec35)后不再 private
        process_frame = source[
            process_frame_start : source.index("\n    private func clearSceneLevels", process_frame_start)
        ]
        identity_guard = process_frame.index(
            "pendingCaptureResourceGeneration == captureResourceGeneration"
        )
        scope_guard = process_frame.index(
            "pendingSceneCaptureToken.scopeEpoch == sceneCaptureScopeEpoch"
        )
        decoded_frame = process_frame.index("captureBuffer.decodedFrame")
        scene_callback = process_frame.index("onSceneLevels?(")
        self.assertLess(identity_guard, scope_guard)
        self.assertLess(scope_guard, decoded_frame)
        self.assertLess(decoded_frame, scene_callback)
        self.assertIn(
            "pendingSceneCaptureToken",
            process_frame,
            "Scene callback must report the captured frame's immutable scope token",
        )

    def test_bar_count_reconfigures_the_stable_capture_service(self) -> None:
        source = ENGINE_SOURCE.read_text(encoding="utf-8")
        configuration = source[
            source.index("public func configureSystemAudioSpectrum(")
            : source.index("func setWebAudioSpectrumRequested(")
        ]
        self.assertNotIn(
            "systemAudioSpectrumService =",
            configuration,
            "presentation changes must not replace the shared capture owner",
        )
        self.assertNotIn(
            "systemAudioSpectrumService.setConsumers(overlayEnabled: false",
            configuration,
            "bar-count changes must not tear down Web/Scene capture",
        )
        self.assertRegex(
            configuration,
            r"systemAudioSpectrumService\.updateConfiguration\(\s*"
            r"style: style,\s*sensitivity: sensitivity,\s*"
            r"barCount: normalizedBarCount\s*\)",
        )


if __name__ == "__main__":
    unittest.main()
