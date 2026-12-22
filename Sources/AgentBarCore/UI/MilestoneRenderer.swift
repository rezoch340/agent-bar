import AppKit
import CoreText

/// Shared geometry for waiting and running tasks on a 1920 × 462 panel.
struct MilestoneRenderer {
    static let capacity = 6
    static let replyDuration: TimeInterval = 5
    static let replyFrames = 50 // 10 visual updates per second, reusing cached USB frames in between.
    static let thinkingPeriod: TimeInterval = 4
    private static let thinkingSteps = 20

    // 每半轮 20 步，亮暗两程对称，间隔内复用缓存的 USB 画面。
    static func thinkingFrame(elapsed: TimeInterval) -> Int {
        let cycle = max(0, elapsed).truncatingRemainder(dividingBy: thinkingPeriod)
        let step = Int(cycle / thinkingPeriod * Double(2 * thinkingSteps))
        return min(step, 2 * thinkingSteps - step)
    }

    private func thinkingStrength(_ frame: Int) -> CGFloat {
        (1 - cos(.pi * CGFloat(frame) / CGFloat(Self.thinkingSteps))) / 2
    }

    let renderer: BarRenderer
    let context: CGContext

    private let black = BarThemes.milestones.bg
    private let surface = BarThemes.milestones.emptyBg
    private let heading = RGB(22, 25, 32)
    private let line = BarThemes.milestones.headerDivider
    private let white = BarThemes.milestones.headerPrimary
    private let gray = BarThemes.milestones.headerSecondary
    private let amber = BarThemes.milestones.waitingSurface.accentBar
    private let blue = BarThemes.milestones.generatingSurface.accentBar
    private let green = BarThemes.milestones.telemetryAccent
    private let red = BarThemes.milestones.errorSurface.accentBar
    private let replySurface = RGB(30, 31, 48)
    private let lavender = RGB(209, 215, 246)
    private let mint = RGB(123, 236, 201)

    func draw(_ state: BarState) {
        context.scaleBy(x: CGFloat(renderer.width) / 1920, y: CGFloat(renderer.height) / 462)
        fill(0, 0, 1920, 462, black)
        let visible = Array(state.agents.prefix(Self.capacity))
        drawHeader(state, visible)
        if let first = visible.first {
            if let frame = first.replyFrame {
                drawReply(first, frame: frame)
            } else {
                drawPrimary(first, now: state.timestamp)
            }
            drawTable(Array(visible.dropFirst()), now: state.timestamp)
        } else {
            label("等待 Agent 接入", 960, 262, 32, gray, align: .center)
        }
    }

    private func drawHeader(_ state: BarState, _ agents: [AgentNode]) {
        label("AGENT BAR", 25, 36, 30, white, weight: .bold)
        let waiting = agents.filter { $0.phase == .waitingInput }.count
        let errors = agents.filter { $0.phase == .error }.count
        let running = agents.filter { $0.phase == .generating || $0.phase == .tools }.count
        let replied = agents.filter { $0.replyFrame != nil }.count
        let idle = agents.filter { $0.phase == .idle }.count - replied
        var cursor: CGFloat = 240
        if waiting + errors + replied == 0 && running > 0 {
            fill(cursor, 30, 12, 12, green, radius: 6)
            cursor += 24
            cursor += label("运行正常", cursor, 36, 24, green) + 35
        }
        let statuses = [(waiting, "待确认", amber), (errors, "异常", red), (running, "运行", blue),
                        (replied, "完成", mint), (idle, "待机", gray)]
        let gap: CGFloat = statuses.allSatisfy { $0.0 > 0 } ? 20 : 34
        for (count, name, tint) in statuses where count > 0 {
            cursor += label("\(name) \(count)", cursor, 36, 24, tint, weight: .semibold) + gap
        }
        let stats = state.system
        var usageRight: CGFloat = 1280
        if stats.memTotalGB > 0 {
            let usage = String(format: "CPU %.0f%%     MEM %.0f GB", stats.cpuPercent, stats.memUsedGB)
            let width = label(usage, 1545, 37, 22, gray, align: .right)
            usageRight = min(usageRight, 1545 - width - 36)
        }
        if state.replyTest != nil {
            label("特效测试  ·  模拟会话", (max(454, cursor + 6) + usageRight) / 2, 36, 22, lavender, align: .center)
        } else {
            drawUsage(agents, left: max(454, cursor + 6), right: usageRight)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: state.timezone) ?? .current
        let date = calendar.dateComponents([.month, .day, .weekday, .hour, .minute], from: Date(timeIntervalSince1970: state.timestamp))
        let weekday = ["日", "一", "二", "三", "四", "五", "六"][(date.weekday ?? 1) - 1]
        label(String(format: "%02d/%02d  周%@", date.month ?? 1, date.day ?? 1, weekday), 1736, 37, 22, gray, align: .right)
        label(String(format: "%02d:%02d", date.hour ?? 0, date.minute ?? 0), 1896, 35, 38, white, weight: .bold, align: .right)
        fill(0, 71, 1920, 1, line)
    }

