import CoreGraphics
import Foundation

public struct RGB: Equatable {
    public let r: CGFloat
    public let g: CGFloat
    public let b: CGFloat

    public init(_ r: Int, _ g: Int, _ b: Int) {
        self.r = CGFloat(r) / 255.0
        self.g = CGFloat(g) / 255.0
        self.b = CGFloat(b) / 255.0
    }

    public init(rf: CGFloat, gf: CGFloat, bf: CGFloat) {
        self.r = rf; self.g = gf; self.b = bf
    }

    public var cgColor: CGColor {
        CGColor(red: r, green: g, blue: b, alpha: 1.0)
    }

    public func cgColor(alpha: CGFloat) -> CGColor {
        CGColor(red: r, green: g, blue: b, alpha: alpha)
    }

    public func blended(with other: RGB, ratio: CGFloat) -> RGB {
        let t = max(0, min(1, ratio))
        return RGB(
            rf: r + (other.r - r) * t,
            gf: g + (other.g - g) * t,
            bf: b + (other.b - b) * t
        )
    }

    public var luminance: CGFloat {
        0.299 * r + 0.587 * g + 0.114 * b
    }

    public var contrastText: RGB {
        luminance > 0.54 ? RGB(17, 17, 19) : RGB(255, 255, 255)
    }
}

/// A card uses a solid fill unless the theme supplies a second color.
public struct CardSurfaceStyle {
    public let bg: RGB
    public let gradientEnd: RGB?
    public let border: RGB?
    public let title: RGB
    public let body: RGB
    public let muted: RGB
    public let pillBg: RGB
    public let pillFg: RGB
    public let accentBar: RGB
    public let trackBg: RGB
    public let divider: RGB

    public init(
        bg: RGB,
        gradientEnd: RGB? = nil,
        border: RGB? = nil,
        title: RGB,
        body: RGB,
        muted: RGB,
        pillBg: RGB,
        pillFg: RGB,
        accentBar: RGB,
        trackBg: RGB,
        divider: RGB
    ) {
        self.bg = bg
        self.gradientEnd = gradientEnd
        self.border = border
        self.title = title
        self.body = body
        self.muted = muted
        self.pillBg = pillBg
        self.pillFg = pillFg
        self.accentBar = accentBar
        self.trackBg = trackBg
        self.divider = divider
    }
}

public struct BarTheme {
    public let name: String
    public let displayName: String
    public let subtitle: String

    // Canvas & minimal Apple top chrome
    public let bg: RGB
    public let headerPrimary: RGB
    public let headerSecondary: RGB
    public let headerMuted: RGB
    public let brandAccent: RGB
    public let telemetryAccent: RGB
    public let headerDivider: RGB

    // Architectural solid color-block surfaces per phase
    public let waitingSurface: CardSurfaceStyle
    public let generatingSurface: CardSurfaceStyle
    public let toolsSurface: CardSurfaceStyle
    public let errorSurface: CardSurfaceStyle
    public let idleSurface: CardSurfaceStyle
    public let emptyBg: RGB
    public let emptyBorder: RGB

    // Subtle provider identity dot colors (restrained, cohesive with palette)
    public let providerAntigravity: RGB
    public let providerCodex: RGB
    public let providerClaude: RGB
    public let providerOther: RGB

    public func surface(for phase: AgentPhase) -> CardSurfaceStyle {
        switch phase {
        case .waitingInput: return waitingSurface
        case .generating: return generatingSurface
        case .tools: return toolsSurface
        case .error: return errorSurface
        case .idle: return idleSurface
        }
    }

    public func phaseColor(_ phase: AgentPhase) -> RGB {
        switch phase {
        case .waitingInput: return waitingSurface.bg
        case .generating: return generatingSurface.accentBar
        case .tools: return toolsSurface.bg
        case .error: return errorSurface.bg
        case .idle: return headerMuted
        }
    }

    public func providerStyle(_ provider: String) -> (label: String, color: RGB) {
        switch provider.lowercased() {
        case "antigravity": return ("ANTIGRAVITY", providerAntigravity)
        case "codex": return ("CODEX", providerCodex)
        case "claude_code", "claude": return ("CLAUDE", providerClaude)
        default: return (String(provider.uppercased().prefix(10)), providerOther)
        }
    }
}

