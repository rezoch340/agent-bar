import Darwin
import Foundation

/// Processed tokens, including cache reads. This is not a monetary cost estimate.
public struct TokenUsage24h: Codable, Equatable {
    public private(set) var input = 0
    public private(set) var output = 0
    public private(set) var cached = 0
    public private(set) var hourly = Array(repeating: 0, count: 24)
    public var total: Int { input + output }

    public init() {}

    public mutating func add(input: Int, output: Int, cached: Int, hour: Int) {
        guard hourly.indices.contains(hour), input >= 0, output >= 0, (0...input).contains(cached) else { return }
        self.input += input
        self.output += output
        self.cached += cached
        hourly[hour] += input + output
    }

    mutating func merge(_ other: TokenUsage24h) {
        input += other.input
        output += other.output
        cached += other.cached
        for index in hourly.indices where other.hourly.indices.contains(index) {
            hourly[index] += other.hourly[index]
        }
    }
}

/// Kept on the provider polling queue. Only timestamps, identifiers and counts survive a scan.
final class TokenUsageLedger {
    enum Source { case codex, claude, antigravity }
    struct Log {
        let url: URL
        let owner: String
        let modified: TimeInterval
        let size: UInt64

        init(_ url: URL, owner: String, modified: TimeInterval, size: UInt64) {
            self.url = url
            self.owner = owner
            self.modified = modified
            self.size = size
        }

        init?(_ url: URL, owner: String) {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let date = values.contentModificationDate, let size = values.fileSize else { return nil }
            self.init(url, owner: owner, modified: date.timeIntervalSince1970, size: UInt64(size))
        }
    }

    private struct Counts {
        let input: Int
        let output: Int
        let cached: Int

        init?(_ usage: [String: Any], source: Source) {
            guard usage["input_tokens"] is Int || usage["output_tokens"] is Int else { return nil }
            func tokens(_ field: String) -> Int {
                let value = usage[field] as? Int ?? 0
                return (0...1_000_000_000_000).contains(value) ? value : 0
            }
            let rawInput = tokens("input_tokens")
            output = tokens("output_tokens")
            switch source {
            case .codex:
                // Cached input and reasoning output are subsets of the two totals.
                input = rawInput
                cached = min(input, tokens("cached_input_tokens"))
            case .claude:
                cached = tokens("cache_read_input_tokens")
                input = rawInput + cached + tokens("cache_creation_input_tokens")
            case .antigravity:
                cached = tokens("cache_read_tokens")
                input = rawInput + cached + tokens("cache_write_tokens")
            }
        }
    }

    private struct Event {
        let time: TimeInterval
        let key: String?
        let counts: Counts
    }

    private final class Stream {
        var owner: String
        var modified: TimeInterval = 0
        var size: UInt64 = 0
        var offset: Int64 = 0
        var inode: UInt64 = 0
        var events: [Event] = []
        var hasModernUsage = false
        var previousTotal: Counts?

        init(owner: String) { self.owner = owner }
    }

    private let source: Source
    private var streams: [URL: Stream] = [:]
    private let plain = ISO8601DateFormatter()
    private let fractional = ISO8601DateFormatter()
    private let markers: [Data]

