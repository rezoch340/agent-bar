import CoreGraphics
import Darwin
import Foundation
import ImageIO
import IOKit
import UniformTypeIdentifiers

public enum JungleLeopardProtocol {
    public static let magic: [UInt8] = [0x55, 0xAA]
    public static let stopMarker: [UInt8] = [0xFF, 0xD9, 0xFF, 0xD9]

    public static let cmdRestart: UInt8 = 0x01
    public static let cmdBrightness: UInt8 = 0x03
    public static let cmdInfo: UInt8 = 0x06
    public static let cmdStartLive: UInt8 = 0x11
    public static let cmdClose: UInt8 = 0x21

    public static let knownVID = 0x33C3
    public static let knownPID = 0x7792
    static let v2Model = "AW_F101-NOR-FL7707N-9.16inch-hor"
    static let cmdV2Setup: UInt8 = 0x26

    public static func buildPacket(cmd: UInt8, payload: [UInt8] = []) -> Data {
        let total = UInt16(7 + payload.count)
        var bytes: [UInt8] = [
            0x55, 0xAA,
            UInt8(total & 0xFF),
            UInt8((total >> 8) & 0xFF),
            cmd
        ]
        bytes.append(contentsOf: payload)
        let sum = bytes.reduce(UInt32(0)) { $0 + UInt32($1) } & 0xFFFF
        bytes.append(UInt8(sum & 0xFF))
        bytes.append(UInt8((sum >> 8) & 0xFF))
        return Data(bytes)
    }

    public static func parsePacket(_ raw: Data) -> (cmd: UInt8, payload: Data)? {
        var buffer = raw
        return takePacket(from: &buffer)
    }

    /// Keep a fragmented reply, skipping noise and bad checksums even if the next
    /// valid response was delivered by the same read.
    static func takePacket(from buffer: inout Data) -> (cmd: UInt8, payload: Data)? {
        while let start = buffer.firstIndex(of: magic[0]) {
            buffer.removeFirst(start - buffer.startIndex)
            guard buffer.count >= 2 else { return nil }
            guard buffer[start + 1] == magic[1] else { buffer.removeFirst(); continue }
            guard buffer.count >= 4 else { return nil }
            let total = Int(buffer[start + 2]) | (Int(buffer[start + 3]) << 8)
            guard (7...4096).contains(total) else { buffer.removeFirst(); continue }
            guard buffer.count >= total else { return nil }
            let end = start + total
            let expected = UInt16(buffer[end - 2]) | (UInt16(buffer[end - 1]) << 8)
            let actual = buffer[start..<(end - 2)].reduce(UInt16(0)) { $0 &+ UInt16($1) }
            guard expected == actual else { buffer.removeFirst(); continue }
            let packet = (buffer[start + 4], Data(buffer[(start + 5)..<(end - 2)]))
            buffer.removeFirst(total)
            return packet
        }
        buffer.removeAll(keepingCapacity: true)
        return nil
    }

    /// F101 v5.3: [4B LE length][JPEG bytes][2B LE sum(header + JPEG)].
    public static func wrapJPEGv28(_ jpeg: Data) -> Data {
        let n = UInt32(jpeg.count)
        var out = Data(capacity: 4 + jpeg.count + 2)
        let h0 = UInt8(n & 0xFF)
        let h1 = UInt8((n >> 8) & 0xFF)
        let h2 = UInt8((n >> 16) & 0xFF)
        let h3 = UInt8((n >> 24) & 0xFF)
        out.append(contentsOf: [h0, h1, h2, h3])
        out.append(jpeg)

        var sum: UInt32 = UInt32(h0) + UInt32(h1) + UInt32(h2) + UInt32(h3)
        jpeg.withUnsafeBytes { ptr in
            for b in ptr { sum &+= UInt32(b) }
        }
        let crc = UInt16(sum & 0xFFFF)
        out.append(UInt8(crc & 0xFF))
        out.append(UInt8((crc >> 8) & 0xFF))
        return out
    }

    public static func parseFirmwareVersion(_ str: String) -> Double? {
        let pattern = #"[\d.]+"#
        guard let range = str.range(of: pattern, options: .regularExpression) else { return nil }
        return Double(str[range])
    }

