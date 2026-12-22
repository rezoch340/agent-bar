import Foundation

/// One short playback. Only the displayed snapshot changes, never the active providers.
public struct ReplyEffectTest: Codable, Equatable {
    public enum Scenario: String, Codable, CaseIterable {
        case thinking, mainCard, rightRow, promote, all
    }

    public let scenario: Scenario
    public let row: Int
    public let startedAt: TimeInterval
    public var replyAt: TimeInterval { startedAt + (scenario == .promote ? 1.5 : 0) }
    public var endsAt: TimeInterval {
        scenario == .thinking ? startedAt + 2 * MilestoneRenderer.thinkingPeriod : replyAt + MilestoneRenderer.replyDuration
    }
}

struct ReplyTestPlayback {
    typealias Snapshot = (agents: [AgentNode], counts: BarCounts)
    let test: ReplyEffectTest
    private let before: Snapshot
    private let after: Snapshot

    init(_ scenario: ReplyEffectTest.Scenario, row: Int, now: TimeInterval) {
        let selected = min(5, max(1, row))
        let info = ReplyEffectTest(scenario: scenario, row: selected, startedAt: now)
        test = info
        let samples = [
            ("codex", "Codex Micro", "Agent Bar", "检查设备状态和偏好设置", "设备已连接，偏好设置已同步到副屏。"),
            ("antigravity", "Gemini 4 Neon", "design", "导出界面方案", "已导出两套配色方案。"),
            ("claude_code", "Claude Opus", "api-edge", "更新接口文档", "接口文档已更新，示例已校验。"),
            ("codex", "GPT-5 Codex", "gallery", "核对图片索引", "图片索引已核对，未发现差异。"),
            ("grok", "Grok 4", "build-tools", "检查服务状态", "所有服务均已通过健康检查。"),
            ("claude_code", "Sonnet 4", "docs-rag", "重建文档索引", "文档索引已更新，搜索可用。")
        ]
        let registry = AgentRegistry()
        var nodes = samples.enumerated().map { index, sample in
            AgentNode(id: "reply-test-\(index)", provider: sample.0, title: sample.3,
                      focus: sample.4, model: sample.1, project: sample.2,
                      startedAt: now - 600, updatedAt: now - Double(index * 75))
        }
        let target = scenario == .mainCard ? 0 : selected
        if scenario == .rightRow {
            nodes[0].phase = .waitingInput
            nodes[0].focus = "要将这套配色应用到副屏吗？"
        } else if scenario == .promote {
            nodes[0].phase = .tools
            nodes[0].focus = "正在检查设备连接"
        }
        for index in nodes.indices {
            var pending = nodes[index]
            if scenario == .thinking {
                if index == 0 || index == selected {
                    pending.phase = .generating
                    pending.focus = "正在思考…"
                }
            } else if scenario == .all || index == target {
                pending.phase = .generating
                pending.focus = "正在生成回复…"
                nodes[index].finalReplyAt = info.replyAt
            }
            registry.upsert(pending)
        }
        before = registry.snapshot(maxCards: samples.count, now: now)
        if scenario == .thinking {
            after = before
            return
        }
        for node in nodes { registry.upsert(node) }
        after = registry.snapshot(maxCards: samples.count, now: info.replyAt)
    }

    func snapshot(now: TimeInterval) -> Snapshot {
        now < test.replyAt ? before : after
    }
}
