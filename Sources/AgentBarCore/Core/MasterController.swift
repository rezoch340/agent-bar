import CoreGraphics
import Darwin
import Foundation

/// Central supervisor orchestrating pluggable AgentProvider components, Registry, Renderer,
/// DisplayDriver, dirty-checked updates, and automatic idle screen sleep/wake.
public final class MasterController {
    public var config: AppConfig
    public let driver: DisplayDriver
    public let renderer: BarRenderer
    public let registry = AgentRegistry()

    /// Invoked whenever a new frame or sleep-state transition occurs (used by SwiftUI UI).
    public var onFrameUpdate: ((BarState, CGImage, Bool) -> Void)?

    private let providersLock = NSLock()
    private var providers: [AgentProvider] = []
    private var providerLastPoll: [String: TimeInterval] = [:]
    private var providerOnline: [String: Bool] = [:]
    private let sysCollector = SystemStatsCollector()
    private var sysStats = SystemStats()
    private var lastSysPoll: TimeInterval = 0
    private var lastStatsUpdate: TimeInterval = 0

    private let stateLock = NSRecursiveLock()
    private var latestImage: CGImage?
    private var lastPushedSig: FrameKey?
    private var focusedAgentID: String?
    private let launchedAt = Date().timeIntervalSince1970
    private let reduceMotion: Bool
    private var replyWindows: [String: (event: TimeInterval, start: TimeInterval)] = [:]
    private var replyPlayback: ReplyTestPlayback?
    private var remainingReplays = 0
    private var streamsCachedFrames: Bool {
        config.display.fps == 30 && (driver as? JungleLeopardDriver)?.supportsCachedStreaming == true
    }
    private var nextSendInterval: TimeInterval {
        if streamsCachedFrames { return 1.0 / config.display.fps }
        return remainingReplays > 0 ? 0.1 : 1.5
    }
    private var lastSendSlot: TimeInterval = 0

    private func recordSend(startedAt: TimeInterval) {
        guard streamsCachedFrames else {
            lastSendSlot = ProcessInfo.processInfo.systemUptime
            return
        }
        // Keep the 30 Hz clock anchored despite timer jitter. After a stall, start
        // a fresh slot instead of trying to catch up with back-to-back packets.
        let period = 1.0 / config.display.fps
        let scheduled = lastSendSlot + period
        let delay = startedAt - scheduled
        lastSendSlot = delay >= 0 && delay < period / 2 ? scheduled : startedAt
    }

    private var lastReconnectTry: TimeInterval = 0

    // Auto-sleep & manual sleep tracking
    private var lastActiveMonotonic: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var manualSleep = false
    public private(set) var isSleeping: Bool = false

