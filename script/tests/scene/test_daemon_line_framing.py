"""Shared daemon newline framing preserves split/coalesced pipe payloads."""

from pathlib import Path
from script.tests.web.test_web_compat_parity import source_block
import json
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[3]
FRAMING = ROOT / "MyWallpaperX/Core/DaemonKit/DaemonNewlineJSON.swift"
PROJECT = ROOT / "MyWallpaperX.xcodeproj/project.pbxproj"

HARNESS = r'''
import Foundation

enum ExampleEvent: Codable {
    case hello
    case outputActivityChanged(UUID, Bool)
}

struct Message: Codable, Equatable {
    let value: Int
}

@main enum Harness {
    static func main() throws {
        var buffer = DaemonNewlineFrameBuffer()
        precondition(buffer.append(Data(#"{"value":1}"#.utf8)).isEmpty)
        precondition(buffer.pendingByteCount > 0)

        let middle = buffer.append(Data("\n\n{\"value\":2}\n{\"value\":".utf8))
        precondition(middle.count == 2)
        let first = try JSONDecoder().decode(Message.self, from: middle[0])
        let second = try JSONDecoder().decode(Message.self, from: middle[1])
        precondition(first == Message(value: 1))
        precondition(second == Message(value: 2))
        precondition(buffer.pendingByteCount > 0)

        let final = buffer.append(Data("3}\n".utf8))
        precondition(final.count == 1)
        let third = try JSONDecoder().decode(Message.self, from: final[0])
        precondition(third == Message(value: 3))
        precondition(buffer.pendingByteCount == 0)

        // Each chunk can split a UTF-8 scalar. Only the newline completes a
        // frame; consumed prefixes, retained tails and value copies stay exact.
        let payload = Data(String(repeating: "aé😀", count: 16_384).utf8)
        for start in stride(from: 0, to: payload.count, by: 257) {
            let end = min(start + 257, payload.count)
            precondition(buffer.append(Data(payload[start..<end])).isEmpty)
        }
        precondition(buffer.pendingByteCount == payload.count)
        let mixed = buffer.append(Data("\n\nfirst\npart".utf8))
        precondition(mixed == [payload, Data("first".utf8)])
        precondition(buffer.pendingByteCount == 4)
        var fork = buffer
        precondition(fork.append(Data("ial\n".utf8)) == [Data("partial".utf8)])
        precondition(fork.pendingByteCount == 0)
        precondition(buffer.append(Data()).isEmpty && buffer.pendingByteCount == 4)
        precondition(buffer.append(Data("2\nleft".utf8)) == [Data("part2".utf8)])
        precondition(buffer.pendingByteCount == 4)
        buffer = DaemonNewlineFrameBuffer()
        precondition(buffer.append(Data("\nreset\nlast".utf8)) == [Data("reset".utf8)])
        precondition(buffer.append(Data("\n".utf8)) == [Data("last".utf8)])
        precondition(buffer.pendingByteCount == 0 && fork.pendingByteCount == 0)

        // A slice may start above zero. Keep each returned frame independent
        // from later input and leave invalid bytes for the endpoint's decoder.
        var bytes = Data(repeating: 0x61, count: 80)
        bytes.append(contentsOf: [0x0A, 0x0A, 0x00, 0xFF, 0x0D, 0x0A, 0xE2])
        let held = buffer.append(bytes.dropFirst(32))
        bytes[32] = 0
        precondition(held == [Data(repeating: 0x61, count: 48), Data([0x00, 0xFF, 0x0D])])
        precondition(buffer.pendingByteCount == 1)
        let boundary = buffer.append(Data([0x82, 0xAC, 0x0A, 0x0A]))
        precondition(boundary == [Data("€".utf8)] && buffer.pendingByteCount == 0)
        precondition(held[0].startIndex == 0 && held[0].first == 0x61)
        precondition(buffer.append(Data(repeating: 0x0A, count: 4096)).isEmpty)
        precondition(buffer.pendingByteCount == 0)

        let codable = try DaemonNewlineJSON.encode(Message(value: 4))
        precondition(codable.last == 0x0A)
        let fourth = try JSONDecoder().decode(Message.self, from: Data(codable.dropLast()))
        precondition(fourth == Message(value: 4))

        let object = try DaemonNewlineJSON.encodeJSONObject(["value": 5], options: [.sortedKeys])
        precondition(object.last == 0x0A)
        let decoded = try JSONSerialization.jsonObject(with: Data(object.dropLast())) as? [String: Int]
        precondition(decoded == ["value": 5])

        let id = UUID()
        var prepared = WebDaemonInput<ExampleEvent>()
        let hello = try DaemonNewlineJSON.encode(WebDaemonEnvelope(requestID: id, payload: ExampleEvent.hello))
        let receipt = try DaemonNewlineJSON.encode(WebDaemonEnvelope(
            requestID: id, payload: ExampleEvent.outputActivityChanged(id, true)))
        let split = receipt.count / 2
        precondition(prepared.append(hello.prefix(9)).isEmpty)
        let early = prepared.append(hello.dropFirst(9) + receipt.prefix(split))
        precondition(early.count == 1)
        guard case .hello? = prepared.decode(early[0], for: id) else { fatalError("prepared hello lost") }
        var adopted = prepared
        let frames = adopted.append(receipt.dropFirst(split))
        precondition(frames.count == 1 && !adopted.pendingExceedsLimit)
        guard case let .outputActivityChanged(receivedID, active)? = adopted.decode(frames[0], for: id) else {
            fatalError("the adopted stream must keep its earlier partial frame")
        }
        precondition(receivedID == id && active && prepared.append(receipt.dropFirst(split)) == frames)
        let invalidVersion = Data(#"{"version":0,"requestID":"\#(id.uuidString)","payload":{"hello":{}}}"#.utf8)
        precondition(adopted.decode(invalidVersion, for: id) == nil)
        precondition(adopted.decode(frames[0], for: UUID()) == nil)
        precondition(adopted.decode(Data("{".utf8), for: id) == nil)
        guard case .hello? = adopted.decode(early[0], for: id) else { fatalError("a rejected decode poisoned later frames") }
        let validEvent = Data(hello.dropLast())
        let exactLimit = validEvent + Data(repeating: 0x20, count: WebDaemonProtocol.maximumFrameBytes - validEvent.count)
        guard case .hello? = adopted.decode(exactLimit, for: id) else { fatalError("exact byte limit stays admitted") }
        precondition(adopted.append(exactLimit).isEmpty && !adopted.pendingExceedsLimit)
        precondition(adopted.append(Data([0x20])).isEmpty && adopted.pendingExceedsLimit)
        let oversized = adopted.append(Data([0x0a]))
        precondition(oversized.count == 1 && adopted.decode(oversized[0], for: id) == nil && !adopted.pendingExceedsLimit)

        print("daemon-line-framing-pass")
    }
}
'''


