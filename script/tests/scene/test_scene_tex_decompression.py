"""Exercise TEX decompression length checks through the production reader."""

import json
import struct
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
FORMAT = ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Format"


def tex(payload: bytes, decoded_size: int) -> bytes:
    header = b"TEXV0005\0TEXI0001\0" + struct.pack("<7I", 0, 0, 1, 1, 1, 1, 0)
    table = b"TEXB0002\0" + struct.pack("<2I", 1, 1)
    return header + table + struct.pack("<5I", 1, 1, 1, decoded_size, len(payload)) + payload


def format_zero_chain(
    prefix: bytes, *, decoded_length: int, tail_width: int, tail_bytes: int, padded: bool = False
) -> bytes:
    physical, mapped, tail_height = (4, 3, 2) if padded else (2, 2, 1)
    header = b"TEXV0005\0TEXI0001\0" + struct.pack("<7I", 0, 0, physical, physical, mapped, mapped, 0)
    table = b"TEXB0002\0" + struct.pack("<2I", 1, 2)
    rgba = prefix.ljust(decoded_length, b"\x00")
    literal = bytes([min(decoded_length, 15) << 4])
    if decoded_length >= 15:
        literal += bytes([decoded_length - 15])
    lz4 = literal + rgba
    first = struct.pack("<5I", physical, physical, 1, physical * physical * 4, len(lz4)) + lz4
    tail = struct.pack("<5I", tail_width, tail_height, 0, 0, tail_bytes)
    tail += (b"\x12\x34\x56\xff" * (tail_width * tail_height))[:tail_bytes]
    return header + table + first + tail


