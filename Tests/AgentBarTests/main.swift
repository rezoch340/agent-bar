import AgentBarCore
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

var passed = 0
var failed = 0

func check(_ cond: Bool, _ msg: String, file: String = #file, line: Int = #line) {
    if cond {
        passed += 1
    } else {
        failed += 1
        fputs("FAIL [\(file):\(line)]: \(msg)\n", stderr)
    }
}

func runTest(_ name: String, _ body: () -> Void) {
    let before = failed
    body()
    let status = (failed == before) ? "OK" : "FAIL"
    print("[\(status)] \(name)")
}

runTest("displayStreamingDefaults") {
    let defaults = DisplayConfig()
    check(defaults.fps == 30 && defaults.maxJpegKB == 100, "30 Hz and 100 KiB defaults")
    let legacy = try? JSONDecoder().decode(DisplayConfig.self, from: Data("{}".utf8))
    check(legacy == defaults, "missing settings use the same display defaults")
    let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("config.example.json")
    guard let contents = try? Data(contentsOf: example),
          let decoded = try? JSONDecoder().decode(AppConfig.self, from: contents) else {
        return check(false, "load sample configuration")
    }
    check(decoded.display.fps == 30 && decoded.display.maxJpegKB == 100, "sample uses the new defaults")
    check(AppConfig.load(from: example.path).display == decoded.display, "loading preserves the 100 KiB budget")
}

runTest("jungleLeopard916Calibration") {
    let decoder = JSONDecoder()
    let legacy = Data(#"{"fps":15,"calibration":{"warmth":12,"tint":-5,"gamma":1.06,"saturation":0.94}}"#.utf8)
    let old = try? decoder.decode(DisplayConfig.self, from: legacy)
    check(old?.fps == 15 && old?.calibration == .warmFix, "legacy settings keep their values and unity gains")
    let partial = try? decoder.decode(ColorCalibration.self, from: Data(#"{"gainB":0.54}"#.utf8))
    check(partial == ColorCalibration(gainB: 0.54) && partial?.isIdentity == false, "channel-only correction is active")
    let preset = ColorCalibration.jungleLeopard916
    let saved = try? JSONEncoder().encode(DisplayConfig(calibration: preset))
    check(saved.flatMap { try? decoder.decode(DisplayConfig.self, from: $0) }?.calibration == preset,
          "the 9.16-inch preset survives a settings round trip")
    check(preset.warmth == 0 && preset.tint == 0 && preset.saturation == 1 && ColorCalibration.standard.isIdentity,
          "no extra color effects in the panel preset or standard mode")

    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: 256, height: 1, bitsPerComponent: 8, bytesPerRow: 1024,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
          let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else {
        return check(false, "sRGB ramp context")
    }
    // 三个通道使用不同的顺序，遍历全部 256 级，同时检测红蓝通道颠倒。
    for level in 0..<256 {
        pixels[4 * level] = UInt8(level)
        pixels[4 * level + 1] = UInt8(255 - level)
        pixels[4 * level + 2] = UInt8((level + 64) % 256)
    }
    guard let source = context.makeImage() else { return check(false, "sRGB ramp") }
    check(JungleLeopardProtocol.rotateForPanel(source, rotationCW: 0) === source, "standard calibration bypasses processing")
    func verify(_ calibration: ColorCalibration, gamma: Double, gains: [Double]) -> Bool {
        let frame = JungleLeopardProtocol.rotateForPanel(source, rotationCW: 0, calibration: calibration)
        guard let buffer = frame.dataProvider?.data else { return false }
        let bytes = buffer as Data
        for level in 0..<256 {
            for channel in 0..<3 {
                let offset = level * 4 + channel
                let normalized = Double(pixels[offset]) / 255
                let value = min(1, max(0, pow(normalized, gamma) * gains[channel]))
                if bytes[offset] != UInt8((value * 255).rounded()) { return false }
            }
        }
        return true
    }
    check(verify(preset, gamma: 0.88, gains: [0.54, 0.76, 1]), "all 768 sRGB levels match the reference formula")
    check(verify(ColorCalibration(gainR: 1.3, gainB: 0.54), gamma: 1, gains: [0.54, 1, 1.3]),
          "independent gains clamp highlights without wrapping")
}

runTest("protocolPacketAndWrapper") {
    let infoPkt = JungleLeopardProtocol.buildPacket(cmd: JungleLeopardProtocol.cmdInfo)
    check(infoPkt.map { String(format: "%02x", $0) }.joined() == "55aa0700060c01", "CMD_INFO hex")
    let parsed = JungleLeopardProtocol.parsePacket(infoPkt)
    check(parsed?.cmd == JungleLeopardProtocol.cmdInfo, "parsePacket cmd")

    let fakeJPG = Data([0xFF, 0xD8, 0x01, 0x02, 0x03, 0xFF, 0xD9])
    let wrapped = JungleLeopardProtocol.wrapJPEGv28(fakeJPG)
    check(wrapped.count == 4 + fakeJPG.count + 2, "wrapped length")
    let declaredLen = UInt32(wrapped[0]) | (UInt32(wrapped[1]) << 8) | (UInt32(wrapped[2]) << 16) | (UInt32(wrapped[3]) << 24)
    check(Int(declaredLen) == fakeJPG.count, "header length")
    let expectedSum = UInt16(wrapped[0..<(wrapped.count - 2)].reduce(UInt32(0)) { $0 + UInt32($1) } & 0xFFFF)
    let gotSum = UInt16(wrapped[wrapped.count - 2]) | (UInt16(wrapped[wrapped.count - 1]) << 8)
    check(gotSum == expectedSum, "wrapper checksum")
    check(JungleLeopardProtocol.parseFirmwareVersion("5.3") == 5.3, "fw version 5.3")
    var corrupt = infoPkt
    corrupt[5] ^= 1
    check(JungleLeopardProtocol.parsePacket(corrupt) == nil, "bad checksum rejected")
    check(JungleLeopardProtocol.parsePacket(Data([0xff]) + corrupt + infoPkt)?.cmd == 6, "resync after corrupt packet")
    check(JungleLeopardProtocol.parsePacket(infoPkt.dropLast()) == nil, "incomplete packet waits")
    check(JungleLeopardProtocol.buildPacket(cmd: 0x26, payload: [10]) == Data([0x55,0xaa,8,0,0x26,10,0x37,1]), "V2 setup bytes")
}

runTest("refreshVisibleCardChanges") {
    let display = NullDisplayDriver()
    display.connect()
    let controller = MasterController(config: AppConfig(), driver: display, renderer: BarRenderer())
    var agent = AgentNode(id: "main", provider: "codex", title: "Test", phase: .tools, model: "model-A", project: "project-A")
    func update(_ name: String, _ change: (inout AgentNode) -> Void) {
        change(&agent)
        controller.registry.upsert(agent)
        let before = display.framesPushed
        _ = controller.tick(skipPoll: true)
        check(display.framesPushed == before + 1, name)
    }
    update("initial") { _ in }
    update("token-only change") { $0.tokensIn = 8_500 }
    update("model-only change") { $0.model = "model-B" }
    update("project-only change") { $0.project = "project-B" }
    update("add step") { $0.steps = [AgentStep(title: "draft", status: "in_progress")] }
    update("step title only") { $0.steps[0].title = "review" }
    update("progress bar") { $0.progress = 0.111 }
    update("same rounded percent, different progress") { $0.progress = 0.114 }
    let unchanged = controller.tick(skipPoll: true)
    let repeatTick = controller.tick(skipPoll: true)
    check(unchanged.1 === repeatTick.1, "unchanged state reuses the rendered image")
    controller.sleepNow()
    let asleep = display.framesPushed
    _ = controller.tick(skipPoll: true)
    check(display.framesPushed == asleep && display.info.brightness == 0, "sleep suppresses replays")
    controller.wakeNow()
    check(display.framesPushed == asleep + 1 && display.info.brightness > 0, "wake repaints")
}

/// A local pseudo-terminal exercises real termios, short reads and backpressure without a USB device.
final class TestPanel {
    let descriptor: Int32
    let slave: Int32
    let driver: JungleLeopardDriver

    init?() {
        var master: Int32 = -1
        var terminal: Int32 = -1
        var path = [CChar](repeating: 0, count: 1024)
        guard openpty(&master, &terminal, &path, nil, nil) == 0 else { return nil }
        descriptor = master
        slave = terminal
        driver = JungleLeopardDriver(port: String(cString: path))
    }

    deinit {
        driver.close()
        Darwin.close(slave)
        Darwin.close(descriptor)
    }

    func readBytes(_ size: Int) -> Data {
        var result = Data()
        var bytes = [UInt8](repeating: 0, count: 8192)
        while result.count < size {
            var event = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&event, 1, 1500) > 0 else { break }
            let count = Darwin.read(descriptor, &bytes, min(bytes.count, size - result.count))
            guard count > 0 else { break }
            result.append(contentsOf: bytes.prefix(count))
        }
        return result
    }

    private func reply(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            Darwin.write(descriptor, bytes.baseAddress!, bytes.count) == bytes.count
        }
    }

    func verify(_ image: CGImage, expected: Data) -> Bool {
        let matched = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            if self.readBytes(expected.count) == expected { matched.signal() }
        }
        return driver.pushFrame(image) && matched.wait(timeout: .now() + 1) == .success
    }

    func receivePicture() -> Data? {
        var header = readBytes(4)
        if header == Data([0x55,0xaa,7,0]) {
            guard header + readBytes(3) == JungleLeopardProtocol.buildPacket(cmd: 0x11),
                  reply(JungleLeopardProtocol.buildPacket(cmd: 0x11, payload: [0])) else { return nil }
            header = readBytes(4)
        }
        guard header.count == 4 else { return nil }
        let length = header.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard (1...(100 * 1024 - 6)).contains(length) else { return nil }
        let body = readBytes(length + 2)
        guard body.count == length + 2, header + body == JungleLeopardProtocol.wrapJPEGv28(body.prefix(length)) else { return nil }
        return body
    }

    func handshake(version: String = "5.3", acceptLive: Bool = true) -> Bool {
        let packet = JungleLeopardProtocol.buildPacket
        let info = #"{"data":{"model":"AW_F101-NOR-FL7707N-9.16inch-hor","version":"\#(version)","width":1920,"height":462}}"#
        let response = packet(6, Array(info.utf8))
        guard readBytes(8) == Data([255,217,255,217,0,0,0,0]), readBytes(7) == packet(6, []),
              reply(packet(3, [0]) + response.prefix(3)) else { return false }
        usleep(1_000)
        guard reply(response.dropFirst(3)) else { return false }
        if version == "5.3" {
            guard readBytes(8) == packet(0x26, [10]), reply(packet(0x26, [1])) else { return false }
        }
        return readBytes(8) == packet(3, [85]) && reply(packet(3, [0])) &&
               readBytes(7) == packet(0x11, []) && reply(packet(0x11, [acceptLive ? 0 : 1]))
    }

    func connect(version: String = "5.3", acceptLive: Bool = true) -> Bool {
        let complete = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            if self.handshake(version: version, acceptLive: acceptLive) { complete.signal() }
        }
        let connected = driver.connect()
        check(complete.wait(timeout: .now() + 2) == .success, "correct wire handshake \(version)")
        return connected
    }
}

