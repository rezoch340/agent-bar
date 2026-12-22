import AppKit
import CoreGraphics
import Foundation
import ImageIO

public enum WatermarkKind: String, CaseIterable {
    case gemini
    case codex
    case claude
    case grok

    /// Matches provider or model name to the appropriate AI brand emblem.
    public static func resolve(provider: String, model: String) -> WatermarkKind? {
        let p = provider.lowercased()
        let m = model.lowercased()
        if p.contains("grok") || p.contains("xai") || m.contains("grok") {
            return .grok
        }
        if p.contains("claude") || p.contains("anthropic") || m.contains("claude") || m.contains("opus") || m.contains("sonnet") || m.contains("haiku") {
            return .claude
        }
        if p.contains("codex") || p.contains("openai") || m.contains("codex") || m.contains("gpt") || m.contains("astra") {
            return .codex
        }
        if p.contains("antigravity") || p.contains("gemini") || m.contains("gemini") {
            return .gemini
        }
        return nil
    }
}

public enum WatermarkIcons {
    private static let lock = NSLock()
    private static var cgCache: [WatermarkKind: CGImage] = [:]
    private static var nsCache: [WatermarkKind: NSImage] = [:]

    private static func iconURL(for kind: WatermarkKind) -> URL? {
        let filename = "\(kind.rawValue).png"
        // 1. Standalone /Applications/AgentBar.app/Contents/Resources/Icons/<name>.png
        if let resURL = Bundle.main.resourceURL {
            let direct = resURL.appendingPathComponent("Icons/\(filename)")
            if FileManager.default.fileExists(atPath: direct.path) { return direct }
            let nested = resURL.appendingPathComponent("AgentBar_AgentBarCore.bundle/Resources/Icons/\(filename)")
            if FileManager.default.fileExists(atPath: nested.path) { return nested }
        }
        // 2. SwiftPM Bundle.module (swift run / tests)
        if let modURL = Bundle.module.url(forResource: kind.rawValue, withExtension: "png", subdirectory: "Resources/Icons") {
            return modURL
        }
        if let modURL = Bundle.module.url(forResource: kind.rawValue, withExtension: "png", subdirectory: "Icons") {
            return modURL
        }
        return nil
    }

    public static func cgImage(for kind: WatermarkKind) -> CGImage? {
        lock.lock()
        if let cached = cgCache[kind] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let url = iconURL(for: kind),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }

        lock.lock()
        cgCache[kind] = img
        lock.unlock()
        return img
    }

    public static func nsImage(for kind: WatermarkKind) -> NSImage? {
        lock.lock()
        if let cached = nsCache[kind] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let url = iconURL(for: kind), let img = NSImage(contentsOf: url) else {
            return nil
        }
        lock.lock()
        nsCache[kind] = img
        lock.unlock()
        return img
    }

    /// True if a card surface is a calm neutral (dark graphite, alpine dark, warm ivory, ceramic white)
    /// where the 4-color Google Gemini star looks super clean without clashing.
    public static func isNeutralSurface(_ bg: RGB) -> Bool {
        let maxC = max(bg.r, max(bg.g, bg.b))
        let minC = min(bg.r, min(bg.g, bg.b))
        return (maxC - minC) < 0.14
    }

    /// Draws a crisp, partially cropped AI brand watermark in the bottom-right corner of a card
    /// inside BarRenderer's top-left flipped CoreGraphics context.
    public static func drawInFlippedContext(
        _ ctx: CGContext,
        cardRect: CGRect,
        cornerRadius: CGFloat,
        kind: WatermarkKind,
        surface: CardSurfaceStyle
    ) {
        guard let img = cgImage(for: kind) else { return }

        let size: CGFloat = min(cardRect.width, cardRect.height) * 0.56
        // Anchor in bottom-right with a tasteful ~24% bleed past the rounded corner
        let drawRect = CGRect(
            x: cardRect.maxX - size * 0.76,
            y: cardRect.maxY - size * 0.78,
            width: size,
            height: size
        )

        ctx.saveGState()
        let clipPath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        ctx.addPath(clipPath)
        ctx.clip()

        // Flip locally around drawRect so the CGImage renders upright inside BarRenderer's flipped Y space
        ctx.translateBy(x: 0, y: drawRect.minY + drawRect.maxY)
        ctx.scaleBy(x: 1, y: -1)

        let neutral = isNeutralSurface(surface.bg)
        let isLight = surface.bg.luminance > 0.54

        if kind == .gemini && neutral {
            // Preserve the iconic Google 4-color Gemini gradient on neutral matte dark/ivory cards
            ctx.setAlpha(isLight ? 0.24 : 0.28)
            ctx.interpolationQuality = .high
            ctx.draw(img, in: drawRect)
        } else {
            // Monochrome embossed tint adapted to surface contrast (never clashes with solid Orange/Blue/Yellow blocks)
            let alpha: CGFloat
            if !neutral {
                alpha = isLight ? 0.14 : 0.16
            } else {
                alpha = isLight ? 0.10 : 0.095
            }
            ctx.clip(to: drawRect, mask: img)
            ctx.setFillColor(surface.title.cgColor(alpha: alpha))
            ctx.fill(drawRect)
        }

        ctx.restoreGState()
    }
}
