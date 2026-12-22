import Foundation

/// Antigravity AgentProvider combining official ConversationService API (when env vars are available)
/// with exact Agent-Speed-style step phase transitions from local brain transcript.jsonl logs.
public final class AntigravityProvider: AgentProvider {
    public let name = "antigravity"
    public let pollInterval: TimeInterval = 2.0

    private let brainDir: URL
    private let maxSessions: Int
    private let lsAddress: String
    private let csrfToken: String
    private let staleActiveSec: TimeInterval = 600.0

    private struct TranscriptState {
        var mtime: TimeInterval
        var size: UInt64
        var title: String = ""
        var focus: String = ""
        var currentTool: String = ""
        var model: String = "Antigravity"
        var steps: [AgentStep] = []
        var tokensIn: Int = 0
        var tokensOut: Int = 0
        var phase: AgentPhase = .idle
        var firstTs: TimeInterval?
        var finalReplyAt: TimeInterval?
        var lastTs: TimeInterval = 0
    }
    private var cache: [String: TranscriptState] = [:]
    private let usageLedger = TokenUsageLedger(.antigravity)

    public init(
        brainDir: String? = nil,
        maxSessions: Int = 6,
        lsAddress: String? = nil,
        csrfToken: String? = nil
    ) {
        let dir = brainDir.map { ($0 as NSString).expandingTildeInPath }
            ?? (NSHomeDirectory() + "/.gemini/antigravity/brain")
        self.brainDir = URL(fileURLWithPath: dir)
        self.maxSessions = maxSessions
        let env = ProcessInfo.processInfo.environment
        self.lsAddress = lsAddress ?? (env["ANTIGRAVITY_LS_ADDRESS"] ?? "")
        self.csrfToken = csrfToken ?? (env["ANTIGRAVITY_CSRF_TOKEN"] ?? "")
    }

    public func poll() -> [AgentNode] {
        let now = Date().timeIntervalSince1970
        var nodes: [AgentNode]
        if let apiConvs = fetchAPIConversations() {
            nodes = buildFromAPI(apiConvs, now: now)
        } else {
            nodes = buildFromBrainDir(now: now)
        }
        let logs = nodes.compactMap { node -> TokenUsageLedger.Log? in
            let identifier = String(node.id.dropFirst(name.count + 1))
            guard let transcript = cache[identifier] else { return nil }
            return TokenUsageLedger.Log(transcriptURL(identifier), owner: node.parentId ?? node.id,
                                        modified: transcript.mtime, size: transcript.size)
        }
        usageLedger.attach(to: &nodes, logs: logs, now: now)
        return nodes
    }

    private func fetchAPIConversations() -> [[String: Any]]? {
        guard !lsAddress.isEmpty,
              let url = URL(string: "http://\(lsAddress)/product.v1.ConversationService/ListConversations") else {
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: 1.5)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        if !csrfToken.isEmpty {
            req.setValue(csrfToken, forHTTPHeaderField: "x-antigravity-csrf-token")
        }
        req.httpBody = #"{"pageSize":12,"includeArchived":false}"#.data(using: .utf8)

        let sem = DispatchSemaphore(value: 0)
        var result: [[String: Any]]?
        let task = URLSession.shared.dataTask(with: req) { data, _, _ in
            defer { sem.signal() }
            guard let data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let convs = obj["conversations"] as? [[String: Any]] else { return }
            result = convs
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 2.0)
        return result
    }