class SceneTexDecompressionTests(unittest.TestCase):
    def test_declared_length_requires_complete_decompression(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mwx-tex-decompression-") as directory:
            root = Path(directory)
            harness = root / "Harness.swift"
            harness.write_text('''
import Foundation
@main enum Harness {
    static func main() throws {
        let results = try CommandLine.arguments.dropFirst().map { path -> String in
            let url = URL(fileURLWithPath: path)
            let data = try Data(contentsOf: url)
            let reader = SceneTexContainerReader()
            do {
                if url.pathExtension == "chain" {
                    let name = url.lastPathComponent
                    typealias RawRGBA = SceneTexContainerReader.ColorMipPreparation.RawRGBA
                    let raw: RawRGBA
                    if name.hasPrefix("auto-x") { raw = .projection(minimumExtent: SIMD2(2, 1)) }
                    else if name.hasPrefix("auto-y") { raw = .projection(minimumExtent: SIMD2(1, 2)) }
                    else if name.hasPrefix("auto-known") { raw = .projection(minimumExtent: SIMD2(1, 1)) }
                    else if name.hasPrefix("auto-") { raw = .projection(minimumExtent: nil) }
                    else { raw = .maximumLongEdge(name.hasPrefix("fits") ? 2 : 1) }
                    switch try reader.readPrepared(data: data,
                        colorMipPreparation: .init(nativeBC: false, rawRGBA: raw)) {
                    case let .indexedColor(index):
                        let tail = try index.decodedMip(at: 1).map { String(format: "%02x", $0) }.joined()
                        let full: String
                        do {
                            _ = try index.materialize()
                            full = "full"
                        } catch SceneTexContainerReader.ReadError.decompressionFailed {
                            full = "decompression-failed"
                        }
                        return "\\(index.imageWidth)x\\(index.imageHeight):\\(tail):\\(full)"
                    case let .full(container):
                        let base = container.mips[0].data
                        if container.isVideoMp4 { return "mp4" }
                        if SceneTexContainer.isVideoPayload(base) { return "webm" }
                        if SceneTexContainer.isEmbeddedImagePayload(base) { return "image" }
                        return "full-raw"
                    }
                }
                let container = try reader.read(data: data)
                return container.mips[0].data.map { String(format: "%02x", $0) }.joined()
            } catch SceneTexContainerReader.ReadError.decompressionFailed {
                return "decompression-failed"
            } catch { return "rejected" }
        }
        print(String(decoding: try JSONEncoder().encode(results), as: UTF8.self))
    }
}
''')
            binary = root / "reader"
            subprocess.run([
                "xcrun", "swiftc", "-parse-as-library",
                str(FORMAT / "SceneTexContainer.swift"),
                str(FORMAT / "SceneTexDataReader.swift"),
                str(harness), "-o", str(binary),
            ], check=True, capture_output=True, text=True)
            # Raw LZ4 literal blocks: high token nibble gives literal length.
            cases = [
                (b"\x40\x01\x02\x03\x04", 4, "01020304"),
                (b"\x30\x01\x02\x03", 4, "decompression-failed"),
                (b"\x50\x01\x02\x03\x04\x05", 4, "decompression-failed"),
                (b"\x80\x01\x02\x03\x04\x05\x06\x07\x08", 4, "decompression-failed"),
                (b"\x1fA\x01\x00\x00\x50\x01\x02\x03\x04\x05", 25,
                 "41" * 20 + "0102030405"),
                (b"\x1fA\x01\x00\x00\x50\x01\x02\x03\x04\x05", 24, "decompression-failed"),
                (b"", 4, "decompression-failed"),
                (b"\x80\x01", 4, "decompression-failed"),
            ]
            paths = []
            for index, (payload, decoded_size, _) in enumerate(cases):
                path = root / f"{index}.tex"
                path.write_bytes(tex(payload, decoded_size))
                paths.append(str(path))
            trailing = root / "next-record.tex"
            trailing.write_bytes(tex(b"\x40AB", 4) + b"CD")
            chain_cases = [
                ("rgba", b"\x10\x20\x30\xff", 16, 1, 4, "2x2:123456ff:full"),
                ("damaged-base", b"\x10\x20\x30\x00", 12, 1, 4, "2x2:123456ff:decompression-failed"),
                ("fits", b"\x10\x20\x30\xff", 16, 1, 4, "full-raw"),
                ("no-lower", b"\x10\x20\x30\xff", 16, 2, 4, "full-raw"),
                ("bad-tail-layout", b"\x10\x20\x30\xff", 12, 1, 3, "decompression-failed"),
                ("png", b"\x89PNG\r\n\x1a\n", 16, 1, 4, "image"),
                ("jpeg", b"\xff\xd8\xff", 16, 1, 4, "image"),
                ("mp4", b"\0\0\0\x10ftypisom", 16, 1, 4, "mp4"),
                ("webm", b"\x1a\x45\xdf\xa3", 16, 1, 4, "webm"),
                ("short", b"\x10\x20\x30\xff", 8, 1, 4, "decompression-failed"),
                ("auto-cold", b"\x10\x20\x30\xff", 16, 1, 4, "2x2:123456ff:full"),
                ("auto-known-damaged-base", b"\x10\x20\x30\x00", 12, 1, 4, "2x2:123456ff:decompression-failed"),
                ("auto-x-needed", b"\x10\x20\x30\x00", 12, 1, 4, "decompression-failed"),
                ("auto-y-needed", b"\x10\x20\x30\x00", 12, 1, 4, "decompression-failed"),
                ("auto-png", b"\x89PNG\r\n\x1a\n", 16, 1, 4, "image"),
            ]
            chain_paths = []
            for name, prefix, decoded_length, tail_width, tail_bytes, _ in chain_cases:
                path = root / f"{name}.chain"
                path.write_bytes(format_zero_chain(prefix, decoded_length=decoded_length,
                                                   tail_width=tail_width, tail_bytes=tail_bytes))
                chain_paths.append(str(path))
            padded_cases = [
                ("auto-known-padded", "3x3:" + "123456ff" * 4 + ":decompression-failed"),
                ("auto-x-padded", "decompression-failed"),
                ("auto-y-padded", "decompression-failed"),
                ("fits-padded", "decompression-failed"),
            ]
            for name, _ in padded_cases:
                path = root / f"{name}.chain"
                path.write_bytes(format_zero_chain(b"\x10\x20\x30\x00", decoded_length=12,
                                                   tail_width=2, tail_bytes=16, padded=True))
                chain_paths.append(str(path))
            result = subprocess.run([str(binary), *paths, str(trailing), *chain_paths], check=True,
                                    capture_output=True, text=True)
            self.assertEqual(json.loads(result.stdout), [case[2] for case in cases]
                             + ["decompression-failed"] + [case[-1] for case in chain_cases]
                             + [case[-1] for case in padded_cases])
