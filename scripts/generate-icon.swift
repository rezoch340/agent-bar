#!/usr/bin/env swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AgentBar.iconset"
let fm = FileManager.default
try? fm.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func renderIcon(size: Int) -> CGImage {
    let s = CGFloat(size)
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    )!

    // Flip to top-left origin
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: 1, y: -1)
    ctx.setAllowsAntialiasing(true)

    let pad = s * 0.08
    let iconRect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let corner = iconRect.width * 0.225
    let squircle = CGPath(roundedRect: iconRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    // Clip to macOS squircle & draw dark obsidian vertical gradient
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let gradColors = [
        CGColor(red: 0.09, green: 0.12, blue: 0.19, alpha: 1.0),
        CGColor(red: 0.04, green: 0.05, blue: 0.09, alpha: 1.0)
    ] as CFArray
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: gradColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: s / 2, y: iconRect.minY), end: CGPoint(x: s / 2, y: iconRect.maxY), options: [])

    // Subtle ambient cyan/indigo radial glow behind the mini bar
    let glowColors = [
        CGColor(red: 0.13, green: 0.83, blue: 0.93, alpha: 0.22),
        CGColor(red: 0.50, green: 0.55, blue: 0.97, alpha: 0.08),
        CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.0)
    ] as CFArray
    let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors, locations: [0.0, 0.45, 1.0])!
    ctx.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: s * 0.5, y: s * 0.5),
        startRadius: 0,
        endCenter: CGPoint(x: s * 0.5, y: s * 0.5),
        endRadius: s * 0.46,
        options: []
    )
    ctx.restoreGState()

    // Rim highlight on squircle
    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(red: 0.45, green: 0.55, blue: 0.78, alpha: 0.28))
    ctx.setLineWidth(max(1.5, s * 0.012))
    ctx.strokePath()

    // Draw the signature 9.16" ultrawide desk-bar chassis in the center
    let barW = iconRect.width * 0.82
    let barH = iconRect.height * 0.34
    let barRect = CGRect(
        x: (s - barW) / 2,
        y: (s - barH) / 2,
        width: barW,
        height: barH
    )
    let barR = barH * 0.20
    let barPath = CGPath(roundedRect: barRect, cornerWidth: barR, cornerHeight: barR, transform: nil)
    ctx.setFillColor(CGColor(red: 0.03, green: 0.04, blue: 0.07, alpha: 1.0))
    ctx.addPath(barPath)
    ctx.fillPath()
    ctx.setStrokeColor(CGColor(red: 0.28, green: 0.36, blue: 0.52, alpha: 0.85))
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.addPath(barPath)
    ctx.strokePath()

    // Top mini header strip inside the bar
    let innerPad = barH * 0.11
    let dotR = barH * 0.055
    ctx.setFillColor(CGColor(red: 0.13, green: 0.83, blue: 0.93, alpha: 1.0))
    ctx.fillEllipse(in: CGRect(x: barRect.minX + innerPad, y: barRect.minY + innerPad, width: dotR * 2, height: dotR * 2))

    // Mini clock pill on top-right of the bar
    let clkW = barW * 0.16
    let clkH = barH * 0.08
    let clkRect = CGRect(x: barRect.maxX - innerPad - clkW, y: barRect.minY + innerPad + (dotR * 2 - clkH) / 2, width: clkW, height: clkH)
    ctx.setFillColor(CGColor(red: 0.92, green: 0.95, blue: 0.99, alpha: 0.85))
    ctx.addPath(CGPath(roundedRect: clkRect, cornerWidth: clkH / 2, cornerHeight: clkH / 2, transform: nil))
    ctx.fillPath()

    // 4 glowing agent cards inside the bar (Amber, Cyan, Indigo, Emerald)
    let cardColors: [(CGFloat, CGFloat, CGFloat)] = [
        (0.98, 0.75, 0.14), // waiting
        (0.13, 0.83, 0.93), // generating
        (0.51, 0.55, 0.97), // tools
        (0.20, 0.83, 0.60)  // ready
    ]
    let gap = barW * 0.032
    let cardsTop = barRect.minY + innerPad + dotR * 2 + barH * 0.09
    let cardsH = barRect.maxY - innerPad - cardsTop
    let totalCardsW = barW - innerPad * 2 - gap * 3
    let cw = totalCardsW / 4.0

    for (i, rgb) in cardColors.enumerated() {
        let cx = barRect.minX + innerPad + CGFloat(i) * (cw + gap)
        let cr = CGRect(x: cx, y: cardsTop, width: cw, height: cardsH)
        let cardPath = CGPath(roundedRect: cr, cornerWidth: cw * 0.16, cornerHeight: cw * 0.16, transform: nil)
        ctx.setFillColor(CGColor(red: rgb.0 * 0.22, green: rgb.1 * 0.22, blue: rgb.2 * 0.22, alpha: 1.0))
        ctx.addPath(cardPath)
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 0.90))
        ctx.setLineWidth(max(1.0, s * 0.008))
        ctx.addPath(cardPath)
        ctx.strokePath()

        // Progress bar at bottom of each mini card
        let pbH = max(1.5, cardsH * 0.12)
        let pbRect = CGRect(x: cr.minX + cw * 0.14, y: cr.maxY - cardsH * 0.22, width: cw * (0.45 + 0.12 * CGFloat(i)), height: pbH)
        ctx.setFillColor(CGColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0))
        ctx.addPath(CGPath(roundedRect: pbRect, cornerWidth: pbH / 2, cornerHeight: pbH / 2, transform: nil))
        ctx.fillPath()
    }

    return ctx.makeImage()!
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, px) in specs {
    let img = renderIcon(size: px)
    let url = URL(fileURLWithPath: outDir).appendingPathComponent(name)
    if let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
    }
}
print("Generated iconset in \(outDir)")
