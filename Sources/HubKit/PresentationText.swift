import Foundation
import HubProviders

public enum HubPresentation {
    public static func roleTitle(_ role: String) -> String {
        switch role {
        case "lead": return "负责人"
        case "frontend": return "前端"
        case "backend": return "后端"
        case "test": return "测试"
        case "review": return "审查"
        case "task": return "任务负责人"
        default: return role
        }
    }

    public static func verificationStateTitle(_ state: VerificationState) -> String {
        switch state {
        case .passed: return "已通过"
        case .failed: return "未通过"
        case .notRun: return "未运行"
        case .blocked: return "受阻"
        case .notApplicable: return "不适用"
        case .waived: return "已豁免"
        }
    }

    public static func attentionTitle(_ code: String) -> String {
        switch code {
        case "connection_required": return "请配置可用连接"
        case "role_unavailable": return "请为角色指定可用连接"
        case "resume_required", "interrupted": return "执行已中断，可从检查点继续"
        case "planning_question": return "请回答计划中的问题"
        case "manual_acceptance": return "请确认人工验收项"
        case "merge_conflict": return "请处理合并冲突"
        case "verification_blocked": return "验证受阻，请查看验证记录"
        case "verification_unstable": return "验证过程中源文件多次发生变化"
        case "time_budget": return "已用完任务时限"
        case "attempt_budget": return "已达到尝试次数上限"
        case "repair_budget": return "已达到修复次数上限"
        case "cost_threshold": return "请核对费用和支出上限"
        case "no_progress": return "多次修复后仍出现同一验证错误"
        case "invalid_plan": return "计划未通过校验"
        case "review_blocked": return "审查者需要你补充信息"
        case "review_budget": return "审查轮数已用完，仍有必改问题"
        case "review_no_progress": return "修改后审查意见没有变化"
        case "review_protocol": return "审查结论无法解析"
        case "final_review_unconfirmed": return "终稿待确认"
        case "step_check_failed": return "步骤验收未通过"
        case "write_scope": return "有更改超出了分配的写入范围"
        case "checkpoint": return "无法保存工作树检查点"
        case "process_incomplete": return "子进程输出未收齐，请检查本次执行"
        case "authentication": return "连接身份验证失败"
        case "quota": return "服务额度受限"
        case "network": return "网络连接失败"
        case "permission": return "操作权限不足"
        case "path_mistyped": return "作者抄错了工作区路径"
        case "protocolError": return "CLI 返回了无法识别的事件"
        case "incompatible": return "CLI 版本不兼容"
        case "waiting": return "CLI 正在等待输入"
        case "cancelled": return "执行已取消"
        case "execution", "execution_error": return "执行失败，请查看本次尝试的记录"
        case "runtime_error": return "任务调度失败，请查看工作区详情"
        default: return code
        }
    }

    /// Check names are durable identifiers. Localize the Hub's labels at display time.
    public static func verificationTitle(_ name: String) -> String {
        let baseline = "Baseline · "
        let manual = "Human · "
        let review = "Review · Round "
        if name.hasPrefix(review) { return "交叉审查 · 第 \(name.dropFirst(review.count)) 轮" }
        if name.hasPrefix(manual) {
            return "人工验收 · " + name.dropFirst(manual.count)
        }
        let isBaseline = name.hasPrefix(baseline)
        let command = isBaseline ? String(name.dropFirst(baseline.count)) : name
        return (isBaseline ? "基线 · " : "") + commandTitle(command)
    }

    private static func commandTitle(_ name: String) -> String {
        switch name {
        case "Swift build": return "Swift 构建"
        case "Swift tests": return "Swift 测试"
        case "Cargo tests": return "Cargo 测试"
        case "Python unit tests": return "Python 单元测试"
        case "Python syntax": return "Python 语法检查"
        case "HTML entry and local assets": return "HTML 入口与本地资源"
        default:
            if name.hasPrefix("Check ") {
                let suffix = name.dropFirst("Check ".count)
                if let separator = suffix.range(of: " · "),
                   let index = Int(suffix[..<separator.lowerBound]), index > 0 {
                    return "检查 " + suffix
                }
            }
            return name
        }
    }
}

extension HubPresentation {
    /// "1.2 万" style token counts.
    public static func tokens(_ value: Int) -> String {
        value >= 10_000 ? String(format: "%.1f 万", Double(value) / 10_000) : "\(value)"
    }

    public static func windowTitle(minutes: Int?) -> String {
        guard let minutes, minutes > 0 else { return "额度窗口" }
        if minutes % 1440 == 0 { return "\(minutes / 1440) 天" }
        if minutes % 60 == 0 { return "\(minutes / 60) 小时" }
        return "\(minutes) 分钟"
    }

    /// "7 天额度已用 75%，12月3日 23:15 重置", one clause per reported window.
    /// Antigravity's windows come per model group: "Gemini 模型：7 天额度已用 21.4%…；Claude 和 GPT 模型：未使用".
    public static func quota(_ quota: ProviderQuota) -> String {
        func clause(_ window: QuotaWindow) -> String {
            var text = "\(windowTitle(minutes: window.windowMinutes))额度已用 \(percent(window.usedPercent))"
            if let reset = window.resetsAt { text += "，" + reset.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier: "zh_Hans"))) + " 重置" }
            return text
        }
        var clauses: [String] = quota.limitReached ? ["已达上限"] : []
        var groups: [(String?, [QuotaWindow])] = []
        for window in quota.windows {
            if let last = groups.indices.last, groups[last].0 == window.group { groups[last].1.append(window) } else { groups.append((window.group, [window])) }
        }
        for (group, windows) in groups {
            guard let group else { clauses += windows.map(clause); continue }
            let unused = windows.allSatisfy { $0.usedPercent == 0 && $0.resetsAt == nil }
            let body = unused ? ["未使用"] : windows.map(clause)
            clauses.append(quotaGroupTitle(group) + "：" + body[0])
            clauses += body.dropFirst()
        }
        return clauses.joined(separator: "；")
    }

    public static func quotaGroupTitle(_ group: String) -> String {
        switch group {
        case "gemini": "Gemini 模型"
        case "3p": "Claude 和 GPT 模型"
        default: group
        }
    }

    /// Whole percentages stay whole; Antigravity's fractional readings keep one decimal.
    static func percent(_ value: Double) -> String {
        abs(value - value.rounded()) < 0.05 ? "\(Int(value.rounded()))%" : String(format: "%.1f%%", value)
    }

    /// Remaining share of the tightest window, e.g. "剩 25%".
    public static func quotaLeft(_ quota: ProviderQuota) -> String {
        quota.limitReached ? "已达上限" : "剩 \(max(0, 100 - Int(quota.usedPercent.rounded())))%"
    }

    /// "上下文 4.4 万 / 47.5 万（9%）", or without a window when the CLI does not report one.
    public static func context(_ use: ContextUse) -> String {
        guard let window = use.windowTokens, let fraction = use.fraction else { return "上下文 \(tokens(use.usedTokens))（窗口大小未公开）" }
        return "上下文 \(tokens(use.usedTokens)) / \(tokens(window))（\(Int((fraction * 100).rounded()))%）"
    }
}
