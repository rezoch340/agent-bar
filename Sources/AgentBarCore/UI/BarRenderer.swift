import AppKit
import CoreGraphics
import CoreText
import Foundation

/// Native CoreGraphics + CoreText 1920x462 Apple Industrial Design renderer.
/// High-legibility typography calibrated for a 9.16-inch desk bar display (~60cm viewing distance),
/// crisp OLED sRGB output (no LCD subpixel fringing), and bold solid color-block cards.
public final class BarRenderer {
    public let width: Int
    public let height: Int
    public let maxCards: Int

    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private var shellCache: [String: CGImage] = [:]
    private var blackFrameCache: CGImage?

    private static let weekdaysZH = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    public init(width: Int = 1920, height: Int = 462, maxCards: Int = 4) {
        self.width = width
        self.height = height
        self.maxCards = max(1, min(4, maxCards))
    }

    public func renderBlackFrame() -> CGImage {
        if let cached = blackFrameCache { return cached }
        let ctx = makeContext()
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = ctx.makeImage()!
        blackFrameCache = img
        return img
    }

    public func render(_ state: BarState) -> CGImage {
        let theme = BarThemes.named(state.theme)
        let ctx = makeContext()
        if theme.name == BarThemes.milestones.name {
            MilestoneRenderer(renderer: self, context: ctx).draw(state)
            return ctx.makeImage()!
        }
        if theme.name == "focus" {
            drawFocusLayout(ctx, state: state, theme: theme)
            return ctx.makeImage()!
        }

        let shell = getStaticShell(theme: theme)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(shell, in: CGRect(x: 0, y: 0, width: width, height: height))
        ctx.restoreGState()

        drawHeader(ctx: ctx, state: state, theme: theme)

        let rects = slotRects()
        for (idx, rect) in rects.enumerated() {
            if idx < state.agents.count {
                drawAgentCard(ctx: ctx, agent: state.agents[idx], state: state, theme: theme, rect: rect)
            } else {
                drawEmptySlot(ctx: ctx, slotNum: idx + 1, theme: theme, rect: rect)
            }
        }

        return ctx.makeImage()!
    }

    // MARK: - Context & Shell Cache

    private func makeContext() -> CGContext {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        // Disable LCD RGB subpixel smoothing so 90 deg rotation + 4:2:0 JPEG stays razor clean
        ctx.setAllowsFontSmoothing(false)
        ctx.setShouldSmoothFonts(false)
        return ctx
    }

    private func slotRects() -> [CGRect] {
        let top: CGFloat = 92
        let bottom = CGFloat(height) - 18
        let left: CGFloat = 24
        let right = CGFloat(width) - 24
        let gap: CGFloat = 16
        let n = CGFloat(maxCards)
        let cardW = floor((right - left - gap * (n - 1)) / n)
        var out: [CGRect] = []
        for i in 0..<maxCards {
            let x0 = left + CGFloat(i) * (cardW + gap)
            let w = (i == maxCards - 1) ? (right - x0) : cardW
            out.append(CGRect(x: x0, y: top, width: w, height: bottom - top))
        }
        return out
    }

