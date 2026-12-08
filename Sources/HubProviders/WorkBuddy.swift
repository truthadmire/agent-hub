import Foundation

/// WorkBuddy has no command line or public API of its own. Its desktop app runs the CodeBuddy Code CLI in a
/// sidecar, and ships that CLI inside the app bundle. Agent Hub drives the same CLI headlessly
/// (`-p --output-format stream-json`), preferring the copy inside WorkBuddy so it uses the desktop app's account,
/// and falling back to a CodeBuddy Code CLI on PATH (`npm i -g @tencent-ai/codebuddy-code`).
///
/// The contract below follows two integrations that were checked against the real CLI: OpenAgents
/// (openagents-org/openagents#654, CodeBuddy Code 2.142.0) and Codync (leepokai/Codync#215, WorkBuddy 5.8.3).
/// It has not been run against WorkBuddy on this machine yet.
public enum WorkBuddyCLI {
    /// The international build is `WorkBuddy AI`; the one for mainland China is `WorkBuddy`.
    static let appNames = ["WorkBuddy.app", "WorkBuddy AI.app"]
    static let bundledCLI = "Contents/Resources/app.asar.unpacked/cli/bin/codebuddy"

    /// The bundled CLI, when WorkBuddy is installed. A `codebuddy` on PATH is CodeBuddy Code's own install.
    static func bundledPaths(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        let roots = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        return roots.flatMap { root in appNames.map { root.appendingPathComponent($0).appendingPathComponent(bundledCLI) } }
    }

    public static func isBundled(_ executable: URL) -> Bool {
        let path = executable.path
        return appNames.contains { path.hasSuffix("/\($0)/\(bundledCLI)") }
    }

    /// The desktop app ships only its lite bundle; without this the CLI looks for a headless bundle that is not
    /// in the app and exits at once. Updates, telemetry and error reports are turned off for an unattended run:
    /// a self-update mid-run would change the stream this decoder reads.
    static func environment(for executable: URL) -> [String: String] {
        var env = ["DISABLE_AUTOUPDATER": "1", "DISABLE_TELEMETRY": "1", "DISABLE_ERROR_REPORTING": "1"]
        if isBundled(executable) { env["CODEBUDDY_FORCE_LITE_WB_BUNDLE"] = "1" }
        return env
    }

    /// Tools that would stall a run nobody is watching (asking a question), or reach the user's own accounts
    /// (WeChat, WeCom, push) or schedule work outside the task.
    static let disallowedTools = ["AskUserQuestion", "AskUserForStructuredInput", "WeChatReply", "WeComReply",
                                  "PushNotification", "CronCreate", "CronDelete", "CronList"]

    /// Older releases have no stream-json contract.
    static let minimumVersion = [2, 0, 0]

    static func version(_ output: String) -> String? {
        guard let range = output.range(of: #"\b\d+\.\d+\.\d+\b"#, options: .regularExpression) else { return nil }
        return String(output[range])
    }

    static func supported(_ version: String) -> Bool {
        let parts = version.split(separator: ".").compactMap { Int($0) }
        return parts.lexicographicallyPrecedes(minimumVersion) == false
    }

    /// Where a `/login` from a CodeBuddy Code CLI leaves its session. Only whether a file exists is read.
    static func hasLoginFile(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let folder = home.appendingPathComponent("Library/Application Support/CodeBuddyExtension/Data/Public/auth")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return files.contains { !$0.hasPrefix(".") }
    }

    /// `errors_info[].category` on a failed result frame. The CLI's own error text is localized (Chinese on a
    /// China-site account), so the category is read instead of the words.
    static func failure(category: String) -> ProviderFailureKind? {
        switch category {
        case "auth": .authentication
        case "quota": .quota
        case "network": .network
        case "model_service": .execution
        default: nil
        }
    }
}
