import Foundation
import ImageIO
import XCTest
@testable import AyuPluginBridge

/// A plugin that draws an avatar placeholder, composes frames from it with Pillow, reduces them to one shared palette
/// with a clear index and saves them as an animated GIF (the "pet the avatar" kind), on the real SDK and image service.
@MainActor final class AyuWave9SmallPaletteTests: XCTestCase {
    func testFramesQuantizedToASharedPaletteAreSavedAsAGIFThatClearsBetweenFrames() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = stack.bindApplication()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ayu-palette-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            stack.unbindApplication()
            try? FileManager.default.removeItem(at: folder)
        }
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_palette", """
        import os
        from android.graphics import Bitmap, Canvas
        from base_plugin import BasePlugin
        from java import jint
        from java.io import FileOutputStream
        from org.telegram.tgnet import TLRPC
        from org.telegram.ui.Components import AvatarDrawable
        from PIL import Image

        \(AyuEndToEnd.recorder)

        FRAMES = 5
        FOLDER = "OUT_FOLDER"
        CLEAR_LUT = bytes([255] * 8 + [0] * 248)


        def hand(index, side):
            image = Image.new("RGBA", (side, side), (0, 0, 0, 0))
            block = Image.new("RGBA", (side // 4, side // 4), (20 + index * 40, 200, 90, 255))
            image.paste(block, (index * (side // 8), 0), block)
            return image


        def placeholder(path, size):
            user = TLRPC.TL_user()
            user.id, user.first_name, user.last_name = 9, "John", "Smith"
            drawable = AvatarDrawable()
            try:
                drawable.setInfo(jint(0), user)
            except Exception:
                drawable.setInfo(user)
            bitmap = Bitmap.createBitmap(jint(size), jint(size), Bitmap.Config.ARGB_8888)
            canvas = Canvas(bitmap)
            drawable.setBounds(jint(0), jint(0), jint(size), jint(size))
            drawable.draw(canvas)
            stream = FileOutputStream(path)
            try:
                return bitmap.compress(Bitmap.CompressFormat.PNG, jint(100), stream)
            finally:
                stream.close()


        def compose(index, avatar, hands, resolution):
            canvas = Image.new("RGBA", (resolution, resolution), (0, 0, 0, 0))
            bounce = index if index < FRAMES / 2.0 else FRAMES - index
            width, height = 0.8 + bounce * 0.02, 0.8 - bounce * 0.05
            box = (max(1, int(width * resolution)), max(1, int(height * resolution)))
            squeezed = avatar.resize(box, Image.Resampling.LANCZOS)
            canvas.paste(squeezed, (int(((1 - width) * 0.5 + 0.1) * resolution), int((1 - height - 0.08) * resolution)), squeezed)
            canvas.paste(hands[index], (0, 0), hands[index])
            return canvas


        class PalettePlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.record("gif", self.render, 32, 40)

            def render(self, resolution, delay):
                source = os.path.join(FOLDER, "avatar.png")
                drawn = placeholder(source, 160)
                opened = Image.open(source)
                opened.load()
                avatar = opened.convert("RGBA")
                limit = max(resolution * 2, 160)
                if max(avatar.size) > limit:
                    avatar.thumbnail((limit, limit), Image.Resampling.LANCZOS)
                drawn = [drawn, list(avatar.size), avatar.getpixel((1, 1))[3], avatar.getpixel((80, 20))[3]]
                hands = [hand(index, resolution) for index in range(FRAMES)]
                sample = Image.new("RGBA", (resolution, resolution * 2), (0, 0, 0, 0))
                fitted = avatar.resize((int(0.8 * resolution), int(0.8 * resolution)), Image.Resampling.LANCZOS)
                sample.paste(fitted, (0, resolution), fitted)
                sample.paste(hands[0], (0, 0), hands[0])
                palette = sample.convert("RGB").quantize(colors=255, method=Image.FASTOCTREE, dither=Image.Dither.NONE)
                frames, wanted = [], []
                for index in range(FRAMES):
                    rgba = compose(index, avatar, hands, resolution)
                    paletted = rgba.convert("RGB").quantize(palette=palette, dither=Image.Dither.NONE)
                    mask = rgba.getchannel("A").point(CLEAR_LUT)
                    paletted.paste(Image.new("P", paletted.size, 255), mask=mask)
                    paletted.info["transparency"] = 255
                    frames.append(paletted)
                    wanted.append(paletted.convert("RGBA"))
                output = os.path.join(FOLDER, "petpet.gif")
                frames[0].save(output, save_all=True, append_images=frames[1:], duration=max(20, int(delay)), loop=0, disposal=2,
                               transparency=255, optimize=False)
                back = Image.open(output)
                report = []
                for index in range(back.n_frames):
                    back.seek(index)
                    got, want = list(back.convert("RGBA").getdata()), list(wanted[index].getdata())
                    clear = sum(1 for pixel in want if pixel[3] == 0)
                    wrong = sum(1 for a, b in zip(got, want) if (a[3] == 0) != (b[3] == 0))
                    worst = max(max(abs(a[band] - b[band]) for band in range(3)) for a, b in zip(got, want) if b[3] and a[3])
                    report.append([clear > 0, wrong, worst <= 8, back.info.get("duration")])
                # A corner the first frame's hand covers and the second frame leaves clear.
                moved = [wanted[0].getpixel((0, 0))[3], wanted[1].getpixel((0, 0))[3]]
                return [palette.mode, len(palette.getpalette()) // 3 <= 255, frames[0].mode, back.format, back.n_frames, back.info.get("loop"), moved, report, drawn]
        """.replacingOccurrences(of: "OUT_FOLDER", with: folder.path)))
        let frame: AyuBridgeValue = .array([.bool(true), .integer(0), .bool(true), .integer(40)])
        XCTAssertEqual(stack.stored(id, "gif"), .array([.string("P"), .bool(true), .string("P"), .string("GIF"), .integer(5), .integer(0),
                                                        .array([.integer(255), .integer(0)]), .array(Array(repeating: frame, count: 5)),
                                                        .array([.bool(true), .array([.integer(160), .integer(160)]), .integer(0), .integer(255)])]), "\(stack.stored(id, "gif"))")
        // The file itself: every frame replaces the one before (disposal 2), names a clear index and uses the file's one
        // color table; the encoder trims a frame to the box of its opaque pixels, which the cleared canvas makes equivalent.
        let bytes = [UInt8](try Data(contentsOf: folder.appendingPathComponent("petpet.gif")))
        XCTAssertEqual(bytes.count > 13 ? bytes[10] & 0x80 : 0, 0x80, "one color table for the file")
        var index = 13 + 3 * (1 << (Int(bytes[10] & 7) + 1)), controls: [[Int]] = [], images: [[Int]] = []
        while index < bytes.count, bytes[index] != 0x3B {
            if bytes[index] == 0x21, bytes[index + 1] == 0xF9 {
                controls.append([Int(bytes[index + 3] >> 2) & 7, Int(bytes[index + 3] & 1), Int(bytes[index + 4]) | Int(bytes[index + 5]) << 8])
                index += 8
            } else if bytes[index] == 0x21 {
                index += 2
                while bytes[index] != 0 { index += Int(bytes[index]) + 1 }
                index += 1
            } else if bytes[index] == 0x2C {
                let flags = bytes[index + 9]
                let right = (Int(bytes[index + 1]) | Int(bytes[index + 2]) << 8) + (Int(bytes[index + 5]) | Int(bytes[index + 6]) << 8)
                let bottom = (Int(bytes[index + 3]) | Int(bytes[index + 4]) << 8) + (Int(bytes[index + 7]) | Int(bytes[index + 8]) << 8)
                images.append([right <= 32 && bottom <= 32 ? 1 : 0, Int(flags & 0x80)])
                index += 10 + (flags & 0x80 != 0 ? 3 * (1 << (Int(flags & 7) + 1)) : 0) + 1
                while bytes[index] != 0 { index += Int(bytes[index]) + 1 }
                index += 1
            } else {
                return XCTFail("unknown block \(bytes[index]) at \(index)")
            }
        }
        XCTAssertEqual(controls, Array(repeating: [2, 1, 4], count: 5))
        XCTAssertEqual(images, Array(repeating: [1, 0], count: 5))
        await stack.remove(id)
    }
}
