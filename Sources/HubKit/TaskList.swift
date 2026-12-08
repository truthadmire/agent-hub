import Foundation
import HubProviders

protocol UsageAttempt {
    var id: String { get }
    var itemID: String { get }
    var provider: ProviderID { get }
    var state: AttemptState { get }
    var model: String? { get }
    var startedAt: Date { get }
    var endedAt: Date? { get }
    var inputTokens: Int? { get }
    var outputTokens: Int? { get }
    var modelRequestCount: Int? { get }
    var failureKind: String? { get }
}

protocol UsageTask {
    associatedtype Attempt: UsageAttempt
    var id: String { get }
    var title: String { get }
    var attempts: [Attempt] { get }
}

extension HubAttempt: UsageAttempt {}
extension HubTask: UsageTask {}

/// Read-only projection of the existing task JSON. Only the selected workspace needs the aggregate.
package final class HubTaskSummary: Identifiable, Decodable, Sendable, UsageTask {
    package let id, projectID, title, goal, summary: String
    package let state: TaskState
    package let phase: TaskPhase
    package let attentionReason: String?
    package let priority, generation, requirementRevision: Int
    package let updatedAt: Date
    package let isArchived: Bool

    struct Attempt: Decodable, Sendable, UsageAttempt {
        let id, itemID, role: String
        let provider: ProviderID
        let state: AttemptState
        let model, failureKind: String?
        let startedAt: Date
        let endedAt: Date?
        let inputTokens, outputTokens, modelRequestCount: Int?
        let quota: ProviderQuota?
    }
    private struct Plan: Decodable {
        struct Item: Decodable { let provider: ProviderID }
        let items: [Item]
    }
    private struct Overrides: Decodable { let roles: [String: ProviderID]? }
    let attempts: [Attempt]
    private let plan: Plan?
    private let overrides: Overrides

    package var providers: [ProviderID] {
        var used = Set(attempts.map(\.provider))
        if let plan { used.formUnion(plan.items.map(\.provider)) }
        if used.isEmpty, let roles = overrides.roles { used.formUnion(roles.values) }
        return ProviderID.allCases.filter(used.contains)
    }

    package var lastFailedRole: String? {
        attempts.last { $0.state == .failed || $0.state == .interrupted }?.role
    }
}

package final class HubTaskList: Sendable {
    package let tasks: [HubTaskSummary]
    package let recordedQuotas: [ProviderID: ProviderQuota]
    private let indices: [String: Int]

    package init(_ rows: [HubTaskSummary] = []) {
        tasks = rows.sorted {
            if $0.priority != $1.priority { return $0.priority > $1.priority }
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id < $1.id
        }
        indices = Dictionary(uniqueKeysWithValues: tasks.enumerated().map { ($1.id, $0) })
        var quotas: [ProviderID: ProviderQuota] = [:]
        for task in tasks {
            for attempt in task.attempts {
                guard let quota = attempt.quota else { continue }
                if let current = quotas[quota.provider], current.observedAt >= quota.observedAt { continue }
                quotas[quota.provider] = quota
            }
        }
        recordedQuotas = quotas
    }

    package subscript(_ id: String) -> HubTaskSummary? { indices[id].map { tasks[$0] } }

    package func usage(now: Date = Date()) -> [ProviderID: ProviderUsage] {
        StrategyRules.providerUsage(in: tasks, now: now)
    }

    package func usageOverview() -> UsageOverview { UsageOverview.summarize(tasks) }
}