    private func tokenCount(_ count: Int) -> String {
        let scales: [(Double, String)] = [(1e12, "T"), (1e9, "B"), (1e6, "M"), (1e3, "K")]
        for (scale, suffix) in scales where Double(count) >= scale * 0.99995 {
            let value = Double(count) / scale
            return String(format: value < 10 ? "%.2f" : "%.1f", value) + suffix
        }
        return String(count)
    }

    private func drawUsage(_ agents: [AgentNode], left: CGFloat, right: CGFloat) {
        guard !agents.isEmpty else { return }
        let reports = agents.compactMap(\.usage24h)
        guard !reports.isEmpty else {
            label("近 24h 用量暂无记录", (left + right) / 2, 36, 21, gray, align: .center)
            return
        }
        var usage = TokenUsage24h()
        for report in reports { usage.merge(report) }
        let complete = reports.count == agents.count
        let coverage = complete ? "\(agents.count) 会话" : "\(reports.count)/\(agents.count) 会话"
        let caption = "24h  ·  " + coverage
        let total = tokenCount(usage.total)
        let cached = "含缓存 " + tokenCount(usage.cached)
        let compact = right - left < 650
        let size: CGFloat = compact ? 20 : 22
        let valueSize: CGFloat = compact ? 26 : 29
        let spacing: CGFloat = compact ? 15 : 24
        let font = NSFont.systemFont(ofSize: size, weight: .medium) as CTFont
        let valueFont = NSFont.systemFont(ofSize: valueSize, weight: .semibold) as CTFont
        let textWidth = renderer.measureWidth(caption, font: font) + renderer.measureWidth(total, font: valueFont)
            + renderer.measureWidth("tokens", font: font) + renderer.measureWidth(cached, font: font)
            + 3 * spacing + 8
        let step = max(0, min(9, floor((right - left - textWidth) / 24)))
        let chartWidth = step >= 4 ? step * 24 : 0
        var cursor = floor((left + right - textWidth - chartWidth) / 2)
        fill(cursor - 22, 21, 1, 30, line)
        cursor += label(caption, cursor, 36, size, complete ? gray : amber) + spacing
        cursor += label(total, cursor, 35, valueSize, white, weight: .semibold) + 8
        cursor += label("tokens", cursor, 37, size, gray) + spacing
        if chartWidth > 0 {
            let peak = Double(max(1, usage.hourly.max() ?? 0))
            for (index, volume) in usage.hourly.enumerated() {
                let height = volume == 0 ? 3 : max(5, round(34 * CGFloat(Double(volume) / peak)))
                let color = volume == 0 ? line : index == 23 ? green : blue
                fill(round(cursor) + CGFloat(index) * step, 53 - height, step - 2, height, color, radius: 1.5)
            }
            cursor += chartWidth + spacing
        }
        label(cached, cursor, 36, size, gray)
    }

    private func pulse(_ frame: Int) -> CGFloat {
        let elapsed = CGFloat(frame) / CGFloat(Self.replyFrames)
        return (1 + cos(6 * .pi * elapsed)) / 2
    }

