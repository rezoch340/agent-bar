@preconcurrency import AgentBarCore
import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        DistributedNotificationCenter.default().postNotificationName(
            DashboardWindowController.openNotificationName,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        return true
    }
}

@main
struct AgentBarMenuBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var vm = AppViewModel()

    init() {
        if let bundleId = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !others.isEmpty {
                DistributedNotificationCenter.default().postNotificationName(
                    DashboardWindowController.openNotificationName,
                    object: nil,
                    userInfo: nil,
                    deliverImmediately: true
                )
                exit(0)
            }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverContentView(vm: vm)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: vm.menuBarSymbol)
                if !vm.menuBarTitle.isEmpty {
                    Text(vm.menuBarTitle)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}

private struct PopoverContentView: View {
    @ObservedObject var vm: AppViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let sleepChoices: [(String, Double)] = [
        ("从不", 0),
        ("2 分钟", 2),
        ("5 分钟", 5),
        ("10 分钟", 10),
        ("15 分钟", 15)
    ]

    var body: some View {
        let th = BarThemes.named(vm.theme)
        VStack(alignment: .leading, spacing: 13) {
            headerSection(theme: th)
            previewSection
            agentsSection(theme: th)
            controlsSection
            footerSection
        }
        .padding(14)
        .frame(width: 448)
        .preferredColorScheme(.dark)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.32, dampingFraction: 1.0), value: vm.theme)
    }

    private func headerSection(theme th: BarTheme) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2.5)
                .fill(rgbColor(th.brandAccent))
                .frame(width: 4, height: 24)

            VStack(alignment: .leading, spacing: 1) {
                Text("Agent Bar")
                    .font(.system(size: 14, weight: .bold))
                    .tracking(-0.2)
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 6, height: 6)
                    Text(statusSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            Button {
                DashboardWindowController.shared.show(vm: vm)
            } label: {
                Label("控制台", systemImage: "macwindow")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .foregroundStyle(Color.black)
                    .background(Capsule().fill(Color.white))
            }
            .buttonStyle(ApplePressButtonStyle(reduceMotion: reduceMotion))

            Button {
                vm.toggleSleep()
            } label: {
                Image(systemName: vm.isSleeping ? "sun.max.fill" : "moon.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .foregroundStyle(vm.isSleeping ? rgbColor(th.brandAccent.contrastText) : Color.primary)
                    .background(
                        Circle().fill(vm.isSleeping ? rgbColor(th.brandAccent) : Color.white.opacity(0.10))
                    )
            }
            .buttonStyle(ApplePressButtonStyle(reduceMotion: reduceMotion))
            .help(vm.isSleeping ? "唤醒副屏" : "立即息屏")
        }
    }

    private var previewSection: some View {
        Button {
            DashboardWindowController.shared.show(vm: vm)
        } label: {
            ZStack {
                if let img = vm.previewImage {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(1920.0 / 462.0, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    Rectangle()
                        .fill(Color.black)
                        .aspectRatio(1920.0 / 462.0, contentMode: .fit)
                        .overlay {
                            Text("正在初始化 1920 × 462 画面…")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                if vm.isSleeping {
                    Label("屏幕休眠中", systemImage: "moon.zzz.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())
                } else {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Label("打开大面板", systemImage: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.black.opacity(0.68), in: Capsule())
                                .padding(5)
                        }
                    }
                }
            }
            .padding(4)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
            )
        }
        .buttonStyle(ApplePressButtonStyle(reduceMotion: reduceMotion))
    }

    private func agentsSection(theme th: BarTheme) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("监控中的 Agent")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let c = vm.state?.counts {
                    Text("活跃 \(c.active)")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(c.active > 0 ? Color.primary : Color.secondary)
                }
            }

            if let agents = vm.state?.agents, !agents.isEmpty {
                VStack(spacing: 4) {
                    ForEach(agents, id: \.id) { agent in
                        let s = th.surface(for: agent.phase)
                        let isAct = agent.phase.isActive
                        HStack(spacing: 8) {
                            Circle()
                                .fill(isAct ? rgbColor(s.bg) : rgbColor(th.providerStyle(agent.provider).color))
                                .frame(width: 7, height: 7)

                            Text(providerTag(agent.provider))
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 46, alignment: .leading)

                            Text(agent.title)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)

                            Spacer(minLength: 6)

                            Text(agent.currentTool.isEmpty ? agent.phase.labelZH : agent.currentTool)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(isAct ? rgbColor(s.title) : Color.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(
                                    isAct ? rgbColor(s.bg) : Color.white.opacity(0.08),
                                    in: Capsule()
                                )
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            } else {
                Text("暂无活跃或近期 Agent 会话")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            }
        }
    }

    private var controlsSection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("主题")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 44, alignment: .leading)
                Picker("", selection: Binding(get: { vm.theme }, set: { vm.applyTheme($0) })) {
                    Text("仪表盘").tag("milestones")
                    Text("聚焦").tag("focus")
                    Text("Ultra").tag("obsidian")
                    Text("陶瓷").tag("minimal")
                    Text("森系").tag("cyber")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider().opacity(0.22)

            HStack(spacing: 10) {
                Text("亮度")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 44, alignment: .leading)
                Slider(
                    value: Binding(get: { vm.brightness }, set: { vm.applyBrightness($0) }),
                    in: 0...100,
                    step: 5
                )
                .controlSize(.small)
                Text("\(Int(vm.brightness))%")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider().opacity(0.22)

            HStack(spacing: 10) {
                Text("息屏")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 44, alignment: .leading)
                Picker("", selection: Binding(get: { vm.idleSleepMinutes }, set: { vm.applyIdleSleep($0) })) {
                    ForEach(sleepChoices, id: \.1) { item in
                        Text(item.0).tag(item.1)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 84)
                Spacer()
                Toggle("演示", isOn: Binding(get: { vm.demoMode }, set: { vm.demoMode = $0; vm.rebuildProviders() }))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.system(size: 11))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 0.75)
        )
    }

    private var footerSection: some View {
        HStack {
            Toggle("开机自启", isOn: Binding(get: { vm.launchAtLogin }, set: { vm.setLaunchAtLogin($0) }))
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
            Spacer()
            Button {
                ReplyTestWindow.shared.show(vm)
            } label: {
                Label("特效测试", systemImage: "play.rectangle")
            }
            .controlSize(.small)
            Button("退出") {
                vm.shutdown()
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private var statusDotColor: Color {
        if vm.isSleeping { return Color.secondary }
        if vm.state?.displayConnected == true { return Color(red: 0.19, green: 0.82, blue: 0.35) }
        return Color(red: 1.0, green: 0.27, blue: 0.23)
    }

    private var statusSubtitle: String {
        if vm.isSleeping { return "已息屏 · 有 Agent 开工时自动唤醒" }
        if let st = vm.state, st.displayConnected {
            return "已连接 · \(st.displayModel)"
        }
        return "等待 USB 丛林豹屏幕连接…"
    }

    private func rgbColor(_ c: RGB) -> Color {
        Color(red: Double(c.r), green: Double(c.g), blue: Double(c.b))
    }

    private func providerTag(_ provider: String) -> String {
        switch provider.lowercased() {
        case "antigravity": return "AGY"
        case "claude_code", "claude": return "CLAUDE"
        case "codex": return "CODEX"
        default: return String(provider.uppercased().prefix(6))
        }
    }
}
