@preconcurrency import AgentBarCore
import AppKit
import Combine
import SwiftUI

// MARK: - Apple Design Press Feedback (§1 Response + §4 Critically Damped Spring)

struct ApplePressButtonStyle: ButtonStyle {
    var reduceMotion: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1.0)
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .animation(
                reduceMotion
                    ? .easeOut(duration: 0.12)
                    : (configuration.isPressed
                        ? .easeOut(duration: 0.10)
                        : .spring(response: 0.30, dampingFraction: 1.0)),
                value: configuration.isPressed
            )
    }
}

// MARK: - 原生控制台窗口和统一工具栏

@MainActor
final class DashboardWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    static let shared = DashboardWindowController()
    static let openNotificationName = Notification.Name("\(AppViewModel.launchAgentLabel).openDashboard")
    private static let autosaveName = "AgentBarDashboardWindowV3"
    private static let defaultSize = NSSize(width: 1060, height: 740)
    private static let minimumSize = NSSize(width: 860, height: 600)

    private var window: NSWindow?
    private weak var boundVM: AppViewModel?
    private var themeControl: NSSegmentedControl?
    private var sleepButton: NSButton?
    private var themeObserver: Any?
    private var sleepObserver: Any?

    private static let statusItemID = NSToolbarItem.Identifier("agentbar.status")
    private static let themeItemID = NSToolbarItem.Identifier("agentbar.theme")
    private static let telemetryItemID = NSToolbarItem.Identifier("agentbar.telemetry")
    private static let sleepItemID = NSToolbarItem.Identifier("agentbar.sleep")
    private static let themeIDs = ["milestones", "focus", "obsidian", "minimal", "cyber"]
    private static let themeTitles = themeIDs.map { BarThemes.named($0).displayName }

    func show(vm: AppViewModel) {
        boundVM = vm
        if let win = window {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(rootView: DashboardPanelView(vm: vm))
        hosting.sizingOptions = []

        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        win.contentViewController = hosting
        win.setContentSize(Self.defaultSize)
        win.minSize = Self.minimumSize
        win.title = "Agent Bar"
        win.titleVisibility = .hidden
        win.toolbarStyle = .unified
        win.appearance = NSAppearance(named: .darkAqua)
        win.isReleasedWhenClosed = false
        win.isRestorable = false
        win.tabbingMode = .disallowed
        win.collectionBehavior = [.moveToActiveSpace, .fullScreenPrimary]
        win.delegate = self

        let toolbar = NSToolbar(identifier: "AgentBarMainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [Self.themeItemID]
        win.toolbar = toolbar

        if !win.setFrameUsingName(Self.autosaveName) {
            win.center()
        }
        win.setFrameAutosaveName(Self.autosaveName)

        self.window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    // MARK: - NSToolbarDelegate

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.statusItemID, .flexibleSpace, Self.themeItemID, Self.telemetryItemID, Self.sleepItemID]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.statusItemID, .flexibleSpace, Self.themeItemID, .flexibleSpace, Self.telemetryItemID, Self.sleepItemID]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let vm = boundVM else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        switch itemIdentifier {
        case Self.statusItemID:
            let view = NSHostingView(rootView: ToolbarStatusView(vm: vm))
            view.frame = NSRect(x: 0, y: 0, width: 168, height: 28)
            item.view = view
            return item

        case Self.themeItemID:
            // Native AppKit NSSegmentedControl renders genuine macOS 26 Liquid Glass tabs (no double-pill!)
            let seg = NSSegmentedControl(labels: Self.themeTitles, trackingMode: .selectOne, target: self, action: #selector(handleThemeSegment(_:)))
            seg.segmentStyle = .automatic
            seg.selectedSegment = Self.themeIDs.firstIndex(of: vm.theme) ?? 0
            seg.sizeToFit()
            self.themeControl = seg
            self.themeObserver = vm.$theme.sink { [weak seg] newTheme in
                if let idx = Self.themeIDs.firstIndex(of: newTheme), seg?.selectedSegment != idx {
                    seg?.selectedSegment = idx
                }
            }
            item.view = seg
            return item

        case Self.telemetryItemID:
            let view = NSHostingView(rootView: ToolbarTelemetryView(vm: vm))
            view.frame = NSRect(x: 0, y: 0, width: 148, height: 28)
            item.view = view
            return item

        case Self.sleepItemID:
            // Native AppKit NSButton inside its own toolbar item — never clips!
            let btn = NSButton(title: vm.isSleeping ? "唤醒" : "息屏", target: self, action: #selector(handleSleepToggle(_:)))
            btn.bezelStyle = .toolbar
            btn.image = NSImage(systemSymbolName: vm.isSleeping ? "sun.max.fill" : "moon.fill", accessibilityDescription: nil)
            btn.imagePosition = .imageLeading
            btn.sizeToFit()
            self.sleepButton = btn
            self.sleepObserver = vm.$isSleeping.sink { [weak btn] sleeping in
                btn?.title = sleeping ? "唤醒" : "息屏"
                btn?.image = NSImage(systemSymbolName: sleeping ? "sun.max.fill" : "moon.fill", accessibilityDescription: nil)
                btn?.sizeToFit()
            }
            item.view = btn
            return item

        default:
            return nil
        }
    }

    @objc private func handleThemeSegment(_ sender: NSSegmentedControl) {
        let idx = sender.selectedSegment
        guard idx >= 0 && idx < Self.themeIDs.count else { return }
        boundVM?.applyTheme(Self.themeIDs[idx])
    }

    @objc private func handleSleepToggle(_ sender: NSButton) {
        boundVM?.toggleSleep()
    }
}

// MARK: - Unified macOS Toolbar Items

private struct ToolbarStatusView: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(dotColor)
                .frame(width: 7.5, height: 7.5)
            Text(labelText)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .preferredColorScheme(.dark)
    }

    private var dotColor: Color {
        if vm.isSleeping { return Color.secondary }
        if vm.state?.displayConnected == true { return Color(red: 0.25, green: 0.77, blue: 0.42) }
        return Color(red: 1.0, green: 0.42, blue: 0.38)
    }

    private var labelText: String {
        if vm.isSleeping { return "副屏休眠中" }
        if vm.state?.displayConnected == true { return "丛林豹 9.16\" 已连接" }
        return "等待 USB 连接"
    }
}

