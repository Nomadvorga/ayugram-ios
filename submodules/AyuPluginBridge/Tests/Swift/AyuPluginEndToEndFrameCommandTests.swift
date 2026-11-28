import Foundation
import ImageIO
import XCTest
@testable import AyuPluginBridge

/// A Telegram backend that keeps the requests it is sent for the test to answer, and what is sent out.
private final class FrameCommandBackend: AyuPluginTelegramBackend, @unchecked Sendable {
    struct State {
        var requests: [(function: Data, completion: @Sendable (AyuPluginTelegramRequestResult) -> Void)] = []
        var peers: [String: Data] = [:]
        var outgoing: [AyuPluginTelegramOutgoingMessage] = []
    }
    let state = AyuTestBox(State())
    let operations: Set<String> = AyuPluginTelegramBridge.Operation.served
    let sendMessageParameters: Set<String> = AyuPluginTelegramBridge.sendMessageParameters
    let sendHookMutableFields: Set<String> = ["message", "caption", "entities", "notify"]

    func sendRequest(account: AyuPluginTelegramAccount, function: Data, flags: Int32,
                     completion: @escaping @Sendable (AyuPluginTelegramRequestResult) -> Void) throws -> AyuPluginTelegramCancellation {
        self.state.update { $0.requests.append((function, completion)) }
        return AyuPluginTelegramCancellation {}
    }
    func connectionState(account: AyuPluginTelegramAccount, completion: @escaping @Sendable (Result<AyuPluginTelegramConnectionState, AyuPluginTelegramBackendError>) -> Void) {
        completion(.success(AyuPluginTelegramConnectionState(timeMilliseconds: 1_700_000_123_456, timeDifference: 0, status: .connected, datacenterID: 2)))
    }
    func hookFilterDidChange(_ filter: AyuPluginTelegramHookFilter) {}
    func sendMessage(account: AyuPluginTelegramAccount, message: AyuPluginTelegramOutgoingMessage, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        self.state.update { $0.outgoing.append(message) }
        completion(.success(()))
    }
    func editMessage(account: AyuPluginTelegramAccount, edit: AyuPluginTelegramMessageEdit, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("edit")))
    }
    func peer(account: AyuPluginTelegramAccount, kind: AyuPluginTelegramPeerKind, id: Int64, completion: @escaping @Sendable (Result<Data?, AyuPluginTelegramBackendError>) -> Void) {
        completion(.success(self.state.value.peers[kind.rawValue + ":" + String(id)]))
    }
    func messages(account: AyuPluginTelegramAccount, dialogID: Int64, ids: [Int32], completion: @escaping @Sendable (Result<[Data?], AyuPluginTelegramBackendError>) -> Void) {
        completion(.success(ids.map { _ in nil }))
    }
    func navigate(account: AyuPluginTelegramAccount, target: AyuPluginTelegramNavigationTarget, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("navigate")))
    }
    func filePath(account: AyuPluginTelegramAccount, target: Data, cache: Bool, completion: @escaping @Sendable (Result<String, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("filePath")))
    }
    func loadFile(account: AyuPluginTelegramAccount, target: Data, parent: Data?, priority: Int32, cacheType: Int32, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("loadFile")))
    }
    func cancelFileLoad(account: AyuPluginTelegramAccount, target: Data, completion: @escaping @Sendable (Result<Void, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("cancelFileLoad")))
    }
    func player(action: AyuPluginTelegramPlayerAction, completion: @escaping @Sendable (Result<AyuPluginTelegramPlayerState, AyuPluginTelegramBackendError>) -> Void) {
        completion(.failure(.unsupported("player")))
    }
}