runTest("rejectSilentAndRejectedDisplays") {
    guard let panel = TestPanel() else { return check(false, "openpty") }
    DispatchQueue.global().async { _ = panel.readBytes(15) }
    check(!panel.driver.connect() && !panel.driver.isConnected && panel.driver.info.version.isEmpty, "no invented device on silence")
    guard let rejecting = TestPanel() else { return check(false, "openpty") }
    check(!rejecting.connect(acceptLive: false) && !rejecting.driver.isConnected, "rejected live mode closes the port")
}

runTest("serialFramesAndCacheLifetime") {
    guard let panel = TestPanel(), panel.connect() else { return check(false, "V2 handshake") }
    let driver = panel.driver
    let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
    func picture(_ index: Int) -> CGImage {
        context.setFillColor(red: CGFloat(index) / 120, green: 0.4, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        return context.makeImage()!
    }
    let encoder = JungleLeopardDriver()
    var matched = 0
    for index in 0..<120 {
        let valid = autoreleasepool {
            let frame = picture(index)
            let expected = JungleLeopardProtocol.wrapJPEGv28(encoder.encodeJPEG(frame))
            return panel.verify(frame, expected: expected)
        }
        if !valid { break }
        matched += 1
    }
    check(matched == 120, "\(matched)/120 consecutive released images have the correct wire bytes")
    let frame = picture(60)
    let original = JungleLeopardProtocol.wrapJPEGv28(encoder.encodeJPEG(frame))
    check(panel.verify(frame, expected: original), "normal image")
    check(panel.verify(frame, expected: original), "cached repeat")
    driver.setColorCalibration(.jungleLeopard916)
    encoder.setColorCalibration(.jungleLeopard916)
    let tuned = JungleLeopardProtocol.wrapJPEGv28(encoder.encodeJPEG(frame))
    check(tuned != original && tuned.count <= 102400 && panel.verify(frame, expected: tuned),
          "switching to the panel preset replaces cached wire pixels within budget")
    check(panel.verify(frame, expected: tuned), "a repeated frame reuses the panel correction without applying it twice")
    driver.setColorCalibration(.softCinema)
    encoder.setColorCalibration(.softCinema)
    let corrected = encoder.encodeJPEG(frame)
    let wrapped = JungleLeopardProtocol.wrapJPEGv28(corrected)
    check(wrapped != original && panel.verify(frame, expected: wrapped), "calibration invalidates cache")
    driver.close()
    guard panel.connect(version: "2.8") else { return check(false, "legacy handshake") }
    check(panel.verify(frame, expected: corrected), "reconnect removes old envelope")
}

runTest("boundedSerialBackpressure") {
    guard let panel = TestPanel(), panel.connect() else { return check(false, "V2 handshake") }
    let display = NullDisplayDriver()
    let controller = MasterController(config: AppConfig(), driver: display, renderer: BarRenderer())
    controller.registry.replaceProviderAgents("demo", nodes: DemoProvider().poll())
    let image = controller.tick(skipPoll: true).1
    let encoded = panel.driver.encodeJPEG(image)
    check(!encoded.isEmpty && JungleLeopardProtocol.wrapJPEGv28(encoded).count <= 100 * 1024,
          "V2 dashboard fits 100 KiB including header and checksum")
    // No receiver drains the master while writing this large frame.
    let start = ProcessInfo.processInfo.systemUptime
    let sent = panel.driver.pushFrame(image)
    let elapsed = ProcessInfo.processInfo.systemUptime - start
    check(!sent && !panel.driver.isConnected, "stalled write forces reconnect")
    check(elapsed < 1.5, "whole-frame timeout, elapsed \(elapsed)")
}

runTest("backgroundLoopsReleaseTemporaryObjects") {
    final class ReleaseProbe: NSObject {
        let released: DispatchSemaphore

        init(_ released: DispatchSemaphore) { self.released = released }
        deinit { released.signal() }

        static func schedule(inPoolFor signal: DispatchSemaphore) {
            _ = Unmanaged.passRetained(ReleaseProbe(signal)).autorelease()
        }
    }

    final class ProbeProvider: AgentProvider {
        let name = "probe"
        let pollInterval: TimeInterval = 0
        let startup = DispatchSemaphore(value: 0)
        let recurring = DispatchSemaphore(value: 0)
        private var calls = 0

        func poll() -> [AgentNode] {
            calls += 1
            if calls == 1 { ReleaseProbe.schedule(inPoolFor: startup) }
            if calls == 2 { ReleaseProbe.schedule(inPoolFor: recurring) }
            return []
        }
    }

    let provider = ProbeProvider()
    let rendered = DispatchSemaphore(value: 0)
    let controller = MasterController(config: AppConfig(), driver: NullDisplayDriver(),
                                      renderer: BarRenderer(), providers: [provider])
    controller.onFrameUpdate = { _, _, _ in ReleaseProbe.schedule(inPoolFor: rendered) }
    controller.startInBackground()
    defer { controller.stop() }
    // Both queues must drain temporary objects while the controller is still running.
    let deadline = DispatchTime.now() + 3
    check(provider.startup.wait(timeout: deadline) == .success, "release the initial scan before shutdown")
    check(provider.recurring.wait(timeout: deadline) == .success, "release each recurring scan before shutdown")
    check(rendered.wait(timeout: deadline) == .success, "release each preview and render pass before shutdown")
}

runTest("streamCachedDashboardAt30FPS") {
    guard let panel = TestPanel(), panel.connect() else { return check(false, "V2 handshake") }
    let controller = MasterController(config: AppConfig(), driver: panel.driver, renderer: BarRenderer())
    var agent = AgentNode(id: "main", provider: "codex", title: "before", phase: .tools)
    controller.registry.upsert(agent)
    var renders = 0
    controller.onFrameUpdate = { _, _, _ in renders += 1 }
    let received = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        guard let initial = panel.receivePicture() else { return }
        for _ in 0..<4 {
            guard panel.receivePicture() == initial else { return }
        }
        guard let latest = panel.receivePicture(), latest != initial,
              panel.receivePicture() == latest else { return }
        received.signal()
    }
    _ = controller.tick(skipPoll: true)
    for _ in 0..<4 {
        Thread.sleep(forTimeInterval: 0.04)
        _ = controller.tick(skipPoll: true)
    }
    agent.title = "after"
    controller.registry.upsert(agent)
    _ = controller.tick(skipPoll: true)
    Thread.sleep(forTimeInterval: 0.04)
    _ = controller.tick(skipPoll: true)
    check(received.wait(timeout: .now() + 1) == .success, "steady replays switch to the latest packet")
    check(renders == 2, "only new states are rendered")
    controller.setFPS(15)
    Thread.sleep(forTimeInterval: 0.05)
    _ = controller.tick(skipPoll: true)
    var event = pollfd(fd: panel.descriptor, events: Int16(POLLIN), revents: 0)
    check(panel.driver.isConnected && poll(&event, 1, 10) == 0, "leaving 30 FPS stops cached streaming")
}

