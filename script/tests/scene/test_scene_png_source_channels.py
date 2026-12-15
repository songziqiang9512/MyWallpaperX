"""Round-trip owned PNG rows through source decode and preserved RGBA conversion."""
import json
from pathlib import Path
import random
import struct
import subprocess
import tempfile
import unittest
import zlib

ROOT = Path(__file__).resolve().parents[3]
SOURCE = ROOT / 'MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/SceneImageTextureUploader.swift'
RESAMPLE_SOURCE = ROOT / 'MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/SceneImageTextureUploader+Resample.swift'
RESOURCE_BUDGET_SOURCE = ROOT / 'MyWallpaperX/Core/SteamWorkshopScene/Resources/Textures/SceneResourceBudget.swift'
SIGNATURE = b'\x89PNG\r\n\x1a\n'
PASSES = [(0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4),
          (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2)]


def chunk(kind, payload):
    return struct.pack('>I', len(payload)) + kind + payload + struct.pack('>I', zlib.crc32(kind + payload))


def png(width, height, pixels, interlaced=False, row_filter=0, raw=None):
    scanlines = bytearray()
    for sx, sy, dx, dy in PASSES if interlaced else [(0, 0, 1, 1)]:
        previous = None
        for y in range(sy, height, dy):
            row = b''.join(pixels[(y * width + x) * 4:(y * width + x + 1) * 4]
                           for x in range(sx, width, dx))
            if not row:
                continue
            previous = previous or bytes(len(row))
            selected_filter = row_filter(y, dx, dy) if callable(row_filter) else row_filter
            encoded = bytearray()
            for i, value in enumerate(row):
                left = row[i - 4] if i >= 4 else 0
                above = previous[i]
                corner = previous[i - 4] if i >= 4 else 0
                p = left + above - corner
                paeth = min((left, above, corner), key=lambda v: abs(p - v))
                prediction = [0, left, above, (left + above) // 2, paeth][selected_filter]
                encoded.append((value - prediction) % 256)
            scanlines.extend(bytes([selected_filter]) + encoded)
            previous = row
    header = struct.pack('>IIBBBBB', width, height, 8, 6, 0, 0, int(interlaced))
    return (SIGNATURE + chunk(b'IHDR', header)
            + chunk(b'IDAT', zlib.compress(bytes(scanlines) if raw is None else raw))
            + chunk(b'IEND', b''))


class PNGSourceChannelsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.directory = tempfile.TemporaryDirectory(prefix='mwx-png-source-')
        cls.root = Path(cls.directory.name)
        harness = cls.root / 'main.swift'
        harness.write_text('''import Foundation
import CoreGraphics
import Metal
enum SceneTextureLoadOutcome {
    case loaded(MTLTexture), decodeFailed(String)
    case textureAllocationFailed(width: Int, height: Int)
}
enum FixtureError: Error { case preservedChannelsMismatch(String) }
let edgesOnly = CommandLine.arguments.dropFirst().first == "--edges"
for path in CommandLine.arguments.dropFirst(edgesOnly ? 2 : 1) {
    let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
    if let image = SceneImageTextureUploader.decodeSourceImage(data),
       let bytes = image.dataProvider?.data {
        let source = bytes as Data
        if !edgesOnly, image.alphaInfo == .last {
            guard let preserved = SceneImageTextureUploader.rgbaData(
                image: image, width: image.width, height: image.height,
                purpose: .preservedChannels), preserved == source else {
                throw FixtureError.preservedChannelsMismatch(path)
            }
        }
        let pixels = edgesOnly ? Array(source.prefix(4)) + Array(source.suffix(4)) : Array(source)
        print(String(decoding: try JSONEncoder().encode(pixels), as: UTF8.self))
    } else { print("null") }
}
''')
        cls.binary = cls.root / 'decode'
        compiled = subprocess.run(
            ['xcrun', 'swiftc', str(SOURCE.with_name('SceneTextureLookupIdentity.swift')), str(SOURCE), str(RESAMPLE_SOURCE),
             str(RESOURCE_BUDGET_SOURCE), str(harness), '-o', str(cls.binary)],
            capture_output=True, text=True, timeout=60)
        if compiled.returncode:
            cls.directory.cleanup()
            raise RuntimeError(compiled.stderr)

    @classmethod
    def tearDownClass(cls):
        cls.directory.cleanup()

    def decode(self, *sources):
        paths = []
        for index, source in enumerate(sources):
            path = self.root / f'{index}.png'
            path.write_bytes(source)
            paths.append(str(path))
        return self.run_decoder(*paths)

    def run_decoder(self, *arguments):
        run = subprocess.run([str(self.binary), *arguments], capture_output=True, text=True, timeout=30)
        self.assertEqual(run.returncode, 0, run.stderr)
        return [json.loads(line) for line in run.stdout.splitlines()]

    def test_every_filter_and_interlace_retains_all_four_channels(self):
        for width, height in [(1, 1), (2, 3), (9, 11), (1, 17), (17, 1), (257, 17)]:
            rng = random.Random(4231)
            pixels = bytes(v for _ in range(width * height)
                           for v in [rng.randrange(256), rng.randrange(256), rng.randrange(256), rng.choice([0, 64, 255])])
            for interlaced in [False, True]:
                with self.subTest(size=(width, height), interlaced=interlaced):
                    outputs = self.decode(*(png(width, height, pixels, interlaced, f) for f in range(5)))
                    self.assertEqual(outputs, [list(pixels)] * 5)

    def test_mixed_row_filters_restart_at_each_interlace_pass(self):
        # Different first-row predictors across Adam7 passes, transparent
        # color bytes, odd widths and filter changes within a complete row stream.
        for width, height in [(5, 7), (19, 23), (71, 37)]:
            pixels = bytes(v for i in range(width * height)
                           for v in [(i * 11) % 256, 255 - ((i * 17) % 256),
                                     (i * 29 + 37) % 256, (0, 63, 255)[i % 3]])
            choose_filter = lambda y, dx, dy: (y * 3 + dx + dy) % 5
            for interlaced in [False, True]:
                source = png(width, height, pixels, interlaced, choose_filter)
                offset = len(SIGNATURE) + 25
                length = struct.unpack_from('>I', source, offset)[0]
                payload = source[offset + 8:offset + 8 + length]
                fragmented = source[:offset] + b''.join(chunk(b'IDAT', payload[i:i + 23])
                                                        for i in range(0, length, 23)) + source[-12:]
                with self.subTest(size=(width, height), interlaced=interlaced):
                    self.assertEqual(self.decode(source, fragmented), [list(pixels)] * 2)

    def test_corruption_and_bounded_decode_fail_without_image_fallback(self):
        good = png(1, 1, bytes([231, 17, 149, 0]))
        compressed = zlib.compress(b'\x00\xe7\x11\x95\x00')
        extra = good[:33] + chunk(b'IDAT', compressed + b'\0') + good[-12:]
        incomplete = good[:33] + chunk(b'IDAT', compressed[:-1]) + good[-12:]
        bad_crc = bytearray(good); bad_crc[29] ^= 1
        huge = SIGNATURE + chunk(b'IHDR', struct.pack('>IIBBBBB', 16384, 16384, 8, 6, 0, 0, 0)) + good[33:]
        unknown = good[:33] + chunk(b'NOPE', b'') + good[33:]
        invalid = [bytes(bad_crc), good[:-12], huge, unknown, extra, incomplete,
                   png(1, 1, b'', raw=b'\x05\x01\x02\x03\x04'),
                   png(1, 1, b'', raw=b'\x00\x01\x02\x03'),
                   png(1, 1, b'', raw=b'\x00\x01\x02\x03\x04\x05')]
        self.assertEqual(self.decode(*invalid), [None] * len(invalid))

    def test_consecutive_split_idat_is_accepted_but_separated_data_is_rejected(self):
        pixels = bytes([231, 17, 149, 0])
        good = png(1, 1, pixels)
        compressed = zlib.compress(b'\x00' + pixels)
        first, second = chunk(b'IDAT', compressed[:4]), chunk(b'IDAT', compressed[4:])
        split = good[:33] + first + second + chunk(b'IEND', b'')
        split_footer = good[:33] + b''.join(chunk(b'IDAT', payload)
                                           for payload in (compressed[:-2], b'', compressed[-2:])) + good[-12:]
        separated = good[:33] + first + chunk(b'tEXt', b'note\x00text') + second + chunk(b'IEND', b'')
        self.assertEqual(self.decode(split, split_footer, separated), [list(pixels), list(pixels), None])

    def test_large_valid_encoded_size_uses_decoded_extent(self):
        size = 4096
        ends = bytes([21, 66, 199, 0, 201, 17, 40, 255])
        row = b'\0' + ends * (size // 2)
        header = struct.pack('>IIBBBBB', size, size, 8, 6, 0, 0, 0)
        path = self.root / 'large-input.png'
        compressor = zlib.compressobj(level=0)
        with path.open('wb') as output:
            output.write(SIGNATURE + chunk(b'IHDR', header))
            for _ in range(size):
                if fragment := compressor.compress(row):
                    output.write(chunk(b'IDAT', fragment))
            output.write(chunk(b'IDAT', compressor.flush()) + chunk(b'IEND', b''))
        self.assertGreater(path.stat().st_size, 64 * 1024 * 1024)
        self.assertEqual(self.run_decoder('--edges', str(path)), [list(ends)])

    def test_animated_png_retains_first_animation_frame_instead_of_excluded_poster(self):
        header = chunk(b'IHDR', struct.pack('>IIBBBBB', 1, 1, 8, 6, 0, 0, 0))
        animation = chunk(b'acTL', struct.pack('>II', 1, 0))
        poster = chunk(b'IDAT', zlib.compress(bytes([0, 255, 0, 0, 255])))
        control = chunk(b'fcTL', struct.pack('>IIIIIHHBB', 0, 1, 1, 0, 0, 1, 10, 0, 0))
        frame = chunk(b'fdAT', struct.pack('>I', 1) + zlib.compress(bytes([0, 0, 255, 0, 255])))
        source = SIGNATURE + header + animation + poster + control + frame + chunk(b'IEND', b'')
        self.assertEqual(self.decode(source), [[0, 255, 0, 255]])
