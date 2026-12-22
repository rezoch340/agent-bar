import AppKit
import CoreText

private extension AgentPhase {
    var shortLabel: String {
        switch self {
        case .waitingInput: return "待确认"
        case .error: return "异常"
        case .generating: return "生成中"
        case .tools: return "执行中"
        case .idle: return "待机"
        }
    }
}

private struct FocusCard {
    let node: AgentNode
    let surface: CardSurfaceStyle
    let model: String
    let headline: String
    let detail: String
    let metadata: String

    init(_ agent: AgentNode, now: TimeInterval, theme: BarTheme) {
        node = agent
        surface = theme.surface(for: agent.phase)
        model = agent.model.isEmpty ? theme.providerStyle(agent.provider).label : agent.model
        var project = agent.project
        var title = agent.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let readableProject = project.replacingOccurrences(of: "-", with: " ")
        for prefix in [project, readableProject] where !prefix.isEmpty {
            if title.lowercased().hasPrefix(prefix.lowercased() + " ") {
                project = String(title.prefix(prefix.count))
                title = String(title.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
                break
            }
        }
        var action = agent.focus.trimmingCharacters(in: .whitespacesAndNewlines)
        if agent.phase == .waitingInput {
            for prefix in ["等待你确认", "等待回复: "] where action.hasPrefix(prefix) && action.count > prefix.count {
                action = (prefix == "等待你确认" ? "确认" : "") + action.dropFirst(prefix.count)
            }
        }
        if agent.phase == .idle, action.hasSuffix("，等待下一次触发") {
            action.removeLast("，等待下一次触发".count)
        }
        let genericTool = action.hasPrefix("正在执行工具:") || action == agent.currentTool
        let useTitle = genericTool || action.isEmpty || action == "等待你的输入确认" ||
            action.hasPrefix("等待确认 (") || action.hasPrefix("正在分析结果并")
        let main = useTitle && !title.isEmpty ? title : action
        headline = main.isEmpty ? (project.isEmpty ? agent.phase.labelZH : project) : main
        var parts = [String]()
        if !project.isEmpty && project != main { parts.append(project) }
        if !title.isEmpty && title != main && title != project { parts.append(title) }
        if agent.phase == .tools && !agent.currentTool.isEmpty && !main.contains(agent.currentTool) {
            parts.append(agent.currentTool)
        }
        if !agent.children.isEmpty { parts.append("\(agent.children.count) 个子任务") }
        detail = parts.joined(separator: "  ·  ")

        let start = agent.phase.isActive ? agent.startedAt : nil
        let minutes = max(0, Int((now - (start ?? agent.updatedAt)) / 60))
        let duration: String
        switch minutes {
        case 0: duration = "不到 1 分钟"
        case 1..<60: duration = "\(minutes) 分钟"
        case 60..<1440: duration = "\(minutes / 60) 小时"
        default: duration = "\(minutes / 1440) 天"
        }
        let time = start != nil ? "运行 \(duration)" : minutes == 0 ? "刚刚更新" : "\(duration)前更新"
        let tokens = agent.tokensIn + agent.tokensOut
        let amount = tokens >= 1_000_000 ? String(format: "%.1fM", Double(tokens) / 1_000_000) :
            tokens >= 1000 ? String(format: "%.1fk", Double(tokens) / 1000) : String(tokens)
        metadata = tokens > 0 ? "\(time)  ·  \(amount) tokens" : time
    }
}

extension BarRenderer {
    /// Design coordinates match the 9.16-inch panel. The registry supplies the urgent task first.
    func drawFocusLayout(_ ctx: CGContext, state: BarState, theme: BarTheme) {
        ctx.scaleBy(x: CGFloat(width) / 1920, y: CGFloat(height) / 462)
        ctx.interpolationQuality = .high
        ctx.setFillColor(theme.bg.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 1920, height: 462))
        let cards = state.agents.prefix(maxCards).map { FocusCard($0, now: state.timestamp, theme: theme) }
        drawFocusHeader(ctx, cards: cards, state: state, theme: theme)
        guard let first = cards.first else {
            block(ctx, CGRect(x: 24, y: 92, width: 1872, height: 352), 24, theme.emptyBg)
            label(ctx, "等待 Agent 接入", 960, 268, 34, theme.headerSecondary, align: .center)
            return
        }
        let mainWidth: CGFloat = cards.count == 1 ? 1872 : cards.count == 2 ? 1080 : 675
        drawLargeCard(ctx, first, left: 24, width: mainWidth)
        if cards.count == 2 {
            drawLargeCard(ctx, cards[1], left: 1120, width: 776)
        } else if cards.count > 2 {
            let rowHeight: CGFloat = cards.count == 3 ? 169 : 108
            for (index, card) in cards.dropFirst().enumerated() {
                drawCompactCard(ctx, card, top: 92 + CGFloat(index) * (rowHeight + 14), height: rowHeight)
            }
        }
    }