    private func getStaticShell(theme: BarTheme) -> CGImage {
        if let cached = shellCache[theme.name] { return cached }
        let ctx = makeContext()

        ctx.setFillColor(theme.bg.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Crisp vertical dividers framing the balanced top bar (Brand/Status | Telemetry | Clock)
        ctx.setStrokeColor(theme.headerDivider.cgColor)
        ctx.setLineWidth(1.5)
        ctx.move(to: CGPoint(x: 1580, y: 22))
        ctx.addLine(to: CGPoint(x: 1580, y: 68))
        ctx.strokePath()

        let img = ctx.makeImage()!
        shellCache[theme.name] = img
        return img
    }

    // MARK: - Large, Balanced Top Header (Zero Dead Space, Desk-Distance Legible)

    private func drawHeader(ctx: CGContext, state: BarState, theme: BarTheme) {
        let cy: CGFloat = 45
        let c = state.counts

        // Left: Authoritative brand mark + prominent status readout
        fillStrokeRoundedRect(ctx, CGRect(x: 26, y: cy - 15, width: 6, height: 30), radius: 3, fill: theme.brandAccent, stroke: nil, lineWidth: 0)
        drawText(ctx, "Agent Bar", at: CGPoint(x: 44, y: cy), font: fontSans(28, bold: true), color: theme.headerPrimary, align: .left, vAlign: .center, tracking: -0.6)

        // Subtle vertical divider between brand and live status
        ctx.setStrokeColor(theme.headerDivider.cgColor)
        ctx.setLineWidth(1.5)
        ctx.move(to: CGPoint(x: 204, y: 26))
        ctx.addLine(to: CGPoint(x: 204, y: 64))
        ctx.strokePath()

        var parts: [String] = []
        if c.waitingInput > 0 { parts.append("\(c.waitingInput) 待确认") }
        if c.generating > 0 { parts.append("\(c.generating) 生成中") }
        if c.tools > 0 { parts.append("\(c.tools) 工具中") }

        let statusDot: RGB
        let summaryText: String
        let summaryColor: RGB
        if c.waitingInput > 0 {
            statusDot = theme.waitingSurface.bg
            summaryText = parts.joined(separator: "  ·  ")
            summaryColor = theme.headerPrimary
        } else if c.active > 0 {
            statusDot = theme.brandAccent
            summaryText = parts.joined(separator: "  ·  ")
            summaryColor = theme.headerPrimary
        } else {
            statusDot = theme.headerMuted
            summaryText = "全部待机"
            summaryColor = theme.headerSecondary
        }

        ctx.setFillColor(statusDot.cgColor)
        ctx.fillEllipse(in: CGRect(x: 224, y: cy - 6, width: 12, height: 12))
        drawText(ctx, summaryText, at: CGPoint(x: 246, y: cy), font: fontSans(22, bold: true), color: summaryColor, align: .left, vAlign: .center, tracking: 0)

        // Center-Right: Large, bold tabular CPU & MEM telemetry blocks filling the bar cleanly
        let sys = state.system
        let labelFont = fontMono(16, bold: true)
        let valFont = fontMono(25, bold: true)
        drawHeaderMetric(
            ctx,
            rightX: 1126,
            cy: cy,
            label: "CPU",
            value: String(format: "%4.1f%%", sys.cpuPercent),
            ratio: sys.cpuPercent / 100.0,
            theme: theme,
            labelFont: labelFont,
            valFont: valFont
        )
        drawHeaderMetric(
            ctx,
            rightX: 1550,
            cy: cy,
            label: "MEM",
            value: String(format: "%4.1f/%2.0fG", sys.memUsedGB, sys.memTotalGB),
            ratio: sys.memPercent / 100.0,
            theme: theme,
            labelFont: labelFont,
            valFont: valFont
        )

        drawClock(ctx, state: state, theme: theme)
    }

    func drawClock(_ ctx: CGContext, state: BarState, theme: BarTheme) {
        let cy: CGFloat = 45
        let date = Date(timeIntervalSince1970: state.timestamp)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: state.timezone) ?? TimeZone(secondsFromGMT: 8 * 3600)!
        let comps = cal.dateComponents([.month, .day, .weekday, .hour, .minute, .second], from: date)
        let mm = comps.month ?? 1
        let dd = comps.day ?? 1
        let wdIdx = comps.weekday ?? 1
        let wd = (wdIdx >= 1 && wdIdx < Self.weekdaysZH.count) ? Self.weekdaysZH[wdIdx] : ""
        let hh = comps.hour ?? 0
        let mi = comps.minute ?? 0
        let ss = comps.second ?? 0

        let dateStr = String(format: "%02d/%02d %@", mm, dd, wd)
        let clockStr = state.showSeconds ? String(format: "%02d:%02d:%02d", hh, mi, ss) : String(format: "%02d:%02d", hh, mi)

        let clockFont = theme.name == "focus" ? NSFont.monospacedDigitSystemFont(ofSize: 42, weight: .semibold) as CTFont : fontMono(44, bold: true)
        let dateFont = fontSans(22, bold: true)
        drawText(ctx, clockStr, at: CGPoint(x: 1894, y: cy), font: clockFont, color: theme.headerPrimary, align: .right, vAlign: .center, tracking: -1.4)
        let dateRight: CGFloat = theme.name == "focus" ? (state.showSeconds ? 1684 : 1750) : (state.showSeconds ? 1666 : 1736)
        drawText(ctx, dateStr, at: CGPoint(x: dateRight, y: cy + 2), font: dateFont, color: theme.headerSecondary, align: .right, vAlign: .center, tracking: 0.1)
    }