public enum BarThemes {
    private static func instrumentSurface(_ tint: RGB) -> CardSurfaceStyle {
        let panel = RGB(14, 16, 20)
        let secondary = RGB(176, 187, 202)
        return CardSurfaceStyle(
            bg: panel.blended(with: tint, ratio: 0.1), border: tint,
            title: RGB(244, 246, 250), body: secondary, muted: secondary,
            pillBg: tint, pillFg: RGB(8, 10, 14), accentBar: tint,
            trackBg: RGB(45, 50, 60), divider: RGB(45, 50, 60)
        )
    }

    public static let milestones = BarTheme(
        name: "milestones", displayName: "仪表盘", subtitle: "一张主卡 · 五行状态",
        bg: RGB(0, 0, 0), headerPrimary: RGB(244, 246, 250), headerSecondary: RGB(163, 174, 193),
        headerMuted: RGB(150, 161, 179), brandAccent: RGB(255, 166, 16),
        telemetryAccent: RGB(47, 199, 134), headerDivider: RGB(45, 50, 60),
        waitingSurface: instrumentSurface(RGB(255, 166, 16)),
        generatingSurface: instrumentSurface(RGB(67, 189, 255)),
        toolsSurface: instrumentSurface(RGB(67, 189, 255)),
        errorSurface: instrumentSurface(RGB(255, 103, 99)),
        idleSurface: instrumentSurface(RGB(163, 174, 193)),
        emptyBg: RGB(14, 16, 20), emptyBorder: RGB(45, 50, 60),
        providerAntigravity: RGB(67, 189, 255), providerCodex: RGB(47, 199, 134),
        providerClaude: RGB(255, 166, 16), providerOther: RGB(163, 174, 193)
    )

    private static func focusSurface(_ background: RGB, end: RGB, accent: RGB, secondary: RGB,
                                     primary: RGB = RGB(252, 253, 255)) -> CardSurfaceStyle {
        CardSurfaceStyle(
            bg: background, gradientEnd: end, title: primary, body: secondary, muted: secondary,
            pillBg: accent, pillFg: RGB(15, 18, 22), accentBar: accent,
            trackBg: end.blended(with: accent, ratio: 0.24),
            divider: background.blended(with: accent, ratio: 0.32)
        )
    }

    public static let focus = BarTheme(
        name: "focus", displayName: "智能聚焦", subtitle: "待确认优先 · 一大三小",
        bg: RGB(7, 9, 18), headerPrimary: RGB(245, 246, 252), headerSecondary: RGB(194, 203, 225),
        headerMuted: RGB(158, 168, 197), brandAccent: RGB(255, 157, 76),
        telemetryAccent: RGB(130, 177, 255), headerDivider: RGB(49, 56, 80),
        waitingSurface: CardSurfaceStyle(
            bg: RGB(255, 148, 69), gradientEnd: RGB(255, 205, 105),
            title: RGB(48, 21, 6), body: RGB(91, 39, 12), muted: RGB(91, 39, 12),
            pillBg: RGB(48, 21, 6), pillFg: RGB(255, 225, 175), accentBar: RGB(48, 21, 6),
            trackBg: RGB(206, 117, 41), divider: RGB(199, 98, 31)
        ),
        generatingSurface: focusSurface(RGB(37, 67, 185), end: RGB(21, 35, 93),
                                        accent: RGB(161, 227, 255), secondary: RGB(206, 225, 255)),
        toolsSurface: focusSurface(RGB(0, 99, 87), end: RGB(6, 47, 51),
                                   accent: RGB(124, 255, 215), secondary: RGB(194, 238, 230)),
        errorSurface: focusSurface(RGB(150, 31, 55), end: RGB(72, 19, 37),
                                   accent: RGB(255, 192, 185), secondary: RGB(255, 222, 226)),
        idleSurface: focusSurface(RGB(60, 39, 88), end: RGB(30, 24, 46),
                                  accent: RGB(202, 173, 255), secondary: RGB(187, 173, 218),
                                  primary: RGB(225, 216, 248)),
        emptyBg: RGB(26, 23, 43), emptyBorder: RGB(49, 56, 80),
        providerAntigravity: RGB(135, 182, 255), providerCodex: RGB(105, 223, 190),
        providerClaude: RGB(255, 146, 75), providerOther: RGB(183, 190, 199)
    )

