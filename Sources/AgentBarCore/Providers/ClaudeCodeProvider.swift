import Foundation

/// Exact Claude Code / Claude Desktop transcript state machine ported from zoefix/agent-speed (ClaudeParser.swift).
public final class ClaudeCodeProvider: AgentProvider {
    public let name = "claude_code"
    public let pollInterval: TimeInterval = 2.0

    private let projectsDir: URL
    private let maxSessions: Int
    private let staleActiveSec: TimeInterval = 600.0

    private struct CacheEntry {
        var mtime: TimeInterval
        var size: UInt64
        var node: AgentNode
    }
    private var cache: [String: CacheEntry] = [:]
    private let usageLedger = TokenUsageLedger(.claude)

    public init(projectsDir: String? = nil, maxSessions: Int = 6) {
        let dir = projectsDir.map { ($0 as NSString).expandingTildeInPath }
            ?? (NSHomeDirectory() + "/.claude/projects")
        self.projectsDir = URL(fileURLWithPath: dir)
        self.maxSessions = maxSessions
    }

    public func poll() -> [AgentNode] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: projectsDir.path) else { return [] }

        var files: [(mtime: TimeInterval, size: UInt64, url: URL)] = []
        if let projDirs = try? fm.contentsOfDirectory(at: projectsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for pdir in projDirs {
                guard let items = try? fm.contentsOfDirectory(at: pdir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else { continue }
                for url in items where url.pathExtension == "jsonl" {
                    guard let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                          vals.isRegularFile == true,
                          let mdate = vals.contentModificationDate else { continue }
                    files.append((mdate.timeIntervalSince1970, UInt64(vals.fileSize ?? 0), url))
                }
            }
        }
        files.sort { $0.mtime > $1.mtime }

        let now = Date().timeIntervalSince1970
        var out: [AgentNode] = []
        var logs: [TokenUsageLedger.Log] = []
        for item in files.prefix(maxSessions) {
            if let node = parseFile(item.url, mtime: item.mtime, size: item.size, now: now) {
                out.append(node)
                logs.append(.init(item.url, owner: node.id, modified: item.mtime, size: item.size))
                let directory = item.url.deletingPathExtension().appendingPathComponent("subagents")
                if let children = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) {
                    for child in children where child.pathExtension == "jsonl" {
                        if let log = TokenUsageLedger.Log(child, owner: node.id) { logs.append(log) }
                    }
                }
            }
        }
        usageLedger.attach(to: &out, logs: logs, now: now)
        return out
    }

    public func parseJSONLContent(_ content: String, sessionId: String, project: String, mtime: TimeInterval, now: TimeInterval = Date().timeIntervalSince1970) -> AgentNode {
        var model = "Claude Code"
        var firstPrompt = ""
        var focus = ""
        var question: String?
        var steps: [AgentStep] = []
        var latestUpdate = ""
        var promptTimestamp: String?
        var replyTimestamp: String?
        var currentTool = ""
        var phase: AgentPhase = .idle
        var tokensIn = 0
        var tokensOut = 0
        var projName = project

        for rawLine in content.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let data = rawLine.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

            if let cwd = obj["cwd"] as? String, !cwd.isEmpty {
                projName = URL(fileURLWithPath: cwd).lastPathComponent
            }
            if let reqM = obj["requestedModel"] as? String, !reqM.isEmpty {
                model = String(reqM.prefix(24))
            }

            let lineType = (obj["type"] as? String) ?? ""
            let msg = obj["message"] as? [String: Any]
            let role = (msg?["role"] as? String) ?? lineType

            if let m = msg?["model"] as? String, !m.isEmpty {
                if m == "<synthetic>" {
                    if (obj["isApiErrorMessage"] as? Bool) == true {
                        phase = .idle
                        replyTimestamp = nil
                    }
                    continue
                }
                model = String(m.prefix(24))
            }

            if let usage = msg?["usage"] as? [String: Any] {
                tokensIn += (usage["input_tokens"] as? Int) ?? 0
                tokensOut += (usage["output_tokens"] as? Int) ?? 0
            }

            if lineType == "user" || role == "user" {
                if (obj["isMeta"] as? Bool) == true { continue }
                replyTimestamp = nil
                let blocks = msg?["content"] as? [[String: Any]]
                if blocks?.contains(where: { ($0["type"] as? String) == "tool_result" }) != true {
                    steps = []
                    latestUpdate = ""
                    focus = ""
                    promptTimestamp = obj["timestamp"] as? String
                }
                var isInterrupt = false
                if let str = msg?["content"] as? String {
                    if str.contains("[Request interrupted by user]") { isInterrupt = true }
                    if firstPrompt.isEmpty, let clean = cleanClaudeText(str) {
                        firstPrompt = String(clean.prefix(40))
                    }
                } else if let blocks = msg?["content"] as? [[String: Any]] {
                    for b in blocks {
                        if (b["type"] as? String) == "text", let txt = b["text"] as? String {
                            if txt.contains("[Request interrupted by user]") { isInterrupt = true }
                            if firstPrompt.isEmpty, let clean = cleanClaudeText(txt) {
                                firstPrompt = String(clean.prefix(40))
                            }
                        }
                    }
                }
                if isInterrupt {
                    phase = .idle
                    currentTool = ""
                } else {
                    // User prompt or tool_result sent to Claude -> model is now generating
                    phase = .generating
                    currentTool = ""
                    if focus.hasPrefix("正在执行工具:") || focus.hasPrefix("等待确认") {
                        focus = "正在分析结果并生成回复…"
                    }
                }
            } else if lineType == "assistant" || role == "assistant" {
                replyTimestamp = nil
                var hasAnswer = false
                let stopReason = msg?["stop_reason"] as? String
                var hasToolUse = false
                var needsUserInput = false

                if let str = msg?["content"] as? String {
                    if let clean = cleanClaudeText(str) {
                        hasAnswer = true
                        focus = String(clean.prefix(80))
                        latestUpdate = focus
                    }
                } else if let blocks = msg?["content"] as? [[String: Any]] {
                    for b in blocks {
                        let btype = (b["type"] as? String) ?? ""
                        if btype == "tool_use" {
                            hasToolUse = true
                            let tname = (b["name"] as? String) ?? "tool"
                            currentTool = tname
                            let lowerT = tname.lowercased()
                            if lowerT == "todowrite", let todos = agentPlan(b["input"]) {
                                steps = todos
                            }
                            if lowerT.contains("askuser") || tname == "ExitPlanMode" || lowerT.contains("request_user_input") {
                                needsUserInput = true
                                question = firstAgentQuestion(b["input"])
                                focus = "等待确认 (\(tname))"
                            } else {
                                focus = "正在执行工具: \(tname)"
                            }
                        } else if btype == "text", let txt = b["text"] as? String {
                            if let clean = cleanClaudeText(txt) {
                                hasAnswer = true
                                focus = String(clean.prefix(80))
                                latestUpdate = focus
                            }
                        }
                    }
                }

                // Exact ClaudeParser phase transition rules
                if needsUserInput {
                    phase = .waitingInput
                } else if stopReason == "tool_use" || (stopReason == nil && hasToolUse) {
                    phase = .tools
                } else if stopReason == nil || stopReason == "pause_turn" {
                    phase = .generating
                } else {
                    phase = .idle
                    currentTool = ""
                    // A standalone thinking block can also have stop_reason = end_turn.
                    if hasAnswer, !hasToolUse, obj["isApiErrorMessage"] as? Bool != true,
                       stopReason == "end_turn" || stopReason == "stop_sequence" {
                        replyTimestamp = obj["timestamp"] as? String
                    }
                }
            }
        }

        if phase.isActive && (now - mtime) > staleActiveSec {
            phase = .idle
            currentTool = ""
        }

        if !latestUpdate.isEmpty && (focus.hasPrefix("正在执行工具:") || focus == "正在分析结果并生成回复…") {
            focus = latestUpdate
        }
        let title = firstPrompt.isEmpty ? projName : "\(projName) · \(firstPrompt)"
        func parseTimestamp(_ timestamp: String) -> TimeInterval? {
            let formatter = ISO8601DateFormatter()
            if let date = formatter.date(from: timestamp) { return date.timeIntervalSince1970 }
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter.date(from: timestamp)?.timeIntervalSince1970
        }
        return AgentNode(
            id: "claude_code:\(sessionId)",
            provider: name,
            title: title,
            phase: phase,
            focus: phase == .waitingInput ? (question ?? focus) : (focus.isEmpty ? "Claude Code (\(projName))" : focus),
            currentTool: (phase == .tools || phase == .waitingInput) ? currentTool : "",
            model: model,
            project: projName,
            steps: steps,
            startedAt: promptTimestamp.flatMap(parseTimestamp),
            updatedAt: mtime,
            tokensIn: tokensIn,
            tokensOut: tokensOut,
            finalReplyAt: replyTimestamp.flatMap(parseTimestamp)
        )
    }

    private func cleanClaudeText(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("[Request interrupted by user]") { return nil }
        // Skip Claude Code system/IDE XML wrappers
        if trimmed.hasPrefix("<") && trimmed.contains(">") { return nil }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[{\"") { return nil }
        let noBold = trimmed.replacingOccurrences(of: "**", with: "")
        for line in noBold.components(separatedBy: .newlines) {
            let l = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if l.isEmpty || (l.hasPrefix("<") && l.contains(">")) { continue }
            return l
        }
        return nil
    }

    private func decodeProjectDir(_ dirname: String) -> String {
        let parts = dirname.split(separator: "-").filter { !$0.isEmpty }
        return parts.last.map(String.init) ?? dirname
    }

    private func parseFile(_ url: URL, mtime: TimeInterval, size: UInt64, now: TimeInterval) -> AgentNode? {
        let key = url.path
        if let entry = cache[key], entry.mtime == mtime, entry.size == size {
            var n = entry.node
            if n.phase.isActive && (now - mtime) > staleActiveSec {
                n.phase = .idle
                n.currentTool = ""
            }
            return n
        }

        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        // Read first 64KB head (real first user prompt + cwd) + last 256KB tail (live state)
        var data = Data()
        if size > 327_680 {
            let head = fh.readData(ofLength: 65_536)
            if let nl = head.lastIndex(of: 0x0A) {
                data.append(head[...nl])
            }
            try? fh.seek(toOffset: size - 262_144)
            let tail = fh.readDataToEndOfFile()
            if let firstNL = tail.firstIndex(of: 0x0A) {
                data.append(tail[tail.index(after: firstNL)...])
            }
        } else {
            data = fh.readDataToEndOfFile()
        }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let proj = decodeProjectDir(url.deletingLastPathComponent().lastPathComponent)
        let node = parseJSONLContent(text, sessionId: url.deletingPathExtension().lastPathComponent, project: proj, mtime: mtime, now: now)
        cache[key] = CacheEntry(mtime: mtime, size: size, node: node)
        return node
    }
}
