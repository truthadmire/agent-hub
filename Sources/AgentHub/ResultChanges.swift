import HubGit
import SwiftUI

/// One file's part of the unified patch between the baseline and the reviewed commit.
struct FileDiff: Identifiable, Equatable, Sendable {
    var id: String { path }
    var path: String
    var lines: [Substring]
    var added = 0
    var removed = 0
    var binary = false
    var status = "M"

    /// Splits `git diff --src-prefix=a/ --dst-prefix=b/` output into per-file sections.
    static func parse(_ data: Data) -> [FileDiff] {
        let text = String(decoding: data, as: UTF8.self)
        var result: [FileDiff] = []
        var current: FileDiff?
        var inHeader = true
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") {
                if let current { result.append(current) }
                let path = line.range(of: " b/", options: .backwards).map { String(line[$0.upperBound...]) } ?? String(line.dropFirst(11))
                current = FileDiff(path: path, lines: [])
                inHeader = true
                continue
            }
            guard current != nil else { continue }
            if inHeader {
                if line.hasPrefix("@@") { inHeader = false; current?.lines.append(line) }
                else if line.hasPrefix("+++ b/") { current?.path = String(line.dropFirst(6)) }
                else if line.hasPrefix("new file") { current?.status = "A" }
                else if line.hasPrefix("deleted file") { current?.status = "D" }
                else if line.hasPrefix("rename to ") { current?.status = "R"; current?.path = String(line.dropFirst(10)) }
                else if line.hasPrefix("Binary files") || line.hasPrefix("GIT binary patch") { current?.binary = true }
                continue
            }
            if line.hasPrefix("+") { current?.added += 1 } else if line.hasPrefix("-") { current?.removed += 1 }
            current?.lines.append(line)
        }
        if let current { result.append(current) }
        for index in result.indices {
            // The patch text ends with a newline; drop the empty tail line.
            while result[index].lines.last?.isEmpty == true { result[index].lines.removeLast() }
        }
        return result
    }
}

/// File list on the left, the selected file's diff on the right.
struct ResultChanges: View {
    let snapshot: ResultSnapshot
    let service: GitWorkspaceService
    @State private var files: [FileDiff]?
    @State private var selection: String?
    @State private var error: String?