    /// 1. Ultra 撞色 — Apple Watch Ultra × Hermès × Braun:
    /// Strictly 3 iconic colors on OLED Black: Hermès Orange (#FF4D00) × Warm Ivory (#F4F3EE) × Klein Cobalt (#1D5BFF) × Matte Graphite (#161618).
    public static let obsidian = BarTheme(
        name: "obsidian",
        displayName: "Ultra 撞色",
        subtitle: "哑光黑 · 爱马仕橙 · 象牙白 · 克莱因蓝",
        bg: RGB(0, 0, 0),
        headerPrimary: RGB(255, 255, 255),
        headerSecondary: RGB(168, 168, 176),
        headerMuted: RGB(108, 108, 116),
        brandAccent: RGB(255, 77, 0),        // Hermès International Orange
        telemetryAccent: RGB(255, 77, 0),
        headerDivider: RGB(38, 38, 42),
        // Waiting: Bold Solid Hermès Orange card
        waitingSurface: CardSurfaceStyle(
            bg: RGB(255, 77, 0),
            border: nil,
            title: RGB(255, 255, 255),
            body: RGB(255, 240, 232),
            muted: RGB(255, 214, 194),
            pillBg: RGB(18, 18, 20),
            pillFg: RGB(255, 255, 255),
            accentBar: RGB(255, 255, 255),
            trackBg: RGB(214, 60, 0),
            divider: RGB(255, 118, 56)
        ),
        // Generating: Crisp Warm Ivory White card (dramatic contrast on OLED black!)
        generatingSurface: CardSurfaceStyle(
            bg: RGB(244, 243, 238),
            border: nil,
            title: RGB(17, 17, 19),
            body: RGB(64, 64, 70),
            muted: RGB(118, 118, 126),
            pillBg: RGB(17, 17, 19),
            pillFg: RGB(255, 255, 255),
            accentBar: RGB(255, 77, 0),
            trackBg: RGB(218, 216, 210),
            divider: RGB(220, 218, 212)
        ),
        // Tools: Bold Solid Klein Cobalt Blue card
        toolsSurface: CardSurfaceStyle(
            bg: RGB(29, 91, 255),
            border: nil,
            title: RGB(255, 255, 255),
            body: RGB(224, 236, 255),
            muted: RGB(184, 208, 255),
            pillBg: RGB(14, 48, 148),
            pillFg: RGB(255, 255, 255),
            accentBar: RGB(255, 255, 255),
            trackBg: RGB(20, 68, 204),
            divider: RGB(72, 124, 255)
        ),
        // Error: Deep Apple Crimson card
        errorSurface: CardSurfaceStyle(
            bg: RGB(220, 38, 38),
            border: nil,
            title: RGB(255, 255, 255),
            body: RGB(254, 226, 226),
            muted: RGB(252, 186, 186),
            pillBg: RGB(127, 29, 29),
            pillFg: RGB(255, 255, 255),
            accentBar: RGB(255, 255, 255),
            trackBg: RGB(175, 28, 28),
            divider: RGB(240, 82, 82)
        ),
        // Idle: Calm Matte Graphite (Apple Titanium)
        idleSurface: CardSurfaceStyle(
            bg: RGB(22, 22, 24),
            border: RGB(40, 40, 44),
            title: RGB(245, 245, 247),
            body: RGB(158, 158, 166),
            muted: RGB(104, 104, 112),
            pillBg: RGB(36, 36, 40),
            pillFg: RGB(174, 174, 182),
            accentBar: RGB(96, 96, 104),
            trackBg: RGB(38, 38, 42),
            divider: RGB(38, 38, 42)
        ),
        emptyBg: RGB(14, 14, 16),
        emptyBorder: RGB(32, 32, 36),
        providerAntigravity: RGB(244, 243, 238),
        providerCodex: RGB(255, 77, 0),
        providerClaude: RGB(29, 91, 255),
        providerOther: RGB(168, 168, 176)
    )

