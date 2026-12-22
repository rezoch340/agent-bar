import Foundation

/// Software color calibration applied exclusively to the outgoing USB display framebuffer
/// to compensate for panel tint / color temperature / gamma shifts on 9.16" IPS screens.
public struct ColorCalibration: Codable, Equatable {
    /// -30 (cooler/bluer) ... +30 (warmer/more amber)
    public var warmth: Double
    /// -30 (remove green cast / more magenta) ... +30 (more green)
    public var tint: Double
    /// 0.75 (brighter shadows) ... 1.35 (deeper contrast/gamma)
    public var gamma: Double
    /// 0.60 (softer) ... 1.35 (more vivid)
    public var saturation: Double
    /// 伽马校正后的独立通道增益，旧配置默认不改变通道比例。
    public var gainR: Double
    public var gainG: Double
    public var gainB: Double

    public init(warmth: Double = 0, tint: Double = 0, gamma: Double = 1.0, saturation: Double = 1.0,
                gainR: Double = 1, gainG: Double = 1, gainB: Double = 1) {
        self.warmth = warmth
        self.tint = tint
        self.gamma = gamma
        self.saturation = saturation
        self.gainR = gainR
        self.gainG = gainG
        self.gainB = gainB
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(warmth: try values.decodeIfPresent(Double.self, forKey: .warmth) ?? 0,
                  tint: try values.decodeIfPresent(Double.self, forKey: .tint) ?? 0,
                  gamma: try values.decodeIfPresent(Double.self, forKey: .gamma) ?? 1,
                  saturation: try values.decodeIfPresent(Double.self, forKey: .saturation) ?? 1,
                  gainR: try values.decodeIfPresent(Double.self, forKey: .gainR) ?? 1,
                  gainG: try values.decodeIfPresent(Double.self, forKey: .gainG) ?? 1,
                  gainB: try values.decodeIfPresent(Double.self, forKey: .gainB) ?? 1)
    }

    public var isIdentity: Bool {
        gainR == 1 && gainG == 1 && gainB == 1 &&
        abs(warmth) < 0.01 && abs(tint) < 0.01 && abs(gamma - 1.0) < 0.01 && abs(saturation - 1.0) < 0.01
    }

    public static let standard = ColorCalibration(warmth: 0, tint: 0, gamma: 1.0, saturation: 1.0)
    public static let warmFix = ColorCalibration(warmth: 12, tint: -5, gamma: 1.06, saturation: 0.94)
    public static let softCinema = ColorCalibration(warmth: 6, tint: -2, gamma: 1.12, saturation: 0.86)
    /// 丛林豹 AW_F101-NOR-FL7707N-9.16inch-hor 与 Mac 同屏比对的校色参数。
    public static let jungleLeopard916 = ColorCalibration(gamma: 0.88, gainR: 1.00, gainG: 0.76, gainB: 0.54)
}

public struct DisplayConfig: Codable, Equatable {
    public static let defaultMaxJpegKB = 100
    public static let defaultFPS = 30.0

    public var port: String
    public var width: Int
    public var height: Int
    /// Degrees clockwise to rotate the rendered 1920x462 canvas before sending.
    /// For Jungle Leopard 9.16" (hardware angle=270, USB on left), 90 produces 462x1920.
    public var rotation: Int
    public var brightness: Int
    public var jpegQuality: Int
    public var maxJpegKB: Int
    public var fps: Double
    /// Auto-sleep (backlight 0 + black frame) after this many minutes with 0 active agents. 0 disables.
    public var idleSleepMinutes: Double
    public var calibration: ColorCalibration

    public init(
        port: String = "auto",
        width: Int = 1920,
        height: Int = 462,
        rotation: Int = 90,
        brightness: Int = 85,
        jpegQuality: Int = 90,
        maxJpegKB: Int = DisplayConfig.defaultMaxJpegKB,
        fps: Double = DisplayConfig.defaultFPS,
        idleSleepMinutes: Double = 5.0,
        calibration: ColorCalibration = .standard
    ) {
        self.port = port
        self.width = width
        self.height = height
        self.rotation = rotation
        self.brightness = brightness
        self.jpegQuality = jpegQuality
        self.maxJpegKB = maxJpegKB
        self.fps = fps
        self.idleSleepMinutes = idleSleepMinutes
        self.calibration = calibration
    }