    init(_ source: Source) {
        self.source = source
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        switch source {
        case .codex: markers = ["session_meta", "token_usage_record", "token_count"].map { Data($0.utf8) }
        case .claude: markers = [Data(#""usage""#.utf8)]
        case .antigravity: markers = [Data("PLANNER_RESPONSE".utf8)]
        }
    }

    func attach(to nodes: inout [AgentNode], logs: [Log], now: TimeInterval) {
        let start = now - 86_400
        let owners = Set(nodes.map { $0.parentId ?? $0.id })
        var totals: [String: TokenUsage24h] = [:]
        var seen: [String: Set<String>] = [:]
        var retained: [URL: Stream] = [:]
        for log in logs where log.modified >= start {
            guard let stream = scan(log, since: start) else { continue }
            retained[log.url] = stream
            let owner = stream.owner
            guard owners.contains(owner) else { continue }
            if stream.events.first.map({ $0.time < start }) == true {
                stream.events.removeAll { $0.time < start }
            }
            for event in stream.events where event.time >= start && event.time <= now {
                if let key = event.key, !seen[owner, default: []].insert(key).inserted { continue }
                let hour = min(23, Int((event.time - start) / 3600))
                let counts = event.counts
                totals[owner, default: TokenUsage24h()].add(input: counts.input, output: counts.output,
                                                           cached: counts.cached, hour: hour)
            }
        }
        streams = retained
        for index in nodes.indices {
            let owner = nodes[index].parentId ?? nodes[index].id
            nodes[index].usage24h = totals[owner]
        }
    }

    private func scan(_ log: Log, since start: TimeInterval) -> Stream? {
        var stream = streams[log.url] ?? Stream(owner: log.owner)
        if stream.modified == log.modified && stream.size == log.size { return stream }
        guard let file = fopen(log.url.path, "r") else { return nil }
        defer { fclose(file) }
        var metadata = stat()
        guard fstat(fileno(file), &metadata) == 0 else { return nil }
        if stream.inode != metadata.st_ino || log.size <= stream.size || log.modified < stream.modified {
            stream = Stream(owner: log.owner)
        }
        guard fseeko(file, stream.offset, SEEK_SET) == 0 else { return nil }
        stream.inode = metadata.st_ino
        var buffer: UnsafeMutablePointer<CChar>?
        var capacity = 0
        defer { free(buffer) }
        while true {
            let length = getline(&buffer, &capacity, file)
            guard length > 0, let buffer else { break }
            let line = Data(bytesNoCopy: buffer, count: length, deallocator: .none)
            let range = 0..<(source == .claude ? length : min(length, 512))
            let partial = buffer[length - 1] != 0x0A
            if partial || markers.contains(where: { line.range(of: $0, in: range) != nil }) {
                if let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                    consume(record, into: stream, since: start)
                } else if partial {
                    // Retry a line that was being written when the poll reached EOF.
                    break
                }
            }
            stream.offset += Int64(length)
        }
        guard ferror(file) == 0 else { return nil }
        stream.modified = log.modified
        stream.size = log.size
        return stream
    }

    private func consume(_ record: [String: Any], into stream: Stream, since start: TimeInterval) {
        guard let kind = record["type"] as? String else { return }
        let payload = record["payload"] as? [String: Any] ?? [:]
        if source == .codex && kind == "session_meta" {
            // A Codex child has its own thread id but shares the root session's usage.
            let session = payload["session_id"] as? String
            let thread = payload["id"] as? String
            let parent = payload["parent_thread_id"] as? String
            if let owner = (session != thread ? session : nil) ?? parent ?? thread ?? session, !owner.isEmpty {
                stream.owner = "codex:" + owner
            }
            return
        }
        guard let value = (record["timestamp"] ?? record["created_at"]) as? String,
              let time = (fractional.date(from: value) ?? plain.date(from: value))?.timeIntervalSince1970 else { return }
        let key: String?
        let usage: [String: Any]
        switch source {
        case .codex:
            if kind == "token_usage_record", let current = payload["usage"] as? [String: Any] {
                // The same requests are also echoed as token_count snapshots.
                if !stream.hasModernUsage {
                    stream.hasModernUsage = true
                    stream.events.removeAll()
                }
                key = payload["response_id"] as? String
                usage = current
            } else {
                guard !stream.hasModernUsage, kind == "event_msg", payload["type"] as? String == "token_count",
                      let info = payload["info"] as? [String: Any],
                      let cumulative = info["total_token_usage"] as? [String: Any],
                      let total = Counts(cumulative, source: .codex) else { return }
                let previous = stream.previousTotal
                stream.previousTotal = total
                if let previous, total.input >= previous.input, total.output >= previous.output {
                    guard total.input != previous.input || total.output != previous.output else { return }
                    usage = ["input_tokens": total.input - previous.input, "output_tokens": total.output - previous.output,
                             "cached_input_tokens": max(0, total.cached - previous.cached)]
                } else if let last = info["last_token_usage"] as? [String: Any] {
                    usage = last
                } else { return }
                key = nil
            }
        case .claude:
            guard kind == "assistant", let message = record["message"] as? [String: Any],
                  let current = message["usage"] as? [String: Any] else { return }
            key = (message["id"] as? String) ?? (record["requestId"] as? String) ?? (record["requestRef"] as? String)
            usage = current
        case .antigravity:
            guard kind == "PLANNER_RESPONSE" else { return }
            key = (record["step_index"] as? Int).map { stream.owner + ":\($0):" + value }
            usage = record
        }
        guard time >= start, let counts = Counts(usage, source: source) else { return }
        stream.events.append(Event(time: time, key: key, counts: counts))
    }
}
