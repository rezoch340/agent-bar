import Foundation

/// Thread-safe registry owned by MasterController.
/// Builds parent->child trees, ranks by phase urgency, and caps output to top N slots (default 4).
public final class AgentRegistry {
    private let lock = NSLock()
    private var byProvider: [String: [String: AgentNode]] = [:]

    public init() {}

    public func replaceProviderAgents(_ providerName: String, nodes: [AgentNode]) {
        lock.lock()
        defer { lock.unlock() }
        var map: [String: AgentNode] = [:]
        for n in nodes {
            map[n.id] = n
        }
        byProvider[providerName] = map
    }

    public func upsert(_ node: AgentNode) {
        lock.lock()
        defer { lock.unlock() }
        var bucket = byProvider[node.provider] ?? [:]
        bucket[node.id] = node
        byProvider[node.provider] = bucket
    }

    @discardableResult
    public func remove(id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var removed = false
        for (prov, var bucket) in byProvider {
            if bucket.removeValue(forKey: id) != nil {
                byProvider[prov] = bucket
                removed = true
            }
        }
        return removed
    }

    public func snapshot(
        maxCards: Int = 4,
        includeIdle: Bool = true,
        idleMaxAgeSec: TimeInterval? = 86_400,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> (agents: [AgentNode], counts: BarCounts) {
        lock.lock()
        var flat: [String: AgentNode] = [:]
        for (prov, var bucket) in byProvider {
            var pruned = false
            for (aid, node) in bucket {
                if let exp = node.expiresAt, exp <= now {
                    bucket.removeValue(forKey: aid)
                    pruned = true
                    continue
                }
                var copy = node
                copy.children = []
                flat[aid] = copy
            }
            if pruned { byProvider[prov] = bucket }
        }
        lock.unlock()

        // Filter stale idle agents while preserving all active agents
        var filtered: [String: AgentNode] = [:]
        for (aid, node) in flat {
            if node.phase == .idle {
                if !includeIdle { continue }
                if let maxAge = idleMaxAgeSec, (now - node.updatedAt) > maxAge { continue }
            }
            filtered[aid] = node
        }

        // Attach children to parents
        var childMap: [String: [AgentNode]] = [:]
        var rootIds: [String] = []
        for (aid, node) in filtered {
            if let pid = node.parentId, pid != aid, filtered[pid] != nil {
                childMap[pid, default: []].append(node)
            } else {
                rootIds.append(aid)
            }
        }

        var roots: [AgentNode] = rootIds.compactMap { id in
            guard var node = filtered[id] else { return nil }
            if var kids = childMap[id] {
                kids.sort { a, b in
                    if a.phase.sortRank != b.phase.sortRank { return a.phase.sortRank < b.phase.sortRank }
                    return a.updatedAt > b.updatedAt
                }
                node.children = kids
            }
            return node
        }

        func effectiveRank(_ n: AgentNode) -> Int {
            var rank = n.phase.sortRank
            for c in n.children {
                if c.phase.sortRank < rank { rank = c.phase.sortRank }
            }
            return rank
        }

        roots.sort { a, b in
            let ra = effectiveRank(a)
            let rb = effectiveRank(b)
            if ra != rb { return ra < rb }
            if a.priority != b.priority { return a.priority > b.priority }
            return a.updatedAt > b.updatedAt
        }

        // Strictly cap to top `maxCards` (default 4 — clean, no clutter or page-jumping)
        let capped = Array(roots.prefix(max(1, maxCards)))

        var counts = BarCounts()
        counts.displayed = capped.count
        for node in filtered.values {
            switch node.phase {
            case .waitingInput: counts.waitingInput += 1; counts.active += 1
            case .generating: counts.generating += 1; counts.active += 1
            case .tools: counts.tools += 1; counts.active += 1
            case .error: counts.error += 1; counts.active += 1
            case .idle: counts.idle += 1
            }
        }
        return (capped, counts)
    }
}