    /// Rotate landscape CGImage clockwise by 0/90/180/270 degrees for panel framebuffer
    /// using exact 1:1 nearest pixels in sRGB color space, optionally applying software panel calibration.
    public static func rotateForPanel(_ image: CGImage, rotationCW: Int, calibration: ColorCalibration = .standard) -> CGImage {
        let deg = ((rotationCW % 360) + 360) % 360
        if deg == 0 && calibration.isIdentity { return image }

        let srcW = image.width
        let srcH = image.height
        let dstW = (deg == 90 || deg == 270) ? srcH : srcW
        let dstH = (deg == 90 || deg == 270) ? srcW : srcH
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: dstW * 4,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return image
        }

        ctx.interpolationQuality = .none
        switch deg {
        case 90:
            ctx.translateBy(x: 0, y: CGFloat(dstH))
            ctx.rotate(by: -.pi / 2)
        case 180:
            ctx.translateBy(x: CGFloat(dstW), y: CGFloat(dstH))
            ctx.rotate(by: .pi)
        case 270:
            ctx.translateBy(x: CGFloat(dstW), y: 0)
            ctx.rotate(by: .pi / 2)
        default:
            break
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))

        if !calibration.isIdentity, let rawPtr = ctx.data {
            applyCalibrationInPlace(
                pixels: rawPtr.assumingMemoryBound(to: UInt8.self),
                pixelCount: dstW * dstH,
                calibration: calibration
            )
        }
        return ctx.makeImage() ?? image
    }

    /// Ultra-fast 256-entry RGB LUT + optional saturation pass on BGRA32LE framebuffer (~1.5 ms).
    private static func applyCalibrationInPlace(pixels: UnsafeMutablePointer<UInt8>, pixelCount: Int, calibration cal: ColorCalibration) {
        let w = max(-30.0, min(30.0, cal.warmth)) / 100.0   // +warmth => boost R, reduce B
        let t = max(-30.0, min(30.0, cal.tint)) / 100.0     // -tint   => reduce G, boost R/B slightly
        let g = max(0.70, min(1.45, cal.gamma))
        let sat = max(0.50, min(1.45, cal.saturation))

        // 将通道增益和色温、色调合并进原有查找表，像素只需遍历一次。
        let gainR = (1.0 + w * 0.45 - t * 0.12) * max(0, min(2, cal.gainR))
        let gainG = (1.0 + t * 0.45) * max(0, min(2, cal.gainG))
        let gainB = (1.0 - w * 0.55 - t * 0.12) * max(0, min(2, cal.gainB))

        var lutR = [UInt8](repeating: 0, count: 256)
        var lutG = [UInt8](repeating: 0, count: 256)
        var lutB = [UInt8](repeating: 0, count: 256)

        for i in 0..<256 {
            let norm = pow(Double(i) / 255.0, g)
            lutR[i] = UInt8(max(0, min(255, Int((norm * gainR * 255.0).rounded()))))
            lutG[i] = UInt8(max(0, min(255, Int((norm * gainG * 255.0).rounded()))))
            lutB[i] = UInt8(max(0, min(255, Int((norm * gainB * 255.0).rounded()))))
        }

        let adjustSat = abs(sat - 1.0) >= 0.01
        let satF = Float(sat)
        var idx = 0
        let totalBytes = pixelCount * 4
        // Byte order is BGRA (little-endian noneSkipFirst)
        if !adjustSat {
            while idx < totalBytes {
                pixels[idx] = lutB[Int(pixels[idx])]
                pixels[idx + 1] = lutG[Int(pixels[idx + 1])]
                pixels[idx + 2] = lutR[Int(pixels[idx + 2])]
                idx += 4
            }
        } else {
            while idx < totalBytes {
                let b = Float(lutB[Int(pixels[idx])])
                let gr = Float(lutG[Int(pixels[idx + 1])])
                let r = Float(lutR[Int(pixels[idx + 2])])
                let luma = 0.2126 * r + 0.7152 * gr + 0.0722 * b
                let nb = luma + (b - luma) * satF
                let ng = luma + (gr - luma) * satF
                let nr = luma + (r - luma) * satF
                pixels[idx] = UInt8(max(0, min(255, Int(nb))))
                pixels[idx + 1] = UInt8(max(0, min(255, Int(ng))))
                pixels[idx + 2] = UInt8(max(0, min(255, Int(nr))))
                idx += 4
            }
        }
    }

    public static func discoverSerialPort() -> String? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOSerialBSDClient"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { return nil }
            defer { IOObjectRelease(service) }
            func property(_ key: String) -> Any? {
                IORegistryEntrySearchCFProperty(service, kIOServicePlane, key as CFString, nil, options)
            }
            guard property("idVendor") as? Int == knownVID,
                  property("idProduct") as? Int == knownPID,
                  let path = property("IOCalloutDevice") as? String,
                  FileManager.default.fileExists(atPath: path) else { continue }
            return path
        }
    }
}

