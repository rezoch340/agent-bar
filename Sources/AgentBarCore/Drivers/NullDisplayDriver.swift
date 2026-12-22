import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public final class NullDisplayDriver: DisplayDriver {
    public private(set) var isConnected: Bool = false
    public private(set) var info: DisplayInfo
    public private(set) var framesPushed: Int = 0
    private let outputPath: String?

    public init(width: Int = 1920, height: Int = 462, outputPath: String? = nil, brightness: Int = 85) {
        self.info = DisplayInfo(width: width, height: height, model: "Virtual Preview Display", version: "sim", brightness: brightness, port: "virtual")
        self.outputPath = outputPath
    }

    @discardableResult
    public func connect() -> Bool {
        isConnected = true
        return true
    }

    public func close() {
        isConnected = false
    }

    @discardableResult
    public func setBrightness(_ level: Int) -> Bool {
        info.brightness = max(0, min(100, level))
        return true
    }

    @discardableResult
    public func pushFrame(_ image: CGImage) -> Bool {
        guard isConnected else { return false }
        framesPushed += 1
        if let outPath = outputPath {
            let url = URL(fileURLWithPath: outPath)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tmp = url.appendingPathExtension("tmp")
            if let dest = CGImageDestinationCreateWithURL(tmp as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, image, nil)
                if CGImageDestinationFinalize(dest) {
                    _ = try? FileManager.default.replaceItemAt(url, withItemAt: tmp)
                }
            }
        }
        return true
    }
}
