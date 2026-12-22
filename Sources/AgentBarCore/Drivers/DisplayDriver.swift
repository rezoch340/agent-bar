import CoreGraphics
import Foundation

public struct DisplayInfo: Codable, Equatable {
    public var width: Int
    public var height: Int
    public var model: String
    public var version: String
    public var uid: String
    public var brightness: Int
    public var angle: Int
    public var port: String

    public init(
        width: Int = 1920,
        height: Int = 462,
        model: String = "Unknown",
        version: String = "",
        uid: String = "",
        brightness: Int = 85,
        angle: Int = 270,
        port: String = ""
    ) {
        self.width = width
        self.height = height
        self.model = model
        self.version = version
        self.uid = uid
        self.brightness = brightness
        self.angle = angle
        self.port = port
    }
}

public protocol DisplayDriver: AnyObject {
    var isConnected: Bool { get }
    var info: DisplayInfo { get }
    @discardableResult func connect() -> Bool
    func close()
    @discardableResult func setBrightness(_ level: Int) -> Bool
    @discardableResult func pushFrame(_ image: CGImage) -> Bool
    func setColorCalibration(_ calibration: ColorCalibration)
}

public extension DisplayDriver {
    func setColorCalibration(_ calibration: ColorCalibration) {}
}