    /// 2. Bauhaus 陶瓷 — Dieter Rams × Apple Store Warm Paper Gallery:
    /// Crisp Ceramic White (#F5F5F7) idle cards on OLED black bezel, colliding with Signal Yellow, Klein Blue & Jet Black!
    public static let minimal = BarTheme(
        name: "minimal",
        displayName: "陶瓷画廊",
        subtitle: "陶瓷白 · 信号黄 · 钴蓝 · 墨黑",
        bg: RGB(0, 0, 0),
        headerPrimary: RGB(255, 255, 255),
        headerSecondary: RGB(168, 168, 176),
        headerMuted: RGB(108, 108, 116),
        brandAccent: RGB(255, 204, 0),       // Bauhaus Sunburst Yellow
        telemetryAccent: RGB(245, 245, 247),
        headerDivider: RGB(38, 38, 42),
        // Waiting: Solid Signal Yellow with Jet Black ink
        waitingSurface: CardSurfaceStyle(
            bg: RGB(255, 204, 0),
            border: nil,
            title: RGB(17, 17, 19),
            body: RGB(48, 44, 22),
            muted: RGB(96, 86, 36),
            pillBg: RGB(17, 17, 19),
            pillFg: RGB(255, 255, 255),
            accentBar: RGB(17, 17, 19),
            trackBg: RGB(224, 178, 0),
            divider: RGB(224, 178, 0)
        ),
        // Generating: Deep Jet Black card colliding against the white ceramic cards!
        generatingSurface: CardSurfaceStyle(
            bg: RGB(26, 26, 29),
            border: RGB(54, 54, 58),
            title: RGB(255, 255, 255),
            body: RGB(192, 192, 200),
            muted: RGB(132, 132, 140),
            pillBg: RGB(255, 255, 255),
            pillFg: RGB(17, 17, 19),
            accentBar: RGB(255, 204, 0),
            trackBg: RGB(48, 48, 54),
            divider: RGB(46, 46, 50)
        ),
        // Tools: Apple Store Cobalt Blue card
        toolsSurface: CardSurfaceStyle(
            bg: RGB(0, 102, 245),
            border: nil,
            title: RGB(255, 255, 255),
            body: RGB(224, 238, 255),
            muted: RGB(180, 210, 255),
            pillBg: RGB(0, 62, 168),
            pillFg: RGB(255, 255, 255),
            accentBar: RGB(255, 255, 255),
            trackBg: RGB(0, 78, 196),
            divider: RGB(52, 134, 255)
        ),
        // Error: Vermilion Red card
        errorSurface: CardSurfaceStyle(
            bg: RGB(235, 52, 42),
            border: nil,
            title: RGB(255, 255, 255),
            body: RGB(255, 228, 224),
            muted: RGB(255, 192, 186),
            pillBg: RGB(148, 24, 18),
            pillFg: RGB(255, 255, 255),
            accentBar: RGB(255, 255, 255),
            trackBg: RGB(190, 36, 28),
            divider: RGB(248, 92, 82)
        ),
        // Idle: Crisp Apple Ceramic White
        idleSurface: CardSurfaceStyle(
            bg: RGB(245, 245, 247),
            border: nil,
            title: RGB(20, 20, 22),
            body: RGB(86, 86, 94),
            muted: RGB(136, 136, 144),
            pillBg: RGB(226, 226, 232),
            pillFg: RGB(72, 72, 80),
            accentBar: RGB(20, 20, 22),
            trackBg: RGB(222, 222, 228),
            divider: RGB(224, 224, 230)
        ),
        emptyBg: RGB(18, 18, 20),
        emptyBorder: RGB(36, 36, 40),
        providerAntigravity: RGB(235, 52, 42),
        providerCodex: RGB(0, 102, 245),
        providerClaude: RGB(20, 20, 22),
        providerOther: RGB(142, 142, 147)
    )