    private func checkmark(_ left: CGFloat, _ center: CGFloat, radius: CGFloat, tint: RGB, ink: RGB) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: left, y: center)
        context.scaleBy(x: radius, y: radius)
        context.setFillColor(tint.cgColor)
        context.fillEllipse(in: CGRect(x: -1, y: -1, width: 2, height: 2))
        context.setStrokeColor(ink.cgColor)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(0.19)
        context.move(to: CGPoint(x: -0.46, y: 0.02))
        context.addLine(to: CGPoint(x: -0.13, y: 0.35))
        context.addLine(to: CGPoint(x: 0.48, y: -0.34))
        context.strokePath()
    }

    private func drawReply(_ agent: AgentNode, frame: Int) {
        let strength = pulse(frame)
        let background = replySurface.blended(with: lavender, ratio: 0.045 * strength)
        let accent = lavender.blended(with: mint, ratio: 0.45 + 0.55 * strength)
        let border = background.blended(with: accent, ratio: 0.42 + 0.55 * strength)
        let rect = CGRect(x: 24, y: 92, width: 552, height: 350)
        renderer.fillStrokeRoundedRect(context, rect, radius: 15, fill: background, stroke: border, lineWidth: 3)
        let radius = 23 + 6 * strength
        context.setFillColor(mint.cgColor(alpha: 0.08 + 0.11 * strength))
        context.fillEllipse(in: CGRect(x: 75 - radius, y: 145 - radius, width: 2 * radius, height: 2 * radius))
        checkmark(75, 145, radius: 17, tint: mint, ink: replySurface)
        label("回复完成", 112, 145, 26, mint, weight: .semibold)
        label(agent.project, 546, 145, 23, lavender, align: .right, limit: 290)
        label(model(agent), 54, 219, 40, lavender, weight: .semibold, limit: 492)
        let title = Self.titleWithoutProject(agent)
        let answer = Self.message(agent)
        let hasTitle = !title.isEmpty && title != answer
        if hasTitle { label(title, 54, 269, 25, RGB(170, 179, 207), limit: 492) }
        let font = NSFont.systemFont(ofSize: 27, weight: .medium) as CTFont
        let lines = renderer.wrapLines(answer, font: font, maxWidth: 492, maxLines: hasTitle ? 2 : 3)
        for (index, text) in lines.enumerated() {
            label(text, 54, (hasTitle ? 331 : 290) + CGFloat(index) * 37, 27, white)
        }
        fill(54, 410, 492, 5, RGB(65, 69, 92), radius: 2.5)
        let remaining = 1 - CGFloat(frame) / CGFloat(Self.replyFrames)
        fill(54, 410, round(492 * remaining), 5, accent, radius: 2.5)
    }

    private func drawPrimary(_ agent: AgentNode, now: TimeInterval) {
        let waiting = agent.phase == .waitingInput
        let attention = waiting || agent.phase == .error
        let tint = color(agent.phase)
        let strength = agent.thinkingFrame.map(thinkingStrength)
        let headerTint = strength.map { 0.075 + 0.14 * $0 } ?? 0.13
        let border = strength.map { surface.blended(with: tint, ratio: 0.45 + 0.55 * $0) } ?? tint
        let rect = CGRect(x: 24, y: 92, width: 552, height: 350)
        let path = CGPath(roundedRect: rect, cornerWidth: 15, cornerHeight: 15, transform: nil)
        context.saveGState()
        context.addPath(path)
        context.clip()
        context.setFillColor(surface.cgColor)
        context.fill(rect)
        fill(24, 92, 552, 62, attention ? tint : surface.blended(with: tint, ratio: headerTint))
        context.restoreGState()
        renderer.fillStrokeRoundedRect(context, rect, radius: 15, fill: nil, stroke: border, lineWidth: 2)
        let phase = waiting ? "待确认" : agent.phase == .error ? "异常" : agent.phase == .idle ? "待机" : "进行中"
        let identity = [phase, model(agent), agent.project].filter { !$0.isEmpty }.joined(separator: "  ·  ")
        label(identity, 49, 123, 24, attention ? black : tint, weight: .semibold, limit: 502)
        let prompt = Self.message(agent)
        let projectTitle = Self.titleWithoutProject(agent)
        let title = attention || projectTitle.isEmpty ? prompt : projectTitle
        let titleFont = NSFont.systemFont(ofSize: 36, weight: .semibold) as CTFont
        let lines = renderer.wrapLines(title, font: titleFont, maxWidth: 502, maxLines: 2)
        for (index, text) in lines.enumerated() {
            label(text, 49, (lines.count == 1 ? 213 : 190) + CGFloat(index) * 44, 36, white, weight: .semibold)
        }
        let detail = title == prompt ? projectTitle : prompt
        let current = agent.steps.first { $0.status == "in_progress" }?.title
        let showStep = current != nil && current != title && current != detail
        if !detail.isEmpty && detail != title {
            let availableLines = showStep || !agent.children.isEmpty ? 1 : 3
            let detailFont = NSFont.systemFont(ofSize: 25, weight: .medium) as CTFont
            let details = renderer.wrapLines(detail, font: detailFont, maxWidth: 502, maxLines: availableLines)
            for (index, text) in details.enumerated() {
                label(text, 49, (details.count == 1 ? 288 : 277) + CGFloat(index) * 34, 25, gray)
            }
        }
        if showStep, let current {
            label(current, 49, 342, 24, attention ? tint : white, limit: 502)
        } else if !agent.children.isEmpty {
            let active = agent.children.filter { $0.phase.isActive }.count
            label("子任务  \(agent.children.count) 项，\(active) 项进行中", 49, 342, 24, gray, limit: 502)
        }
        var notes = [String]()
        if let step = agent.stepSummary() {
            notes.append("已完成 \(step.done) / \(step.total) 步")
        } else if let value = progress(agent) {
            notes.append(value)
        }
        notes.append(duration(agent, now: now, compact: false))
        label(notes.joined(separator: "   ·   "), 49, 400, 23, gray, limit: 502)
    }

    private func drawBadge(_ agent: AgentNode, center: CGFloat) {
        let phase = agent.phase
        let status: String
        let tint: RGB
        switch phase {
        case .generating: (status, tint) = ("生成中", RGB(94, 190, 255))
        case .tools: (status, tint) = ("执行中", RGB(69, 218, 180))
        case .waitingInput: (status, tint) = ("待确认", RGB(255, 182, 67))
        case .error: (status, tint) = ("异常", RGB(255, 111, 106))
        case .idle: (status, tint) = ("待机", RGB(175, 172, 221))
        }
        let attention = phase == .waitingInput || phase == .error
        let foreground = attention ? black : tint
        let strength = agent.thinkingFrame.map(thinkingStrength)
        let intensity = strength.map { 0.09 + 0.17 * $0 } ?? 0.16
        let background = attention ? tint : surface.blended(with: tint, ratio: intensity)
        let symbol = strength.map { surface.blended(with: tint, ratio: 0.55 + 0.45 * $0) } ?? foreground
        fill(1606, center - 20, 150, 40, background, radius: 20)
        let offset: CGFloat = status.count == 2 ? 11 : 0
        drawSymbol(phase, 1640 + offset, center, symbol)
        label(status, 1664 + offset, center, 23, foreground, weight: .semibold)
    }

    private func drawSymbol(_ phase: AgentPhase, _ left: CGFloat, _ center: CGFloat, _ tint: RGB) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: left, y: center)
        context.setFillColor(tint.cgColor)
        context.setStrokeColor(tint.cgColor)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(2.6)
        switch phase {
        case .generating:
            for (index, height) in [5, 13, 22, 12, 6].enumerated() {
                let axis = CGFloat(index - 2) * 4.7
                context.move(to: CGPoint(x: axis, y: -CGFloat(height) / 2))
                context.addLine(to: CGPoint(x: axis, y: CGFloat(height) / 2))
            }
            context.strokePath()
        case .tools:
            context.move(to: CGPoint(x: -10, y: -7))
            context.addLine(to: CGPoint(x: -3, y: 0))
            context.addLine(to: CGPoint(x: -10, y: 7))
            context.move(to: CGPoint(x: 0, y: 7))
            context.addLine(to: CGPoint(x: 10, y: 7))
            context.strokePath()
        case .waitingInput:
            context.strokeEllipse(in: CGRect(x: -10, y: -10, width: 20, height: 20))
            context.move(to: CGPoint(x: 0, y: -5))
            context.addLine(to: CGPoint(x: 0, y: 1))
            context.strokePath()
            context.fillEllipse(in: CGRect(x: -1.5, y: 4, width: 3, height: 3))
        case .error:
            context.move(to: CGPoint(x: -11, y: 9))
            context.addLine(to: CGPoint(x: 0, y: -10))
            context.addLine(to: CGPoint(x: 11, y: 9))
            context.closePath()
            context.strokePath()
            context.move(to: CGPoint(x: 0, y: -3))
            context.addLine(to: CGPoint(x: 0, y: 1))
            context.strokePath()
            context.fillEllipse(in: CGRect(x: -1.4, y: 3.8, width: 2.8, height: 2.8))
        case .idle:
            context.move(to: CGPoint(x: -1, y: -10))
            context.addCurve(to: CGPoint(x: 10, y: 3), control1: CGPoint(x: -5, y: -1), control2: CGPoint(x: 2, y: 6))
            context.addCurve(to: CGPoint(x: -1, y: -10), control1: CGPoint(x: 3, y: 18), control2: CGPoint(x: -19, y: -1))
            context.fillPath()
        }
    }

    private func drawBrand(_ agent: AgentNode, _ center: CGFloat) {
        guard let kind = WatermarkKind.resolve(provider: agent.provider, model: agent.model),
              let image = WatermarkIcons.cgImage(for: kind) else {
            label(String(model(agent).prefix(1)), 635, center, 22, gray, weight: .semibold, align: .center, limit: 30)
            return
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: 620, y: center + 15)
        context.scaleBy(x: 1, y: -1)
        let rect = CGRect(x: 0, y: 0, width: 30, height: 30)
        let tint: RGB
        switch kind {
        case .gemini: tint = RGB(122, 175, 255)
        case .codex: tint = RGB(92, 211, 172)
        case .claude: tint = RGB(245, 144, 106)
        case .grok: tint = RGB(218, 223, 239)
        }
        context.clip(to: rect, mask: image)
        context.setFillColor(tint.cgColor)
        context.fill(rect)
    }

    private func drawTable(_ rows: [AgentNode], now: TimeInterval) {
        let rect = CGRect(x: 598, y: 92, width: 1298, height: 350)
        context.saveGState()
        context.addPath(CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil))
        context.clip()
        context.setFillColor(surface.cgColor)
        context.fill(rect)
        fill(598, 92, 1298, 55, heading)
        label("AGENT", 620, 120, 21, gray, weight: .semibold)
        label("项目", 859, 120, 21, gray, weight: .semibold)
        label("当前进展", 1071, 120, 21, gray, weight: .semibold)
        label("当前状态", 1681, 120, 21, gray, weight: .semibold, align: .center)
        label("时间", 1874, 120, 21, gray, weight: .semibold, align: .right)
        if rows.isEmpty {
            label("暂无其他任务", rect.midX, 293, 25, gray, align: .center)
        }
        let rowHeight = 295 / CGFloat(max(1, rows.count))
        for (index, agent) in rows.enumerated() {
            let top = round(147 + CGFloat(index) * rowHeight)
            let center = floor(top + rowHeight / 2)
            if let frame = agent.replyFrame {
                fill(598, top, 1298, rowHeight, replySurface.blended(with: mint, ratio: 0.05 + 0.08 * pulse(frame)))
            }
            fill(598, top, 1298, 1, line)
            drawBrand(agent, center)
            label(model(agent), 661, center, 23, white, limit: 184)
            label(agent.project.isEmpty ? "—" : agent.project, 859, center, 23, white, limit: 195)
            let summary = Self.message(agent)
            let title = Self.titleWithoutProject(agent)
            let showDetail = rows.count <= 3 && !title.isEmpty && title != summary
            label(summary, 1071, center - (showDetail ? 15 : 0), 23, white, limit: 509)
            if showDetail { label(title, 1071, center + 17, 20, gray, limit: 509) }
            if let frame = agent.replyFrame {
                let accent = lavender.blended(with: mint, ratio: 0.55 + 0.45 * pulse(frame))
                fill(1606, center - 20, 150, 40, accent, radius: 20)
                checkmark(1640, center, radius: 11, tint: replySurface, ink: accent)
                label("已回复", 1664, center, 23, replySurface, weight: .semibold)
                label("刚刚", 1874, center, 21, accent, align: .right)
            } else {
                drawBadge(agent, center: center)
                label(duration(agent, now: now, compact: true), 1874, center, 21, gray, align: .right, limit: 92)
            }
        }
        context.restoreGState()
        renderer.fillStrokeRoundedRect(context, rect, radius: 14, fill: nil, stroke: line, lineWidth: 1.5)
    }

    private func model(_ agent: AgentNode) -> String {
        agent.model.isEmpty ? agent.provider : agent.model
    }

    private static func titleWithoutProject(_ agent: AgentNode) -> String {
        let title = agent.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title == agent.project { return "" }
        for prefix in [agent.project, agent.project.replacingOccurrences(of: "-", with: " ")] where !prefix.isEmpty {
            if title.lowercased().hasPrefix(prefix.lowercased() + " ") {
                return String(title.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
            }
        }
        return title
    }

    static func message(_ agent: AgentNode) -> String {
        var text = agent.focus.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("等待你确认") { text.removeFirst(3) }
        if text.hasPrefix("等待回复: ") { text.removeFirst(6) }
        if text.isEmpty || text.hasPrefix("正在执行工具:") || text == "等待你的输入确认" ||
            text.hasPrefix("等待确认 (") || text.hasPrefix("正在分析结果并") {
            if agent.phase != .waitingInput, let step = agent.steps.first(where: { $0.status == "in_progress" }) {
                return step.title
            }
            let title = titleWithoutProject(agent)
            if !title.isEmpty { return title }
            return agent.phase == .tools || agent.phase == .generating ? "进行中" : agent.phase.labelZH
        }
        return text
    }

    private func progress(_ agent: AgentNode) -> String? {
        guard let value = agent.progress, value.isFinite else { return nil }
        return "\(Int((min(1, max(0, value)) * 100).rounded()))%"
    }

    private func duration(_ agent: AgentNode, now: TimeInterval, compact: Bool) -> String {
        let start = agent.phase.isActive ? agent.startedAt : nil
        let minutes = max(0, Int((now - (start ?? agent.updatedAt)) / 60))
        let text = minutes >= 60 ? "\(minutes / 60)h" : minutes > 0 ? "\(minutes)m" : "<1m"
        if compact { return start == nil ? (minutes == 0 ? "刚刚" : text + "前") : text }
        if start == nil { return minutes == 0 ? "刚刚更新" : "\(text) 前更新" }
        return minutes == 0 ? "运行不到 1 分钟" : "已运行 \(minutes) 分钟"
    }

    private func color(_ phase: AgentPhase) -> RGB {
        switch phase {
        case .waitingInput: return amber
        case .error: return red
        case .generating, .tools: return blue
        case .idle: return gray
        }
    }

    @discardableResult
    private func label(_ text: String, _ left: CGFloat, _ center: CGFloat, _ size: CGFloat, _ tint: RGB,
                       weight: NSFont.Weight = .medium, align: BarRenderer.HAlign = .left, limit: CGFloat? = nil) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size, weight: weight) as CTFont
        let clipped = limit.map { renderer.truncate(text, font: font, maxWidth: $0) } ?? text
        return renderer.drawText(context, clipped, at: CGPoint(x: left, y: center), font: font, color: tint,
                                 align: align, vAlign: .center)
    }

    private func fill(_ left: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat, _ tint: RGB, radius: CGFloat = 0) {
        let rect = CGRect(x: left, y: top, width: width, height: height)
        renderer.fillStrokeRoundedRect(context, rect, radius: radius, fill: tint, stroke: nil, lineWidth: 0)
    }
}