    private func parseISO(_ str: String?) -> TimeInterval? {
        guard let str, !str.isEmpty else { return nil }
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: str) { return d.timeIntervalSince1970 }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        return f2.date(from: str)?.timeIntervalSince1970
    }

    private func humanizeModel(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("gemini-4-neon") { return "Gemini 4 Neon" }
        if lower.contains("gemini-3") { return "Gemini 3" }
        if lower.contains("gemini-2.5-pro") { return "Gemini 2.5 Pro" }
        if lower.contains("gemini-2.5-flash") { return "Gemini 2.5 Flash" }
        return String(raw.prefix(24))
    }

    private func unwrapArg(_ val: Any?) -> Any? {
        guard let s = val as? String, s.count >= 2 else { return val }
        let first = s.first!
        let last = s.last!
        if (first == "\"" && last == "\"") || (first == "[" && last == "]") || (first == "{" && last == "}") {
            if let d = s.data(using: .utf8), let parsed = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) {
                return parsed
            }
        }
        return val
    }

    public func parseTranscriptContent(_ content: String, mtime: TimeInterval, now: TimeInterval = Date().timeIntervalSince1970) -> (title: String, focus: String, tool: String, model: String, steps: [AgentStep], phase: AgentPhase, tokensIn: Int, tokensOut: Int, firstTs: TimeInterval?, lastTs: TimeInterval) {
        var st = TranscriptState(mtime: mtime, size: 0, lastTs: mtime)
        applyTranscriptLines(content, into: &st)
        if st.phase.isActive && (now - max(mtime, st.lastTs)) > staleActiveSec {
            st.phase = .idle
            st.currentTool = ""
        }
        return (st.title, st.focus, st.currentTool, st.model, st.steps, st.phase, st.tokensIn, st.tokensOut, st.firstTs, st.lastTs)
    }

    private func cleanUserText(_ raw: String) -> String {
        var text = raw
        let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Skip pure system / compaction messages that have no <USER_REQUEST>
        if !trimmedRaw.contains("<USER_REQUEST>")
            && (trimmedRaw.contains("<SYSTEM_MESSAGE>")
                || trimmedRaw.contains("<CONTEXT_SUMMARY>")
                || trimmedRaw.hasPrefix("The following is a <SYSTEM_MESSAGE>")) {
            return ""
        }
        // Extract inner text of <USER_REQUEST>...</USER_REQUEST> if present
        if let startRange = text.range(of: "<USER_REQUEST>"),
           let endRange = text.range(of: "</USER_REQUEST>", range: startRange.upperBound..<text.endIndex) {
            text = String(text[startRange.upperBound..<endRange.lowerBound])
        } else if let metaRange = text.range(of: "<ADDITIONAL_METADATA>") {
            text = String(text[..<metaRange.lowerBound])
        }
        // Strip any remaining XML-like tags and markdown bold markers
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "**", with: "")
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return String(trimmed.prefix(64))
            }
        }
        return ""
    }

    private func applyTranscriptLines(_ content: String, into st: inout TranscriptState) {
        for rawLine in content.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let data = rawLine.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

            let eventTime = parseISO(obj["created_at"] as? String)
            if let ts = eventTime {
                if st.firstTs == nil { st.firstTs = ts }
                st.lastTs = max(st.lastTs, ts)
            }

            let entryType = (obj["type"] as? String) ?? ""
            let statusStr = ((obj["status"] as? String) ?? "").uppercased()
            let isOpen = statusStr.contains("RUNNING") || statusStr.contains("PENDING") || statusStr.contains("GENERATING") || statusStr.contains("IN_PROGRESS") || statusStr.contains("WAITING")

            if entryType == "USER_INPUT" {
                st.finalReplyAt = nil
                if let c = obj["content"] as? String {
                    let cleaned = cleanUserText(c)
                    if !cleaned.isEmpty && st.title.isEmpty { st.title = cleaned }
                }
                st.phase = .generating
                st.currentTool = ""
                if st.focus.hasPrefix("等待回复:") {
                    st.focus = "正在处理回复并继续执行…"
                }
            } else if entryType == "PLANNER_RESPONSE" {
                st.finalReplyAt = nil
                if let m = obj["model"] as? String, !m.isEmpty { st.model = humanizeModel(m) }
                st.tokensIn += (obj["input_tokens"] as? Int) ?? 0
                st.tokensOut += (obj["output_tokens"] as? Int) ?? 0

                let tcalls = (obj["tool_calls"] as? [[String: Any]]) ?? []
                var hasAsk = false
                var realTool = ""
                for tc in tcalls {
                    let tname = (tc["name"] as? String) ?? ""
                    let args = (tc["args"] as? [String: Any]) ?? [:]
                    if tname == "update_focus" {
                        if let f = unwrapArg(args["focus"]) as? String, !f.isEmpty {
                            st.focus = f.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    } else if tname == "update_steps" {
                        if let arr = unwrapArg(args["steps"]) as? [[String: Any]] {
                            let parsed = arr.compactMap { item -> AgentStep? in
                                guard let t = item["title"] as? String, !t.isEmpty else { return nil }
                                return AgentStep(title: t, status: (item["status"] as? String) ?? "pending")
                            }
                            if !parsed.isEmpty { st.steps = parsed }
                        }
                    } else if tname == "ask_question" {
                        hasAsk = true
                        realTool = "ask_question"
                        if let qs = unwrapArg(args["questions"]) as? [[String: Any]],
                           let q = qs.first?["question"] as? String, !q.isEmpty {
                            st.focus = "等待回复: \(q)"
                        }
                    } else if !tname.isEmpty {
                        realTool = tname
                    }
                }

                if hasAsk {
                    st.phase = .waitingInput
                    st.currentTool = "ask_question"
                } else if !realTool.isEmpty {
                    // Planner emitted tool call(s) -> now executing tools
                    st.phase = .tools
                    st.currentTool = realTool
                } else if isOpen || !tcalls.isEmpty {
                    st.phase = .generating
                    st.currentTool = ""
                } else {
                    // Final text response with no tool calls -> turn idle
                    st.phase = .idle
                    st.currentTool = ""
                    if let txt = (obj["content"] as? String) ?? (obj["response"] as? String) {
                        let cleaned = cleanUserText(txt)
                        if !cleaned.isEmpty, statusStr == "DONE" || statusStr == "STEP_STATUS_DONE" {
                            st.focus = cleaned
                            st.finalReplyAt = eventTime
                        } else if st.focus.isEmpty {
                            st.focus = cleaned
                        }
                    }
                }
            } else {
                // Tool execution step (GENERIC / RUN_COMMAND / etc.) — exact AntigravityParser.updatePhase() rule
                st.finalReplyAt = nil
                if statusStr.contains("WAITING") {
                    st.phase = .waitingInput
                } else if isOpen {
                    st.phase = .tools
                } else if statusStr == "DONE" || statusStr == "STEP_STATUS_DONE" {
                    // Tool completed -> planner is now generating next response
                    st.phase = .generating
                    st.currentTool = ""
                    if st.focus.hasPrefix("等待回复:") {
                        st.focus = "正在分析结果并继续执行…"
                    }
                } else if statusStr.contains("ERROR") || statusStr.contains("FAIL") || statusStr.contains("CANCEL") {
                    st.phase = .idle
                    st.currentTool = ""
                }
            }
        }
    }

    private func transcriptURL(_ convId: String) -> URL {
        brainDir
            .appendingPathComponent(convId)
            .appendingPathComponent(".system_generated/logs/transcript.jsonl")
    }

    private func loadTranscript(convId: String) -> TranscriptState? {
        let logURL = transcriptURL(convId)
        guard let vals = try? logURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let mdate = vals.contentModificationDate else { return nil }
        let mtime = mdate.timeIntervalSince1970
        let size = UInt64(vals.fileSize ?? 0)

        if let cached = cache[convId], cached.mtime == mtime, cached.size == size {
            return cached
        }
        guard let content = try? String(contentsOf: logURL, encoding: .utf8) else { return nil }
        var st = TranscriptState(mtime: mtime, size: size, lastTs: mtime)
        applyTranscriptLines(content, into: &st)
        cache[convId] = st
        return st
    }

    private func buildFromAPI(_ convs: [[String: Any]], now: TimeInterval) -> [AgentNode] {
        var out: [AgentNode] = []
        var roots = Set<String>()
        for conv in convs {
            if roots.count >= maxSessions { break }
            guard let cid = conv["id"] as? String, !cid.isEmpty else { continue }
            let meta = (conv["metadata"] as? [String: Any]) ?? [:]
            let ann = (conv["annotations"] as? [String: Any]) ?? [:]
            let state = (conv["state"] as? [String: Any]) ?? [:]

            let tr = loadTranscript(convId: cid)
            let updatedAt = parseISO(state["updateTime"] as? String) ?? tr?.lastTs ?? now
            let createdAt = parseISO(meta["createTime"] as? String) ?? tr?.firstTs ?? updatedAt
            let runState = (state["runState"] as? String) ?? ""

            var phase: AgentPhase
            if tr?.phase == .waitingInput && (runState == "RUN_STATE_RUNNING" || (now - updatedAt) < 1800) {
                phase = .waitingInput
            } else if runState == "RUN_STATE_RUNNING" {
                phase = (tr?.phase == .tools) ? .tools : .generating
            } else if runState == "RUN_STATE_CANCELLING" {
                phase = .error
            } else {
                phase = .idle
            }

            let annTitle = ((ann["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let summary = ((state["summary"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = !annTitle.isEmpty ? annTitle : (!(tr?.title ?? "").isEmpty ? tr!.title : (!summary.isEmpty ? summary : String(cid.prefix(8))))
            let focus = !(tr?.focus ?? "").isEmpty ? tr!.focus : summary
            let parentRaw = ((meta["parentConversationId"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let parentId = (!parentRaw.isEmpty && parentRaw != cid) ? "antigravity:\(parentRaw)" : nil
            if parentId == nil { roots.insert(cid) }

            out.append(AgentNode(
                id: "antigravity:\(cid)",
                provider: name,
                title: title,
                phase: phase,
                focus: focus,
                currentTool: (phase == .tools || phase == .waitingInput) ? (tr?.currentTool ?? "") : "",
                model: tr?.model ?? "Antigravity",
                steps: tr?.steps ?? [],
                parentId: parentId,
                startedAt: createdAt,
                updatedAt: updatedAt,
                tokensIn: tr?.tokensIn ?? 0,
                tokensOut: tr?.tokensOut ?? 0,
                finalReplyAt: phase == .idle ? tr?.finalReplyAt : nil
            ))
        }
        return out
    }

    private func buildFromBrainDir(now: TimeInterval) -> [AgentNode] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: brainDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        var candidates: [(mtime: TimeInterval, id: String)] = []
        for d in dirs {
            let cid = d.lastPathComponent
            if cid == "tempmediaStorage" { continue }
            let logURL = d.appendingPathComponent(".system_generated/logs/transcript.jsonl")
            if let vals = try? logURL.resourceValues(forKeys: [.contentModificationDateKey]),
               let mdate = vals.contentModificationDate {
                candidates.append((mdate.timeIntervalSince1970, cid))
            }
        }
        candidates.sort { $0.mtime > $1.mtime }

        var out: [AgentNode] = []
        // Internal transcripts have no user prompt. They must not consume the session limit.
        for item in candidates {
            if out.count >= maxSessions { break }
            guard var tr = loadTranscript(convId: item.id) else { continue }
            // Skip headless internal subagent sessions with no real user prompt
            if tr.title.isEmpty { continue }
            if tr.phase.isActive && (now - max(item.mtime, tr.lastTs)) > staleActiveSec {
                tr.phase = .idle
                tr.currentTool = ""
            }
            out.append(AgentNode(
                id: "antigravity:\(item.id)",
                provider: name,
                title: tr.title.isEmpty ? "Antigravity 会话" : tr.title,
                phase: tr.phase,
                focus: tr.focus.isEmpty ? "等待下一步指令" : tr.focus,
                currentTool: (tr.phase == .tools || tr.phase == .waitingInput) ? tr.currentTool : "",
                model: tr.model,
                steps: tr.steps,
                startedAt: tr.firstTs ?? item.mtime,
                updatedAt: max(item.mtime, tr.lastTs),
                tokensIn: tr.tokensIn,
                tokensOut: tr.tokensOut,
                finalReplyAt: tr.finalReplyAt
            ))
        }
        return out
    }
}