    private func drawFocusHeader(_ ctx: CGContext, cards: [FocusCard], state: BarState, theme: BarTheme) {
        for (index, height) in [17.0, 31.0, 23.0].enumerated() {
            block(ctx, CGRect(x: 28 + CGFloat(index) * 10, y: 45 - height / 2, width: 6, height: height),
                  3, theme.brandAccent)
        }
        label(ctx, "Agent Bar", 68, 45, 28, theme.headerPrimary)
        block(ctx, CGRect(x: 224, y: 29, width: 2, height: 32), 1, theme.headerDivider)
        let phases = cards.map { $0.node.phase }
        let groups = [
            (phases.filter { $0 == .waitingInput }.count, "待确认", theme.brandAccent),
            (phases.filter { $0 == .error }.count, "异常", theme.errorSurface.accentBar),
            (phases.filter { $0 == .generating || $0 == .tools }.count, "进行中", theme.generatingSurface.accentBar),
            (phases.filter { $0 == .idle }.count, "待机", theme.idleSurface.accentBar)
        ]
        var cursor: CGFloat = 256
        for (count, name, color) in groups where count > 0 {
            cursor += label(ctx, "\(count) \(name)", cursor, 45, 23, color, weight: .medium) + 35
        }
        let shift: CGFloat = state.showSeconds ? 68 : 0
        let stats = state.system
        let metricFont = NSFont.systemFont(ofSize: 18, weight: .semibold) as CTFont
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 22, weight: .medium) as CTFont
        drawHeaderMetric(ctx, rightX: 1256 - shift, cy: 45, label: "CPU",
                         value: String(format: "%.1f%%", stats.cpuPercent), ratio: stats.cpuPercent / 100,
                         theme: theme, labelFont: metricFont, valFont: valueFont)
        drawHeaderMetric(ctx, rightX: 1560 - shift, cy: 45, label: "MEM",
                         value: String(format: "%.1f / %.0f G", stats.memUsedGB, stats.memTotalGB),
                         ratio: stats.memPercent / 100, theme: theme, labelFont: metricFont, valFont: valueFont)
        block(ctx, CGRect(x: 1612 - shift, y: 26, width: 2, height: 38), 1, theme.headerDivider)
        drawClock(ctx, state: state, theme: theme)
    }

    private func drawCardBackground(_ ctx: CGContext, _ rect: CGRect, radius: CGFloat, style: CardSurfaceStyle) {
        guard let end = style.gradientEnd, let space = ctx.colorSpace,
              let gradient = CGGradient(colorSpace: space,
                                        colorComponents: [style.bg.r, style.bg.g, style.bg.b, 1, end.r, end.g, end.b, 1],
                                        locations: nil, count: 2) else {
            block(ctx, rect, radius, style.bg)
            return
        }
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.clip()
        ctx.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.midY),
                               end: CGPoint(x: rect.maxX, y: rect.midY), options: [])
        ctx.restoreGState()
    }

    private func drawLargeCard(_ ctx: CGContext, _ card: FocusCard, left: CGFloat, width: CGFloat) {
        let style = card.surface
        let start = left + 32, end = left + width - 36
        let phase = card.node.phase
        drawCardBackground(ctx, CGRect(x: left, y: 92, width: width, height: 352), radius: 24, style: style)
        let badgeWidth: CGFloat = phase.shortLabel.count == 3 ? 139 : 117
        block(ctx, CGRect(x: start - 2, y: 118, width: badgeWidth, height: 43), 12, style.pillBg)
        drawMark(ctx, phase, left: start + 14, center: 139, color: style.pillFg, cutout: style.pillBg)
        label(ctx, phase.shortLabel, start + 46, 139, 22, style.pillFg)
        let textWidth = label(ctx, card.model, end, 139, 23, style.title,
                              align: .right, limit: end - start - badgeWidth - 68)
        drawLogo(ctx, card, left: end - textWidth - 46, center: 139, edge: 35)

        let available = end - start
        let lineFont = fittedFont(card.headline, width: available, maximum: left == 24 ? 52 : 42, minimum: 34)
        var lines = wrapLines(card.headline, font: lineFont, maxWidth: available, maxLines: 2)
        if lines.count == 2, measureWidth(lines[1], font: lineFont) < available * 0.3 {
            let balanced = wrapLines(card.headline, font: lineFont, maxWidth: available * 0.72, maxLines: 2)
            if balanced.last?.hasSuffix("…") == false { lines = balanced }
        }
        label(ctx, card.detail, start, lines.count == 2 ? 195 : 211, 27, style.body,
              weight: .medium, limit: available)
        let middle: CGFloat = card.detail.isEmpty ? 249 : 272
        for (index, text) in lines.enumerated() {
            let center = middle + (CGFloat(index) - CGFloat(lines.count - 1) / 2) * 46
            drawText(ctx, text, at: CGPoint(x: start - 2, y: center), font: lineFont, color: style.title,
                     align: .left, vAlign: .center)
        }
        let progress = drawProgress(ctx, card, left: start, top: 342, width: available)
        label(ctx, progress, end, 390, 23, style.accentBar, align: .right, limit: 166)
        label(ctx, card.metadata, start, 390, 22, style.body, weight: .medium,
              limit: available - (progress.isEmpty ? 0 : 180))
    }

    private func drawCompactCard(_ ctx: CGContext, _ card: FocusCard, top: CGFloat, height: CGFloat) {
        let style = card.surface
        let center = top + height / 2
        let phase = card.node.phase
        drawCardBackground(ctx, CGRect(x: 715, y: top, width: 1181, height: height), radius: 21, style: style)
        drawLogo(ctx, card, left: 745, center: center, edge: 43)
        label(ctx, card.model, 810, center - 18, 24, style.title, limit: 208)
        drawMark(ctx, phase, left: 810, center: center + 21, color: style.accentBar, cutout: style.bg)
        label(ctx, phase.shortLabel, 841, center + 21, 21, style.accentBar)
        block(ctx, CGRect(x: 1035, y: center - 31, width: 2, height: 62), 1, style.divider)
        let textFont = fittedFont(card.headline, width: 490, maximum: 30, minimum: 24)
        let headline = truncate(card.headline, font: textFont, maxWidth: 490, keepingTail: 6)
        drawText(ctx, headline, at: CGPoint(x: 1070, y: card.detail.isEmpty ? center : center - 20),
                 font: textFont, color: style.title, align: .left, vAlign: .center)
        label(ctx, card.detail, 1070, center + 22, 21, style.body, weight: .medium, limit: 485)
        let progress = drawProgress(ctx, card, left: 1605, top: center - 23, width: 151)
        label(ctx, progress, 1865, center - 19, 23, style.accentBar, align: .right, limit: 102)
        label(ctx, card.metadata, 1865, progress.isEmpty ? center : center + 22, 20, style.muted,
              weight: .medium, align: .right, limit: 290)
    }

    /// Step counts use discrete segments. Only explicit progress gets a percentage.
    private func drawProgress(_ ctx: CGContext, _ card: FocusCard, left: CGFloat, top: CGFloat, width: CGFloat) -> String {
        guard card.node.phase != .idle else { return "" }
        let style = card.surface
        if let value = card.node.progress, value.isFinite {
            let fraction = max(0, min(1, value))
            block(ctx, CGRect(x: left, y: top, width: width, height: 8), 4, style.trackBg)
            block(ctx, CGRect(x: left, y: top, width: round(width * fraction), height: 8), 4, style.accentBar)
            return "\(Int((fraction * 100).rounded()))%"
        }
        guard let summary = card.node.stepSummary() else { return "" }
        let count = min(summary.total, Int(width / 14))
        let segment = (width + 8) / CGFloat(count) - 8
        for index in 0..<count {
            let filled = (index + 1) * summary.total <= summary.done * count
            block(ctx, CGRect(x: left + CGFloat(index) * (segment + 8), y: top, width: segment, height: 8),
                  4, filled ? style.accentBar : style.trackBg)
        }
        return "\(summary.done) / \(summary.total) 步"
    }

    private func drawLogo(_ ctx: CGContext, _ card: FocusCard, left: CGFloat, center: CGFloat, edge: CGFloat) {
        guard let kind = WatermarkKind.resolve(provider: card.node.provider, model: card.node.model),
              let image = WatermarkIcons.cgImage(for: kind) else {
            label(ctx, String(card.model.prefix(1)), left + edge / 2, center, edge * 0.75,
                  card.surface.title, align: .center, limit: edge)
            return
        }
        ctx.saveGState()
        ctx.translateBy(x: left, y: center + edge / 2)
        ctx.scaleBy(x: 1, y: -1)
        let rect = CGRect(x: 0, y: 0, width: edge, height: edge)
        ctx.clip(to: rect, mask: image)
        ctx.setFillColor(card.surface.title.cgColor)
        ctx.fill(rect)
        ctx.restoreGState()
    }

    private func drawMark(_ ctx: CGContext, _ phase: AgentPhase, left: CGFloat, center: CGFloat,
                          color: RGB, cutout: RGB) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: left, y: center)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(3)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch phase {
        case .waitingInput, .error:
            block(ctx, CGRect(x: 0, y: -11, width: 22, height: 22), 11, color)
            block(ctx, CGRect(x: 9.5, y: -6, width: 3, height: 8), 1.5, cutout)
            block(ctx, CGRect(x: 9.5, y: 4, width: 3, height: 3), 1.5, cutout)
        case .generating:
            for (index, height) in [10.0, 20.0, 14.0, 7.0].enumerated() {
                block(ctx, CGRect(x: CGFloat(index) * 6, y: -height / 2, width: 3.5, height: height), 1.75, color)
            }
        case .tools:
            ctx.addLines(between: [CGPoint(x: 1, y: -7), CGPoint(x: 8, y: 0), CGPoint(x: 1, y: 7)])
            ctx.addLines(between: [CGPoint(x: 12, y: 7), CGPoint(x: 21, y: 7)])
            ctx.strokePath()
        case .idle:
            ctx.strokeEllipse(in: CGRect(x: 3, y: -8, width: 16, height: 16))
        }
    }

    private func block(_ ctx: CGContext, _ rect: CGRect, _ radius: CGFloat, _ color: RGB) {
        guard !rect.isEmpty else { return }
        fillStrokeRoundedRect(ctx, rect, radius: min(radius, rect.width / 2), fill: color, stroke: nil, lineWidth: 0)
    }

    private func fittedFont(_ text: String, width: CGFloat, maximum: CGFloat, minimum: CGFloat) -> CTFont {
        let font = NSFont.systemFont(ofSize: maximum, weight: .semibold) as CTFont
        let length = measureWidth(text, font: font)
        guard length > width else { return font }
        let size = max(minimum, floor(maximum * width / length))
        return NSFont.systemFont(ofSize: size, weight: .semibold) as CTFont
    }

    @discardableResult
    private func label(_ ctx: CGContext, _ value: String, _ left: CGFloat, _ center: CGFloat,
                       _ size: CGFloat, _ color: RGB, weight: NSFont.Weight = .semibold,
                       align: HAlign = .left, limit: CGFloat? = nil) -> CGFloat {
        guard !value.isEmpty else { return 0 }
        let font = NSFont.systemFont(ofSize: size, weight: weight) as CTFont
        let text = limit.map { truncate(value, font: font, maxWidth: $0) } ?? value
        return drawText(ctx, text, at: CGPoint(x: left, y: center), font: font, color: color,
                        align: align, vAlign: .center)
    }
}