    func drawHeaderMetric(
        _ ctx: CGContext,
        rightX: CGFloat,
        cy: CGFloat,
        label: String,
        value: String,
        ratio: Double,
        theme: BarTheme,
        labelFont: CTFont,
        valFont: CTFont
    ) {
        let barW: CGFloat = theme.name == "focus" ? 71 : 92
        let barH: CGFloat = theme.name == "focus" ? 6 : 9
        let barX = rightX - barW
        fillStrokeRoundedRect(ctx, CGRect(x: barX, y: cy - barH / 2, width: barW, height: barH), radius: 4.5, fill: theme.headerDivider, stroke: nil, lineWidth: 0)
        let fillW = max(6, barW * CGFloat(max(0, min(1, ratio))))
        fillStrokeRoundedRect(ctx, CGRect(x: barX, y: cy - barH / 2, width: fillW, height: barH), radius: 4.5, fill: theme.telemetryAccent, stroke: nil, lineWidth: 0)

        let valRight = barX - 16
        drawText(ctx, value, at: CGPoint(x: valRight, y: cy), font: valFont, color: theme.headerPrimary, align: .right, vAlign: .center, tracking: -0.4)
        let valW = measureWidth(value, font: valFont, tracking: -0.4)
        drawText(ctx, label, at: CGPoint(x: valRight - valW - 10, y: cy + 2), font: labelFont, color: theme.headerMuted, align: .right, vAlign: .center, tracking: 0.7)
    }

    // MARK: - Architectural Solid Color-Block Card (Enlarged Labels & Hierarchy)

