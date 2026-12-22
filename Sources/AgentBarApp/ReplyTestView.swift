@preconcurrency import AgentBarCore
import AppKit
import SwiftUI

@MainActor
final class ReplyTestWindow: NSObject, NSWindowDelegate {
    static let shared = ReplyTestWindow()
    private var window: NSWindow?
    private weak var model: AppViewModel?

    func show(_ viewModel: AppViewModel) {
        if window == nil {
            model = viewModel
            let hosting = NSHostingController(rootView: ReplyTestView(model: viewModel))
            hosting.sizingOptions = []
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 570),
                                 styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: true)
            panel.title = "Agent Bar · 特效测试"
            panel.titlebarAppearsTransparent = true
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.isReleasedWhenClosed = false
            panel.isRestorable = false
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.contentViewController = hosting
            panel.delegate = self
            panel.center()
            window = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model?.stopReplyTest()
        window = nil
    }
}

private extension ReplyEffectTest.Scenario {
    var title: String {
        switch self {
        case .thinking: return "思考呼吸"
        case .mainCard: return "主卡完成"
        case .rightRow: return "原地高亮"
        case .promote: return "切到主卡"
        case .all: return "全部完成"
        }
    }

    var symbol: String {
        switch self {
        case .thinking: return "waveform"
        case .mainCard: return "checkmark.circle.fill"
        case .rightRow: return "list.bullet.rectangle"
        case .promote: return "arrow.up.left.square"
        case .all: return "square.grid.3x2.fill"
        }
    }

    var tint: Color {
        switch self {
        case .thinking: return Color(red: 0.37, green: 0.75, blue: 1)
        case .mainCard: return .mint
        case .rightRow: return .orange
        case .promote: return .cyan
        case .all: return Color(red: 0.76, green: 0.69, blue: 1)
        }
    }

    func detail(row: Int) -> String {
        switch self {
        case .thinking: return "主卡和第 \(row) 行 · 8 秒"
        case .mainCard: return "左侧显示回复摘要"
        case .rightRow: return "保留待确认，点亮第 \(row) 行"
        case .promote: return "第 \(row) 行生成后移至左侧"
        case .all: return "6 个会话同时提醒"
        }
    }
}

private struct ReplyTestView: View {
    @ObservedObject var model: AppViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedRow = 1
    @State private var hovered: ReplyEffectTest.Scenario?
    private var playing: ReplyEffectTest? { model.state?.replyTest }
    private var connected: Bool { model.state?.displayConnected == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 8) {
                Text("会话特效").font(.system(size: 23, weight: .semibold))
                Spacer()
                Circle()
                    .fill(model.isSleeping ? Color.secondary : connected ? .mint : .orange)
                    .frame(width: 8, height: 8)
                Text(model.isSleeping ? "副屏已休眠" : connected ? "副屏已连接" : "仅本机预览")
                    .font(.callout).foregroundStyle(.secondary)
            }
            VStack(spacing: 9) {
                Color.black
                    .aspectRatio(1920.0 / 462.0, contentMode: .fit)
                    .overlay {
                        if let preview = model.previewImage {
                            Image(nsImage: preview).resizable().interpolation(.high).scaledToFit()
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        if model.isSleeping {
                            Button("唤醒副屏") { model.toggleSleep() }.controlSize(.large)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.12)))
                playbackStatus
            }
            Divider()
            HStack {
                Text("选择场景").font(.headline)
                Spacer()
                Text("右侧目标行").foregroundStyle(.secondary)
                Picker("右侧目标行", selection: $selectedRow) {
                    ForEach(1...5, id: \.self) { row in Text("\(row)").tag(row) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)
                .help("用于思考呼吸、原地高亮和切到主卡，按从上到下的顺序选择")
            }
            HStack(spacing: 12) {
                ForEach(ReplyEffectTest.Scenario.allCases, id: \.self) { scenario in
                    trigger(scenario)
                }
            }
            .disabled(model.isSleeping)
            Spacer(minLength: 0)
            HStack {
                Text("使用模拟会话，播放结束后自动恢复。")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("停止测试") { model.stopReplyTest() }
                    .disabled(playing == nil)
                Button("关闭") { NSApp.keyWindow?.performClose(nil) }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 19)
        .frame(width: 940, height: 570)
        .preferredColorScheme(.dark)
    }

    private var playbackStatus: some View {
        HStack(spacing: 8) {
            if let test = playing {
                Image(systemName: "waveform").foregroundStyle(test.scenario.tint)
                Text(test.scenario.title).fontWeight(.semibold)
                if test.scenario == .thinking || test.scenario == .promote || test.scenario == .rightRow {
                    Text("右侧第 \(test.row) 行").foregroundStyle(.secondary)
                }
                Spacer()
                TimelineView(.periodic(from: .now, by: 0.1)) { timeline in
                    let now = timeline.date.timeIntervalSince1970
                    let end = now < test.replyAt ? test.replyAt : test.endsAt
                    let label = test.scenario == .thinking ? "思考中" : now < test.replyAt ? "生成中" : "剩余"
                    Text(label + String(format: "  %.1f 秒", max(0, end - now)))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            } else {
                Text(model.isSleeping ? "唤醒后即可测试" : connected ? "当前副屏画面" : "当前预览画面")
                Spacer()
                Text(reduceMotion ? "已减少动态效果 · 静态显示" : "思考每 4 秒呼吸一次 · 完成提醒 5 秒")
            }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(.secondary)
        .frame(height: 18)
    }

    private func trigger(_ scenario: ReplyEffectTest.Scenario) -> some View {
        let active = playing?.scenario == scenario
        let highlighted = hovered == scenario
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button {
            model.startReplyTest(scenario, row: selectedRow)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: scenario.symbol)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(scenario.tint)
                    Spacer()
                    Image(systemName: active ? "arrow.clockwise" : "play.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(active || highlighted ? scenario.tint : Color.secondary)
                }
                .frame(height: 24)
                .padding(.bottom, 7)
                Text(scenario.title).font(.system(size: 15, weight: .semibold))
                Text(scenario.detail(row: selectedRow))
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.9)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(active ? scenario.tint.opacity(0.13) : Color.white.opacity(highlighted ? 0.1 : 0.05), in: shape)
            .overlay(shape.stroke(active ? scenario.tint : Color.white.opacity(highlighted ? 0.25 : 0.09)))
            .contentShape(shape)
        }
        .buttonStyle(ApplePressButtonStyle(reduceMotion: reduceMotion))
        .accessibilityLabel(scenario.title)
        .accessibilityHint(scenario.detail(row: selectedRow))
        .onHover { inside in hovered = inside ? scenario : nil }
    }
}