    enum CodingKeys: String, CodingKey {
        case port, width, height, rotation, brightness, jpegQuality, maxJpegKB, fps, idleSleepMinutes, calibration
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.port = try c.decodeIfPresent(String.self, forKey: .port) ?? "auto"
        self.width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 1920
        self.height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 462
        self.rotation = try c.decodeIfPresent(Int.self, forKey: .rotation) ?? 90
        self.brightness = try c.decodeIfPresent(Int.self, forKey: .brightness) ?? 85
        self.jpegQuality = try c.decodeIfPresent(Int.self, forKey: .jpegQuality) ?? 90
        self.maxJpegKB = try c.decodeIfPresent(Int.self, forKey: .maxJpegKB) ?? Self.defaultMaxJpegKB
        self.fps = try c.decodeIfPresent(Double.self, forKey: .fps) ?? Self.defaultFPS
        self.idleSleepMinutes = try c.decodeIfPresent(Double.self, forKey: .idleSleepMinutes) ?? 5.0
        self.calibration = try c.decodeIfPresent(ColorCalibration.self, forKey: .calibration) ?? .standard
    }
}

public struct UIConfig: Codable, Equatable {
    public var theme: String
    public var timezone: String
    public var showSeconds: Bool
    public var maxCards: Int
    public var showSystemStats: Bool
    public var showIdleAgents: Bool
    public var idleMaxAgeHours: Double

    public init(
        theme: String = "focus",
        timezone: String = "Asia/Shanghai",
        showSeconds: Bool = false,
        maxCards: Int = 4,
        showSystemStats: Bool = true,
        showIdleAgents: Bool = true,
        idleMaxAgeHours: Double = 24.0
    ) {
        self.theme = theme
        self.timezone = timezone
        self.showSeconds = showSeconds
        self.maxCards = maxCards
        self.showSystemStats = showSystemStats
        self.showIdleAgents = showIdleAgents
        self.idleMaxAgeHours = idleMaxAgeHours
    }
}

public struct ProvidersConfig: Codable, Equatable {
    public var antigravity: Bool
    public var codex: Bool
    public var claudeCode: Bool

    public init(antigravity: Bool = true, codex: Bool = true, claudeCode: Bool = true) {
        self.antigravity = antigravity
        self.codex = codex
        self.claudeCode = claudeCode
    }
}

public struct AppConfig: Codable, Equatable {
    public var display: DisplayConfig
    public var ui: UIConfig
    public var providers: ProvidersConfig

    public init(
        display: DisplayConfig = DisplayConfig(),
        ui: UIConfig = UIConfig(),
        providers: ProvidersConfig = ProvidersConfig()
    ) {
        self.display = display
        self.ui = ui
        self.providers = providers
    }

    public static var defaultConfigURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        return appSupport.appendingPathComponent("AgentBar/config.json")
    }

    public static func load(from explicitPath: String? = nil) -> AppConfig {
        var cfg = AppConfig()
        var candidates: [URL] = []
        if let p = explicitPath {
            candidates.append(URL(fileURLWithPath: (p as NSString).expandingTildeInPath))
        } else {
            candidates.append(defaultConfigURL)
            candidates.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/config.json"))
        }

        for url in candidates {
            if FileManager.default.fileExists(atPath: url.path),
               let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) {
                cfg = decoded
                break
            }
        }

        // Respect configured budgets down to the encoder's minimum.
        if cfg.display.maxJpegKB < 48 {
            cfg.display.maxJpegKB = DisplayConfig.defaultMaxJpegKB
        }
        if cfg.display.jpegQuality < 82 {
            cfg.display.jpegQuality = 90
        }
        if cfg.display.fps <= 2.0 {
            cfg.display.fps = DisplayConfig.defaultFPS
        }
        return cfg
    }

    public func save(to url: URL = AppConfig.defaultConfigURL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(self) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