runTest("onlyReplayTheLatestDashboard") {
    guard let panel = TestPanel(), panel.connect() else { return check(false, "V2 handshake") }
    let controller = MasterController(config: AppConfig(display: DisplayConfig(fps: 15)),
                                      driver: panel.driver, renderer: BarRenderer())
    var agent = AgentNode(id: "main", provider: "codex", title: "before", phase: .tools)
    controller.registry.upsert(agent)
    _ = panel.driver.encodeJPEG(controller.renderer.render(controller.buildState()))
    let received = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        guard let initial = panel.receivePicture() else { return }
        for _ in 0..<3 {
            guard panel.receivePicture() == initial else { return }
        }
        guard let latest = panel.receivePicture(), initial != latest else { return }
        for _ in 0..<5 {
            guard panel.receivePicture() == latest else { return }
        }
        received.signal()
    }
    _ = controller.tick(skipPoll: true)
    agent.title = "after"
    controller.registry.upsert(agent)
    _ = controller.tick(skipPoll: true)
    for _ in 0..<2 {
        Thread.sleep(forTimeInterval: 0.12)
        _ = controller.tick(skipPoll: true)
    }
    check(received.wait(timeout: .now() + 1) == .success, "four copies per update, then only the latest state replays")
    Thread.sleep(forTimeInterval: 0.12)
    _ = controller.tick(skipPoll: true)
    var event = pollfd(fd: panel.descriptor, events: Int16(POLLIN), revents: 0)
    check(panel.driver.isConnected && poll(&event, 1, 10) == 0, "no unbounded repeat loop")
    controller.setFPS(30)
    let single = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        if panel.receivePicture() != nil { single.signal() }
    }
    _ = controller.tick(skipPoll: true, forcePush: true)
    check(single.wait(timeout: .now() + 1) == .success && panel.driver.isConnected && poll(&event, 1, 10) == 0,
          "30 FPS does not insert an extra copy between successive updates")
}

runTest("codexMultiTurnToolCallingNeverShowsIdle") {
    let now = Date().timeIntervalSince1970
    let jsonl = """
    {"timestamp":"2026-12-11T15:00:00Z","type":"session_meta","payload":{"session_id":"cx-1","cwd":"/workspace/photo-gallery"}}
    {"timestamp":"2026-12-11T15:00:01Z","type":"event_msg","payload":{"type":"user_message","message":"检查图片索引"}}
    {"timestamp":"2026-12-11T15:00:10Z","type":"event_msg","payload":{"type":"task_complete","last_agent_message":"第一轮完成"}}
    {"timestamp":"2026-12-11T15:01:00Z","type":"event_msg","payload":{"type":"user_message","message":"继续查最近上传的图片"}}
    {"timestamp":"2026-12-11T15:01:05Z","type":"response_item","payload":{"type":"function_call","name":"exec_command"}}
    """
    let prov = CodexProvider()
    let node = prov.parseJSONLContent(jsonl, fallbackId: "cx-1", mtime: now - 2, now: now)
    check(node.phase == .tools, "phase should be .tools while calling tool, got \(node.phase)")
    check(node.currentTool == "exec_command", "tool name")
    check(node.project == "photo-gallery", "project name")

    let jsonl2 = jsonl + "\n" + #"{"timestamp":"2026-12-11T15:01:08Z","type":"response_item","payload":{"type":"function_call_output","output":"ok"}}"#
    let node2 = prov.parseJSONLContent(jsonl2, fallbackId: "cx-1", mtime: now - 1, now: now)
    check(node2.phase == .generating, "phase should be .generating after tool output")
    check(node2.currentTool.isEmpty, "tool cleared")
    check(!node2.focus.hasPrefix("正在执行工具:"), "stale tool focus cleared when generating")

    let jsonlWait = jsonl2 + "\n" + #"{"timestamp":"2026-12-11T15:01:12Z","type":"response_item","payload":{"type":"function_call","name":"request_user_input_async"}}"#
    let nodeWait = prov.parseJSONLContent(jsonlWait, fallbackId: "cx-1", mtime: now - 1, now: now)
    check(nodeWait.phase == .waitingInput, "request_user_input_async should trigger .waitingInput")
    let questionLog = jsonl2 + "\n" + #"{"type":"response_item","payload":{"type":"function_call","name":"request_user_input_async","arguments":"{\"questions\":[{\"title\":\"要保留旧数据吗？\"}]}"}}"#
    let asked = prov.parseJSONLContent(questionLog, fallbackId: "cx-1", mtime: now, now: now)
    check(asked.focus == "要保留旧数据吗？", "Codex shows the first question")
    let answered = questionLog + "\n" + #"{"type":"response_item","payload":{"type":"function_call_output","output":"ok"}}"#
    let resumed = prov.parseJSONLContent(answered, fallbackId: "cx-1", mtime: now, now: now)
    check(resumed.phase == .generating && resumed.focus != asked.focus, "Codex clears answered question")

    let xmlReplyLog = """
    {"timestamp":"2026-12-11T15:00:00Z","type":"session_meta","payload":{"session_id":"cx-xml","cwd":"/workspace/photo-gallery"}}
    {"timestamp":"2026-12-11T15:01:00Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<send_user_message_question_reply>\\n[{\\"questionItemId\\":\\"x\\"}]"}]}}
    """
    let nodeXml = prov.parseJSONLContent(xmlReplyLog, fallbackId: "cx-xml", mtime: now, now: now)
    check(!nodeXml.title.contains("<send_user_message_question_reply>"), "XML question reply must never become card title, got \(nodeXml.title)")

    let jsonl3 = jsonl2 + "\n" + #"{"timestamp":"2026-12-11T15:01:20Z","type":"event_msg","payload":{"type":"task_complete","last_agent_message":"核查完毕"}}"#
    let node3 = prov.parseJSONLContent(jsonl3, fallbackId: "cx-1", mtime: now, now: now)
    check(node3.phase == .idle, "phase should be .idle after task_complete")
    check(node3.finalReplyAt != nil && nodeWait.finalReplyAt == nil, "only the final message marks a reply")
    let finalText = #"{"timestamp":"2026-12-11T15:01:19.900Z","type":"response_item","payload":{"type":"message","role":"assistant","phase":"final_answer","content":[{"type":"output_text","text":"核查完毕"}]}}"#
    let final = prov.parseJSONLContent(finalText, fallbackId: "cx-1", mtime: now)
    let echoed = prov.parseJSONLContent(finalText + "\n" + jsonl3.components(separatedBy: "\n").last!, fallbackId: "cx-1", mtime: now)
    check(final.phase == .idle && final.finalReplyAt != nil && final.finalReplyAt == echoed.finalReplyAt,
          "the final answer and task_complete are one notification")
    let interim = finalText.replacingOccurrences(of: "final_answer", with: "commentary")
    let aborted = jsonl3.replacingOccurrences(of: "task_complete", with: "turn_aborted")
    for text in [interim, aborted, jsonl3 + "\n" + #"{"type":"event_msg","payload":{"type":"task_started"}}"#] {
        check(prov.parseJSONLContent(text, fallbackId: "cx-1", mtime: now).finalReplyAt == nil,
              "commentary, cancelled turns and new prompts do not announce a reply")
    }
}