/// The whole path of a "frame this message" command, as plugins of the corpus build it: the send
/// hook cancels the command and reads the replied message, two requests fetch the sender's photo
/// (the second answers `upload.file`, whose bytes Android hands over as a `NativeByteBuffer`), the
/// request callback renders a picture with `PIL`, `generatePhotoSizes` prepares it and `send_message`
/// sends it as a photo in reply. Synthetic plugin, real interpreter, real SDK, real image service.
@MainActor
final class AyuPluginEndToEndFrameCommandTests: XCTestCase {
    private func wait(_ condition: @escaping () -> Bool, timeout: TimeInterval = 20) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline { return false }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return true
    }

    private func words(_ data: Data) -> [UInt32] {
        stride(from: 0, to: data.count - data.count % 4, by: 4).map { offset in
            (0..<4).reduce(UInt32(0)) { $0 | UInt32(data[data.startIndex + offset + $1]) << (8 * UInt32($1)) }
        }
    }

    func testACommandInReplyBecomesAFramedPhotoOfTheRepliedMessage() async throws {
        let stack = try AyuEndToEnd.shared()
        _ = stack.bindApplication(dialogID: 77, telegram: AyuPluginTelegramScreen(kind: .chat, dialogID: 77))
        let backend = FrameCommandBackend()
        AyuPluginTelegramBridge.shared.bind(backend: backend)
        defer {
            AyuPluginTelegramBridge.shared.bind(backend: nil)
            stack.unbindApplication()
        }
        // With the bridge built as the app is (`run_swift_tests.py --optimize`), also time what a full-size picture costs.
        let optimized = ProcessInfo.processInfo.environment["AYU_PLUGIN_TEST_OPTIMIZED"] == "1"
        let source = AyuEndToEnd.source(id: "e2e_frame_command", AyuEndToEnd.recorder + "\nFULL_SIZE = \(optimized ? "True" : "False")\n" + #"""

        import base64
        import os
        import re
        import tempfile
        import threading
        import time
        import uuid
        from base_plugin import BasePlugin, HookResult, HookStrategy
        from client_utils import RequestCallback, get_messages_controller, get_send_messages_helper, send_message, send_request
        from org.telegram.tgnet import SerializedData, TLRPC
        from PIL import Image, ImageDraw, ImageFont, ImageOps

        FACE = (30, 200, 90)


        def wire(value):
            stream = SerializedData()
            value.serializeToStream(stream)
            return base64.b64encode(bytes(stream.toByteArray())).decode("ascii")


        class FramePlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                self.directory = tempfile.mkdtemp(prefix="ayu-frame-command-")
                self.set_setting("directory", self.directory)
                self.record("fixtures", self.fixtures)
                self.ready = threading.Event()
                threading.Thread(target=self.prepare, daemon=True).start()
                self.add_on_send_message_hook()

            def fixtures(self):
                """What the test's server answers with, serialized by the SDK."""
                user = TLRPC.TL_user()
                user.id, user.access_hash, user.first_name, user.last_name, user.flags = 77, 9001, "Ada", "Lovelace", 7
                self.set_setting("fixture_user", wire(user))
                replied = TLRPC.TL_message()
                replied.id, replied.date, replied.message = 12, 1700000000, "Is it  ready yet?"
                replied.peer_id, replied.from_id, replied.media = TLRPC.TL_peerUser(), TLRPC.TL_peerUser(), TLRPC.TL_messageMediaEmpty()
                replied.peer_id.user_id = replied.from_id.user_id = 77
                replied.flags = (1 << 8) | (1 << 9)
                self.set_setting("fixture_replied", wire(replied))
                size = TLRPC.TL_photoSize()
                size.type, size.w, size.h, size.size = "a", 160, 160, 4321
                photo = TLRPC.TL_photo()
                photo.id, photo.access_hash, photo.file_reference, photo.date, photo.dc_id = 555, 666, bytes([1, 2, 250]), 1700000001, 2
                photo.sizes.add(size)
                photos = TLRPC.TL_photos_photos()
                photos.photos.add(photo)
                self.set_setting("fixture_photos", wire(photos))
                portrait = os.path.join(self.directory, "portrait.jpg")
                Image.new("RGB", (48, 48), FACE).save(portrait, quality=95)
                with open(portrait, "rb") as stream:
                    data = stream.read()
                file = TLRPC.TL_upload_file()
                file.type, file.mtime, file.bytes = TLRPC.TL_storage_fileJpeg(), 1700000002, data
                self.set_setting("fixture_file", wire(file))
                return len(data)

            def prepare(self):
                """A small frame: gold around a dark inside, which is cut out through load()."""
                def build():
                    frame = Image.new("RGBA", (160, 120), (212, 175, 55, 255))
                    ImageDraw.Draw(frame).rectangle((30, 24, 129, 95), fill=(8, 8, 8, 255))
                    pixels = frame.load()
                    for y in range(frame.height):
                        for x in range(frame.width):
                            red, green, blue, alpha = pixels[x, y]
                            if alpha > 200 and red + green + blue < 90:
                                pixels[x, y] = (red, green, blue, 0)
                    frame.save(os.path.join(self.directory, "frame.png"))
                    return frame.getpixel((80, 60))
                self.record("frame", build)
                self.ready.set()

            def on_send_message_hook(self, account, params):
                if not isinstance(params.message, str) or params.message.strip().lower() != ".frame":
                    return HookResult()
                self.record("hook", lambda: self.begin(params))
                return HookResult(strategy=HookStrategy.CANCEL)

            def begin(self, params):
                reply = getattr(params, "replyToMsg", None) or getattr(params, "reply_to_message", None)
                owner = reply.messageOwner
                media = getattr(owner, "media", None)
                sender = owner.from_id
                if owner.fwd_from is not None and owner.fwd_from.from_id is not None:
                    sender = owner.fwd_from.from_id
                user = get_messages_controller().getUser(sender.user_id)
                name = " ".join([user.first_name or "", user.last_name or ""]).strip()
                request = TLRPC.TL_photos_getUserPhotos()
                request.user_id = get_messages_controller().getInputUser(user.id)
                request.limit = 1
                send_request(request, RequestCallback(lambda response, error: self.record("photos", lambda: self.photos(params, owner, name, response, error))))
                return [type(params.peer).__name__, params.peer, owner.message, media.getClass().getSimpleName(),
                        [sender.channel_id, sender.chat_id, sender.user_id], name, owner.date]

            def photos(self, params, owner, name, response, error):
                if error or not response or response.photos is None or response.photos.size() == 0:
                    raise RuntimeError("no photos: " + str(getattr(error, "text", error)))
                photo = response.photos.get(0)
                size = photo.sizes.get(0)
                location = TLRPC.TL_inputPhotoFileLocation()
                location.id, location.access_hash, location.file_reference, location.thumb_size = photo.id, photo.access_hash, photo.file_reference, size.type
                request = TLRPC.TL_upload_getFile()
                request.location, request.offset, request.limit = location, 0, 1024 * 1024
                send_request(request, RequestCallback(lambda response, error: self.record("file", lambda: self.file(params, owner, name, response, error))))
                return [response.photos.size(), size.type]

            def file(self, params, owner, name, response, error):
                if error or not response:
                    raise RuntimeError("no file: " + str(getattr(error, "text", error)))
                started = time.thread_time()
                # Android's NativeByteBuffer: its ByteBuffer is read one signed byte at a time.
                buffer = response.bytes.buffer
                buffer.rewind()
                length = buffer.remaining()
                data = bytes([buffer.get() & 0xFF for _ in range(length)])
                portrait = os.path.join(self.directory, "avatar_%s.jpg" % uuid.uuid4())
                with open(portrait, "wb") as stream:
                    stream.write(data)
                if not self.ready.wait(25):
                    raise RuntimeError("the frame is not ready")

                font = ImageFont.load_default(11)
                measure = ImageDraw.Draw(Image.new("RGB", (10, 10)))
                card = Image.new("RGB", (150, 60), (255, 255, 255))
                draw = ImageDraw.Draw(card)
                widths = []
                for line, text in enumerate((name, owner.message)):
                    left = 44
                    for part in re.split(r"(\s+)", text):
                        width = measure.textbbox((0, 0), part, font=font)[2]
                        draw.text((left, 8 + line * 20), part, font=font, fill=(20, 20, 20))
                        left += width
                        widths.append(width)
                frame = Image.open(os.path.join(self.directory, "frame.png")).convert("RGBA")
                canvas = Image.new("RGBA", frame.size, (0, 0, 0, 255))
                canvas.paste(card.resize((100, 72), Image.LANCZOS), (30, 24))
                face = ImageOps.fit(Image.open(portrait).convert("RGB"), (20, 20), Image.LANCZOS)
                mask = Image.new("L", (20, 20), 0)
                ImageDraw.Draw(mask).ellipse((0, 0, 20, 20), fill=255)
                round_face = Image.new("RGBA", (20, 20), (0, 0, 0, 0))
                round_face.paste(face, (0, 0))
                round_face.putalpha(mask)
                canvas.alpha_composite(round_face, (36, 30))
                canvas.alpha_composite(frame)
                final = canvas.convert("RGB")
                out = os.path.join(self.directory, "framed_%s.jpg" % uuid.uuid4())
                final.save(out, quality=95)

                photo = get_send_messages_helper().generatePhotoSizes(out, None)
                if photo is None:
                    raise RuntimeError("the photo could not be prepared")
                values = {"message": None, "peer": params.peer, "photo": photo, "path": out}
                reply = getattr(params, "replyToMsg", None)
                if reply is not None:
                    values["replyToMsg"] = reply
                top = getattr(params, "replyToTopMsg", None)
                if top is not None:
                    values["replyToTopMsg"] = top
                send_message(values)
                cpu, sizes_cpu = time.thread_time() - started, None
                if FULL_SIZE:
                    wide = os.path.join(self.directory, "wide.jpg")
                    picture = Image.new("RGB", (1154, 774), (250, 250, 250))
                    ImageDraw.Draw(picture).ellipse((100, 100, 900, 600), fill=(200, 60, 60))
                    picture.save(wide, quality=95)
                    sizes_cpu = time.thread_time()
                    get_send_messages_helper().generatePhotoSizes(wide, None)
                    sizes_cpu = time.thread_time() - sizes_cpu
                return {"cpu": cpu, "sizes_cpu": sizes_cpu, "length": length, "photo": type(photo).__name__, "sizes": photo.sizes.size(), "out": out, "widths": widths,
                        "face": final.getpixel((46, 40)), "gold": final.getpixel((5, 5)), "paper": final.getpixel((125, 90))}
        """#)
        let preview = try await stack.preview(source)
        XCTAssertEqual(preview.plugin.blockers, [], "the path has no static blocker")
        let id = try await stack.start(source)
        let directory = stack.stored(id, "directory").string
        defer { if let directory { try? FileManager.default.removeItem(atPath: directory) } }
        func fixture(_ key: String) throws -> Data { try XCTUnwrap(Data(base64Encoded: stack.stored(id, "fixture_" + key).string ?? ""), key + ": \(stack.stored(id, "fixtures"))") }
        let user = try fixture("user"), replied = try fixture("replied"), photos = try fixture("photos"), file = try fixture("file")
        backend.state.update { $0.peers = ["user:77": user] }
        let frame = await stack.waitForStored(id, "frame")
        XCTAssertEqual(frame, .array([.integer(8), .integer(8), .integer(8), .integer(0)]), "the inside of the frame was cut out")

        // The user sends the command in reply to message 12.
        var command = AyuPluginTelegramHookedMessage(peer: 77)
        command.message = ".frame"
        command.replyTo = AyuPluginTelegramMessageReference(dialogID: 77, messageID: 12, message: replied)
        command.isComplete = true
        let bridge = AyuPluginTelegramBridge.shared
        let decision = await withCheckedContinuation { continuation in bridge.interceptSendMessage(account: 0, message: command) { continuation.resume(returning: $0) } }
        XCTAssertEqual(decision, .cancel, "the command itself is not sent")
        XCTAssertEqual(stack.stored(id, "hook"), .array([.string("int"), .integer(77), .string("Is it  ready yet?"), .string("TL_messageMediaEmpty"),
                                                        .array([.integer(0), .integer(0), .integer(77)]), .string("Ada Lovelace"), .integer(1_700_000_000)]))

        // photos.getUserPhotos#91cd32a8 user_id:InputUser offset:int max_id:long limit:int, with inputUser#f21158c6 user_id:long access_hash:long.
        let asked = await self.wait { backend.state.value.requests.count == 1 }
        XCTAssertTrue(asked, "\(stack.stored(id))")
        guard asked else { await stack.remove(id); return }
        XCTAssertEqual(self.words(backend.state.value.requests[0].function), [0x91cd_32a8, 0xf211_58c6, 77, 0, 9001, 0, 0, 0, 0, 1])
        backend.state.value.requests[0].completion(.response(photos))

        // upload.getFile#be5335be flags:# location:InputFileLocation offset:long limit:int, with
        // inputPhotoFileLocation#40181ffe id:long access_hash:long file_reference:bytes thumb_size:string.
        let fetched = await self.wait { backend.state.value.requests.count == 2 }
        XCTAssertTrue(fetched, "\(stack.stored(id))")
        guard fetched else { await stack.remove(id); return }
        XCTAssertEqual(stack.stored(id, "photos"), .array([.integer(1), .string("a")]))
        XCTAssertEqual(self.words(backend.state.value.requests[1].function),
                       [0xbe53_35be, 0, 0x4018_1ffe, 555, 0, 666, 0, 0xfa02_0103, 0x0000_6101, 0, 0, 1_048_576])
        backend.state.value.requests[1].completion(.response(file))

        let result = await stack.waitForStored(id, "file", timeout: 30)
        let sent = await self.wait { backend.state.value.outgoing.count == 1 }
        XCTAssertTrue(sent, "\(result)")
        guard sent, let outgoing = backend.state.value.outgoing.first else { await stack.remove(id); return }
        XCTAssertEqual(result["length"], stack.stored(id, "fixtures"), "every byte of the file came through the buffer: \(result)")
        XCTAssertEqual(result["photo"], .string("TL_photo"))
        XCTAssertGreaterThanOrEqual(result["sizes"].integer ?? 0, 1)
        // "Ada", " ", "Lovelace", then "Is", " ", "it", "  ", "ready", " ", "yet?": every space has a width.
        let widths = (result["widths"].array ?? []).map { $0.number ?? -1 }
        XCTAssertEqual(widths.count, 10)
        XCTAssertTrue(widths.allSatisfy { $0 >= 2 }, "\(widths)")
        if widths.count == 10 { XCTAssertEqual(widths[6], widths[4] * 2, accuracy: 1, "two spaces are twice one") }
        func close(_ value: AyuBridgeValue, _ expected: [Int], _ what: String) {
            let got = (value.array ?? []).map { Int($0.integer ?? -1) }
            XCTAssertTrue(got.count == 3 && zip(got, expected).allSatisfy { abs($0 - $1) <= 12 }, "\(what): \(got) is not \(expected)")
        }
        close(result["face"], [30, 200, 90], "the downloaded portrait is in the picture")
        close(result["gold"], [212, 175, 55], "the frame")
        close(result["paper"], [255, 255, 255], "the card shows through the cut-out")

        XCTAssertEqual(outgoing.peer, 77)
        XCTAssertEqual(outgoing.keys, ["path", "peer", "photo", "replyToMsg"], "a null message is no message")
        XCTAssertNil(outgoing.message)
        XCTAssertEqual(outgoing.path, result["out"].string)
        // What the app's backend makes of it: a photo file, described by the plugin's TL photo.
        if case let .file(path, kind, description)? = try? AyuPluginTelegramSendPlan(outgoing).media {
            XCTAssertEqual(path, outgoing.path)
            XCTAssertEqual(kind, .photo)
            XCTAssertEqual(description, outgoing.objects["photo"])
        } else {
            XCTFail("The message is not a photo file to the backend: \(outgoing)")
        }
        XCTAssertEqual(outgoing.replyTo?.messageID, 12)
        XCTAssertEqual(outgoing.replyTo?.dialogID, 77)
        XCTAssertEqual(outgoing.objects["photo"].map { self.words($0).first }, 0xfb19_7a65, "photo#fb197a65")
        if let path = outgoing.path, let image = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil).flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) }) {
            XCTAssertEqual([image.width, image.height], [160, 120])
        } else {
            XCTFail("The sent file is not a picture: \(outgoing.path ?? "<nil>")")
        }
        XCTAssertEqual(stack.record(id)?.error, nil)
        // The callback has 250 ms of interpreter CPU; this small picture must stay far from it even unoptimized.
        XCTAssertLessThan(result["cpu"].number ?? .infinity, 0.15, "the request callback that renders and sends")
        print(String(format: "frame command: the rendering callback took %.0f ms of interpreter CPU", (result["cpu"].number ?? -1) * 1000)
              + (result["sizes_cpu"].number.map { String(format: "; generatePhotoSizes of a 1154 x 774 JPEG %.0f ms", $0 * 1000) } ?? ""))
        await stack.remove(id)
    }
}