    private func drawAgentCard(ctx: CGContext, agent: AgentNode, state: BarState, theme: BarTheme, rect: CGRect) {
        let s = theme.surface(for: agent.phase)
        let (provLabel, provDotColor) = theme.providerStyle(agent.provider)
        let isActive = agent.phase.isActive
        let cornerR: CGFloat = 24

        fillStrokeRoundedRect(
            ctx,
            rect,
            radius: cornerR,
            fill: s.bg,
            stroke: s.border,
            lineWidth: s.border != nil ? 1.0 : 0.0
        )

        // Subtle partially-cropped AI brand watermark in bottom-right card background
        if let wmKind = WatermarkKind.resolve(provider: agent.provider, model: agent.model) {
            WatermarkIcons.drawInFlippedContext(ctx, cardRect: rect, cornerRadius: cornerR, kind: wmKind, surface: s)
        }

        let pad: CGFloat = 24
        let ix0 = rect.minX + pad
        let ix1 = rect.maxX - pad
        let innerW = ix1 - ix0

        // Row 1: Larger Provider identity + Model | Larger Status Pill (114x32)
        let row1CY = rect.minY + 38
        let dotColor = isActive ? s.accentBar : provDotColor
        ctx.setFillColor(dotColor.cgColor)
        ctx.fillEllipse(in: CGRect(x: ix0, y: row1CY - 5.5, width: 11, height: 11))

        let provFont = fontSans(16, bold: true)
        drawText(ctx, provLabel, at: CGPoint(x: ix0 + 18, y: row1CY), font: provFont, color: s.title, align: .left, vAlign: .center, tracking: 0.8)
        let provW = measureWidth(provLabel, font: provFont, tracking: 0.8)

        let stW: CGFloat = 114
        let stX0 = ix1 - stW
        fillStrokeRoundedRect(ctx, CGRect(x: stX0, y: row1CY - 16, width: stW, height: 32), radius: 16, fill: s.pillBg, stroke: nil, lineWidth: 0)
        drawText(ctx, agent.phase.labelZH, at: CGPoint(x: stX0 + stW / 2, y: row1CY), font: fontSans(15.5, bold: true), color: s.pillFg, align: .center, vAlign: .center, tracking: 0.2)

        if !agent.model.isEmpty {
            let modelX = ix0 + 18 + provW + 10
            let avail = stX0 - modelX - 10
            if avail > 54 {
                let mFont = fontMono(14.5, bold: false)
                let mTxt = truncate(agent.model, font: mFont, maxWidth: avail, tracking: 0)
                drawText(ctx, mTxt, at: CGPoint(x: modelX, y: row1CY + 0.5), font: mFont, color: s.muted, align: .left, vAlign: .center, tracking: 0)
            }
        }

        // Row 2: Large, Confident Hero Title (27pt Bold)
        let titleFont = fontSans(27, bold: true)
        let titleTxt = truncate(agent.title.isEmpty ? agent.id : agent.title, font: titleFont, maxWidth: innerW, tracking: -0.5)
        drawText(ctx, titleTxt, at: CGPoint(x: ix0, y: rect.minY + 74), font: titleFont, color: s.title, align: .left, vAlign: .top, tracking: -0.5)

        // Hairline rule
        ctx.setStrokeColor(s.divider.cgColor(alpha: 0.65))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: ix0, y: rect.minY + 118))
        ctx.addLine(to: CGPoint(x: ix1, y: rect.minY + 118))
        ctx.strokePath()

        // Row 3: Spacious Unboxed Focus Description (20pt)
        let focusFont = fontSans(20, bold: false)
        let focusRaw = !agent.focus.isEmpty ? agent.focus : (!agent.currentTool.isEmpty ? "正在执行 \(agent.currentTool)" : "等待新的任务指令")
        let hasChips = !agent.currentTool.isEmpty || !agent.children.isEmpty || agent.stepSummary() != nil
        let maxFocusLines = hasChips ? 2 : 3
        let lines = wrapLines(focusRaw, font: focusFont, maxWidth: innerW, maxLines: maxFocusLines, tracking: 0)
        var ty = rect.minY + 134
        for ln in lines {
            drawText(ctx, ln, at: CGPoint(x: ix0, y: ty), font: focusFont, color: s.body, align: .left, vAlign: .top, tracking: 0)
            ty += 31
        }

        // Row 4: Larger Context Chips (30px height, 15pt text)
        let chipCY = rect.maxY - 94
        var chipX = ix0
        if !agent.currentTool.isEmpty {
            let toolFont = fontMono(14.5, bold: true)
            let toolTxt = truncate("▸ \(agent.currentTool)", font: toolFont, maxWidth: innerW * 0.56, tracking: 0.2)
            chipX = drawPill(ctx, text: toolTxt, x: chipX, cy: chipCY, height: 30, padX: 12, bg: s.pillBg, fg: s.pillFg, font: toolFont, tracking: 0.2) + 8
        }

        let remainW = ix1 - chipX
        if remainW > 70 {
            let subFont = fontSans(15, bold: false)
            if !agent.children.isEmpty {
                let activeKids = agent.children.filter { $0.phase.isActive }.count
                var parts = ["\(agent.children.count) 子Agent"]
                if activeKids > 0 { parts.append("\(activeKids) 活跃") }
                let subTxt = truncate("↳ " + parts.joined(separator: " · "), font: subFont, maxWidth: remainW - 24, tracking: 0)
                _ = drawPill(ctx, text: subTxt, x: chipX, cy: chipCY, height: 30, padX: 12, bg: s.trackBg, fg: s.body, font: subFont, tracking: 0)
            } else if let step = agent.stepSummary() {
                let stepTxt = truncate("步骤 \(step.done)/\(step.total) · \(step.current)", font: subFont, maxWidth: remainW - 24, tracking: 0)
                _ = drawPill(ctx, text: stepTxt, x: chipX, cy: chipCY, height: 30, padX: 12, bg: s.trackBg, fg: s.body, font: subFont, tracking: 0)
            }
        }

        // Row 5: Precision Progress Bar (7px)
        let progY = rect.maxY - 56
        let progH: CGFloat = 7
        fillStrokeRoundedRect(ctx, CGRect(x: ix0, y: progY, width: innerW, height: progH), radius: 3.5, fill: s.trackBg, stroke: nil, lineWidth: 0)
        let prog = agent.effectiveProgress()
        if let p = prog, p > 0 {
            let fillW = max(10, innerW * CGFloat(p))
            fillStrokeRoundedRect(ctx, CGRect(x: ix0, y: progY, width: fillW, height: progH), radius: 3.5, fill: s.accentBar, stroke: nil, lineWidth: 0)
        } else if isActive {
            let frac: CGFloat = (agent.phase == .tools) ? 0.65 : 0.45
            fillStrokeRoundedRect(ctx, CGRect(x: ix0, y: progY, width: innerW * frac, height: progH), radius: 3.5, fill: s.accentBar, stroke: nil, lineWidth: 0)
        }

        // Row 6: Larger Tabular Footer (16pt)
        let footY = rect.maxY - 25
        let footCJK = fontSans(16, bold: false)
        let footMono = fontMono(15.5, bold: false)
        let leftMeta: String
        if isActive, let st = agent.startedAt {
            leftMeta = "运行 \(formatDuration(state.timestamp - st))"
        } else {
            leftMeta = "更新于 \(formatAgo(agent.updatedAt, now: state.timestamp))"
        }
        drawText(ctx, leftMeta, at: CGPoint(x: ix0, y: footY), font: footCJK, color: s.muted, align: .left, vAlign: .center, tracking: 0)

        var rightParts: [String] = []
        let tokStr = formatTokens(agent.tokensIn + agent.tokensOut)
        if !tokStr.isEmpty { rightParts.append(tokStr) }
        if let p = prog {
            rightParts.append("\(Int((p * 100).rounded()))%")
        } else if !agent.project.isEmpty {
            rightParts.append(String(agent.project.prefix(16)))
        }
        if !rightParts.isEmpty {
            let rightTxt = rightParts.joined(separator: " · ")
            let useMono = rightTxt.unicodeScalars.allSatisfy { $0.value < 128 || $0.value == 0xB7 }
            drawText(ctx, rightTxt, at: CGPoint(x: ix1, y: footY), font: useMono ? footMono : footCJK, color: s.muted, align: .right, vAlign: .center, tracking: 0)
        }
    }

    private func drawEmptySlot(ctx: CGContext, slotNum: Int, theme: BarTheme, rect: CGRect) {
        fillStrokeRoundedRect(ctx, rect, radius: 24, fill: theme.emptyBg, stroke: theme.emptyBorder, lineWidth: 1)
        drawText(ctx, "SLOT 0\(slotNum)", at: CGPoint(x: rect.midX, y: rect.midY - 14), font: fontMono(16, bold: true), color: theme.headerMuted, align: .center, vAlign: .center, tracking: 1.0)
        drawText(ctx, "等待接入", at: CGPoint(x: rect.midX, y: rect.midY + 18), font: fontSans(17, bold: false), color: theme.headerDivider.blended(with: theme.headerMuted, ratio: 0.6), align: .center, vAlign: .center, tracking: 0)
    }

    // MARK: - CoreGraphics & CoreText Primitives

    private func fontSans(_ size: CGFloat, bold: Bool) -> CTFont {
        let name = bold ? "PingFangSC-Semibold" : "PingFangSC-Regular"
        return CTFontCreateWithName(name as CFString, size, nil)
    }

    private func fontMono(_ size: CGFloat, bold: Bool) -> CTFont {
        let weight: NSFont.Weight = bold ? .semibold : .regular
        let nsFont = NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        return nsFont as CTFont
    }

    enum HAlign { case left, center, right }
    enum VAlign { case top, center }

    private func makeLine(_ text: String, font: CTFont, color: RGB, tracking: CGFloat = 0) -> CTLine {
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color.cgColor
        ]
        if tracking != 0 {
            attrs[.kern] = tracking
        }
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        return CTLineCreateWithAttributedString(attrStr)
    }

    func measureWidth(_ text: String, font: CTFont, tracking: CGFloat = 0) -> CGFloat {
        let line = makeLine(text, font: font, color: RGB(255, 255, 255), tracking: tracking)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    @discardableResult
    func drawText(
        _ ctx: CGContext,
        _ text: String,
        at pt: CGPoint,
        font: CTFont,
        color: RGB,
        align: HAlign,
        vAlign: VAlign,
        tracking: CGFloat = 0
    ) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let line = makeLine(text, font: font, color: color, tracking: tracking)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))

        let drawX: CGFloat
        switch align {
        case .left: drawX = pt.x
        case .center: drawX = pt.x - width / 2
        case .right: drawX = pt.x - width
        }

        let baselineY: CGFloat
        switch vAlign {
        case .top: baselineY = pt.y + ascent
        case .center: baselineY = pt.y + (ascent - descent) / 2
        }

        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: drawX, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
        return width
    }

    private func drawPill(
        _ ctx: CGContext,
        text: String,
        x: CGFloat,
        cy: CGFloat,
        height: CGFloat,
        padX: CGFloat,
        bg: RGB,
        fg: RGB,
        font: CTFont,
        tracking: CGFloat = 0
    ) -> CGFloat {
        let tw = ceil(measureWidth(text, font: font, tracking: tracking))
        let w = tw + padX * 2
        let rect = CGRect(x: x, y: cy - height / 2, width: w, height: height)
        fillStrokeRoundedRect(ctx, rect, radius: height / 2, fill: bg, stroke: nil, lineWidth: 0)
        drawText(ctx, text, at: CGPoint(x: x + padX, y: cy), font: font, color: fg, align: .left, vAlign: .center, tracking: tracking)
        return x + w
    }

    func fillStrokeRoundedRect(_ ctx: CGContext, _ rect: CGRect, radius: CGFloat, fill: RGB?, stroke: RGB?, lineWidth: CGFloat) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if let f = fill {
            ctx.setFillColor(f.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
        }
        if let s = stroke, lineWidth > 0 {
            ctx.setStrokeColor(s.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.addPath(path)
            ctx.strokePath()
        }
    }

    func truncate(_ text: String, font: CTFont, maxWidth: CGFloat, tracking: CGFloat = 0, keepingTail: Int = 0) -> String {
        let clean = text.replacingOccurrences(of: "\n", with: " ").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !clean.isEmpty else { return "" }
        if measureWidth(clean, font: font, tracking: tracking) <= maxWidth { return clean }
        let ell = "…" + clean.suffix(keepingTail)
        let budget = max(0, maxWidth - measureWidth(ell, font: font, tracking: tracking))
        let chars = Array(clean)
        var lo = 0, hi = chars.count
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if measureWidth(String(chars[0..<mid]), font: font, tracking: tracking) <= budget {
                lo = mid
            } else {
                hi = mid - 1
            }
        }
        return String(chars[0..<lo]).trimmingCharacters(in: .whitespaces) + ell
    }

    func wrapLines(_ text: String, font: CTFont, maxWidth: CGFloat, maxLines: Int, tracking: CGFloat = 0) -> [String] {
        let clean = text.replacingOccurrences(of: "\n", with: " ").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !clean.isEmpty, maxLines > 0 else { return [] }
        if maxLines == 1 { return [truncate(clean, font: font, maxWidth: maxWidth, tracking: tracking)] }

        var lines: [String] = []
        var rem = clean
        for i in 0..<maxLines {
            if rem.isEmpty { break }
            if i == maxLines - 1 {
                lines.append(truncate(rem, font: font, maxWidth: maxWidth, tracking: tracking))
                break
            }
            if measureWidth(rem, font: font, tracking: tracking) <= maxWidth {
                lines.append(rem)
                break
            }
            let chars = Array(rem)
            var lo = 1, hi = chars.count
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if measureWidth(String(chars[0..<mid]), font: font, tracking: tracking) <= maxWidth {
                    lo = mid
                } else {
                    hi = mid - 1
                }
            }
            var cut = lo
            if cut < chars.count && chars[cut - 1].isASCII && chars[cut].isASCII {
                let wordStart = chars[..<cut].lastIndex { !$0.isASCII || $0.isWhitespace }.map { $0 + 1 } ?? 0
                if wordStart > cut / 2 { cut = wordStart }
            }
            lines.append(String(chars[0..<cut]).trimmingCharacters(in: .whitespaces))
            rem = String(chars[cut...]).trimmingCharacters(in: .whitespaces)
        }
        return lines
    }

    // MARK: - Formatting Helpers

    private func formatDuration(_ sec: TimeInterval) -> String {
        let s = max(0, Int(sec))
        if s < 60 { return "<1m" }
        if s < 3600 { return "\(s / 60)m" }
        return "\(s / 3600)h\(String(format: "%02d", (s % 3600) / 60))m"
    }

    private func formatAgo(_ updatedAt: TimeInterval, now: TimeInterval) -> String {
        let diff = max(0, Int(now - updatedAt))
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(diff / 60)m前" }
        if diff < 86_400 { return "\(diff / 3600)h前" }
        return "\(diff / 86_400)d前"
    }

    private func formatTokens(_ total: Int) -> String {
        if total <= 0 { return "" }
        if total >= 1_000_000 { return String(format: "%.1fM tok", Double(total) / 1_000_000.0) }
        if total >= 1_000 { return String(format: "%.1fk tok", Double(total) / 1_000.0) }
        return "\(total) tok"
    }
}