runTest("claudeCodeToolUseAndWaitingDetection") {
    let now = Date().timeIntervalSince1970
    let prov = ClaudeCodeProvider()

    let toolLog = """
    {"type":"user","message":{"role":"user","content":"Fix login bug"}}
    {"type":"assistant","message":{"role":"assistant","model":"claude-opus-4","stop_reason":"tool_use","content":[{"type":"tool_use","name":"Bash"}]}}
    """
    let n1 = prov.parseJSONLContent(toolLog, sessionId: "s1", project: "notes-api", mtime: now - 2, now: now)
    check(n1.phase == .tools, "claude phase .tools")
    check(n1.currentTool == "Bash", "claude tool Bash")

    let waitLog = """
    {"type":"user","isMeta":true,"message":{"role":"user","content":"<system-reminder>ignore me</system-reminder>"}}
    {"type":"user","message":{"role":"user","content":"<command-name>/compact</command-name>"}}
    {"type":"user","message":{"role":"user","content":"修复同步回调"}}
    {"type":"assistant","message":{"role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","name":"AskUserQuestion"}]}}
    """
    let n2 = prov.parseJSONLContent(waitLog, sessionId: "s2", project: "notes-api", mtime: now - 2, now: now)
    check(n2.phase == .waitingInput, "claude phase .waitingInput")
    check(n2.title == "notes-api · 修复同步回调", "claude XML/meta skipped cleanly, got \(n2.title)")

    let afterReply = waitLog + "\n" + #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"1","content":"ok"}]}}"#
    let n3 = prov.parseJSONLContent(afterReply, sessionId: "s2", project: "notes-api", mtime: now - 1, now: now)
    check(n3.phase == .generating, "claude resumes .generating after tool_result")
    check(!n3.focus.hasPrefix("等待确认"), "claude stale waiting focus cleared")
    let questionLog = #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"AskUserQuestion","input":{"questions":[{"header":"迁移","question":"现在执行迁移吗？"}]}}]}}"#
    let asked = prov.parseJSONLContent(questionLog, sessionId: "ask", project: "demo", mtime: now, now: now)
    check(asked.focus == "现在执行迁移吗？", "Claude shows the question text")
    let answered = questionLog + "\n" + #"{"type":"user","message":{"role":"user","content":"继续"}}"#
    let resumed = prov.parseJSONLContent(answered, sessionId: "ask", project: "demo", mtime: now, now: now)
    check(resumed.phase == .generating && resumed.focus != asked.focus, "Claude clears answered question")
    let answer = #"{"type":"assistant","timestamp":"2026-12-11T15:01:20Z","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"校验通过"}]}}"#
    func answeredAt(_ text: String) -> TimeInterval? {
        prov.parseJSONLContent(text, sessionId: "s1", project: "demo", mtime: now).finalReplyAt
    }
    check(answeredAt(answer) != nil, "Claude final text can notify")
    check(answeredAt(answer.replacingOccurrences(of: #""type":"text""#, with: #""type":"thinking""#)) == nil,
          "Claude thinking may carry end_turn but has no answer")
    check(answeredAt(answer.replacingOccurrences(of: "end_turn", with: "max_tokens")) == nil &&
          answeredAt(answer + "\n" + toolLog) == nil, "truncation and later tools clear any Claude reply")
}

runTest("antigravityTranscriptPhases") {
    let now = Date().timeIntervalSince1970
    let prov = AntigravityProvider(lsAddress: "", csrfToken: "")
    let log = """
    {"type":"USER_INPUT","content":"<USER_REQUEST>\\n重构 Agent Bar\\n</USER_REQUEST>\\n<ADDITIONAL_METADATA>time</ADDITIONAL_METADATA>"}
    {"type":"PLANNER_RESPONSE","model":"gemini-4-neon-high","tool_calls":[{"name":"run_command","args":{}}]}
    """
    let parsed = prov.parseTranscriptContent(log, mtime: now - 2, now: now)
    check(parsed.title == "重构 Agent Bar", "XML USER_REQUEST tag stripped cleanly, got '\(parsed.title)'")
    check(parsed.phase == .tools, "ag phase .tools")
    check(parsed.tool == "run_command", "ag tool run_command")

    let logDoneStep = log + "\n" + #"{"type":"GENERIC","status":"DONE"}"#
    let parsed2 = prov.parseTranscriptContent(logDoneStep, mtime: now - 1, now: now)
    check(parsed2.phase == .generating, "ag phase .generating after DONE step")

    let sysOnlyLog = """
    {"type":"USER_INPUT","content":"The following is a <SYSTEM_MESSAGE> not actually sent by the user."}
    """
    let parsedSys = prov.parseTranscriptContent(sysOnlyLog, mtime: now, now: now)
    check(parsedSys.title.isEmpty, "SYSTEM_MESSAGE never becomes Antigravity title, got '\(parsedSys.title)'")
}

runTest("registryCapsAtFourAndRanksByUrgency") {
    let reg = AgentRegistry()
    let now = Date().timeIntervalSince1970
    var nodes: [AgentNode] = []
    for i in 0..<8 {
        nodes.append(AgentNode(id: "ag:\(i)", provider: "antigravity", title: "Idle \(i)", phase: .idle, updatedAt: now - Double(i * 10)))
    }
    nodes.append(AgentNode(id: "cx:tools", provider: "codex", title: "Codex Tools", phase: .tools, updatedAt: now - 5))
    nodes.append(AgentNode(id: "cc:wait", provider: "claude_code", title: "Claude Wait", phase: .waitingInput, updatedAt: now - 3))
    reg.replaceProviderAgents("all", nodes: nodes)

    let snap = reg.snapshot(maxCards: 4, now: now)
    check(snap.agents.count == 4, "capped at 4 cards")
    check(snap.agents[0].id == "cc:wait", "waitingInput ranked 1st")
    check(snap.agents[1].id == "cx:tools", "tools ranked 2nd")
    check(snap.counts.active == 2, "active count == 2")
}

runTest("focusPriorityAndChildUpdates") {
    let display = NullDisplayDriver()
    display.connect()
    let controller = MasterController(config: AppConfig(ui: UIConfig(theme: "focus")), driver: display,
                                      renderer: BarRenderer())
    let registry = controller.registry
    var parent = AgentNode(id: "alpha", provider: "test", title: "主任务", phase: .generating, project: "demo")
    var other = AgentNode(id: "beta", provider: "test", title: "另一项", phase: .tools)
    registry.replaceProviderAgents("test", nodes: [parent, other])
    check(controller.buildState().agents.first?.id == "alpha", "initial active task")
    parent.phase = .tools
    other.phase = .generating
    registry.replaceProviderAgents("test", nodes: [parent, other])
    check(controller.buildState().agents.first?.id == "alpha", "tool transitions keep the main card stable")
    other.phase = .error
    registry.upsert(other)
    check(controller.buildState().agents.first?.id == "beta", "error takes priority over working tasks")
    var child = AgentNode(id: "child", provider: "test", title: "审批", phase: .waitingInput,
                          focus: "是否继续？", parentId: parent.id)
    registry.upsert(child)
    let waiting = controller.tick(skipPoll: true)
    check(waiting.0.agents.map(\.id) == ["child", "beta"], "child confirmation occupies the parent slot")
    check(waiting.0.agents[0].project == "demo", "promoted child has project context")
    child.focus = "选择哪个目标？"
    registry.upsert(child)
    let changed = controller.tick(skipPoll: true)
    check(changed.1 !== waiting.1 && changed.0.agents[0].focus == child.focus, "a changed question invalidates the cache")
    other.phase = .waitingInput
    other.updatedAt += 1
    registry.upsert(other)
    check(controller.buildState().agents.map(\.id) == ["child", "beta"], "a second request stays visible")
    child.phase = .idle
    registry.upsert(child)
    check(controller.buildState().agents.map(\.id) == ["beta", "alpha"], "answered child returns its slot")
    child.phase = .waitingInput
    registry.upsert(child)
    controller.setTheme("obsidian")
    check(Set(controller.buildState().agents.map(\.id)) == ["alpha", "beta"], "classic themes keep parent cards")
}

func exportPreview(_ image: CGImage, named name: String) {
    guard let directory = ProcessInfo.processInfo.environment["EXPORT_PREVIEW_DIR"], !directory.isEmpty else { return }
    let url = URL(fileURLWithPath: directory).appendingPathComponent(name + ".png")
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        return check(false, "create \(name) preview")
    }
    CGImageDestinationAddImage(destination, image, nil)
    check(CGImageDestinationFinalize(destination), "write \(name) preview")
}

runTest("focusPaletteContrast") {
    func luminance(_ color: RGB) -> CGFloat {
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.r) + 0.7152 * linear(color.g) + 0.0722 * linear(color.b)
    }
    func contrast(_ first: RGB, _ second: RGB) -> CGFloat {
        let light = luminance(first), dark = luminance(second)
        return (max(light, dark) + 0.05) / (min(light, dark) + 0.05)
    }
    let theme = BarThemes.focus
    for phase in [AgentPhase.waitingInput, .generating, .tools, .idle, .error] {
        let style = theme.surface(for: phase)
        let end = style.gradientEnd ?? style.bg
        let foregrounds = [style.title, style.body, style.muted, style.accentBar]
        for background in [style.bg, style.bg.blended(with: end, ratio: 0.5), end] {
            check(foregrounds.allSatisfy { contrast($0, background) >= 4.5 }, "\(phase) text on card background")
        }
        check(contrast(style.pillFg, style.pillBg) >= 4.5, "\(phase) badge contrast")
    }
}

runTest("coreGraphicsRendererAndRotation") {
    let renderer = BarRenderer(width: 1920, height: 462, maxCards: 4)
    let demo = DemoProvider().poll()
    let reg = AgentRegistry()
    reg.replaceProviderAgents("demo", nodes: demo)
    let snap = reg.snapshot(maxCards: 4)
    let state = BarState(
        agents: snap.agents,
        system: SystemStats(cpuPercent: 25.4, memUsedGB: 18.2, memTotalGB: 32.0, memPercent: 56.8),
        counts: snap.counts,
        providersOnline: ["demo"],
        displayConnected: true,
        displayModel: "AW_F101",
        brightness: 85,
        theme: "obsidian"
    )
    let t0 = ProcessInfo.processInfo.systemUptime
    let img = renderer.render(state)
    let renderMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000
    print(String(format: "  CoreGraphics 1920x462 render time: %.2f ms", renderMs))
    check(img.width == 1920 && img.height == 462, "rendered 1920x462")

    let rot = JungleLeopardProtocol.rotateForPanel(img, rotationCW: 90)
    check(rot.width == 462 && rot.height == 1920, "rotated 462x1920")

    for themeName in ["obsidian", "cyber", "minimal"] {
        var sample = state
        sample.theme = themeName
        exportPreview(renderer.render(sample), named: "preview_colorblock_\(themeName)")
    }
    check(BarThemes.named("focus").name == "focus", "focus theme registered")
    var sample = state
    sample.theme = "focus"
    for count in 0...4 {
        sample.agents = Array(state.agents.prefix(count))
        let frame = renderer.render(sample)
        check(frame.width == 1920 && frame.height == 462, "focus with \(count) cards fits the panel")
        exportPreview(frame, named: "focus-\(count)")
    }
    // Sample away from glyphs and rounded corners. Allow a small amount of gradient dithering.
    func pixel(_ frame: CGImage, _ column: Int, _ row: Int) -> [UInt8] {
        let data = frame.dataProvider!.data! as Data
        let offset = frame.bytesPerRow * row + column * 4
        return Array(data[offset..<(offset + 3)])
    }
    func colorDifference(_ first: [UInt8], _ second: [UInt8]) -> Int {
        zip(first, second).map { abs(Int($0) - Int($1)) }.max() ?? 0
    }
    let panel = renderer.render(sample)
    let rowColors = [116, 238, 360].map { pixel(panel, 740, $0) }
    for (index, color) in rowColors.dropLast().enumerated() {
        check(rowColors.dropFirst(index + 1).allSatisfy { colorDifference(color, $0) > 40 },
              "compact tasks in different phases have distinct backgrounds")
    }
    check(colorDifference(pixel(panel, 80, 346), pixel(panel, 600, 346)) > 80, "completed and remaining steps have distinct fills")
    check(colorDifference(pixel(panel, 1615, 249), pixel(panel, 1745, 249)) > 80, "explicit percentage fills the compact bar")
    check(colorDifference(pixel(panel, 1615, 371), pixel(panel, 1615, 355)) <= 2, "idle row has no progress track")
    sample.showSeconds = true
    sample.agents[0].focus = String(repeating: "这是一行比较长的问题，包含中文、English 和 🧪。", count: 4)
    sample.agents[0].model = String(repeating: "a-very-long-model-name-", count: 4)
    sample.agents[0].steps = []
    sample.agents[1].phase = .waitingInput
    sample.agents[2].phase = .error
    sample.agents[2].progress = nil
    let multiple = renderer.render(sample)
    check(colorDifference(pixel(multiple, 80, 346), pixel(multiple, 80, 362)) <= 2, "unknown progress leaves the main card blank")
    check(colorDifference(pixel(multiple, 740, 116), pixel(multiple, 38, 362)) <= 2, "additional waiting task stays highlighted")
    exportPreview(multiple, named: "focus-multiple")
    sample.agents = Array(state.agents.dropFirst())
    exportPreview(renderer.render(sample), named: "focus-running")
}