    /// 3. Alpine 森系钛绿 — Apple iPhone Pro Alpine Green × Warm Sand Cream × Terracotta:
    /// Ultra-calm, architectural, luxury desk palette with warm sand contrast!
    public static let cyber = BarTheme(
        name: "cyber",
        displayName: "森系撞色",
        subtitle: "深松绿 · 奶油白 · 陶土橙 · 鼠尾草",
        bg: RGB(0, 0, 0),
        headerPrimary: RGB(246, 243, 236),
        headerSecondary: RGB(162, 174, 166),
        headerMuted: RGB(104, 116, 108),
        brandAccent: RGB(224, 104, 58),      // Terracotta
        telemetryAccent: RGB(134, 198, 152), // Sage
        headerDivider: RGB(34, 44, 38),
        // Waiting: Warm Terracotta card
        waitingSurface: CardSurfaceStyle(
            bg: RGB(218, 96, 48),
            border: nil,
            title: RGB(255, 255, 255),
            body: RGB(255, 236, 226),
            muted: RGB(255, 208, 188),
            pillBg: RGB(24, 20, 18),
            pillFg: RGB(255, 255, 255),
            accentBar: RGB(255, 255, 255),
            trackBg: RGB(178, 72, 32),
            divider: RGB(236, 128, 84)
        ),
        // Generating: Warm Sand Cream card
        generatingSurface: CardSurfaceStyle(
            bg: RGB(242, 236, 224),
            border: nil,
            title: RGB(18, 28, 22),
            body: RGB(64, 78, 70),
            muted: RGB(114, 126, 118),
            pillBg: RGB(22, 62, 44),
            pillFg: RGB(242, 236, 224),
            accentBar: RGB(26, 106, 68),
            trackBg: RGB(214, 206, 192),
            divider: RGB(218, 210, 196)
        ),
        // Tools: Deep Botanical British Racing Green card
        toolsSurface: CardSurfaceStyle(
            bg: RGB(22, 92, 64),
            border: nil,
            title: RGB(250, 248, 242),
            body: RGB(206, 234, 220),
            muted: RGB(158, 202, 182),
            pillBg: RGB(12, 56, 38),
            pillFg: RGB(242, 236, 224),
            accentBar: RGB(242, 236, 224),
            trackBg: RGB(14, 68, 46),
            divider: RGB(42, 120, 88)
        ),
        // Error: Burgundy Crimson card
        errorSurface: CardSurfaceStyle(
            bg: RGB(196, 46, 52),
            border: nil,
            title: RGB(255, 255, 255),
            body: RGB(255, 224, 226),
            muted: RGB(246, 184, 188),
            pillBg: RGB(110, 22, 26),
            pillFg: RGB(255, 255, 255),
            accentBar: RGB(255, 255, 255),
            trackBg: RGB(150, 32, 38),
            divider: RGB(220, 84, 90)
        ),
        // Idle: Deep Alpine Obsidian
        idleSurface: CardSurfaceStyle(
            bg: RGB(19, 25, 22),
            border: RGB(36, 48, 42),
            title: RGB(240, 238, 232),
            body: RGB(154, 168, 160),
            muted: RGB(102, 116, 108),
            pillBg: RGB(32, 42, 37),
            pillFg: RGB(176, 190, 182),
            accentBar: RGB(108, 134, 118),
            trackBg: RGB(34, 44, 38),
            divider: RGB(34, 44, 38)
        ),
        emptyBg: RGB(13, 17, 15),
        emptyBorder: RGB(28, 38, 33),
        providerAntigravity: RGB(242, 236, 224),
        providerCodex: RGB(218, 96, 48),
        providerClaude: RGB(116, 186, 146),
        providerOther: RGB(162, 174, 166)
    )

    public static let all: [String: BarTheme] = [
        "milestones": milestones,
        "focus": focus,
        "obsidian": obsidian,
        "cyber": cyber,
        "minimal": minimal
    ]

    public static func named(_ name: String) -> BarTheme {
        all[name.lowercased()] ?? obsidian
    }
}