public final class JungleLeopardDriver: DisplayDriver {
    private let configuredPort: String
    private let width: Int
    private let height: Int
    private let rotation: Int
    private let maxQuality: Int
    private let maxJPEGBytes: Int
    private var adaptiveQuality: Int
    private var targetBrightness: Int
    private var calibration: ColorCalibration
    // Keep the source alive. A released CGImage's address can be reused by the next frame.
    private var cachedImage: CGImage?
    private var cachedWireData: Data?

    private let lock = NSLock()
    private var fd: Int32 = -1
    private var input = Data()
    private var isV2 = false
    private var lastLive: TimeInterval = 0
    private var useWrapper = true
    private var _info: DisplayInfo

    public init(
        port: String = "auto",
        width: Int = 1920,
        height: Int = 462,
        rotation: Int = 90,
        jpegQuality: Int = 90,
        maxJPEGKB: Int = DisplayConfig.defaultMaxJpegKB,
        brightness: Int = 85,
        calibration: ColorCalibration = .standard
    ) {
        self.configuredPort = port
        self.width = width
        self.height = height
        self.rotation = rotation
        self.maxQuality = max(40, min(96, jpegQuality))
        self.adaptiveQuality = max(40, min(96, jpegQuality))
        self.maxJPEGBytes = max(48, maxJPEGKB) * 1024
        self.targetBrightness = max(0, min(100, brightness))
        self.calibration = calibration
        self._info = DisplayInfo(width: width, height: height, model: "Jungle Leopard (disconnected)")
    }

    public func setColorCalibration(_ calibration: ColorCalibration) {
        lock.lock()
        self.calibration = calibration
        self.cachedImage = nil
        self.cachedWireData = nil
        lock.unlock()
    }

