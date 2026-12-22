import Foundation

/// Exact Codex rollout state machine ported from zoefix/agent-speed (CodexParser.swift / CodexLine.swift).
/// Tracks generating vs tools vs waitingInput vs idle across multi-turn sessions so active tool calls
/// are NEVER misreported as done/idle.
public final class CodexProvider: AgentProvider {
    public let name = "codex"
    public let pollInterval: TimeInterval = 2.0

    private let sessionsDir: URL
    private let maxSessions: Int
    private let staleActiveSec: TimeInterval = 600.0

    private struct CacheEntry {
        var mtime: TimeInterval
        var size: UInt64
        // A nil entry is a dormant child. Its unchanged transcript needs no more reads.
        var node: AgentNode?
    }
    private var cache: [String: CacheEntry] = [:]
    private let usageLedger = TokenUsageLedger(.codex)

    public init(sessionsDir: String? = nil, maxSessions: Int = 6) {
        let dir = sessionsDir.map { ($0 as NSString).expandingTildeInPath }
            ?? (NSHomeDirectory() + "/.codex/sessions")
        self.sessionsDir = URL(fileURLWithPath: dir)
        self.maxSessions = maxSessions
    }

    public func poll() -> [AgentNode] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sessionsDir.path) else { return [] }

        var files: [(mtime: TimeInterval, size: UInt64, url: URL)] = []
        if let enumerator = fm.enumerator(
            at: sessionsDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let url as URL in enumerator {
                guard url.pathExtension == "jsonl" else { continue }
                guard let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                      vals.isRegularFile == true,
                      let mdate = vals.contentModificationDate else { continue }
                files.append((mdate.timeIntervalSince1970, UInt64(vals.fileSize ?? 0), url))
            }
        }
        files.sort { $0.mtime > $1.mtime }

        let now = Date().timeIntervalSince1970
        var out: [AgentNode] = []
        var roots = Set<String>()
        var seen = Set<String>()
        for item in files {
            if roots.count >= maxSessions { break }
            guard let node = parseFile(item.url, mtime: item.mtime, size: item.size, now: now),
                  seen.insert(node.id).inserted else { continue }
            if node.parentId == nil { roots.insert(node.id) }
            out.append(node)
        }
        // Include child rollouts that are too old to have a live card but still in the last day.
        let logs = files.prefix { $0.mtime >= now - 86_400 }.map { item in
            TokenUsageLedger.Log(item.url, owner: "codex:" + item.url.deletingPathExtension().lastPathComponent,
                                 modified: item.mtime, size: item.size)
        }
        usageLedger.attach(to: &out, logs: logs, now: now)
        return out
    }

    private func parentID(_ payload: [String: Any]) -> String? {
        let source = payload["source"] as? [String: Any]
        let subagent = source?["subagent"] as? [String: Any]
        let spawn = subagent?["thread_spawn"] as? [String: Any]
        guard let parent = (payload["parent_thread_id"] ?? source?["parent_thread_id"] ?? spawn?["parent_thread_id"]) as? String,
              !parent.isEmpty else { return nil }
        return "codex:\(parent)"
    }

    public func parseJSONLContent(_ content: String, fallbackId: String, mtime: TimeInterval, now: TimeInterval = Date().timeIntervalSince1970) -> AgentNode {
        parseRollout(Data(content.utf8), fallbackId: fallbackId, mtime: mtime, now: now)
    }

    private static let headBytes = 256 * 1024
    private static let historyBytes = 8 * 1024 * 1024

    /// Long rollouts can have megabytes of images and tool results between the start
    /// of the current turn and the last event. Only carry identity across a read gap.
    private func parseRollout(_ data: Data, fallbackId: String, mtime: TimeInterval, now: TimeInterval) -> AgentNode {
        let window = Self.headBytes
        if data.count <= 2 * window {
            return parseEvents(data, fallbackId: fallbackId, mtime: mtime, now: now)
        }
        let header = parseEvents(data.prefix(window), fallbackId: fallbackId, mtime: mtime, now: now)
        let newline = Data([0x0A])
        let lower = max(0, data.count - Self.historyBytes)
        var cursor = lower == 0 ? 0 : (data.range(of: newline, in: lower..<data.count)?.upperBound ?? data.count)
        var recent = Data()
        let fullTail = data.count - window
        // Keep small control events from earlier in the turn without JSON-decoding
        // image data, tool output, or large context messages every poll.
        let markers = ["task_started", "task_complete", "turn_aborted", "turn_context", "update_plan", "agent_message"].map { Data($0.utf8) }
        while cursor < fullTail {
            let end = data.range(of: newline, in: cursor..<data.count)?.upperBound ?? data.count
            let prefix = cursor..<min(end, cursor + 512)
            if end - cursor <= 65_536 && markers.contains(where: { data.range(of: $0, in: prefix) != nil }) {
                recent.append(data[cursor..<end])
            }
            cursor = end
        }
        recent.append(data[cursor...])
        return parseEvents(recent, fallbackId: fallbackId, mtime: mtime, now: now, identity: header)
    }

    private func parseEvents(_ data: Data, fallbackId: String, mtime: TimeInterval, now: TimeInterval, identity: AgentNode? = nil) -> AgentNode {
        let content = String(decoding: data, as: UTF8.self)
        var sessionId = fallbackId
        var project = identity?.project ?? "Codex"
        var title = identity?.title ?? ""
        var focus = ""
        var question: String?
        var steps: [AgentStep] = []
        var latestUpdate = ""
        var model = identity?.model ?? "Codex"
        var currentTool = ""
        var parentThreadId = identity?.parentId
        var tokensIn = 0
        var tokensOut = 0
        var phase: AgentPhase = .idle
        var streaming = false
        var sawModernUsage = false
        var startedAt: TimeInterval?
        var finalReplyAt: TimeInterval?

        let isoWithFrac = ISO8601DateFormatter()
        isoWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]
        func eventTime(_ record: [String: Any]) -> TimeInterval? {
            guard let stamp = record["timestamp"] as? String else { return nil }
            return (isoWithFrac.date(from: stamp) ?? isoPlain.date(from: stamp))?.timeIntervalSince1970
        }

        for rawLine in content.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let data = rawLine.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            let envelope = (obj["type"] as? String) ?? ""
            let payload = (obj["payload"] as? [String: Any]) ?? [:]

            switch envelope {
            case "session_meta":
                // Subagents share session_id with their parent but have their own thread id.
                parentThreadId = parentID(payload)
                let thread = (payload["id"] as? String) ?? ""
                let session = (payload["session_id"] as? String) ?? ""
                if !thread.isEmpty { sessionId = thread }
                else if !session.isEmpty && parentThreadId != "codex:\(session)" { sessionId = session }
                if parentThreadId == "codex:\(sessionId)" { parentThreadId = nil }
                if let cwd = payload["cwd"] as? String, !cwd.isEmpty {
                    project = URL(fileURLWithPath: cwd).lastPathComponent
                }
                if let m = payload["model"] as? String, !m.isEmpty {
                    model = String(m.prefix(24))
                }

            case "turn_context":
                if let m = payload["model"] as? String, !m.isEmpty {
                    model = String(m.prefix(24))
                }
                if let cwd = payload["cwd"] as? String, !cwd.isEmpty {
                    project = URL(fileURLWithPath: cwd).lastPathComponent
                }

            case "token_usage_record":
                sawModernUsage = true
                if let usage = payload["usage"] as? [String: Any] {
                    tokensIn += (usage["input_tokens"] as? Int) ?? 0
                    tokensOut += (usage["output_tokens"] as? Int) ?? 0
                }
                // Model finished emitting a turn chunk (often a tool call); enter .tools until turnEnded or output
                if streaming {
                    streaming = false
                    phase = .tools
                }

            case "event_msg":
                let evType = (payload["type"] as? String) ?? ""
                switch evType {
                case "task_started", "user_message":
                    finalReplyAt = nil
                    if evType == "task_started" {
                        startedAt = eventTime(obj)
                        latestUpdate = ""
                        steps = []
                        focus = ""
                    }
                    if !streaming {
                        phase = .generating
                        currentTool = ""
                    }
                    if evType == "user_message", let msg = payload["message"] as? String {
                        let first = msg.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? ""
                        if !first.isEmpty && !isCodexBoilerplate(first) && title.isEmpty {
                            title = String(first.prefix(48))
                        }
                    }

                case "token_count":
                    if let info = payload["info"] as? [String: Any],
                       let total = info["total_token_usage"] as? [String: Any] {
                        tokensIn = (total["input_tokens"] as? Int) ?? tokensIn
                        tokensOut = (total["output_tokens"] as? Int) ?? tokensOut
                    }
                    if streaming {
                        streaming = false
                        phase = .tools
                    }

                case "agent_message":
                    if let msg = payload["message"] as? String {
                        let first = msg.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? ""
                        if !first.isEmpty {
                            focus = String(first.prefix(80))
                            latestUpdate = focus
                        }
                    }

                case "task_complete", "turn_aborted":
                    if evType == "turn_aborted" { finalReplyAt = nil }
                    phase = .idle
                    streaming = false
                    currentTool = ""
                    if let lastMsg = payload["last_agent_message"] as? String {
                        let first = lastMsg.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? ""
                        if !first.isEmpty {
                            focus = String(first.prefix(80))
                            if evType == "task_complete", finalReplyAt == nil {
                                finalReplyAt = eventTime(obj)
                            }
                        }
                    }

                default:
                    break
                }

            case "response_item":
                finalReplyAt = nil
                let itemType = (payload["type"] as? String) ?? ""
                if itemType.hasSuffix("_output") {
                    // Tool output returned to model -> model is generating next step
                    phase = .generating
                    currentTool = ""
                    if focus.hasPrefix("正在执行工具:") || focus == "等待你的输入确认" {
                        focus = "正在分析结果并生成回复…"
                    }
                } else if itemType.hasSuffix("_call") {
                    let toolName = (payload["name"] as? String) ?? itemType
                    currentTool = toolName
                    streaming = false
                    if toolName.split(separator: ".").last == "update_plan",
                       let plan = agentPlan(payload["arguments"] ?? payload["input"]) {
                        steps = plan
                    }
                    if toolName.contains("request_user_input") || toolName.contains("ask_user") || toolName == "send_user_message" {
                        phase = .waitingInput
                        question = firstAgentQuestion(payload["arguments"] ?? payload["input"])
                        focus = "等待你的输入确认"
                    } else {
                        phase = .tools
                        focus = "正在执行工具: \(toolName)"
                    }
                } else if itemType == "reasoning" {
                    streaming = true
                    phase = .generating
                    currentTool = ""
                } else if itemType == "message" {
                    let role = (payload["role"] as? String) ?? ""
                    if role == "user" || role == "developer" || role == "system" {
                        if !streaming { phase = .generating }
                        if role == "user" && title.isEmpty, let text = extractCodexMessageText(payload), !isCodexBoilerplate(text) {
                            title = String(text.prefix(48))
                        }
                    } else if role == "assistant" {
                        streaming = true
                        phase = .generating
                        currentTool = ""
                        if let text = extractCodexMessageText(payload), !text.isEmpty {
                            focus = String(text.prefix(80))
                            latestUpdate = focus
                            // The final answer may arrive a poll before task_complete.
                            if payload["phase"] as? String == "final_answer" {
                                finalReplyAt = eventTime(obj)
                                phase = .idle
                                streaming = false
                            }
                        }
                    }
                } else if itemType == "agent_message" {
                    if !streaming { phase = .generating }
                }

            default:
                _ = sawModernUsage
            }
        }

        // Stale safeguard (if terminal closed mid-turn)
        if phase.isActive && (now - mtime) > staleActiveSec {
            phase = .idle
            currentTool = ""
        }

        if !latestUpdate.isEmpty && (focus.hasPrefix("正在执行工具:") || focus == "正在分析结果并生成回复…") {
            focus = latestUpdate
        }
        let displayTitle: String
        if !title.isEmpty {
            displayTitle = title
        } else if project.lowercased() != "codex" {
            displayTitle = "Codex · \(project)"
        } else {
            displayTitle = "Codex Session"
        }
        return AgentNode(
            id: identity?.id ?? "codex:\(sessionId)",
            provider: name,
            title: displayTitle,
            phase: phase,
            focus: phase == .waitingInput ? (question ?? focus) : (focus.isEmpty ? "Codex (\(project))" : focus),
            currentTool: (phase == .tools || phase == .waitingInput) ? currentTool : "",
            model: model,
            project: project,
            steps: steps,
            parentId: parentThreadId,
            startedAt: startedAt,
            updatedAt: mtime,
            tokensIn: tokensIn,
            tokensOut: tokensOut,
            finalReplyAt: finalReplyAt
        )
    }

    private func isCodexBoilerplate(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        // Skip any XML wrapper / system / question-reply tags (e.g. <send_user_message_question_reply>, <INSTRUCTIONS>, <environment_context>)
        if trimmed.hasPrefix("<") && trimmed.contains(">") { return true }
        // Skip raw JSON payloads
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[{\"") { return true }
        let lower = trimmed.lowercased()
        return lower.hasPrefix("# agents.md")
            || lower.hasPrefix("# global codex")
    }

    private func extractCodexMessageText(_ payload: [String: Any]) -> String? {
        if let s = payload["text"] as? String {
            return s.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first
        }
        if let blocks = payload["content"] as? [[String: Any]] {
            for b in blocks {
                if let t = (b["text"] as? String) ?? (b["output_text"] as? String) ?? (b["input_text"] as? String) {
                    let clean = t.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? ""
                    if !clean.isEmpty { return clean }
                }
            }
        }
        return nil
    }

    private func parseFile(_ url: URL, mtime: TimeInterval, size: UInt64, now: TimeInterval) -> AgentNode? {
        let key = url.path
        if let entry = cache[key], entry.mtime == mtime, entry.size == size {
            guard var n = entry.node else { return nil }
            if n.phase.isActive && (now - mtime) > staleActiveSec {
                n.phase = .idle
                n.currentTool = ""
            }
            if n.parentId != nil && now - mtime > staleActiveSec { return nil }
            return n
        }

        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }

        // Hundreds of completed child logs may precede the next independent thread.
        // Check just the first record before paying to parse their tool history.
        if now - mtime > staleActiveSec {
            let prefix = fh.readData(ofLength: 65_536)
            let first = prefix.prefix(while: { $0 != 0x0A })
            if let record = try? JSONSerialization.jsonObject(with: first) as? [String: Any],
               record["type"] as? String == "session_meta",
               let payload = record["payload"] as? [String: Any], parentID(payload) != nil {
                cache[key] = CacheEntry(mtime: mtime, size: size, node: nil)
                return nil
            }
            try? fh.seek(toOffset: 0)
        }
        // Retain a bounded history for turn metadata, even on multi-hour sessions.
        var combined = Data()
        if size > UInt64(Self.headBytes + Self.historyBytes) {
            combined = fh.readData(ofLength: Self.headBytes)
            try? fh.seek(toOffset: size - UInt64(Self.historyBytes))
        }
        combined.append(fh.readDataToEndOfFile())
        let node = parseRollout(combined, fallbackId: url.deletingPathExtension().lastPathComponent, mtime: mtime, now: now)
        cache[key] = CacheEntry(mtime: mtime, size: size, node: node)
        return node
    }
}