class DaemonLineFramingTests(unittest.TestCase):
    def test_split_coalesced_and_blank_frames_round_trip(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mwx-daemon-framing-") as directory:
            root = Path(directory)
            harness = root / "Harness.swift"
            binary = root / "harness"
            path = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Process/WebDaemonProtocol.swift"
            protocol = path.read_text()
            source = "\n".join(source_block(protocol, name) for name in (
                "enum WebDaemonProtocol", "struct WebDaemonEnvelope", "struct WebDaemonInput"))
            harness.write_text(HARNESS + source, encoding="utf-8")
            compiled = subprocess.run(
                [
                    "xcrun", "swiftc", "-parse-as-library",
                    str(FRAMING), str(harness), "-o", str(binary),
                ],
                capture_output=True, text=True, timeout=60,
            )
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            completed = subprocess.run(
                [str(binary)], capture_output=True, text=True, timeout=10
            )
            self.assertEqual(completed.returncode, 0, completed.stderr)
            self.assertIn("daemon-line-framing-pass", completed.stdout)

    def test_shared_source_has_real_app_scene_and_video_tool_consumers(self) -> None:
        project = PROJECT.read_text(encoding="utf-8")
        self.assertIn("Core/DaemonKit/DaemonNewlineJSON.swift", project)

        consumers = [
            ROOT / "MyWallpaperX/Core/Playback/WallpaperEngine.swift",
            ROOT / "MyWallpaperX/Core/Playback/WallpaperEngine+DaemonEvents.swift",
            ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/IPC/SceneDaemonRuntime.swift",
            ROOT / "WallpaperDaemonSources/Daemon/Support/CommandReader.swift",
            ROOT / "WallpaperDaemonSources/Daemon/Support/WallpaperDaemon+Events.swift",
        ]
        sources = [path.read_text(encoding="utf-8") for path in consumers]
        self.assertIn("DaemonNewlineFrameBuffer", sources[0])
        self.assertIn("DaemonNewlineJSON", sources[1])
        self.assertIn("DaemonNewlineJSON", sources[2])
        self.assertIn("DaemonNewlineFrameBuffer", sources[3])
        self.assertIn("DaemonNewlineJSON", sources[4])


if __name__ == "__main__":
    unittest.main()