private struct ToolbarTelemetryView: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        HStack(spacing: 6) {
            if let sys = vm.state?.system {
                Text(String(format: "CPU %.0f%% · %.1fG", sys.cpuPercent, sys.memUsedGB))
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 6)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Centered, Flat, Adaptive Dashboard Content (Zero Nested Cards, Zero Scrollbar)

struct DashboardPanelView: View {
    @ObservedObject var vm: AppViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var showCalibrationPopover = false

    private let sleepChoices: [(String, Double)] = [
        ("从不", 0),
        ("2 分钟", 2),
        ("5 分钟", 5),
        ("10 分钟", 10),
        ("15 分钟", 15)
    ]

    private var uiSpring: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.32, dampingFraction: 1.0)
    }

    var body: some View {
        let th = vm.state?.replyTest == nil ? BarThemes.named(vm.theme) : BarThemes.milestones
        VStack(spacing: 0) {
            // 居中显示自适应单列内容。
            VStack(spacing: 16) {
                // 1. Hero 1920x462 Live Preview (direct on canvas, zero nested outer card)
                previewSection(theme: th)

                hairline

                // 2. Direct 2x2 Adaptive Agent Cards Grid (expands & centers fluidly with window!)
                agentsSection(theme: th)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                hairline

                // 3. Flat, Clean Hardware & Source Controls Strip (direct on canvas, zero nested boxes)
                controlsStrip
            }
            .padding(.horizontal, 26)
            .padding(.top, 14)
            .padding(.bottom, 16)
            .frame(maxWidth: 1200, maxHeight: .infinity, alignment: .top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

            hairline

            // 4. 底部固定的状态栏。
            footerBar
                .padding(.horizontal, 26)
                .frame(height: 34)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(.dark)
        .animation(uiSpring, value: vm.theme)
        .animation(uiSpring, value: vm.isSleeping)
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.white.opacity(contrast == .increased ? 0.24 : 0.08))
            .frame(height: 1)
    }

    // MARK: - 1. Hero Live Display Preview

    private func previewSection(theme th: BarTheme) -> some View {
        VStack(spacing: 7) {
            ZStack {
                if let img = vm.previewImage {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(1920.0 / 462.0, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                } else {
                    Rectangle()
                        .fill(Color.black)
                        .aspectRatio(1920.0 / 462.0, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .overlay { ProgressView().controlSize(.small) }
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }

                if vm.isSleeping {
                    HStack(spacing: 7) {
                        Image(systemName: "moon.zzz.fill").foregroundStyle(.secondary)
                        Text("副屏休眠中 · 检测到 Agent 活跃后自动唤醒")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.95).combined(with: .opacity))
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(Color.white.opacity(0.11), lineWidth: 1)
            )

            HStack {
                Text("1920 × 462  ·  \(th.displayName)  ·  \(th.subtitle)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                if let c = vm.state?.counts {
                    Text("活跃 \(c.active)  ·  待确认 \(c.waitingInput)  ·  工具中 \(c.tools)")
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - 2. Agent grid

    private func agentsSection(theme th: BarTheme) -> some View {
        let agents = vm.state?.agents ?? []
        let dashboard = th.name == BarThemes.milestones.name
        let columns = dashboard ? 3 : 2
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("监控槽位")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                if vm.demoMode || vm.state?.replyTest != nil {
                    Text(vm.state?.replyTest == nil ? "演示数据" : "特效测试")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.12), in: Capsule())
                }
                Spacer()
                Text(dashboard ? "最多 6 个任务 · 待确认优先" : th.name == "focus" ? "副屏优先放大待确认任务" : "固定 4 槽位 · 按状态紧急度排序")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Button {
                    ReplyTestWindow.shared.show(vm)
                } label: {
                    Label("特效测试", systemImage: "play.rectangle")
                }
                .controlSize(.small)
            }

            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                ForEach(0..<2, id: \.self) { row in
                    GridRow {
                        ForEach(0..<columns, id: \.self) { column in
                            slotCard(index: row * columns + column, agents: agents, theme: th)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func slotCard(index: Int, agents: [AgentNode], theme th: BarTheme) -> some View {
        if index < agents.count {
            architecturalAgentCard(agent: agents[index], theme: th)
        } else {
            emptySlotCard(index: index + 1)
        }
    }

    private func architecturalAgentCard(agent: AgentNode, theme th: BarTheme) -> some View {
        let s = th.surface(for: agent.phase)
        let prov = th.providerStyle(agent.provider)
        let dotCol = agent.phase.isActive ? s.accentBar : prov.color
        let useQuietFill = !agent.phase.isActive && th.name != "minimal"

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(rgbColor(dotCol))
                    .frame(width: 6.5, height: 6.5)

                Text(prov.label)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(0.6)
                    .foregroundStyle(rgbColor(s.title))

                if !agent.model.isEmpty {
                    Text(agent.model)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(rgbColor(s.muted))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Text(agent.phase.labelZH)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(rgbColor(s.pillFg))
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 2.5)
                    .background(rgbColor(s.pillBg), in: Capsule())
            }

            Text(agent.title.isEmpty ? agent.id : agent.title)
                .font(.system(size: 15, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(rgbColor(s.title))
                .lineLimit(1)

            Text(agent.focus.isEmpty ? (agent.currentTool.isEmpty ? "等待新的任务指令" : "正在执行 \(agent.currentTool)") : agent.focus)
                .font(.system(size: 12.5))
                .foregroundStyle(rgbColor(s.body))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .topLeading)

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                if !agent.currentTool.isEmpty {
                    Text("▸ \(agent.currentTool)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(rgbColor(s.pillFg))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(rgbColor(s.pillBg), in: Capsule())
                } else if !agent.project.isEmpty {
                    Text(agent.project)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(rgbColor(s.muted))
                        .lineLimit(1)
                }

                Spacer()

                let totalTok = agent.tokensIn + agent.tokensOut
                if totalTok > 0 {
                    Text(formatTokens(totalTok))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(rgbColor(s.muted))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(useQuietFill ? Color.white.opacity(0.055) : rgbColor(s.bg))

                if let kind = WatermarkKind.resolve(provider: agent.provider, model: agent.model),
                   let nsImg = WatermarkIcons.nsImage(for: kind) {
                    let neutral = useQuietFill || WatermarkIcons.isNeutralSurface(s.bg)
                    let isLight = !useQuietFill && s.bg.luminance > 0.54
                    Group {
                        if kind == .gemini && neutral {
                            Image(nsImage: nsImg)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .opacity(isLight ? 0.24 : 0.28)
                        } else {
                            Image(nsImage: nsImg)
                                .resizable()
                                .renderingMode(.template)
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .foregroundStyle(rgbColor(s.title))
                                .opacity(!neutral ? (isLight ? 0.14 : 0.16) : (isLight ? 0.10 : 0.095))
                        }
                    }
                    .frame(width: 108, height: 108)
                    .offset(x: 24, y: 24)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .overlay {
            // 仅在增强对比度时突出边框。
            if contrast == .increased {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.32), lineWidth: 1)
            }
        }
    }

    private func emptySlotCard(index: Int) -> some View {
        VStack(spacing: 4) {
            Text("SLOT 0\(index)")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .tracking(0.8)
                .foregroundStyle(.tertiary)
            Text("等待接入")
                .font(.system(size: 11))
                .foregroundStyle(.quaternary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white.opacity(0.028), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 3. Flat Bottom Controls Strip (2 Clean Horizontal Rows Directly on Canvas)

    private var controlsStrip: some View {
        VStack(spacing: 11) {
            // Row 1: Brightness | FPS | Auto-Sleep | Color Calibration
            HStack(spacing: 10) {
                // Brightness
                HStack(spacing: 8) {
                    Text("亮度")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(get: { vm.brightness }, set: { vm.applyBrightness($0) }),
                        in: 0...100,
                        step: 5
                    )
                    .controlSize(.small)
                    .frame(width: 116)
                    Text("\(Int(vm.brightness))%")
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                }

                // FPS
                HStack(spacing: 6) {
                    Text("刷新")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        ForEach([5, 10, 15, 30], id: \.self) { rate in
                            let isSelected = Int(vm.fps.rounded()) == rate
                            Button("\(rate)") {
                                vm.applyFPS(Double(rate))
                            }
                            .buttonStyle(ApplePressButtonStyle(reduceMotion: reduceMotion))
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .foregroundStyle(isSelected ? Color.black : Color.secondary)
                            .background(Capsule().fill(isSelected ? Color.white : Color.white.opacity(0.08)))
                        }
                    }
                }

                // Idle Sleep
                HStack(spacing: 6) {
                    Text("息屏")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(get: { vm.idleSleepMinutes }, set: { vm.applyIdleSleep($0) })) {
                        ForEach(sleepChoices, id: \.1) { item in
                            Text(item.0).tag(item.1)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 84)
                }

                Spacer(minLength: 4)

                // Color Calibration Presets + Native Popover
                HStack(spacing: 6) {
                    Text("校色")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    calibrationPresetButton("标准", preset: .standard)
                    calibrationPresetButton("9.16″", preset: .jungleLeopard916)
                        .help("丛林豹 9.16″ 专属校色 · RGB 1.00 / 0.76 / 0.54 · 伽马 0.88")
                    calibrationPresetButton("去冷偏暖", preset: .warmFix)
                    calibrationPresetButton("柔和", preset: .softCinema)
                    Button("微调…") {
                        showCalibrationPopover.toggle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .popover(isPresented: $showCalibrationPopover, arrowEdge: .top) {
                        calibrationPopoverView
                    }
                }
            }

            // Row 2: Providers | Demo | Launch at Login
            HStack(spacing: 18) {
                HStack(spacing: 7) {
                    Text("监控源")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    providerChipToggle("Antigravity", isOn: Binding(get: { vm.enableAntigravity }, set: { vm.enableAntigravity = $0; vm.rebuildProviders() }))
                    providerChipToggle("Codex", isOn: Binding(get: { vm.enableCodex }, set: { vm.enableCodex = $0; vm.rebuildProviders() }))
                    providerChipToggle("Claude", isOn: Binding(get: { vm.enableClaude }, set: { vm.enableClaude = $0; vm.rebuildProviders() }))
                }

                Spacer()

                Toggle("演示模式", isOn: Binding(get: { vm.demoMode }, set: { vm.demoMode = $0; vm.rebuildProviders() }))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.system(size: 12))

                Toggle("登录时自启", isOn: Binding(get: { vm.launchAtLogin }, set: { vm.setLaunchAtLogin($0) }))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.system(size: 12))
            }
        }
    }

    private var calibrationPopoverView: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("副屏实时校色")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("重置") {
                    vm.applyCalibration(.standard)
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }

            Text(vm.calibration == .jungleLeopard916 ? "丛林豹 9.16″ · 仅作用于 USB 副屏" : "仅作用于 USB 副屏，Mac 预览保留原色")
                .font(.caption).foregroundStyle(.secondary)
            gainSlider("红", \.gainR)
            gainSlider("绿", \.gainG)
            gainSlider("蓝", \.gainB)
            Divider()
            calSliderRow(
                label: "色温",
                valueText: String(format: "%+.0f", vm.calibration.warmth),
                binding: calibrationBinding(\.warmth),
                range: -30...30,
                step: 1
            )
            calSliderRow(
                label: "色调",
                valueText: String(format: "%+.0f", vm.calibration.tint),
                binding: calibrationBinding(\.tint),
                range: -30...30,
                step: 1
            )
            calSliderRow(
                label: "伽马",
                valueText: String(format: "%.2f", vm.calibration.gamma),
                binding: calibrationBinding(\.gamma),
                range: 0.75...1.35,
                step: 0.01
            )
            calSliderRow(
                label: "饱和",
                valueText: String(format: "%.0f%%", vm.calibration.saturation * 100),
                binding: calibrationBinding(\.saturation),
                range: 0.60...1.30,
                step: 0.02
            )
        }
        .padding(14)
        .frame(width: 260)
        .preferredColorScheme(.dark)
    }

    // MARK: - 4. Quiet Footer

    private var footerBar: some View {
        HStack {
            Text(vm.state?.displayConnected == true ? (vm.state?.displayModel ?? "Agent Bar") : "Agent Bar · 9.16\" USB Display")
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
            Spacer()
            Button("退出 Agent Bar") {
                vm.shutdown()
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Helpers

    private func calibrationPresetButton(_ title: String, preset: ColorCalibration) -> some View {
        let isSelected = vm.calibration == preset
        return Button(title) {
            vm.applyCalibration(preset)
        }
        .buttonStyle(ApplePressButtonStyle(reduceMotion: reduceMotion))
        .font(.system(size: 10.5, weight: .semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .foregroundStyle(isSelected ? Color.black : Color.secondary)
        .background(Capsule().fill(isSelected ? Color.white : Color.white.opacity(0.08)))
    }

    private func calibrationBinding(_ channel: WritableKeyPath<ColorCalibration, Double>) -> Binding<Double> {
        Binding(get: { vm.calibration[keyPath: channel] }, set: { value in
            var updated = vm.calibration
            updated[keyPath: channel] = value
            vm.applyCalibration(updated)
        })
    }

    private func gainSlider(_ title: String, _ channel: WritableKeyPath<ColorCalibration, Double>) -> some View {
        calSliderRow(label: title, valueText: String(format: "%.2f", vm.calibration[keyPath: channel]),
                     binding: calibrationBinding(channel), range: 0...2, step: 0.01)
    }

    private func calSliderRow(label: String, valueText: String, binding: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 32, alignment: .leading)
            Slider(value: binding, in: range, step: step)
                .controlSize(.small)
            Text(valueText)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
        }
    }

    private func providerChipToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .foregroundStyle(isOn.wrappedValue ? Color.black : Color.secondary)
                .background(Capsule().fill(isOn.wrappedValue ? Color.white : Color.white.opacity(0.08)))
        }
        .buttonStyle(ApplePressButtonStyle(reduceMotion: reduceMotion))
    }

    private func rgbColor(_ c: RGB) -> Color {
        Color(red: Double(c.r), green: Double(c.g), blue: Double(c.b))
    }

    private func formatTokens(_ total: Int) -> String {
        if total >= 1_000_000 { return String(format: "%.1fM tok", Double(total) / 1_000_000.0) }
        if total >= 1_000 { return String(format: "%.1fk tok", Double(total) / 1_000.0) }
        return "\(total) tok"
    }
}