    var body: some View {
        Group {
            if let error {
                WorkspaceEmpty(icon: "exclamationmark.triangle", title: "无法读取差异", detail: error)
            } else if let files {
                if files.isEmpty {
                    WorkspaceEmpty(icon: "doc.on.doc", title: "任务分支相对基线没有已提交的改动")
                } else {
                    HStack(spacing: 0) {
                        fileList(files).frame(width: 250)
                        Rectangle().fill(HubDesign.hairline).frame(width: 0.5)
                        if let file = files.first(where: { $0.path == selection }) ?? files.first {
                            ResultFileDiff(file: file).id(file.path)
                        }
                    }
                }
            } else {
                ProgressView("读取 Git 差异…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: snapshot.head) {
            do {
                let workspace = snapshot.workspace, head = snapshot.head
                let parsed = try await Task.detached(priority: .userInitiated) {
                    FileDiff.parse(try service.diff(of: workspace, expectedHead: head))
                }.value
                guard !Task.isCancelled else { return }
                files = parsed
                if selection == nil || !parsed.contains(where: { $0.path == selection }) { selection = parsed.first?.path }
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    private func fileList(_ files: [FileDiff]) -> some View {
        List(selection: $selection) {
            Section {
                ForEach(files) { file in
                    HStack(spacing: 6) {
                        Text(file.status).font(.caption.monospaced().weight(.semibold))
                            .foregroundStyle(file.status == "A" ? HubDesign.green : file.status == "D" ? HubDesign.red : HubDesign.muted)
                            .frame(width: 12)
                        VStack(alignment: .leading, spacing: 1) {
                            Text((file.path as NSString).lastPathComponent).lineLimit(1)
                            let folder = (file.path as NSString).deletingLastPathComponent
                            if !folder.isEmpty { Text(folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
                        }
                        Spacer(minLength: 4)
                        if file.binary { Text("二进制").font(.caption2).foregroundStyle(.secondary) }
                        else {
                            Text("+\(file.added)").foregroundStyle(HubDesign.green)
                            + Text(" −\(file.removed)").foregroundStyle(HubDesign.red)
                        }
                    }
                    .font(.callout.monospacedDigit())
                    .help(file.path)
                    .tag(file.path)
                    .contextMenu { Button("复制路径") { ResultFileAction.copy(file.path) } }
                }
            } header: {
                let added = files.reduce(0) { $0 + $1.added }, removed = files.reduce(0) { $0 + $1.removed }
                Text("\(files.count) 个文件 · +\(added) −\(removed)").monospacedDigit()
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(HubDesign.canvas)
    }
}

private struct ResultFileDiff: View {
    let file: FileDiff
    private static let limit = 5_000

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(file.path).font(.callout.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button { ResultFileAction.copy(file.lines.joined(separator: "\n")) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("复制此文件的差异")
            }.padding(.horizontal, 14).padding(.vertical, 9)
            .background(HubDesign.sheet)
            Rectangle().fill(HubDesign.hairline).frame(height: 0.5)
            if file.binary {
                WorkspaceEmpty(icon: "doc", title: "二进制文件", detail: "二进制内容不在此显示。可导出补丁或在编辑器中查看。")
                    .frame(maxHeight: .infinity)
            } else {
                GeometryReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(numbered.enumerated()), id: \.offset) { _, entry in
                            DiffLine(line: entry.line, old: entry.old, new: entry.new)
                        }
                        if file.lines.count > Self.limit {
                            Text("此文件差异较长，仅显示前 \(Self.limit) 行。导出补丁可查看全部。")
                                .font(.caption).foregroundStyle(.secondary).padding(10)
                        }
                    }.padding(.vertical, 6)
                    // Row tints span the visible width even when every line is short.
                    .frame(minWidth: proxy.size.width, alignment: .leading)
                }
                }
                .background(HubDesign.sheet)
            }
        }
    }

    /// Old and new line numbers for each patch line, read from the hunk headers.
    private var numbered: [(line: Substring, old: Int?, new: Int?)] {
        var old = 0, new = 0
        return file.lines.prefix(Self.limit).map { line in
            if line.hasPrefix("@@") {
                let numbers = line.split(separator: " ").dropFirst().prefix(2).map { part in
                    Int(part.dropFirst().split(separator: ",").first ?? "") ?? 1
                }
                old = numbers.first ?? 1; new = numbers.dropFirst().first ?? 1
                return (line, nil, nil)
            }
            switch line.first {
            case "+": new += 1; return (line, nil, new - 1)
            case "-": old += 1; return (line, old - 1, nil)
            case "\\": return (line, nil, nil)
            default: old += 1; new += 1; return (line, old - 1, new - 1)
            }
        }
    }
}

private struct DiffLine: View {
    let line: Substring
    let old: Int?
    let new: Int?

    var body: some View {
        let kind = line.first
        let tint: Color = kind == "+" ? HubDesign.green : kind == "-" ? HubDesign.red : kind == "@" ? HubDesign.muted : .clear
        HStack(spacing: 0) {
            Group {
                Text(old.map(String.init) ?? "").frame(width: 40, alignment: .trailing)
                Text(new.map(String.init) ?? "").frame(width: 40, alignment: .trailing)
            }
            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
            .padding(.vertical, 1)
            Text(verbatim: line.isEmpty ? " " : String(kind == "@" ? line : line.dropFirst().isEmpty ? " " : line.dropFirst()))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(kind == "@" ? HubDesign.muted : kind == "\\" ? HubDesign.muted : HubDesign.ink)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.leading, 6).padding(.vertical, 1)
                .overlay(alignment: .leading) {
                    Text(kind == "+" ? "+" : kind == "-" ? "−" : "").font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(tint).offset(x: -6)
                }
                .padding(.leading, 14)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(kind == "@" ? tint.opacity(0.06) : tint.opacity(0.11))
        .background(alignment: .leading) {
            Rectangle().fill(Color.primary.opacity(0.025)).frame(width: 84)
        }
    }
}