    private var running = false
    private var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }
    private let wakeSem = DispatchSemaphore(value: 0)
    private let runQueue = DispatchQueue(label: "agent-bar.render", qos: .userInitiated)
    private let pollQueue = DispatchQueue(label: "agent-bar.poller", qos: .utility)

    private func wakeRenderLoop() {
        wakeSem.signal()
    }

    public init(config: AppConfig, driver: DisplayDriver, renderer: BarRenderer, providers: [AgentProvider] = [],
                reduceMotion: Bool = false) {
        self.config = config
        self.reduceMotion = reduceMotion
        self.driver = driver
        self.renderer = renderer
        for p in providers {
            registerProvider(p)
        }
    }

    public func registerProvider(_ provider: AgentProvider) {
        providersLock.lock()
        providers.append(provider)
        providerLastPoll[provider.name] = 0
        providerOnline[provider.name] = true
        providersLock.unlock()
    }

    public func replaceProviders(_ newProviders: [AgentProvider]) {
        providersLock.lock()
        let oldNames = Set(providers.map(\.name))
        let newNames = Set(newProviders.map(\.name))
        providers = newProviders
        providerLastPoll = [:]
        providerOnline = [:]
        for p in newProviders {
            providerLastPoll[p.name] = 0
            providerOnline[p.name] = true
        }
        providersLock.unlock()

        for removed in oldNames.subtracting(newNames) {
            registry.replaceProviderAgents(removed, nodes: [])
        }
        stateLock.lock()
        lastPushedSig = nil
        stateLock.unlock()
        pollOnce(force: true)
        wakeRenderLoop()
    }

    @discardableResult
    public func setBrightness(_ level: Int) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        let clamped = max(0, min(100, level))
        config.display.brightness = clamped
        if isSleeping && clamped > 0 {
            manualSleep = false
            isSleeping = false
            lastActiveMonotonic = ProcessInfo.processInfo.systemUptime
        }
        let success = driver.setBrightness(clamped)
        lastPushedSig = nil
        wakeRenderLoop()
        return success
    }

    public func setTheme(_ theme: String) {
        stateLock.lock()
        replyPlayback = nil
        config.ui.theme = theme
        lastSysPoll = 0
        lastStatsUpdate = 0
        lastPushedSig = nil
        stateLock.unlock()
        wakeRenderLoop()
    }

    public func setColorCalibration(_ calibration: ColorCalibration) {
        stateLock.lock()
        config.display.calibration = calibration
        driver.setColorCalibration(calibration)
        lastPushedSig = nil
        stateLock.unlock()
        wakeRenderLoop()
    }

    public func setFPS(_ fps: Double) {
        stateLock.lock()
        config.display.fps = max(1.0, min(30.0, fps))
        stateLock.unlock()
        wakeRenderLoop()
    }

    public func setShowSeconds(_ show: Bool) {
        stateLock.lock()
        config.ui.showSeconds = show
        lastPushedSig = nil
        stateLock.unlock()
        wakeRenderLoop()
    }

    public func setIdleSleepMinutes(_ minutes: Double) {
        stateLock.lock()
        config.display.idleSleepMinutes = max(0, minutes)
        lastActiveMonotonic = ProcessInfo.processInfo.systemUptime
        if minutes == 0 && isSleeping && !manualSleep {
            wakeDisplayLocked()
        }
        stateLock.unlock()
    }

    public func sleepNow() {
        stateLock.lock()
        replyPlayback = nil
        manualSleep = true
        enterSleepLocked()
        let st = buildState()
        let black = renderer.renderBlackFrame()
        stateLock.unlock()
        onFrameUpdate?(st, black, true)
    }

    public func wakeNow() {
        stateLock.lock()
        manualSleep = false
        lastActiveMonotonic = ProcessInfo.processInfo.systemUptime
        wakeDisplayLocked()
        stateLock.unlock()
        _ = tick(skipPoll: true, forcePush: true)
    }

    public func pollOnce(force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        providersLock.lock()
        let snapshotProviders = providers
        providersLock.unlock()

        for p in snapshotProviders {
            providersLock.lock()
            let last = providerLastPoll[p.name] ?? 0
            providersLock.unlock()
            if !force && (now - last) < p.pollInterval { continue }

            providersLock.lock()
            providerLastPoll[p.name] = now
            providersLock.unlock()

            let nodes = p.poll()
            registry.replaceProviderAgents(p.name, nodes: nodes)

            providersLock.lock()
            providerOnline[p.name] = true
            providersLock.unlock()
        }

        stateLock.lock()
        let interval: TimeInterval = config.ui.theme == BarThemes.milestones.name ? 10 : 2.5
        let collectStats = config.ui.showSystemStats && (force || (now - lastSysPoll) >= interval)
        if collectStats {
            lastSysPoll = now
        }
        stateLock.unlock()
        if collectStats {
            let collected = sysCollector.collect()
            stateLock.lock()
            if config.ui.theme != BarThemes.milestones.name || lastStatsUpdate == 0 || now - lastStatsUpdate >= 30 ||
                abs(collected.cpuPercent - sysStats.cpuPercent) >= 5 ||
                abs(collected.memPercent - sysStats.memPercent) >= 5 {
                sysStats = collected
                lastStatsUpdate = now
            }
            stateLock.unlock()
        }
    }

    public func startReplyTest(_ scenario: ReplyEffectTest.Scenario, row: Int = 1) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !manualSleep else { return }
        replyPlayback = ReplyTestPlayback(scenario, row: row, now: Date().timeIntervalSince1970)
        lastPushedSig = nil
        wakeRenderLoop()
    }

    public func stopReplyTest() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard replyPlayback != nil else { return }
        replyPlayback = nil
        lastPushedSig = nil
        wakeRenderLoop()
    }

    /// Polling can lag behind a final message. Start the five seconds on first sight,
    /// but never replay historical turns when a session is reloaded or brought back.
    private func highlightReplies(_ agents: inout [AgentNode], now: TimeInterval) {
        let duration = MilestoneRenderer.replyDuration
        replyWindows = replyWindows.filter { now - $0.value.event < 2 * duration }
        for index in agents.indices {
            let agent = agents[index]
            guard agent.phase == .idle, agent.parentId == nil, let event = agent.finalReplyAt,
                  event >= launchedAt, event <= now else { continue }
            if replyWindows[agent.id]?.event != event {
                guard now - event < duration else { continue }
                replyWindows[agent.id] = (event, now)
            }
            guard let window = replyWindows[agent.id] else { continue }
            let elapsed = now - window.start
            guard elapsed >= 0, elapsed < duration, !manualSleep else { continue }
            agents[index].replyFrame = reduceMotion ? 0 : Int(elapsed / duration * Double(MilestoneRenderer.replyFrames))
        }
    }

    public func buildState(now: TimeInterval = Date().timeIntervalSince1970) -> BarState {
        stateLock.lock()
        defer { stateLock.unlock() }
        if let playback = replyPlayback, now >= playback.test.endsAt { replyPlayback = nil }
        let theme = replyPlayback == nil ? config.ui.theme : BarThemes.milestones.name
        let idleMaxAge: TimeInterval? = config.ui.idleMaxAgeHours > 0 ? config.ui.idleMaxAgeHours * 3600.0 : nil
        let dashboard = theme == BarThemes.milestones.name
        let snap = replyPlayback?.snapshot(now: now) ?? registry.snapshot(
            maxCards: dashboard ? Int.max : config.ui.maxCards,
            includeIdle: config.ui.showIdleAgents,
            idleMaxAgeSec: idleMaxAge,
            now: now
        )
        providersLock.lock()
        let online = providerOnline.filter { $0.value }.map(\.key).sorted()
        providersLock.unlock()
        var visible = snap.agents
        if dashboard {
            // Choose the newest conversations globally before deciding which one to enlarge.
            func lastActivity(_ agent: AgentNode) -> TimeInterval {
                agent.children.reduce(agent.updatedAt) { max($0, $1.updatedAt) }
            }
            visible.sort { first, second in
                let firstActivity = lastActivity(first)
                let secondActivity = lastActivity(second)
                if firstActivity != secondActivity { return firstActivity > secondActivity }
                return first.id < second.id
            }
            visible = Array(visible.prefix(MilestoneRenderer.capacity))
        }
        if dashboard || theme == "focus" {
            // A child asking for input must not be hidden behind its working parent.
            visible = visible.map { parent in
                guard var child = parent.children.first, child.phase.sortRank < parent.phase.sortRank,
                      child.phase == .waitingInput || child.phase == .error || parent.phase == .idle else {
                    return parent
                }
                if child.project.isEmpty { child.project = parent.project }
                child.usage24h = parent.usage24h ?? child.usage24h
                return child
            }
            // Generating and tool use alternate frequently in a single turn.
            // Keep the main card in place until another task requires attention.
            if dashboard {
                // Keep the five remaining rows in recency order, even when a request moves up.
                highlightReplies(&visible, now: now)
                if !reduceMotion && !manualSleep && visible.contains(where: { $0.phase == .generating }) {
                    // 所有生成中的会话同步变化，避免每个会话单独触发整屏重绘。
                    let elapsed = now - (replyPlayback?.test.startedAt ?? launchedAt)
                    let frame = MilestoneRenderer.thinkingFrame(elapsed: elapsed)
                    for index in visible.indices where visible[index].phase == .generating {
                        visible[index].thinkingFrame = frame
                    }
                }
                let primary = visible.firstIndex { $0.phase == .waitingInput }
                    ?? visible.firstIndex { $0.phase == .error }
                    ?? visible.firstIndex { $0.replyFrame != nil }
                    ?? visible.firstIndex { $0.phase.isActive }
                if let primary, primary != 0 {
                    let selected = visible.remove(at: primary)
                    visible.insert(selected, at: 0)
                }
            } else if let first = visible.first, let index = visible.firstIndex(where: { $0.id == focusedAgentID }),
               index != 0, visible[index].priority >= first.priority {
                let phase = visible[index].phase
                let working: Set<AgentPhase> = [.tools, .generating]
                if (working.contains(first.phase) && working.contains(phase)) ||
                    (phase == first.phase && phase != .idle) {
                    let pinned = visible.remove(at: index)
                    visible.insert(pinned, at: 0)
                }
            }
            if replyPlayback == nil { focusedAgentID = visible.first?.id }
        } else {
            focusedAgentID = nil
        }
        var counts = snap.counts
        counts.displayed = visible.count
        var state = BarState(
            agents: visible,
            system: sysStats,
            counts: counts,
            providersOnline: online,
            displayConnected: driver.isConnected,
            displayModel: driver.info.model,
            brightness: isSleeping ? 0 : config.display.brightness,
            theme: theme,
            timezone: config.ui.timezone,
            showSeconds: !dashboard && config.ui.showSeconds,
            timestamp: now
        )
        state.replyTest = replyPlayback?.test
        return state
    }

    /// Compare values that can change rendered pixels. Avoid timestamp churn from provider polls.
    private struct FrameKey: Equatable {
        struct Card: Equatable {
            let id: String
            let provider: String
            let phase: AgentPhase
            let title: String
            let focus: String
            let tool: String
            let model: String
            let project: String
            let tokens: Int
            let progress: Double?
            let steps: [AgentStep]
            let children: Int
            let activeChildren: Int
            let replyFrame: Int?
            let thinkingFrame: Int?
            let running: Bool
            let minutes: Int
        }

        let clock: Int
        let timezone: String
        let showSeconds: Bool
        let theme: String
        let displayConnected: Bool
        let counts: BarCounts
        let system: SystemStats
        let usage: [TokenUsage24h?]
        let cards: [Card]

        init(_ state: BarState) {
            let dashboard = state.theme == BarThemes.milestones.name
            clock = Int(state.timestamp / (state.showSeconds ? 1 : 60))
            timezone = state.timezone
            showSeconds = state.showSeconds
            theme = state.theme
            displayConnected = state.displayConnected
            // The dashboard draws its totals directly from visible cards.
            counts = dashboard ? BarCounts() : state.counts
            usage = dashboard ? state.agents.map(\.usage24h) : []
            system = dashboard ? SystemStats(cpuPercent: state.system.cpuPercent.rounded(),
                                            memUsedGB: state.system.memUsedGB.rounded(),
                                            memTotalGB: state.system.memTotalGB) : state.system
            cards = state.agents.enumerated().map { index, agent in
                let start = agent.phase.isActive ? agent.startedAt : nil
                let age = state.timestamp - (start ?? agent.updatedAt)
                // 主卡的执行和生成共用静态样式，呼吸效果单独参与缓存判断。
                let phase: AgentPhase = dashboard && index == 0 && agent.phase == .tools ? .generating : agent.phase
                let focus = dashboard ? MilestoneRenderer.message(agent) : agent.focus
                return Card(id: agent.id, provider: agent.provider, phase: phase, title: agent.title,
                            focus: focus, tool: dashboard ? "" : agent.currentTool, model: agent.model, project: agent.project,
                            tokens: dashboard ? 0 : agent.tokensIn + agent.tokensOut, progress: agent.progress,
                            steps: agent.steps, children: agent.children.count,
                            activeChildren: agent.children.filter { $0.phase.isActive }.count,
                            replyFrame: agent.replyFrame, thinkingFrame: agent.thinkingFrame,
                            running: start != nil, minutes: max(0, Int(age / 60)))
            }
        }
    }

    private func enterSleepLocked() {
        guard !isSleeping else { return }
        isSleeping = true
        remainingReplays = 0
        if driver.isConnected {
            driver.pushFrame(renderer.renderBlackFrame())
            driver.setBrightness(0)
        }
    }

    private func wakeDisplayLocked() {
        guard isSleeping else { return }
        isSleeping = false
        lastPushedSig = nil
        if driver.isConnected {
            driver.setBrightness(config.display.brightness)
        }
    }

    private func sendUpdate(_ image: CGImage, startedAt: TimeInterval) -> Bool {
        if let panel = driver as? JungleLeopardDriver, config.display.fps <= 15 {
            return panel.pushFrame(image, updateStartedAt: startedAt)
        }
        return driver.pushFrame(image)
    }

    @discardableResult
    public func tick(forcePoll: Bool = false, skipPoll: Bool = false, forcePush: Bool = false) -> (BarState, CGImage) {
        if !skipPoll { pollOnce(force: forcePoll) }

        let nowM = ProcessInfo.processInfo.systemUptime
        let connected = driver.isConnected
        stateLock.lock()
        let reconnect = !connected && nowM - lastReconnectTry >= 3
        if reconnect { lastReconnectTry = nowM }
        stateLock.unlock()
        let reconnected = reconnect && driver.connect()

        stateLock.lock()
        defer { stateLock.unlock() }
        if reconnected {
            lastPushedSig = nil
            if isSleeping {
                driver.pushFrame(renderer.renderBlackFrame())
                driver.setBrightness(0)
            }
        }

        var state = buildState()
        if !manualSleep && (state.replyTest != nil || state.counts.active > 0 || state.agents.contains { $0.replyFrame != nil }) {
            lastActiveMonotonic = nowM
            if isSleeping {
                wakeDisplayLocked()
                state = buildState()
            }
        }
        let idleLimit = config.display.idleSleepMinutes * 60
        if manualSleep || (idleLimit > 0 && nowM - lastActiveMonotonic >= idleLimit) {
            let wasSleeping = isSleeping
            enterSleepLocked()
            let black = renderer.renderBlackFrame()
            state.brightness = 0
            if !wasSleeping { onFrameUpdate?(state, black, true) }
            return (state, black)
        }

        let signature = FrameKey(state)
        if forcePush || latestImage == nil || signature != lastPushedSig {
            let startedAt = ProcessInfo.processInfo.systemUptime
            let image = renderer.render(state)
            remainingReplays = 0
            if !driver.isConnected || isSleeping {
                lastPushedSig = signature
            } else if sendUpdate(image, startedAt: startedAt) {
                lastPushedSig = signature
                recordSend(startedAt: startedAt)
                if !streamsCachedFrames {
                    remainingReplays = driver is JungleLeopardDriver ? 2 : 0
                }
            } else {
                lastPushedSig = nil
            }
            latestImage = image
            onFrameUpdate?(state, image, false)
            return (state, image)
        }

        let elapsed = nowM - lastSendSlot
        if elapsed >= nextSendInterval, driver.isConnected, !isSleeping, let cached = latestImage {
            if driver.pushFrame(cached) {
                recordSend(startedAt: nowM)
                remainingReplays = max(0, remainingReplays - 1)
            } else {
                lastPushedSig = nil
                remainingReplays = 0
            }
        }
        return (state, latestImage ?? renderer.render(state))
    }

    /// Starts background polling and USB rendering threads without blocking the SwiftUI main thread.
    public func startInBackground() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !running else { return }
        running = true
        lastActiveMonotonic = ProcessInfo.processInfo.systemUptime

        runQueue.async { [weak self] in
            guard let self else { return }
            // These dispatch blocks live for the lifetime of the app. Drain Foundation
            // and graphics temporaries after each pass, before either queue waits.
            autoreleasepool { self.pollOnce(force: true) }

            self.pollQueue.async { [weak self] in
                while let self = self, self.isRunning {
                    autoreleasepool { self.pollOnce(force: false) }
                    self.wakeRenderLoop()
                    usleep(300_000)
                }
            }

            let process = ProcessInfo.processInfo
            var timebase = mach_timebase_info_data_t()
            mach_timebase_info(&timebase)
            let ticksPerSecond = 1_000_000_000.0 * Double(timebase.denom) / Double(timebase.numer)
            var streamActivity: NSObjectProtocol?
            defer {
                if let activity = streamActivity { process.endActivity(activity) }
            }
            while self.isRunning {
                self.stateLock.lock()
                let targetFPS = self.config.display.fps
                self.stateLock.unlock()
                let minFrameInterval = 1.0 / max(1.0, min(30.0, targetFPS))
                // Coalesce burst signals into a single immediate render wakeup
                while self.wakeSem.wait(timeout: .now()) == .success {}
                let t0 = ProcessInfo.processInfo.systemUptime
                autoreleasepool { _ = self.tick(skipPoll: true) }
                self.stateLock.lock()
                let streaming = !self.isSleeping && self.lastPushedSig != nil && self.streamsCachedFrames
                let deadline = self.lastSendSlot + self.nextSendInterval
                self.stateLock.unlock()
                if streaming {
                    // Keep the menu-bar process responsive while feeding the USB screen.
                    // Background usleep calls can otherwise be coalesced to about 100 ms.
                    if streamActivity == nil {
                        streamActivity = process.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                               reason: "Streaming the Agent Bar USB display")
                    }
                    let remaining = deadline - process.systemUptime
                    if remaining > 0 {
                        mach_wait_until(mach_absolute_time() + UInt64(remaining * ticksPerSecond))
                    }
                    continue
                }
                if let activity = streamActivity {
                    process.endActivity(activity)
                    streamActivity = nil
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - t0
                // Enforce target FPS pacing so fast slider drags stay silky without flooding USB
                if elapsed < minFrameInterval {
                    let paceSleep = minFrameInterval - elapsed
                    if paceSleep > 0.002 {
                        usleep(useconds_t(paceSleep * 1_000_000))
                    }
                }
                self.stateLock.lock()
                let untilSend = self.lastSendSlot + self.nextSendInterval - ProcessInfo.processInfo.systemUptime
                let scheduled = !self.isSleeping && self.lastPushedSig != nil && self.driver.isConnected
                self.stateLock.unlock()
                let wait = scheduled ? max(0, min(0.25, untilSend)) : 0.25
                _ = self.wakeSem.wait(timeout: .now() + wait)
            }
            self.driver.close()
        }
    }

    public func stop() {
        stateLock.lock()
        running = false
        stateLock.unlock()
        wakeRenderLoop()
    }
}
