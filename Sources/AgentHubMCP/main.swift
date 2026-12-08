import Foundation
import HubKit

/// An MCP server over stdio that forwards to the running Agent Hub desktop app. Any MCP client (Codex,
/// Antigravity/Gemini, others) can start tasks on the desktop's engine and read their progress and result.
/// The app does the work under its own accounts, permissions and budgets; this process only relays.

let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    return arguments[i + 1]
}

/// The socket of the running desktop app: an explicit data directory, else the release app, else a development build.
func socketURL() throws -> URL {
    if let dir = option("--data-dir") { return HubPaths.bridgeSocket(dataDirectory: URL(fileURLWithPath: dir, isDirectory: true)) }
    var environment = ProcessInfo.processInfo.environment
    if environment["AGENTHUB_DATA_DIR"]?.isEmpty == false {
        return HubPaths.bridgeSocket(dataDirectory: try HubPaths.dataDirectory(environment: environment, development: false))
    }
    environment["AGENTHUB_DATA_DIR"] = nil
    let candidates = try [false, true].map { HubPaths.bridgeSocket(dataDirectory: try HubPaths.dataDirectory(environment: environment, development: $0)) }
    return candidates.first { FileManager.default.fileExists(atPath: $0.path) } ?? candidates[0]
}

var clientName = option("--client") ?? "mcp"

let tools: [[String: Any]] = [
    ["name": "agenthub_list_projects",
     "description": "列出 Agent Hub 中已登记的项目（名称、ID、路径）。派单前用它确认项目。",
     "inputSchema": ["type": "object", "properties": [String: Any]()]],
    ["name": "agenthub_list_presets",
     "description": "列出 Agent Hub 的工作流预设，例如 Web Fullstack（Planner 拆分、前端与后端并行、联调、独立终审）。",
     "inputSchema": ["type": "object", "properties": [String: Any]()]],
    ["name": "agenthub_preview_task",
     "description": "只预览、不启动：返回这次派单的目标、参考文件、每一步的执行者与模型、依赖、写入范围、验收命令和终审规则。不会启动 worker 或调用模型。返回的 digest 可在派单时传入，确保按预览的配置执行。",
     "inputSchema": ["type": "object", "required": ["project", "goal"], "properties": [
        "project": ["type": "string", "description": "项目名称、ID 或本地 Git 仓库的绝对路径"],
        "goal": ["type": "string", "description": "任务目标，按用户原话写清楚"],
        "preset": ["type": "string", "description": "预设名称，例如 Web Fullstack。用户说“全栈预设”时用它"],
        "acceptance": ["type": "array", "items": ["type": "string"], "description": "可选的验收条件"]]]],
    ["name": "agenthub_dispatch_task",
     "description": "在 Agent Hub 桌面端创建并启动任务，由桌面端的同一套引擎、账号和预算执行。返回任务 ID。同一请求重复提交只会得到同一个任务（deduplicated=true）。之后用 agenthub_wait_task 等待进度和结果，并把任务 ID、阻塞原因和最终结果告诉用户。",
     "inputSchema": ["type": "object", "required": ["project", "goal"], "properties": [
        "project": ["type": "string", "description": "项目名称、ID 或本地 Git 仓库的绝对路径（未登记的仓库会自动导入）"],
        "goal": ["type": "string", "description": "任务目标"],
        "preset": ["type": "string", "description": "预设名称，例如 Web Fullstack"],
        "acceptance": ["type": "array", "items": ["type": "string"]],
        "conversation": ["type": "string", "description": "当前对话或会话的 ID（如已知），用于把结果对应回本对话"],
        "request_key": ["type": "string", "description": "可选的幂等键。想再次运行完全相同的目标时换一个新值"],
        "preview_digest": ["type": "string", "description": "可选：agenthub_preview_task 返回的 digest。配置自预览后变化时会拒绝派单"]]]],
    ["name": "agenthub_get_task",
     "description": "读取任务当前状态：步骤进度、是否阻塞及原因、检查与审查结论、交付分支、提交和改动文件。",
     "inputSchema": ["type": "object", "required": ["task_id"], "properties": ["task_id": ["type": "string"]]]],
    ["name": "agenthub_wait_task",
     "description": "等待任务结束或需要用户处理（最多 timeout_seconds 秒，默认 45，最大 110），然后返回与 agenthub_get_task 相同的内容。未结束时可再次调用。",
     "inputSchema": ["type": "object", "required": ["task_id"], "properties": [
        "task_id": ["type": "string"], "timeout_seconds": ["type": "number"]]]],
]