    public var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fd >= 0
    }

    var supportsCachedStreaming: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fd >= 0 && isV2
    }

    public var info: DisplayInfo {
        lock.lock()
        defer { lock.unlock() }
        return _info
    }

    private func resolvePort() -> String? {
        if !configuredPort.isEmpty && configuredPort != "auto" {
            return FileManager.default.fileExists(atPath: configuredPort) ? configuredPort : nil
        }
        return JungleLeopardProtocol.discoverSerialPort()
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func error(_ message: String) -> NSError {
        NSError(domain: "JungleLeopard", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func configureTermios() throws {
        var attrs = termios()
        guard tcgetattr(fd, &attrs) == 0 else { throw error("Cannot read serial settings") }
        cfmakeraw(&attrs)
        attrs.c_cflag = tcflag_t(CS8 | CREAD | CLOCAL)
        guard cfsetspeed(&attrs, speed_t(B115200)) == 0,
              tcsetattr(fd, TCSANOW, &attrs) == 0,
              tcflush(fd, TCIOFLUSH) == 0 else { throw error("Cannot configure serial port") }

        // macOS IOSSIOSPEED = _IOW('T', 2, speed_t). Virtual terminals don't implement it.
        if _info.port.hasPrefix("/dev/cu.usbmodem") {
            var speed: speed_t = 2_000_000
            var dtr: Int32 = TIOCM_DTR
            guard ioctl(fd, UInt(0x80085402), &speed) == 0,
                  ioctl(fd, UInt(TIOCMBIS), &dtr) == 0 else { throw error("Cannot configure USB CDC") }
        }
    }

    private func waitFor(_ event: Int32, until deadline: TimeInterval) throws {
        var status = pollfd(fd: fd, events: Int16(event), revents: 0)
        while now < deadline {
            let remaining = max(1, Int32(((deadline - now) * 1000).rounded(.up)))
            let result = Darwin.poll(&status, 1, remaining)
            if result < 0 && errno == EINTR { continue }
            if result == 0 { break }
            guard result > 0, status.revents & Int16(POLLERR | POLLHUP | POLLNVAL) == 0 else {
                throw error("Serial port disconnected")
            }
            if status.revents & Int16(event) != 0 { return }
        }
        throw error(event == POLLIN ? "Serial reply timed out" : "Serial write timed out")
    }

    /// The deadline covers the entire frame, including short writes and the host output queue.
    /// Emptying this queue is not an acknowledgement from the LCD.
    private func writeAll(_ data: Data, until cutoff: TimeInterval? = nil) throws {
        let deadline = cutoff ?? (now + 0.5)
        try data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var sent = 0
            while sent < bytes.count {
                guard now < deadline else { throw error("Serial write timed out") }
                let count = Darwin.write(fd, base.advanced(by: sent), bytes.count - sent)
                if count > 0 {
                    sent += count
                } else if count < 0 && errno == EAGAIN {
                    try waitFor(POLLOUT, until: deadline)
                } else if count == 0 || errno != EINTR {
                    throw error("Serial write failed")
                }
            }
        }
        var pending: Int32 = 0
        while true {
            guard ioctl(fd, UInt(TIOCOUTQ), &pending) == 0 else { throw error("Cannot query serial output queue") }
            if pending == 0 { return }
            guard now < deadline else { throw error("Serial output queue stalled") }
            usleep(250)
        }
    }

    private func command(_ code: UInt8, payload: [UInt8] = [], timeout: TimeInterval = 0.35) throws -> Data {
        try writeAll(JungleLeopardProtocol.buildPacket(cmd: code, payload: payload))
        let deadline = now + timeout
        var bytes = [UInt8](repeating: 0, count: 4096)
        while true {
            while let packet = JungleLeopardProtocol.takePacket(from: &input) {
                if packet.cmd == code { return packet.payload }
                if packet.cmd == 0xff { throw error("Display stopped streaming") }
            }
            try waitFor(POLLIN, until: deadline)
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count < 0 && (errno == EAGAIN || errno == EINTR) { continue }
            guard count > 0 else { throw error("Serial read failed") }
            input.append(contentsOf: bytes.prefix(count))
        }
    }

    private func resetStream() throws {
        try writeAll(Data(JungleLeopardProtocol.stopMarker))
        usleep(1_000)
        try writeAll(Data(repeating: 0, count: 4))
        usleep(200_000)
        input.removeAll()
        guard tcflush(fd, TCIFLUSH) == 0 else { throw error("Cannot clear serial input") }
    }

    private func startLive() throws {
        guard try command(JungleLeopardProtocol.cmdStartLive) == Data([0]) else {
            throw error("Live mode rejected")
        }
        lastLive = now
    }

    private func applyBrightness() throws {
        guard try command(JungleLeopardProtocol.cmdBrightness, payload: [UInt8(targetBrightness)]) == Data([0]) else {
            throw error("Brightness rejected")
        }
        _info.brightness = targetBrightness
        usleep(40_000)
        try startLive()
    }

    @discardableResult
    public func connect() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        closeLocked()
        guard let port = resolvePort() else { return false }
        fd = Darwin.open(port, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return false }
        do {
            _info.port = port
            try configureTermios()
            try resetStream()
            let reply = try command(JungleLeopardProtocol.cmdInfo, timeout: 1.5)
            guard let object = try JSONSerialization.jsonObject(with: reply) as? [String: Any],
                  let device = object["data"] as? [String: Any],
                  let model = device["model"] as? String, !model.isEmpty,
                  let version = device["version"] as? String,
                  let firmware = JungleLeopardProtocol.parseFirmwareVersion(version),
                  let panelWidth = device["width"] as? Int, let panelHeight = device["height"] as? Int,
                  panelWidth == width, panelHeight == height else { throw error("Invalid or incompatible display identity") }
            _info = DisplayInfo(width: panelWidth, height: panelHeight, model: model, version: version,
                                uid: device["uid"] as? String ?? "", brightness: device["brightness"] as? Int ?? targetBrightness,
                                angle: device["angle"] as? Int ?? 270, port: port)
            useWrapper = firmware > 2.8
            isV2 = model == JungleLeopardProtocol.v2Model && (5..<6).contains(firmware)
            if isV2 {
                guard try command(JungleLeopardProtocol.cmdV2Setup, payload: [10]) == Data([1]) else {
                    throw error("V2 setup rejected")
                }
                usleep(160_000)
            }
            try applyBrightness()
            fputs("[driver] Connected to \(model) (\(width)x\(height) v\(version), V2=\(isV2)) on \(port)\n", stderr)
            return true
        } catch {
            fputs("[driver] Connect failed on \(port): \(error.localizedDescription)\n", stderr)
            closeLocked()
            return false
        }
    }

    @discardableResult
    public func setBrightness(_ level: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        targetBrightness = max(0, min(100, level))
        guard fd >= 0 else { return false }
        do {
            try resetStream()
            try applyBrightness()
            return true
        } catch {
            fputs("[driver] Brightness failed: \(error.localizedDescription)\n", stderr)
            closeLocked()
            return false
        }
    }

    public func encodeJPEG(_ image: CGImage) -> Data {
        lock.lock()
        defer { lock.unlock() }
        return encodeLocked(image)
    }

    private func encodeLocked(_ image: CGImage) -> Data {
        let rotated = JungleLeopardProtocol.rotateForPanel(image, rotationCW: rotation, calibration: calibration)
        // Reserve the V2 length header and checksum inside the configured packet budget.
        let limit = isV2 ? min(maxJPEGBytes, 120 * 1024) - 6 : maxJPEGBytes
        var quality = adaptiveQuality
        while true {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return Data() }
            let options = [kCGImageDestinationLossyCompressionQuality: Double(quality) / 100.0]
            CGImageDestinationAddImage(destination, rotated, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return Data() }
            if output.length <= limit {
                adaptiveQuality = output.length < limit * 85 / 100 ? min(maxQuality, quality + 2) : quality
                return output as Data
            }
            guard quality > 1 else { return Data() }
            let step = max(4, min(16, (output.length - limit) * 40 / limit))
            quality = max(1, quality - step)
        }
    }

    @discardableResult
    public func pushFrame(_ image: CGImage) -> Bool {
        pushFrame(image, updateStartedAt: nil)
    }

    /// Only newly rendered updates at <= 15 Hz use the measured V2 burst.
    /// Cached keepalives, sleep, and 30 Hz updates each issue a single write.
    func pushFrame(_ image: CGImage, updateStartedAt: TimeInterval?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard fd >= 0 else { return false }
        let wire: Data
        if cachedImage === image, let cached = cachedWireData {
            wire = cached
        } else {
            let jpeg = encodeLocked(image)
            guard !jpeg.isEmpty else { return false }
            wire = useWrapper ? JungleLeopardProtocol.wrapJPEGv28(jpeg) : jpeg
            cachedImage = image
            cachedWireData = wire
        }
        do {
            // Independent, acknowledged control transfer between complete pictures.
            if isV2 && now - lastLive >= 1.25 { try startLive() }
            let deadline = now + 0.5
            try writeAll(wire, until: deadline)
            if isV2, let start = updateStartedAt {
                // In the 120 fps recording the best of the four 15 Hz trials
                // sent copies at 26, 38 and 50 ms from render start. Reserve
                // the last ~13 ms of the slot for finishing a transfer.
                for offset in [0.026, 0.038, 0.050] {
                    let delay = start + offset - now
                    if delay > 0 { Thread.sleep(forTimeInterval: delay) }
                    guard now - start < 0.054 else { break }
                    try writeAll(wire, until: deadline)
                }
            }
            return true
        } catch {
            fputs("[driver] pushFrame failed: \(error.localizedDescription); closing for reconnect\n", stderr)
            closeLocked()
            return false
        }
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        closeLocked()
    }

    private func closeLocked() {
        if fd >= 0 {
            tcflush(fd, TCIOFLUSH)
            Darwin.close(fd)
            fd = -1
        }
        input.removeAll()
        cachedImage = nil
        cachedWireData = nil
        adaptiveQuality = maxQuality
        isV2 = false
        _info = DisplayInfo(width: width, height: height, model: "Jungle Leopard (disconnected)")
    }
}
