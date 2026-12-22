import Foundation

/// 内置演示会话，展示四种常见任务状态。
public final class DemoProvider: AgentProvider {
    public let name = "demo"
    public let pollInterval: TimeInterval = 2.0

    public init() {}

    public func poll() -> [AgentNode] {
        let now = Date().timeIntervalSince1970
        return [
            AgentNode(
                id: "claude_code:demo-wait",
                provider: "claude_code",
                title: "notes-api 笔记服务重构",
                phase: .waitingInput,
                focus: "等待你确认笔记数据库迁移脚本",
                currentTool: "AskUserQuestion",
                model: "Claude Opus",
                project: "notes-api",
                steps: [
                    AgentStep(title: "分析笔记表索引", status: "done"),
                    AgentStep(title: "生成迁移 SQL", status: "done"),
                    AgentStep(title: "等待人工审批", status: "in_progress"),
                    AgentStep(title: "执行集成测试", status: "pending")
                ],
                startedAt: now - 420,
                updatedAt: now - 12,
                tokensIn: 48_200,
                tokensOut: 6_400
            ),
            AgentNode(
                id: "antigravity:demo-gen",
                provider: "antigravity",
                title: "Agent Bar 原生 Swift 重写",
                phase: .generating,
                focus: "CoreGraphics 1920x462 渲染器与状态机联调",
                model: "Gemini 4 Neon",
                project: "agent-bar",
                steps: [
                    AgentStep(title: "统一会话状态", status: "done"),
                    AgentStep(title: "实现 Darwin 串口与硬编 JPEG", status: "done"),
                    AgentStep(title: "CoreGraphics 4 槽位渲染", status: "in_progress"),
                    AgentStep(title: "Release 编译实机推送", status: "pending")
                ],
                startedAt: now - 780,
                updatedAt: now - 2,
                tokensIn: 92_400,
                tokensOut: 18_500
            ),
            AgentNode(
                id: "antigravity:demo-sub",
                provider: "antigravity",
                title: "协议单测子 Agent",
                phase: .tools,
                focus: "执行 swift test",
                currentTool: "run_command",
                parentId: "antigravity:demo-gen",
                startedAt: now - 80,
                updatedAt: now - 3
            ),
            AgentNode(
                id: "codex:demo-tools",
                provider: "codex",
                title: "gallery 图片索引核查",
                phase: .tools,
                focus: "正在执行工具: exec_command",
                currentTool: "exec_command",
                model: "GPT-5 Codex",
                project: "gallery",
                progress: 0.72,
                startedAt: now - 240,
                updatedAt: now - 4,
                tokensIn: 131_443,
                tokensOut: 2_849
            ),
            AgentNode(
                id: "grok:demo-idle",
                provider: "grok",
                title: "build-tools 边缘构建",
                phase: .idle,
                focus: "已部署 v2.4.1，等待下一次触发",
                model: "Grok 4",
                project: "build-tools",
                startedAt: now - 900,
                updatedAt: now - 320
            )
        ]
    }
}