/// MCP tool annotations: everything except dispatch only reads, so clients that auto-approve read-only tools
/// need the user's approval only for starting work.
let annotatedTools: [[String: Any]] = tools.map { tool in
    var copy = tool
    let name = tool["name"] as? String ?? ""
    copy["annotations"] = name == "agenthub_dispatch_task"
        ? ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false]
        : ["readOnlyHint": true, "openWorldHint": false]
    return copy
}

func bridgeParams(_ arguments: [String: Any]) -> [String: BridgeValue] {
    var result: [String: BridgeValue] = [:]
    for (key, value) in arguments {
        if let s = value as? String { result[key] = .string(s) }
        else if let n = value as? NSNumber { result[key] = .number(n.doubleValue) }
        else if let list = value as? [Any] { result[key] = .array(list.map { .string("\($0)") }) }
    }
    return result
}

func summary(_ value: Any) -> String {
    guard let object = value as? [String: Any], let id = object["taskID"] as? String else { return "" }
    var line = "任务 \(id) · 状态 \(object["state"] ?? "")"
    if object["deduplicated"] as? Bool == true { line += " · 重复请求，已返回原任务" }
    if object["blocked"] as? Bool == true { line += "\n阻塞原因：\(object["blockedCode"] ?? "")\n\(object["blockedReason"] ?? "")" }
    if object["finished"] as? Bool == true {
        line += "\n结果：\(object["summary"] ?? "")"
        if let branch = object["branch"] as? String { line += "\n分支 \(branch) · 提交 \(object["snapshot"] ?? "")" }
        if let files = object["changedFiles"] as? [String], !files.isEmpty { line += "\n改动文件：" + files.joined(separator: ", ") }
    }
    return line + "\n\n"
}

func callTool(_ name: String, _ args: [String: Any]) -> (String, Bool) {
    let method: String
    var params = bridgeParams(args)
    switch name {
    case "agenthub_list_projects": method = "projects"
    case "agenthub_list_presets": method = "presets"
    case "agenthub_preview_task": method = "preview"
    case "agenthub_dispatch_task": method = "dispatch"; params["client"] = .string(clientName)
    case "agenthub_get_task": method = "status"
    case "agenthub_wait_task": method = "wait"
    default: return ("未知工具：\(name)", true)
    }
    do {
        let wait = (args["timeout_seconds"] as? NSNumber)?.doubleValue ?? 45
        let response = try HubBridgeClient.call(BridgeRequest(method: method, params: params), socket: try socketURL(),
                                                timeout: method == "wait" ? min(110, wait) + 15 : 120)
        if let error = response.error { return (error, true) }
        let value = response.result?.any ?? NSNull()
        let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed])
        return (summary(value) + String(decoding: data, as: UTF8.self), false)
    } catch {
        return (error.localizedDescription, true)
    }
}

func send(_ object: [String: Any]) {
    guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
    data.append(0x0A)
    FileHandle.standardOutput.write(data)
}

while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty, let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
          let method = message["method"] as? String else { continue }
    let id = message["id"]
    let params = message["params"] as? [String: Any] ?? [:]
    func reply(_ result: [String: Any]) { if let id { send(["jsonrpc": "2.0", "id": id, "result": result]) } }
    switch method {
    case "initialize":
        if let info = params["clientInfo"] as? [String: Any], let name = info["name"] as? String, option("--client") == nil { clientName = name }
        reply(["protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
               "capabilities": ["tools": ["listChanged": false]],
               "serverInfo": ["name": "agenthub", "version": "0.2.0"],
               "instructions": "Agent Hub 派单入口：用 agenthub_dispatch_task 在桌面端启动任务，再用 agenthub_wait_task 取回进度、阻塞原因和最终结果。"])
    case "ping": reply([:])
    case "tools/list": reply(["tools": annotatedTools])
    case "tools/call":
        let name = params["name"] as? String ?? ""
        let (text, isError) = callTool(name, params["arguments"] as? [String: Any] ?? [:])
        reply(["content": [["type": "text", "text": text]], "isError": isError])
    default:
        if id != nil { send(["jsonrpc": "2.0", "id": id!, "error": ["code": -32601, "message": "Method not found: \(method)"]]) }
    }
}