runTest("milestoneProviderPlans") {
    let now = Date().timeIntervalSince1970
    let codex = CodexProvider()
    let events = #"""
    {"timestamp":"2026-12-11T12:00:00Z","type":"event_msg","payload":{"type":"task_started"}}
    {"type":"event_msg","payload":{"type":"agent_message","message":"正在验证结果"}}
    {"type":"response_item","payload":{"type":"function_call","name":"functions.update_plan","arguments":"{\"plan\":[{\"step\":\"定位问题\",\"status\":\"completed\"},{\"step\":\"验证结果\",\"status\":\"in_progress\"}]}"}}
    {"type":"response_item","payload":{"type":"function_call","name":"exec_command"}}
    """#
    func parseCodex(_ log: String) -> AgentNode {
        codex.parseJSONLContent(log, fallbackId: "plan", mtime: now, now: now)
    }
    let testNode = parseCodex(events)
    check(testNode.steps.map(\.status) == ["done", "in_progress"], "Codex decodes a JSON string plan")
    check(testNode.focus == "正在验证结果" && testNode.currentTool == "exec_command", "progress survives a tool invocation")
    check(testNode.startedAt != nil, "Codex uses the task start event")
    let question = #"{"type":"response_item","payload":{"type":"function_call","name":"request_user_input_async","arguments":{"questions":[{"title":"现在发布吗？"}]}}}"#
    check(parseCodex(events + "\n" + question).focus == "现在发布吗？", "question overrides previous progress")
    let next = parseCodex(events + "\n" + #"{"type":"event_msg","payload":{"type":"task_started"}}"#)
    check(next.steps.isEmpty && next.focus != testNode.focus && next.startedAt == nil, "new task clears stale data")
    let padding = String(repeating: "A", count: 300_000)
    let largeResult = #"{"type":"response_item","payload":{"type":"function_call_output","output":"\#(padding)"}}"#
    let head = #"{"type":"session_meta","payload":{"session_id":"persistent","cwd":"/work/agent-bar"}}"#
    let oldStart = #"{"timestamp":"2026-12-11T08:00:00Z","type":"event_msg","payload":{"type":"task_started"}}"#
    let tool = #"{"type":"response_item","payload":{"type":"function_call","name":"exec_command"}}"#
    let large = parseCodex([head, oldStart, largeResult, events, largeResult, tool].joined(separator: "\n"))
    check(large.id == "codex:persistent" && large.project == "agent-bar", "long session retains its identity")
    check(large.startedAt == testNode.startedAt && large.steps == testNode.steps, "large tool results don't hide the current turn or plan")
    check(large.focus == testNode.focus && large.phase == .tools, "large session retains latest progress and phase")
    let gap = parseCodex([head, events, String(repeating: largeResult + "\n", count: 29), tool].joined(separator: "\n"))
    check(gap.startedAt == nil && gap.steps.isEmpty, "missing turn metadata never inherits a stale plan or start")

    let claude = ClaudeCodeProvider()
    let transcript = #"""
    {"type":"user","timestamp":"2026-12-11T12:00:00.000Z","message":{"content":"验证登录"}}
    {"type":"assistant","message":{"content":[{"type":"text","text":"正在检查登录"},{"type":"tool_use","name":"TodoWrite","input":{"todos":[{"content":"检查登录","status":"completed"},{"content":"测试回调","status":"in_progress"}]}}]}}
    {"type":"user","message":{"content":[{"type":"tool_result","content":"ok"}]}}
    """#
    func parseClaude(_ log: String) -> AgentNode {
        claude.parseJSONLContent(log, sessionId: "todos", project: "demo", mtime: now, now: now)
    }
    let todos = parseClaude(transcript)
    check(todos.steps.map(\.title) == ["检查登录", "测试回调"] && todos.stepSummary()?.done == 1, "Claude parses TodoWrite")
    check(todos.focus == "正在检查登录" && todos.startedAt == testNode.startedAt, "tool output preserves task context")
    let resumed = parseClaude(transcript + "\n" + #"{"type":"user","message":{"content":"继续下一项"}}"#)
    check(resumed.steps.isEmpty && resumed.focus != todos.focus && resumed.startedAt == nil, "new prompt clears the old checklist")
}

runTest("recentProviderGroups") {
    let manager = FileManager.default
    let directory = manager.temporaryDirectory.appendingPathComponent("agent-bar-fixtures-" + UUID().uuidString)
    let now = Date()
    do {
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        func fixture(_ path: String, _ contents: String, age: Double) throws {
            let file = directory.appendingPathComponent(path)
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: file)
            try manager.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: file.path)
        }
        let parent = #"{"type":"session_meta","payload":{"id":"root","session_id":"root"}}"#
        let other = #"{"type":"session_meta","payload":{"id":"other","session_id":"other"}}"#
        let child = #"{"type":"session_meta","payload":{"id":"child","session_id":"root","parent_thread_id":"root"}}"#
        let question = #"{"type":"response_item","payload":{"type":"function_call","name":"request_user_input_async"}}"#
        try fixture("codex/root.jsonl", parent, age: 30)
        try fixture("codex/child.jsonl", child + "\n" + question, age: 10)
        try fixture("codex/other.jsonl", other, age: 2000)
        for index in 0..<14 {
            let stale = child.replacingOccurrences(of: "child", with: "old-\(index)")
            try fixture("codex/old-\(index).jsonl", stale, age: 900 + Double(index))
            try fixture("brain/empty-\(index)/.system_generated/logs/transcript.jsonl",
                        #"{"type":"PLANNER_RESPONSE","content":"internal"}"#, age: Double(index))
        }
        let prompt = #"{"type":"USER_INPUT","content":"<USER_REQUEST>任务</USER_REQUEST>"}"#
        try fixture("brain/one/.system_generated/logs/transcript.jsonl", prompt, age: 30)
        try fixture("brain/two/.system_generated/logs/transcript.jsonl", prompt, age: 35)
        let codex = CodexProvider(sessionsDir: directory.appendingPathComponent("codex").path, maxSessions: 2)
        let gravity = AntigravityProvider(brainDir: directory.appendingPathComponent("brain").path,
                                          maxSessions: 2, lsAddress: "", csrfToken: "")
        for _ in 0..<2 {
            let collected = codex.poll()
            check(Set(collected.filter { $0.parentId == nil }.map(\.id)) == ["codex:root", "codex:other"],
                  "child files cannot consume independent conversation slots")
            check(collected.contains { $0.id == "codex:child" && $0.parentId == "codex:root" && $0.phase == .waitingInput },
                  "shared session_id never overwrites the parent thread")
            check(gravity.poll().map(\.id) == ["antigravity:one", "antigravity:two"],
                  "internal Antigravity files cannot hide older user conversations")
        }
    } catch {
        check(false, "provider fixtures: \(error)")
    }
}

runTest("rollingTokenUsage") {
    let manager = FileManager.default
    let directory = manager.temporaryDirectory.appendingPathComponent("agent-bar-usage-" + UUID().uuidString)
    let now = Date()
    let formatter = ISO8601DateFormatter()
    let current = formatter.string(from: now.addingTimeInterval(-15))
    let previous = formatter.string(from: now.addingTimeInterval(-3780))
    let expired = formatter.string(from: now.addingTimeInterval(-86_470))
    let future = formatter.string(from: now.addingTimeInterval(3600))
    do {
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        func fixture(_ path: String, _ records: [String]) throws {
            let file = directory.appendingPathComponent(path)
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((records.joined(separator: "\n") + "\n").utf8).write(to: file)
        }
        let parent = #"{"type":"session_meta","payload":{"id":"root","session_id":"root"}}"#
        let child = #"{"type":"session_meta","payload":{"id":"child","parent_thread_id":"root","session_id":"root"}}"#
        func usage(_ stamp: String, _ identifier: String) -> String {
            #"{"timestamp":"\#(stamp)","type":"token_usage_record","payload":{"response_id":"\#(identifier)","usage":{"input_tokens":100,"cached_input_tokens":70,"output_tokens":20,"reasoning_output_tokens":5}}}"#
        }
        let legacy = #"{"timestamp":"\#(previous)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1234,"output_tokens":567},"last_token_usage":{"input_tokens":400,"output_tokens":60}}}}"#
        let large = #"{"type":"response_item","payload":{"type":"function_call_output","output":"\#(String(repeating: "A", count: 300_000))"}}"#
        try fixture("codex/root.jsonl", [parent, legacy, usage(expired, "old"), large,
                                        usage(previous, "first"), large, usage(previous, "first"),
                                        usage(current, "second"), usage(future, "later"), legacy])
        try fixture("codex/sub.jsonl", [child, usage(current, "second"), usage(current, "sub")])
        let codex = CodexProvider(sessionsDir: directory.appendingPathComponent("codex").path)
        func report() -> TokenUsage24h? { codex.poll().first { $0.id == "codex:root" }?.usage24h }
        let initial = report()
        check(initial?.total == 360 && initial?.cached == 210 && initial?.output == 60,
              "deduplicate Codex responses across children and ignore token_count echoes, expired and future records")
        check(initial?.hourly[22] == 120 && initial?.hourly[23] == 240,
              "place calls into rolling hours including records omitted by the card parser")
        check(initial == report(), "re-polling does not duplicate usage")
        let handle = try FileHandle(forWritingTo: directory.appendingPathComponent("codex/root.jsonl"))
        try handle.seekToEnd()
        let pending = usage(current, "next")
        try handle.write(contentsOf: Data(pending.prefix(42).utf8))
        check(report() == initial, "ignore a partially written JSON record")
        try handle.write(contentsOf: Data((pending.dropFirst(42) + "\n").utf8))
        try handle.close()
        check(report()?.total == 480, "finish and count an appended record once")
        try fixture("codex/root.jsonl", [parent, legacy, legacy])
        check(report()?.total == 700, "a truncated rollout drops old totals and deduplicates legacy snapshots")
        let assistant = #"{"timestamp":"\#(current)","type":"assistant","message":{"role":"assistant","id":"msg1","usage":{"input_tokens":7,"cache_creation_input_tokens":3,"cache_read_input_tokens":90,"output_tokens":11}}}"#
        try fixture("claude/project/main.jsonl", [assistant, assistant])
        try fixture("claude/project/main/subagents/child.jsonl", [assistant.replacingOccurrences(of: "msg1", with: "msg2")])
        let claude = ClaudeCodeProvider(projectsDir: directory.appendingPathComponent("claude").path)
        let claudeUsage = claude.poll().first?.usage24h
        check(claudeUsage?.total == 222 && claudeUsage?.cached == 180, "Claude message blocks count once, including cache writes and children")
        let prompt = #"{"type":"USER_INPUT","content":"<USER_REQUEST>进度</USER_REQUEST>"}"#
        let response = #"{"type":"PLANNER_RESPONSE","created_at":"\#(current)","step_index":12,"input_tokens":4,"output_tokens":8,"cache_read_tokens":80,"content":"检查通过","status":"DONE"}"#
        try fixture("brain/one/.system_generated/logs/transcript.jsonl", [prompt, response, response])
        let gravity = AntigravityProvider(brainDir: directory.appendingPathComponent("brain").path,
                                          lsAddress: "", csrfToken: "")
        let completed = gravity.poll().first
        let gravityUsage = completed?.usage24h
        check(gravityUsage?.total == 92 && gravityUsage?.cached == 80, "Antigravity cache reads are separate inputs")
        check(completed?.finalReplyAt != nil && completed?.focus == "检查通过", "Antigravity final reply uses actual text")
        let tool = #"{"type":"GENERIC","status":"DONE"}"#
        try fixture("brain/one/.system_generated/logs/transcript.jsonl", [prompt, response, tool])
        check(gravity.poll().first?.finalReplyAt == nil, "a completed tool cannot trigger an Antigravity reply")
    } catch {
        check(false, "usage fixtures: \(error)")
    }
}

runTest("globalRecentDashboard") {
    let controller = MasterController(config: AppConfig(ui: UIConfig(theme: "milestones")),
                                      driver: NullDisplayDriver(), renderer: BarRenderer())
    let now = Date().timeIntervalSince1970
    func conversation(_ provider: String, _ age: Int, phase: AgentPhase = .idle) -> AgentNode {
        AgentNode(id: "thread-\(age)", provider: provider, title: "Test \(age)", phase: phase,
                  updatedAt: now - Double(age))
    }
    let registry = controller.registry
    registry.replaceProviderAgents("codex", nodes: (1...6).map { conversation("codex", $0) })
    registry.upsert(conversation("antigravity", 7, phase: .waitingInput))
    check(controller.buildState().agents.map(\.id) == (1...6).map { "thread-\($0)" },
          "a single provider can occupy all six slots, an older alert cannot displace them")
    registry.replaceProviderAgents("codex", nodes: [conversation("codex", 1), conversation("codex", 4), conversation("codex", 8)])
    registry.replaceProviderAgents("antigravity", nodes: [conversation("antigravity", 3), conversation("antigravity", 5, phase: .waitingInput)])
    registry.replaceProviderAgents("claude_code", nodes: [conversation("claude_code", 2), conversation("claude_code", 6)])
    check(controller.buildState().agents.map(\.id) == [5, 1, 2, 3, 4, 6].map { "thread-\($0)" },
          "select six by time globally, focus a question within the selection and keep peers chronological")
    registry.replaceProviderAgents("antigravity", nodes: [])
    registry.replaceProviderAgents("claude_code", nodes: [])
    check(controller.buildState().agents.count == 3, "no placeholder conversations are invented")
}

runTest("replyEffectTestPage") {
    let display = NullDisplayDriver()
    display.connect()
    let config = AppConfig(ui: UIConfig(theme: "focus", maxCards: 2, showIdleAgents: false))
    let renderer = BarRenderer()
    let controller = MasterController(config: config, driver: display, renderer: renderer)
    var live = AgentNode(id: "real", provider: "codex", title: "现实会话", phase: .tools)
    controller.registry.upsert(live)
    let initial = controller.tick(skipPoll: true)
    check(initial.0.replyTest == nil && initial.0.agents.map(\.id) == [live.id], "opening the page is passive")
    controller.startReplyTest(.mainCard)
    let main = controller.tick(skipPoll: true)
    check(main.0.replyTest?.scenario == .mainCard && main.0.agents.first?.replyFrame != nil,
          "the primary test uses the real notification renderer")
    check(main.0.theme == "milestones" && main.0.agents.count == 6 && controller.config.ui == config.ui,
          "a test temporarily shows six sample cards without changing preferences")
    check(main.1 !== initial.1 && controller.registry.snapshot().agents.map(\.id) == [live.id],
          "synthetic cards do not enter the real registry")
    exportPreview(main.1, named: "test-page-primary")
    for row in 1...5 {
        controller.startReplyTest(.rightRow, row: row)
        let inline = controller.buildState()
        check(inline.agents.first?.phase == .waitingInput &&
              inline.agents.indices.filter { inline.agents[$0].replyFrame != nil } == [row],
              "only the selected row lights up under a question: \(row)")
        if row == 3 { exportPreview(renderer.render(inline), named: "test-page-row") }
        controller.startReplyTest(.promote, row: row)
        let before = controller.buildState()
        guard let test = before.replyTest, before.agents.count == 6 else {
            return check(false, "promotion playback started with six slots")
        }
        let chosen = before.agents[row]
        check(chosen.phase == .generating && chosen.replyFrame == nil &&
              before.agents.first?.phase == .tools, "the selected row starts in place: \(row)")
        let after = controller.buildState(now: test.replyAt + 0.01)
        check(after.agents.first?.id == chosen.id && after.agents.first?.replyFrame == 0 &&
              Set(after.agents.map(\.id)).count == 6, "promote the same session once: \(row)")
        if row == 3 { exportPreview(renderer.render(after), named: "test-page-promoted") }
    }
    controller.startReplyTest(.all)
    let together = controller.tick(skipPoll: true)
    guard let test = together.0.replyTest else { return check(false, "all-card playback started") }
    check(together.0.agents.compactMap(\.replyFrame).count == 6 && together.0.counts.idle == 6,
          "simultaneous replies use six independent session IDs")
    exportPreview(together.1, named: "test-page-all")
    live.title = "播放期间更新"
    controller.registry.upsert(live)
    check(controller.buildState(now: test.endsAt - 0.01).replyTest != nil, "test lasts for the whole effect")
    let restored = controller.buildState(now: test.endsAt)
    check(restored.replyTest == nil && restored.agents.first?.title == live.title && restored.theme == config.ui.theme,
          "the latest live session and original theme return automatically")
    controller.startReplyTest(.rightRow, row: 50)
    check(controller.buildState().replyTest?.row == 5, "invalid target rows are clamped")
    controller.stopReplyTest()
    let cancelled = controller.tick(skipPoll: true)
    check(cancelled.0.replyTest == nil && cancelled.0.agents.map(\.id) == [live.id] && cancelled.1 !== together.1,
          "stopping immediately replaces the cached sample")
    controller.startReplyTest(.promote)
    controller.setTheme("milestones")
    check(controller.buildState().replyTest == nil, "a theme switch cancels the test")
    controller.startReplyTest(.mainCard)
    controller.sleepNow()
    controller.startReplyTest(.all)
    check(controller.buildState().replyTest == nil && controller.isSleeping, "manual sleep stops testing and stays dark")
}

runTest("thinkingBreath") {
    let config = AppConfig(ui: UIConfig(theme: "milestones"))
    let display = NullDisplayDriver()
    display.connect()
    let renderer = BarRenderer()
    let controller = MasterController(config: config, driver: display, renderer: renderer)
    for row in 1...5 {
        controller.startReplyTest(.thinking, row: row)
        guard let test = controller.buildState().replyTest else { return check(false, "thinking test started") }
        func snapshot(_ elapsed: Double) -> BarState { controller.buildState(now: test.startedAt + elapsed) }
        let start = snapshot(0)
        let peak = snapshot(2)
        check(start.agents.indices.filter { start.agents[$0].thinkingFrame != nil } == [0, row] &&
              start.agents.allSatisfy { $0.replyFrame == nil }, "only the primary and chosen row breathe: \(row)")
        check(start.agents.compactMap(\.thinkingFrame) == [0, 0] && peak.agents.compactMap(\.thinkingFrame) == [20, 20],
              "both positions reach the same peak after two seconds: \(row)")
        if row == 3 {
            let samples = (0..<120).map { snapshot(Double($0) / 30 + 0.001).agents[0].thinkingFrame }
            check(zip(samples, samples.dropFirst()).filter { $0 != $1 }.count == 39,
                  "a four-second cycle at 30 fps has just 40 animation frames")
            check(snapshot(1).agents[0].thinkingFrame == snapshot(3).agents[0].thinkingFrame &&
                  snapshot(4).agents == start.agents, "breathing is symmetric and repeats after four seconds")
            exportPreview(renderer.render(start), named: "test-page-thinking-low")
            exportPreview(renderer.render(peak), named: "test-page-thinking-peak")
        }
        check(snapshot(7.99).replyTest != nil && snapshot(8).replyTest == nil && controller.registry.snapshot().agents.isEmpty,
              "two cycles finish without a simulated final reply: \(row)")
    }

    let still = MasterController(config: config, driver: display, renderer: renderer, reduceMotion: true)
    still.startReplyTest(.thinking)
    check(still.buildState().agents.allSatisfy { $0.thinkingFrame == nil }, "reduce motion keeps thinking static")
    var session = AgentNode(id: "thinking", provider: "test", title: "主卡", phase: .generating)
    controller.registry.upsert(session)
    let active = controller.tick(skipPoll: true)
    check(active.0.agents.first?.thinkingFrame != nil, "live generation breathes outside test playback")
    session.phase = .tools
    controller.registry.upsert(session)
    let tools = controller.tick(skipPoll: true)
    check(tools.0.agents.first?.thinkingFrame == nil && active.1 !== tools.1, "tool use clears the cached breath")
    session.phase = .generating
    controller.registry.upsert(session)
    controller.setTheme("focus")
    check(controller.buildState().agents.first?.thinkingFrame == nil, "other themes remain static")
    controller.setTheme("milestones")
    controller.sleepNow()
    check(controller.buildState().agents.first?.thinkingFrame == nil, "manual sleep stops the animation")
}

runTest("milestonePriorityAndCache") {
    let display = NullDisplayDriver()
    display.connect()
    let controller = MasterController(config: AppConfig(ui: UIConfig(theme: "milestones", showSeconds: true)),
                                      driver: display, renderer: BarRenderer(), reduceMotion: true)
    let now = Date().timeIntervalSince1970
    var nodes = (0..<7).map { index in
        AgentNode(id: "task-\(index)", provider: "test", title: "任务 \(index)", phase: .generating,
                  project: "demo", startedAt: now - 10, updatedAt: now - Double(index))
    }
    controller.registry.replaceProviderAgents("test", nodes: nodes)
    var first = controller.tick(skipPoll: true)
    check(first.0.agents.count == 6 && first.0.counts.displayed == 6 && !first.0.showSeconds, "dashboard shows six at minute precision")
    check(first.0.agents.first?.id == "task-0", "newest active task starts in front")
    for attempt in 1...2 {
        nodes[0].tokensOut += 5
        nodes[0].phase = .tools
        nodes[0].currentTool = "shell-\(attempt)"
        nodes[0].focus = "正在执行工具: \(nodes[0].currentTool)"
        controller.registry.upsert(nodes[0])
        let changed = controller.tick(skipPoll: true)
        check(changed.0.agents.map(\.id) == first.0.agents.map(\.id), "tool use keeps a slot even with seven active tasks")
        if Int(first.0.timestamp / 60) == Int(changed.0.timestamp / 60) {
            check(changed.1 === first.1, "invisible token and tool changes reuse the dashboard image")
        }
        first = changed
    }
    let order = first.0.agents.map(\.id)
    check(order == Array(nodes.prefix(6)).map(\.id), "one main and five distinct peers occupy the display")
    nodes[1].phase = .tools
    controller.registry.upsert(nodes[1])
    let executing = controller.tick(skipPoll: true)
    check(executing.0.agents.map(\.id) == order && executing.1 !== first.1, "a row updates its tool badge without moving")
    nodes[1].phase = .generating
    controller.registry.upsert(nodes[1])
    let generating = controller.tick(skipPoll: true)
    check(generating.0.agents.map(\.id) == order && generating.1 !== executing.1, "generation restores the blue row badge")
    let child = AgentNode(id: "child", provider: "test", title: "确认", phase: .waitingInput,
                          focus: "执行迁移吗？", parentId: nodes[6].id)
    controller.registry.upsert(child)
    let alert = controller.tick(skipPoll: true)
    check(alert.0.agents.first?.id == child.id && alert.0.agents.first?.project == "demo", "hidden parent promotes its question")
    check(alert.1 !== first.1, "alert redraws the dashboard")
    controller.registry.remove(id: child.id)
    check(controller.buildState().agents.first?.id == nodes[0].id, "active card returns after confirmation")
    controller.setTheme("focus")
    let classic = controller.buildState()
    check(classic.agents.count == 4 && classic.showSeconds, "leaving dashboard restores the configured limit and clock")
}

runTest("milestonePanelRendering") {
    check(BarThemes.named("milestones").name == "milestones", "dashboard theme registered")
    let now = Date().timeIntervalSince1970
    let renderer = BarRenderer()
    func sample(_ model: String, _ project: String, _ title: String, _ summary: String,
                _ phase: AgentPhase, _ minutes: Int) -> AgentNode {
        AgentNode(id: project, provider: model, title: title, phase: phase, focus: summary,
                  model: model, project: project, startedAt: now - Double(minutes * 60),
                  updatedAt: now - Double(minutes * 60))
    }

    func render(_ name: String, _ nodes: [AgentNode]) -> CGImage {
        let state = BarState(agents: nodes, system: SystemStats(cpuPercent: 25.4, memUsedGB: 18.2, memTotalGB: 32, memPercent: 56.8),
                             counts: BarCounts(), providersOnline: ["demo"], displayConnected: false, displayModel: "Preview",
                             brightness: 100, theme: "milestones", timezone: "Asia/Shanghai", timestamp: now)
        let frame = renderer.render(state)
        check(frame.width == 1920 && frame.height == 462, "\(name) panel is native size")
        exportPreview(frame, named: "milestone-\(name)")
        return frame
    }

    var waiting = sample("Claude Opus", "notes-api", "变更笔记表结构", "确认笔记数据库迁移脚本", .waitingInput, 7)
    waiting.steps = [AgentStep(title: "检查表结构", status: "done"), AgentStep(title: "准备脚本", status: "done"),
                     AgentStep(title: "可能锁表，等待人工确认", status: "in_progress"), AgentStep(title: "执行迁移")]
    let review = sample("Gemini 4", "agent-bar", "验证副屏布局", "要把新布局应用到副屏吗？", .waitingInput, 13)
    let failure = sample("GPT-5 Codex", "gallery", "图片索引核查", "索引文件下载超时", .error, 4)
    let api = sample("Sonnet 4", "api-edge", "安全审查", "正在整理认证流程的审查意见", .generating, 6)
    let docs = sample("GPT-6 Astra", "docs-rag", "文档索引", "正在重建文档索引", .tools, 2)
    let deployed = sample("Grok 4", "build-tools", "边缘构建", "v2.4.1 已发布，健康检查通过", .idle, 5)
    let primary = sample("GPT-6 Astra", "agent-bar", "调整副屏任务列表", "正在对比五行满屏时的显示效果", .tools, 3)
    let layout = sample("Gemini 4 Neon", "agent-bar", "副屏布局设计", "已导出两套串口屏设计稿", .idle, 22)
    let session = sample("GPT-6 Astra", "sync-client", "连接稳定性测试", "已完成持续连接测试", .idle, 240)
    let alert = render("alert", [waiting, review, failure, api, docs, deployed])
    let running = render("running", [primary, layout, session])
    let registry = AgentRegistry()
    registry.replaceProviderAgents("demo", nodes: DemoProvider().poll())
    let mixed = render("mixed", registry.snapshot().agents)
    let solo = render("solo", [primary])
    var tracked = [waiting, review, failure, api, docs, deployed]
    for index in tracked.indices {
        var report = TokenUsage24h()
        for hour in 0..<24 {
            report.add(input: (hour + 1) * 112_000, output: 1_000, cached: hour * 100_000, hour: hour)
        }
        tracked[index].usage24h = report
    }
    let crowded = render("usage-crowded", tracked)
    let config = AppConfig(ui: UIConfig(theme: "milestones"))
    let notices = MasterController(config: config, driver: NullDisplayDriver(), renderer: renderer)
    let still = MasterController(config: config, driver: NullDisplayDriver(), renderer: renderer, reduceMotion: true)
    let event = Date().timeIntervalSince1970
    let seen = event + 2
    var replied = sample("Codex Micro", "Agent Bar", "查看设备状态和偏好设置", "设备已连接，偏好设置已同步到副屏。", .idle, 0)
    replied.usage24h = tracked[0].usage24h
    replied.updatedAt = event
    replied.finalReplyAt = event - 1
    notices.registry.upsert(replied)
    check(notices.buildState(now: seen).agents.first?.replyFrame == nil, "startup does not replay a past reply")
    replied.finalReplyAt = event
    still.registry.upsert(replied)
    for item in [replied, tracked[3], tracked[4], tracked[5]] { notices.registry.upsert(item) }
    var peer = tracked[1]
    peer.phase = .idle
    notices.registry.upsert(peer)
    var previous = tracked[2]
    previous.phase = .idle
    notices.registry.upsert(previous)
    let firstNotice = notices.buildState(now: seen).agents
    check(firstNotice.count == 6 && firstNotice.first?.id == replied.id && firstNotice.first?.replyFrame == 0,
          "a final answer moves to the main card for five seconds from detection")
    _ = render("reply", firstNotice)
    notices.registry.upsert(replied)
    let dim = notices.buildState(now: seen + 0.83).agents
    check(dim.first?.replyFrame == 8, "a repeated poll keeps the original timer")
    _ = render("reply-soft", dim)
    check(still.buildState(now: seen).agents.first?.replyFrame == 0 &&
          still.buildState(now: seen + 4.99).agents.first?.replyFrame == 0, "reduced motion keeps the card still")
    notices.registry.upsert(tracked[1])
    notices.registry.upsert(tracked[2])
    let urgent = notices.buildState(now: seen + 1).agents
    check(urgent.first?.phase == .waitingInput && urgent.dropFirst().first?.replyFrame == 10,
          "questions stay in front and move the notice into its own row")
    _ = render("reply-urgent", urgent)
    notices.registry.upsert(peer)
    check(notices.buildState(now: seen + 1.5).agents.first?.phase == .error, "an error outranks a reply")
    notices.registry.upsert(previous)
    peer.finalReplyAt = seen + 2
    peer.updatedAt = seen + 2
    notices.registry.upsert(peer)
    let concurrent = notices.buildState(now: seen + 2).agents
    check(concurrent.first?.id == peer.id && concurrent.compactMap(\.replyFrame).count == 2,
          "concurrent answers have independent timers")
    check(notices.buildState(now: seen + 4.99).agents.compactMap(\.replyFrame).count == 2 &&
          notices.buildState(now: seen + 5).agents.compactMap(\.replyFrame) == [30], "each answer expires after five seconds")
    peer.phase = .generating
    notices.registry.upsert(peer)
    check(notices.buildState(now: seen + 5.1).agents.allSatisfy { $0.replyFrame == nil }, "a new turn dismisses the notice")
    replied.updatedAt = seen + 20
    notices.registry.upsert(replied)
    check(notices.buildState(now: seen + 20).agents.allSatisfy { $0.replyFrame == nil }, "touching a file cannot replay its answer")
    let secondary = MasterController(config: config, driver: NullDisplayDriver(), renderer: renderer)
    var childReply = replied
    childReply.parentId = "background"
    childReply.finalReplyAt = Date().timeIntervalSince1970
    secondary.registry.upsert(childReply)
    check(secondary.buildState().agents.first?.replyFrame == nil, "orphaned subagents cannot announce completion")
    childReply.parentId = nil
    secondary.registry.upsert(childReply)
    secondary.sleepNow()
    let sleeping = secondary.tick(skipPoll: true).0
    check(secondary.isSleeping && sleeping.brightness == 0 && sleeping.agents.first?.replyFrame == nil,
          "a final answer respects manual sleep")
    for index in tracked.indices { tracked[index].phase = .idle }
    let idleUsage = render("usage-idle", tracked)
    tracked[1].usage24h = nil
    let partial = render("usage-partial", tracked)

    func pixel(_ frame: CGImage, _ column: Int, _ row: Int) -> [UInt8] {
        let data = frame.dataProvider!.data! as Data
        let offset = frame.bytesPerRow * row + column * 4
        return Array(data[offset..<(offset + 3)])
    }
    let amber = pixel(alert, 40, 121)
    let blue = pixel(running, 40, 121)
    check(amber[2] > amber[0] && blue[0] > blue[2], "alert and running headers use warm and cool colors")
    // Sample the colored background between the rounded edge and the symbol (BGRA).
    let badges = [176, 235, 294, 353, 412].map { pixel(alert, 1621, $0) }
    check(Set(badges).count == 5, "all five statuses have distinct badges without a plan")
    check(badges[0][2] > 200 && badges[0][1] > 145 && badges[0][0] < 100, "confirmation is amber")
    check(badges[1][2] > 200 && badges[1][1] < 145, "error is red")
    check(badges[2][0] > badges[2][1] && badges[2][1] > badges[2][2], "generation is blue")
    check(badges[3][1] > badges[3][0] && badges[3][1] > badges[3][2], "tool use is mint")
    let idleBackground: [UInt8] = [68, 55, 53] // Lavender blended over the dark surface, in BGR order.
    check(zip(badges[4], idleBackground).allSatisfy { abs(Int($0) - Int($1)) <= 4 }, "idle matches the tinted lavender background")
    check(pixel(running, 1621, 220) == badges[4] && pixel(running, 1621, 368) == badges[4], "two idle rows retain color")
    check(pixel(mixed, 1621, 196) == badges[2] && pixel(mixed, 1621, 294) == badges[3], "steps and percentages still show status badges")
    check(pixel(solo, 1621, 294) == pixel(solo, 1540, 294), "the primary task is not repeated in an empty table")
    for kind in WatermarkKind.allCases {
        check(WatermarkIcons.cgImage(for: kind) != nil, "brand icon is available for \(kind.rawValue)")
    }
    func region(_ frame: CGImage, _ rect: CGRect) -> Data {
        // A cropped CGImage can still share full-width rows with the original frame.
        let pixels = frame.dataProvider!.data! as Data
        let pixelSize = frame.bitsPerPixel / 8
        var result = Data()
        for row in Int(rect.minY)..<Int(rect.maxY) {
            let start = row * frame.bytesPerRow + Int(rect.minX) * pixelSize
            result.append(pixels[start..<(start + Int(rect.width) * pixelSize)])
        }
        return result
    }
    let breathing = MasterController(config: config, driver: NullDisplayDriver(), renderer: renderer)
    breathing.startReplyTest(.thinking, row: 3)
    if let test = breathing.buildState().replyTest {
        let low = renderer.render(breathing.buildState(now: test.startedAt))
        let peak = renderer.render(breathing.buildState(now: test.startedAt + 2))
        check(pixel(peak, 40, 121)[0] > pixel(low, 40, 121)[0] &&
              pixel(peak, 1621, 294)[0] > pixel(low, 1621, 294)[0], "the blue header and selected badge brighten")
        let body = CGRect(x: 30, y: 156, width: 540, height: 278)
        let peers = CGRect(x: 603, y: 148, width: 1280, height: 115)
        check(region(low, body) == region(peak, body) && region(low, peers) == region(peak, peers),
              "breathing preserves the primary text and idle rows")
    }
    let usageArea = CGRect(x: 720, y: 1, width: 555, height: 68)
    check(region(crowded, usageArea) != region(alert, usageArea), "usage replaces the empty readout in a busy header")
    check(region(partial, usageArea) != region(idleUsage, usageArea), "partial coverage changes the header")
    check(region(crowded, CGRect(x: 1290, y: 0, width: 630, height: 70)) == region(alert, CGRect(x: 1290, y: 0, width: 630, height: 70)),
          "usage leaves CPU, memory and clock unchanged")
    var hidden = session
    hidden.usage24h = TokenUsage24h()
    hidden.usage24h?.add(input: 900_000_000, output: 100, cached: 0, hour: 23)
    let overflow = render("usage-overflow", tracked + [hidden])
    let header = CGRect(x: 0, y: 0, width: 1920, height: 72)
    check(region(overflow, header) == region(partial, header), "the seventh session cannot change header usage")
    let display = NullDisplayDriver()
    display.connect()
    let controller = MasterController(config: AppConfig(ui: UIConfig(theme: "milestones")), driver: display, renderer: renderer)
    var visible = tracked[0]
    controller.registry.upsert(visible)
    let before = controller.tick(skipPoll: true)
    visible.usage24h?.add(input: 20_000_000, output: 100, cached: 0, hour: 23)
    controller.registry.upsert(visible)
    let after = controller.tick(skipPoll: true)
    check(before.1 !== after.1, "rolling usage invalidates the cached dashboard")
    let child = AgentNode(id: "question", provider: visible.provider, title: "确认", phase: .waitingInput, parentId: visible.id)
    controller.registry.upsert(child)
    let promoted = controller.buildState()
    check(promoted.agents.count == 1 && promoted.agents.first?.usage24h == visible.usage24h,
          "a promoted child retains exactly one copy of the group total")
}

print("\nSummary: \(passed) assertions passed, \(failed) failed.")
exit(failed == 0 ? 0 : 1)
