import Foundation

/// One rate-limit window as the CLI reports it, e.g. 75% of the 7-day window used.
public struct QuotaWindow: Codable, Equatable, Sendable {
    public var usedPercent: Double
    public var windowMinutes: Int?
    public var resetsAt: Date?
    public init(usedPercent: Double, windowMinutes: Int? = nil, resetsAt: Date? = nil) {
        self.usedPercent = usedPercent
        self.windowMinutes = windowMinutes
        self.resetsAt = resetsAt
    }
}

/// Account quota reported by a CLI. Only Codex reports it today; Antigravity's CLI does not.
public struct ProviderQuota: Codable, Equatable, Sendable {
    public var provider: ProviderID
    public var plan: String?
    public var windows: [QuotaWindow]
    public var limitReached: Bool
    public var observedAt: Date
    public init(provider: ProviderID, plan: String? = nil, windows: [QuotaWindow], limitReached: Bool = false, observedAt: Date) {
        self.provider = provider
        self.plan = plan
        self.windows = windows
        self.limitReached = limitReached
        self.observedAt = observedAt
    }
    /// The most used window decides how much is left.
    public var usedPercent: Double { windows.map(\.usedPercent).max() ?? 0 }
    public var tightest: QuotaWindow? { windows.max { $0.usedPercent < $1.usedPercent } }
}

/// How full a model's context was on its latest request.
public struct ContextUse: Codable, Equatable, Sendable {
    public var usedTokens: Int
    public var windowTokens: Int?
    public init(usedTokens: Int, windowTokens: Int? = nil) {
        self.usedTokens = usedTokens
        self.windowTokens = windowTokens
    }
    public var fraction: Double? { windowTokens.flatMap { $0 > 0 ? Double(usedTokens) / Double($0) : nil } }
}

/// Codex writes every session to `$CODEX_HOME/sessions/YYYY/MM/DD/rollout-…-<thread id>.jsonl`.
/// Its `token_count` events carry the context window and the account's rate limits. Read only.
public enum CodexSessionLog {
    public struct Snapshot: Equatable, Sendable {
        public var context: ContextUse?
        public var quota: ProviderQuota?
    }

    static func root(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let home = environment["CODEX_HOME"], !home.isEmpty { return URL(fileURLWithPath: home).appendingPathComponent("sessions") }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")
    }

    /// Day folders from today back `days` days, newest first.
    static func dayFolders(root: URL, now: Date, days: Int) -> [URL] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return (0...days).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: now) else { return nil }
            let c = calendar.dateComponents([.year, .month, .day], from: day)
            guard let y = c.year, let m = c.month, let d = c.day else { return nil }
            return root.appendingPathComponent(String(format: "%04d/%02d/%02d", y, m, d))
        }
    }

    public static func file(threadID: String, root: URL? = nil, now: Date = Date()) -> URL? {
        guard threadID.range(of: #"^[A-Za-z0-9-]{8,80}$"#, options: .regularExpression) != nil else { return nil }
        for folder in dayFolders(root: root ?? Self.root(), now: now, days: 3) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            if let name = names.first(where: { $0.hasSuffix("-" + threadID + ".jsonl") }) { return folder.appendingPathComponent(name) }
        }
        return nil
    }

    /// The newest session files, most recently modified first.
    static func recentFiles(root: URL, now: Date, limit: Int) -> [URL] {
        var files: [(URL, Date)] = []
        for folder in dayFolders(root: root, now: now, days: 7) {
            let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for url in urls where url.pathExtension == "jsonl" {
                files.append((url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast))
            }
            if files.count >= limit * 4 { break }
        }
        return files.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    public static func snapshot(threadID: String, root: URL? = nil, now: Date = Date()) -> Snapshot? {
        guard let url = file(threadID: threadID, root: root, now: now) else { return nil }
        return snapshot(file: url)
    }

    /// The account quota from the newest session that reported one.
    public static func latestQuota(root: URL? = nil, now: Date = Date()) -> ProviderQuota? {
        for url in recentFiles(root: root ?? Self.root(), now: now, limit: 6) {
            if let quota = snapshot(file: url)?.quota { return quota }
        }
        return nil
    }

    public static func snapshot(file url: URL) -> Snapshot? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let tail: UInt64 = 512 * 1024
        try? handle.seek(toOffset: size > tail ? size - tail : 0)
        guard let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8) else { return nil }
        let observed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        return parse(text, observedAt: observed)
    }

    /// Scans JSONL text from the end for the last `token_count` event.
    public static func parse(_ text: String, observedAt: Date) -> Snapshot? {
        for line in text.split(separator: "\n").reversed() where line.contains("\"token_count\"") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let payload = (object["payload"] as? [String: Any]) ?? object
            guard payload["type"] as? String == "token_count" else { continue }
            var result = Snapshot()
            if let info = payload["info"] as? [String: Any] {
                let last = info["last_token_usage"] as? [String: Any]
                if let used = (last?["input_tokens"] as? NSNumber)?.intValue {
                    result.context = ContextUse(usedTokens: used, windowTokens: (info["model_context_window"] as? NSNumber)?.intValue)
                }
            }
            if let limits = payload["rate_limits"] as? [String: Any] {
                let windows = ["primary", "secondary"].compactMap { key -> QuotaWindow? in
                    guard let w = limits[key] as? [String: Any], let used = (w["used_percent"] as? NSNumber)?.doubleValue else { return nil }
                    let resets = (w["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
                    return QuotaWindow(usedPercent: used, windowMinutes: (w["window_minutes"] as? NSNumber)?.intValue, resetsAt: resets)
                }
                if !windows.isEmpty {
                    let at = (object["timestamp"] as? String).flatMap(timestamp) ?? observedAt
                    result.quota = ProviderQuota(provider: .codex, plan: limits["plan_type"] as? String, windows: windows,
                                                 limitReached: !(limits["rate_limit_reached_type"] is NSNull) && limits["rate_limit_reached_type"] != nil,
                                                 observedAt: at)
                }
            }
            return result
        }
        return nil
    }
}

extension CodexSessionLog {
    static func timestamp(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}
