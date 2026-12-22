import Foundation

/// 各会话来源共用的生命周期状态。
public enum AgentPhase: String, Codable, Equatable {
    case waitingInput = "waiting_input"
    case error = "error"
    case generating = "generating"
    case tools = "tools"
    case idle = "idle"

    public var sortRank: Int {
        switch self {
        case .waitingInput: return 0
        case .error: return 1
        case .generating: return 2
        case .tools: return 3
        case .idle: return 4
        }
    }

    public var isActive: Bool {
        switch self {
        case .waitingInput, .error, .generating, .tools:
            return true
        case .idle:
            return false
        }
    }

    public var labelZH: String {
        switch self {
        case .waitingInput: return "等待确认"
        case .error: return "异常中断"
        case .generating: return "生成中"
        case .tools: return "调用工具"
        case .idle: return "待机"
        }
    }
}

public struct AgentStep: Codable, Equatable {
    public var title: String
    public var status: String // pending | in_progress | done | skipped | failed

    public init(title: String, status: String = "pending") {
        self.title = title
        self.status = status
    }
}

public struct AgentNode: Codable, Equatable {
    public var id: String
    public var provider: String
    public var title: String
    public var phase: AgentPhase
    public var focus: String
    public var currentTool: String
    public var model: String
    public var project: String
    public var steps: [AgentStep]
    public var progress: Double?
    public var parentId: String?
    public var children: [AgentNode]
    public var startedAt: TimeInterval?
    public var updatedAt: TimeInterval
    public var tokensIn: Int
    public var tokensOut: Int
    public var usage24h: TokenUsage24h?
    /// Timestamp of a real final answer in the transcript, independent of file modification time.
    public var finalReplyAt: TimeInterval?
    /// Set only on the visible dashboard copy. An idle session need not have completed a turn.
    public internal(set) var replyFrame: Int?
    /// 仪表盘上生成中的会话共享呼吸进度，静态画面保持为空。
    public internal(set) var thinkingFrame: Int?
    public var priority: Int
    public var expiresAt: TimeInterval?

    public init(
        id: String,
        provider: String,
        title: String,
        phase: AgentPhase = .idle,
        focus: String = "",
        currentTool: String = "",
        model: String = "",
        project: String = "",
        steps: [AgentStep] = [],
        progress: Double? = nil,
        parentId: String? = nil,
        children: [AgentNode] = [],
        startedAt: TimeInterval? = nil,
        updatedAt: TimeInterval = Date().timeIntervalSince1970,
        tokensIn: Int = 0,
        tokensOut: Int = 0,
        priority: Int = 0,
        expiresAt: TimeInterval? = nil,
        finalReplyAt: TimeInterval? = nil
    ) {
        self.id = id
        self.provider = provider
        self.title = title
        self.phase = phase
        self.focus = focus
        self.currentTool = currentTool
        self.model = model
        self.project = project
        self.steps = steps
        self.progress = progress
        self.parentId = parentId
        self.children = children
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.tokensIn = tokensIn
        self.tokensOut = tokensOut
        self.priority = priority
        self.expiresAt = expiresAt
        self.finalReplyAt = finalReplyAt
    }

    public func effectiveProgress() -> Double? {
        if let p = progress {
            return max(0.0, min(1.0, p))
        }
        guard !steps.isEmpty else { return nil }
        let done = steps.filter { $0.status == "done" || $0.status == "skipped" }.count
        let inProg = steps.filter { $0.status == "in_progress" }.count
        return max(0.0, min(1.0, (Double(done) + 0.35 * Double(inProg)) / Double(steps.count)))
    }

    public func stepSummary() -> (done: Int, total: Int, current: String)? {
        guard !steps.isEmpty else { return nil }
        let total = steps.count
        let done = steps.filter { $0.status == "done" || $0.status == "skipped" }.count
        let current = steps.first(where: { $0.status == "in_progress" })?.title
            ?? (done == total ? steps.last?.title : steps.first(where: { $0.status == "pending" })?.title)
            ?? steps[0].title
        return (done, total, current)
    }
}

public struct SystemStats: Codable, Equatable {
    public var cpuPercent: Double
    public var memUsedGB: Double
    public var memTotalGB: Double
    public var memPercent: Double
    public var load1m: Double

    public init(
        cpuPercent: Double = 0,
        memUsedGB: Double = 0,
        memTotalGB: Double = 0,
        memPercent: Double = 0,
        load1m: Double = 0
    ) {
        self.cpuPercent = cpuPercent
        self.memUsedGB = memUsedGB
        self.memTotalGB = memTotalGB
        self.memPercent = memPercent
        self.load1m = load1m
    }
}

public struct BarCounts: Codable, Equatable {
    public var displayed: Int = 0
    public var active: Int = 0
    public var waitingInput: Int = 0
    public var generating: Int = 0
    public var tools: Int = 0
    public var error: Int = 0
    public var idle: Int = 0

    public init(
        displayed: Int = 0,
        active: Int = 0,
        waitingInput: Int = 0,
        generating: Int = 0,
        tools: Int = 0,
        error: Int = 0,
        idle: Int = 0
    ) {
        self.displayed = displayed
        self.active = active
        self.waitingInput = waitingInput
        self.generating = generating
        self.tools = tools
        self.error = error
        self.idle = idle
    }
}

public struct BarState: Codable, Equatable {
    public var agents: [AgentNode]
    public internal(set) var replyTest: ReplyEffectTest?
    public var system: SystemStats
    public var counts: BarCounts
    public var providersOnline: [String]
    public var displayConnected: Bool
    public var displayModel: String
    public var brightness: Int
    public var theme: String
    public var timezone: String
    public var showSeconds: Bool
    public var timestamp: TimeInterval

    public init(
        agents: [AgentNode],
        system: SystemStats,
        counts: BarCounts,
        providersOnline: [String],
        displayConnected: Bool,
        displayModel: String,
        brightness: Int,
        theme: String,
        timezone: String = "Asia/Shanghai",
        showSeconds: Bool = false,
        timestamp: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.agents = agents
        self.system = system
        self.counts = counts
        self.providersOnline = providersOnline
        self.displayConnected = displayConnected
        self.displayModel = displayModel
        self.brightness = brightness
        self.theme = theme
        self.timezone = timezone
        self.showSeconds = showSeconds
        self.timestamp = timestamp
    }
}
