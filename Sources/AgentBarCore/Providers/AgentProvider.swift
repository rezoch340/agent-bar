import Foundation

/// Base protocol for pluggable Agent collector components registered under MasterController.
public protocol AgentProvider: AnyObject {
    var name: String { get }
    var pollInterval: TimeInterval { get }
    func poll() -> [AgentNode]
}

private func agentInput(_ arguments: Any?) -> [String: Any]? {
    if let encoded = arguments as? String {
        return try? JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any]
    }
    return arguments as? [String: Any]
}

/// Keep the reported sequence and status. An empty plan clears the previous steps.
func agentPlan(_ arguments: Any?) -> [AgentStep]? {
    guard let input = agentInput(arguments),
          let items = (input["plan"] ?? input["todos"]) as? [[String: Any]] else { return nil }
    return items.compactMap { item in
        guard let raw = (item["step"] ?? item["content"]) as? String else { return nil }
        let title = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !title.isEmpty else { return nil }
        let status = item["status"] as? String ?? "pending"
        return AgentStep(title: String(title.prefix(160)), status: status == "completed" ? "done" : status)
    }
}

/// Only display the user-facing question. Tool arguments can contain unrelated data.
func firstAgentQuestion(_ arguments: Any?) -> String? {
    guard let input = agentInput(arguments) else { return nil }
    let question = (input["questions"] as? [[String: Any]])?.first ?? input
    for key in ["question", "title"] {
        if let text = question[key] as? String {
            let clean = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !clean.isEmpty { return String(clean.prefix(160)) }
        }
    }
    return nil
}
