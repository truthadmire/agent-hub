import HubGit
import HubKit
import SwiftUI

// MARK: - Work mode

/// How results are presented. Writing work is reviewed as documents and tracked changes;
/// coding work as files and line diffs. Stored on the project so the engine words its work orders to match.
typealias WorkMode = HubWorkMode

extension HubWorkMode: Identifiable {
    public var id: Self { self }
    var title: String {
        switch self { case .auto: return "自动判断"; case .code: return "编程"; case .text: return "文字" }
    }
}

/// Counts written characters, not whitespace, so Chinese and English edits read the same way.
enum ProseCount {
    static func characters(_ text: some StringProtocol) -> Int {
        text.reduce(0) { $0 + ($1.isWhitespace || $1.isPunctuation ? 0 : 1) }
    }

    static func change(_ files: [FileDiff]) -> (added: Int, removed: Int) {
        var added = 0, removed = 0
        for file in files where !file.binary {
            for line in file.lines {
                if line.hasPrefix("+") { added += characters(line.dropFirst()) }
                else if line.hasPrefix("-") { removed += characters(line.dropFirst()) }
            }
        }
        return (added, removed)
    }

    static func label(_ count: Int) -> String {
        count >= 10_000 ? String(format: "%.1f 万字", Double(count) / 10_000) : "\(count) 字"
    }
}

// MARK: - Document model

/// One block of the new document, with the baseline text it replaced when it changed.
struct DocBlock: Identifiable, Equatable {
    enum Kind: Equatable { case heading(Int), paragraph, item(String), quote, code, rule, deleted }
    let id: Int
    var kind: Kind
    var text: String
    var old: String?
    var changed: Bool { old != nil }
}

enum DocModel {
    private static let heading = #"^#{1,6}\s+"#
    private static let item = #"^([-*+]|\d+[.)])\s+"#

    /// Removes the block marker so headings, list items and quotes compare by their words.
    static func content(_ line: String, _ kind: DocBlock.Kind) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        switch kind {
        case .heading: return trimmed.replacingOccurrences(of: heading, with: "", options: .regularExpression)
        case .item: return trimmed.replacingOccurrences(of: item, with: "", options: .regularExpression)
        case .quote: return String(trimmed.drop(while: { $0 == ">" || $0 == " " }))
        default: return line
        }
    }

    /// Inline Markdown markers would show up as noise in tracked changes.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "").replacingOccurrences(of: "`", with: "")
    }

    private static func segment(_ lines: [String], markdown: Bool) -> [(DocBlock.Kind, Range<Int>)] {
        var result: [(DocBlock.Kind, Range<Int>)] = []
        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.isEmpty { i += 1; continue }
            if markdown && line.hasPrefix("```") {
                var j = i + 1
                while j < lines.count && !lines[j].trimmingCharacters(in: .whitespaces).hasPrefix("```") { j += 1 }
                result.append((.code, i..<min(j + 1, lines.count))); i = j + 1; continue
            }
            if markdown, let match = line.range(of: heading, options: .regularExpression) {
                result.append((.heading(line[match].filter { $0 == "#" }.count), i..<i + 1)); i += 1; continue
            }
            if markdown && ["---", "***", "___"].contains(line) { result.append((.rule, i..<i + 1)); i += 1; continue }
            if markdown, let match = line.range(of: item, options: .regularExpression) {
                let marker = line[match].trimmingCharacters(in: .whitespaces)
                result.append((.item(marker.first?.isNumber == true ? marker : "•"), i..<i + 1)); i += 1; continue
            }
            if markdown && line.hasPrefix(">") { result.append((.quote, i..<i + 1)); i += 1; continue }
            var j = i + 1
            while j < lines.count {
                let next = lines[j].trimmingCharacters(in: .whitespaces)
                if next.isEmpty || (markdown && (next.hasPrefix("#") || next.hasPrefix(">") || next.hasPrefix("```")
                    || next.range(of: item, options: .regularExpression) != nil)) { break }
                j += 1
            }
            result.append((.paragraph, i..<j)); i = j
        }
        return result
    }

    static func build(text: String, diff: FileDiff, markdown: Bool) -> [DocBlock] {
        let lines = text.components(separatedBy: "\n")
        var added = Set<Int>()
        var removed: [Int: [String]] = [:]
        if diff.status != "A" {
            var index = 0
            for line in diff.lines {
                if line.hasPrefix("@@") {
                    if let match = line.range(of: #"\+(\d+)"#, options: .regularExpression), let start = Int(line[match].dropFirst()) {
                        index = max(0, start - 1)
                    }
                    continue
                }
                if line.hasPrefix("\\") { continue }
                if line.hasPrefix("+") { added.insert(index); index += 1 }
                else if line.hasPrefix("-") { removed[index, default: []].append(String(line.dropFirst())) }
                else { index += 1 }
            }
        }
        var placed: [(Int, DocBlock)] = []
        var claimed = Set<Int>()
        for (kind, range) in segment(lines, markdown: markdown) {
            let body = range.map { content(lines[$0], kind) }.joined(separator: "\n")
            let touched = range.contains(where: { added.contains($0) || removed[$0] != nil })
            var old: String?
            if touched {
                var before: [String] = []
                for i in range {
                    before += (removed[i] ?? []).map { content($0, kind) }
                    if !added.contains(i) { before.append(content(lines[i], kind)) }
                    claimed.insert(i)
                }
                old = before.joined(separator: "\n")
            }
            let text = kind == .code ? range.dropFirst().dropLast().map { lines[$0] }.joined(separator: "\n") : body
            placed.append((range.lowerBound, DocBlock(id: 0, kind: kind, text: text, old: old)))
        }
        // Removed passages that no longer sit inside any block were whole paragraphs taken out.
        for (anchor, lost) in removed where !claimed.contains(anchor) {
            let words = lost.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if !words.isEmpty { placed.append((anchor, DocBlock(id: 0, kind: .deleted, text: "", old: words.joined(separator: "\n")))) }
        }
        return placed.sorted { $0.0 < $1.0 || ($0.0 == $1.0 && $0.1.kind == .deleted) }
            .enumerated().map { offset, entry in DocBlock(id: offset, kind: entry.1.kind, text: entry.1.text, old: entry.1.old) }
    }
}

// MARK: - Document workspace

/// Writing results as a page on a desk: the finished text first, tracked changes on demand,
/// review notes in the margin beside the passages they point at, and a focus mode.
struct ResultDocuments: View {
    let snapshot: ResultSnapshot
    let service: GitWorkspaceService
    let task: HubTask
    @EnvironmentObject private var hub: HubController
    @AppStorage("reading.revisions") private var showRevisions = false
    @AppStorage("reading.serif") private var serif = false
    @AppStorage("reading.size") private var size = 16.0
    @AppStorage("reading.notes") private var notesFilter = IssueFilter.open.rawValue
    @State private var files: [FileDiff]?
    @AppStorage private var selection: String
    @State private var error: String?

    init(snapshot: ResultSnapshot, service: GitWorkspaceService, task: HubTask) {
        self.snapshot = snapshot
        self.service = service
        self.task = task
        // Remember which document was being read, per task.
        _selection = AppStorage(wrappedValue: "", "workspace.\(snapshot.workspace.taskID.uuidString).document")
    }

    private var filter: IssueFilter { IssueFilter(rawValue: notesFilter) ?? .open }

    var body: some View {
        Group {
            if let error {
                WorkspaceEmpty(icon: "exclamationmark.triangle", title: "无法读取文稿", detail: error)
            } else if let files {
                if files.isEmpty {
                    WorkspaceEmpty(icon: "doc.text", title: "任务分支相对基线没有改动")
                } else {
                    let file = files.first(where: { $0.path == selection }) ?? files[0]
                    let entries = task.reviewIssues.filter { $0.issue.path == nil || $0.issue.path == file.path }
                    DocumentPage(snapshot: snapshot, file: file, revisions: showRevisions, serif: serif, size: size,
                                 task: task, notes: entries.filter { filter.includes($0.status) })
                        .id(file.path)
                        .overlay(alignment: .top) { toolbar(files, current: file, entries: entries).padding(.top, 12) }
                }
            } else {
                ProgressView("读取文稿…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HubDesign.canvas)
        .onExitCommand { if hub.readingFocus { hub.readingFocus = false } }
        .onDisappear { hub.readingFocus = false }
        .task(id: snapshot.head) {
            do {
                let workspace = snapshot.workspace, head = snapshot.head
                let parsed = try await Task.detached(priority: .userInitiated) {
                    FileDiff.parse(try service.diff(of: workspace, expectedHead: head))
                }.value
                guard !Task.isCancelled else { return }
                let ordered = parsed.filter { WorkMode.isProse($0.path) } + parsed.filter { !WorkMode.isProse($0.path) }
                files = ordered
                if !ordered.contains(where: { $0.path == selection }) { selection = ordered.first?.path ?? "" }
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    private func title(_ file: FileDiff) -> String {
        ((file.path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// A floating bar over the page, so the text keeps the full height of the window.
    private func toolbar(_ files: [FileDiff], current: FileDiff, entries: [ReviewIssueEntry]) -> some View {
        HStack(spacing: 12) {
            if files.count > 1 && files.count <= 5 {
                HubSegments(items: files.map { ($0.path, title($0)) }, selection: current.path) { selection = $0 }
            } else if files.count > 5 {
                Picker("文稿", selection: Binding(get: { current.path }, set: { selection = $0 })) {
                    ForEach(files) { Text(title($0)).tag($0.path) }
                }.labelsHidden().fixedSize().controlSize(.small)
            } else {
                Label(title(current), systemImage: "doc.text").font(.callout.weight(.medium)).labelStyle(.titleAndIcon)
            }
            let change = ProseCount.change([current])
            if !current.binary {
                (Text("+\(ProseCount.label(change.added))").foregroundStyle(HubDesign.green)
                 + Text("  −\(ProseCount.label(change.removed))").foregroundStyle(HubDesign.red))
                    .font(.caption.monospacedDigit())
            }
            separator
            Toggle(isOn: $showRevisions) { Label("修订", systemImage: "pencil.line") }
                .toggleStyle(.button).buttonStyle(.borderless)
                .foregroundStyle(showRevisions ? HubDesign.accent : HubDesign.muted)
                .help("在稿子上标出删改的字词")
            if !entries.isEmpty {
                Menu {
                    Picker("批注", selection: $notesFilter) {
                        ForEach(IssueFilter.allCases) { option in
                            let count = entries.filter { option.includes($0.status) }.count
                            Text(option == .hidden ? option.title : "\(option.title) \(count)").tag(option.rawValue)
                        }
                    }.pickerStyle(.inline)
                } label: {
                    let open = entries.filter { $0.status == .open }.count
                    Label(open > 0 ? "批注 \(open)" : "批注", systemImage: "text.bubble")
                }
                .menuStyle(.borderlessButton).fixedSize()
                .foregroundStyle(filter == .hidden ? HubDesign.muted : HubDesign.accent)
                .help("在页边显示交叉审查的意见")
            }
            Menu {
                Picker("字体", selection: $serif) {
                    Text("宋体").tag(true)
                    Text("苹方").tag(false)
                }.pickerStyle(.inline)
                Picker("字号", selection: $size) {
                    Text("小").tag(14.0); Text("中").tag(16.0); Text("大").tag(19.0)
                }.pickerStyle(.inline)
            } label: { Text("Aa").font(.callout.weight(.medium)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("阅读字体与字号")
            Button { hub.readingFocus.toggle() } label: {
                Image(systemName: hub.readingFocus ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(.borderless)
            .help(hub.readingFocus ? "退出专注阅读（Esc）" : "专注阅读：收起列表和任务信息")
            .accessibilityLabel(hub.readingFocus ? "退出专注阅读" : "专注阅读")
        }
        .controlSize(.small)
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.16), radius: 20, y: 12)
    }

    private var separator: some View { Rectangle().fill(HubDesign.hairline).frame(width: 0.5, height: 16) }
}

/// The sheet of paper: blocks in reading typography, change bars and review notes in the margins,
/// the outline at the left edge of the desk.
private struct DocumentPage: View {
    let snapshot: ResultSnapshot
    let file: FileDiff
    let revisions: Bool
    let serif: Bool
    let size: Double
    let task: HubTask
    let notes: [ReviewIssueEntry]
    @State private var blocks: [DocBlock]?
    @State private var characters = 0
    @State private var problem: String?
    nonisolated private static let limit = 2_000_000

    private var markdown: Bool { ["md", "markdown", "mdx"].contains((file.path as NSString).pathExtension.lowercased()) }

    var body: some View {
        GeometryReader { proxy in
            Group {
                if let problem {
                    WorkspaceEmpty(icon: "doc", title: problem)
                } else if let blocks {
                    layout(blocks, width: proxy.size.width)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        // Keyed by the snapshot and the file's diff: a later revision or a reverified edit keeps the same
        // path, and the page must rebuild its text instead of showing the previous version.
        .task(id: LoadKey(head: snapshot.head, file: file)) {
            problem = nil
            if file.status == "D" { blocks = nil; problem = "这篇文稿在任务中被删除"; return }
            if file.binary { blocks = nil; problem = "二进制文件无法在此阅读"; return }
            let url = snapshot.workspace.path.appendingPathComponent(file.path)
            let file = file, markdown = markdown
            let loaded = await Task.detached(priority: .userInitiated) { () -> ([DocBlock], Int)? in
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count <= Self.limit,
                      let text = String(data: data, encoding: .utf8) else { return nil }
                return (DocModel.build(text: text, diff: file, markdown: markdown), ProseCount.characters(text))
            }.value
            guard !Task.isCancelled else { return }
            if let loaded { blocks = loaded.0; characters = loaded.1 } else { blocks = nil; problem = "无法读取，文件可能过大或不是 UTF-8 文本" }
        }
    }

    private struct LoadKey: Equatable {
        let head: String
        let file: FileDiff
    }

    // MARK: Layout

    private static let notesWidth: CGFloat = 268
    private static let outlineWidth: CGFloat = 190

    /// Places each note beside the first block whose text contains its anchor; the rest go to the top.
    private func placement(_ blocks: [DocBlock]) -> (byBlock: [Int: [ReviewIssueEntry]], loose: [ReviewIssueEntry]) {
        var byBlock: [Int: [ReviewIssueEntry]] = [:]
        var loose: [ReviewIssueEntry] = []
        for entry in notes {
            let anchor = entry.issue.anchor?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !anchor.isEmpty, let block = blocks.first(where: { $0.kind != .deleted && DocModel.plain($0.text).contains(anchor) }) {
                byBlock[block.id, default: []].append(entry)
            } else { loose.append(entry) }
        }
        return (byBlock, loose)
    }

    private func layout(_ blocks: [DocBlock], width: CGFloat) -> some View {
        let outline = blocks.filter { if case .heading = $0.kind { return true }; return false }
        let wantsNotes = !notes.isEmpty
        let notesFit = wantsNotes && width >= 1000
        let room = width - 48 - (notesFit ? Self.notesWidth + 20 : 0)
        let showOutline = outline.count >= 2 && room - Self.outlineWidth - 24 >= 560
        let paper = min(760, max(420, room - (showOutline ? Self.outlineWidth + 24 : 0)))
        let placed = placement(blocks)
        return ScrollViewReader { reader in
            ScrollView {
                HStack(alignment: .top, spacing: 24) {
                    if showOutline { outlineView(blocks, reader: reader).frame(width: Self.outlineWidth).padding(.top, 36) }
                    VStack(alignment: .leading, spacing: 0) {
                        row(id: -1, paper: paper, notes: placed.loose, notesFit: notesFit, loose: true) { pageHeader }
                        ForEach(blocks) { block in
                            row(id: block.id, paper: paper, notes: placed.byBlock[block.id] ?? [], notesFit: notesFit) {
                                blockView(block, anchors: placed.byBlock[block.id] ?? [])
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .overlay(alignment: .leading) { changeBar(block) }
                            }.id(block.id)
                        }
                        row(id: -2, paper: paper, notes: [], notesFit: notesFit) { Color.clear.frame(height: 40) }
                    }
                    .background(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: HubDesign.radiusLG, style: .continuous).fill(HubDesign.sheet)
                            .frame(width: paper).frame(maxHeight: .infinity)
                    }
                }
                .padding(.top, 64).padding(.bottom, 40).padding(.horizontal, 24)
                .frame(maxWidth: .infinity)
                .textSelection(.enabled)
            }
        }
    }

    /// One band of the page: the text on the paper, its notes in the margin outside it.
    private func row<Content: View>(id: Int, paper: CGFloat, notes: [ReviewIssueEntry], notesFit: Bool, loose: Bool = false,
                                    @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                content()
                if !notesFit && !notes.isEmpty {
                    ForEach(notes) { MarginNote(task: task, entry: $0, loose: loose) }
                }
            }
            .padding(.horizontal, 64).padding(.vertical, size * 0.42)
            .frame(width: paper, alignment: .leading)
            if notesFit {
                VStack(alignment: .leading, spacing: 8) {
                    if loose && !notes.isEmpty {
                        Text("未在正文中定位").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    ForEach(notes) { MarginNote(task: task, entry: $0, loose: loose) }
                }
                .frame(width: Self.notesWidth, alignment: .leading)
                .padding(.top, size * 0.42)
            }
        }
    }

    private var pageHeader: some View {
        HStack(spacing: 8) {
            Text(file.path).font(.caption.monospaced())
            if file.status == "A" { HubPill(text: "新建", color: HubDesign.green) }
            Spacer()
            Text("全文 \(ProseCount.label(characters))").font(.caption.monospacedDigit())
        }.foregroundStyle(.tertiary).padding(.top, 36).padding(.bottom, 14)
    }

    @ViewBuilder private func changeBar(_ block: DocBlock) -> some View {
        // Change bar in the margin, as in a manuscript under review.
        if block.changed {
            Capsule().fill(block.kind == .deleted ? HubDesign.red : HubDesign.controlBorder)
                .frame(width: 2.5).padding(.vertical, 3).offset(x: -26)
                .help(block.kind == .deleted ? "此处删除了一段" : "这一段有改动")
        }
    }

    private var bodyFont: Font { serif ? .custom("Songti SC", size: size) : .system(size: size) }
    private func headingFont(_ level: Int) -> Font {
        let scale = level == 1 ? 1.75 : level == 2 ? 1.35 : 1.15
        return serif ? .custom("Songti SC", size: size * scale).weight(.bold) : .system(size: size * scale, weight: .semibold)
    }

    @ViewBuilder private func blockView(_ block: DocBlock, anchors: [ReviewIssueEntry]) -> some View {
        let tracked = revisions && block.changed
        switch block.kind {
        case .deleted:
            if revisions {
                Text(TrackedChanges.render(old: DocModel.plain(block.old ?? ""), new: "")).font(bodyFont).lineSpacing(size * 0.5)
            } else {
                Text("此处删除了一段").font(.caption).foregroundStyle(.tertiary)
            }
        case .heading(let level):
            content(block, tracked: tracked, anchors: anchors).font(headingFont(level)).padding(.top, level <= 2 ? size * 0.8 : size * 0.3)
        case .paragraph:
            content(block, tracked: tracked, anchors: anchors).font(bodyFont).lineSpacing(size * 0.5)
        case .item(let marker):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(marker).foregroundStyle(.secondary).frame(minWidth: 14, alignment: .trailing)
                content(block, tracked: tracked, anchors: anchors).lineSpacing(size * 0.4)
            }.font(bodyFont)
        case .quote:
            content(block, tracked: tracked, anchors: anchors).font(bodyFont).foregroundStyle(.secondary).lineSpacing(size * 0.45)
                .padding(.leading, 14)
                .overlay(alignment: .leading) { Rectangle().fill(HubDesign.border).frame(width: 3) }
        case .code:
            Text(verbatim: block.text).font(.system(size: size * 0.78, design: .monospaced))
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(HubDesign.canvas, in: RoundedRectangle(cornerRadius: HubDesign.radiusMD, style: .continuous))
        case .rule:
            HStack { Spacer(); Text("＊　＊　＊").foregroundStyle(.tertiary); Spacer() }
        }
    }

    private func content(_ block: DocBlock, tracked: Bool, anchors: [ReviewIssueEntry]) -> Text {
        if tracked { return Text(TrackedChanges.render(old: DocModel.plain(block.old ?? ""), new: DocModel.plain(block.text))) }
        var styled: AttributedString
        if markdown {
            styled = (try? AttributedString(markdown: block.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(block.text)
        } else { styled = AttributedString(block.text) }
        // The passage a reviewer pointed at, marked like a highlighter on paper.
        for entry in anchors where entry.status == .open {
            guard let anchor = entry.issue.anchor, let range = styled.range(of: anchor) else { continue }
            let color = HubDesign.severityColor(entry.issue.severity)
            styled[range].backgroundColor = color.opacity(entry.issue.severity == .nit ? 0.12 : 0.18)
            styled[range].underlineStyle = .single
            styled[range].underlineColor = NSColor(color)
        }
        return Text(styled)
    }

    private func outlineView(_ blocks: [DocBlock], reader: ScrollViewProxy) -> some View {
        // A section is marked when any block between its heading and the next one changed.
        var marks: [Int: Bool] = [:]
        var current: Int?
        for block in blocks {
            if case .heading = block.kind { current = block.id; marks[block.id] = block.changed }
            else if let current, block.changed { marks[current] = true }
        }
        return VStack(alignment: .leading, spacing: 1) {
            Text("目录").font(.caption.weight(.semibold)).foregroundStyle(.tertiary).padding(.bottom, 8).padding(.leading, 8)
            ForEach(blocks) { block in
                if case .heading(let level) = block.kind {
                    Button { withAnimation(.easeInOut(duration: 0.25)) { reader.scrollTo(block.id, anchor: .top) } } label: {
                        HStack(spacing: 6) {
                            Text(DocModel.plain(block.text)).lineLimit(2).multilineTextAlignment(.leading)
                                .font(.callout.weight(level == 1 ? .semibold : .regular))
                                .foregroundStyle(level == 1 ? HubDesign.ink : HubDesign.muted)
                            Spacer(minLength: 2)
                            if marks[block.id] == true {
                                Circle().fill(HubDesign.controlBorder).frame(width: 5, height: 5).help("这一节有改动")
                            }
                        }
                        .padding(.leading, 8 + CGFloat(max(0, level - 1)) * 12).padding(.trailing, 6).padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}

/// A review note in the page margin, pinned to its paragraph by a thin leader.
private struct MarginNote: View {
    let task: HubTask
    let entry: ReviewIssueEntry
    var loose = false

    var body: some View {
        ReviewIssueRow(task: task, entry: entry, compact: true)
            .padding(.horizontal, 11).padding(.vertical, 9)
            .background(HubDesign.sheet, in: RoundedRectangle(cornerRadius: HubDesign.radiusMD, style: .continuous))
            .opacity(entry.status == .open ? 1 : 0.75)
            .textSelection(.disabled)
    }
}

enum TrackedChanges {
    /// Latin words and digits stay whole; every other character, including each CJK character, is its own token.
    static func tokens(_ text: String) -> [String] {
        var result: [String] = []
        var word = ""
        for character in text {
            if character.isASCII && (character.isLetter || character.isNumber) { word.append(character); continue }
            if !word.isEmpty { result.append(word); word = "" }
            result.append(String(character))
        }
        if !word.isEmpty { result.append(word) }
        return result
    }

    static func render(old: String, new: String) -> AttributedString {
        let a = tokens(old), b = tokens(new)
        var output = AttributedString()
        func piece(_ text: String, _ kind: Int) {
            var part = AttributedString(text)
            if kind < 0 {
                part.strikethroughStyle = .single
                part.foregroundColor = HubDesign.red
                part.backgroundColor = HubDesign.red.opacity(0.12)
            } else if kind > 0 {
                part.backgroundColor = HubDesign.green.opacity(0.22)
            }
            output += part
        }
        // Very long rewrites read better as a replaced block than as a scatter of fragments.
        guard a.count + b.count < 6_000 else {
            if !old.isEmpty { piece(old, -1) }
            if !old.isEmpty && !new.isEmpty { piece("\n", 0) }
            if !new.isEmpty { piece(new, 1) }
            return output
        }
        let difference = b.difference(from: a)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var i = 0, j = 0
        var run = "", runKind = 0
        func emit(_ token: String, _ kind: Int) {
            if kind != runKind && !run.isEmpty { piece(run, runKind); run = "" }
            runKind = kind; run += token
        }
        while i < a.count || j < b.count {
            if i < a.count && removed.contains(i) { emit(a[i], -1); i += 1 }
            else if j < b.count && inserted.contains(j) { emit(b[j], 1); j += 1 }
            else if i < a.count && j < b.count { emit(b[j], 0); i += 1; j += 1 }
            else if i < a.count { emit(a[i], -1); i += 1 }
            else { emit(b[j], 1); j += 1 }
        }
        if !run.isEmpty { piece(run, runKind) }
        return output
    }
}

/// The project's work mode, as a picker usable in menus and settings.
struct WorkModePicker: View {
    let projectID: String
    var inline = false
    @EnvironmentObject private var hub: HubController

    init(projectID: String, inline: Bool = false) {
        self.projectID = projectID
        self.inline = inline
    }

    var body: some View {
        let binding = Binding(get: { hub.workMode(projectID: projectID) }, set: { hub.setWorkMode($0, projectID: projectID) })
        if inline {
            Picker("工作模式", selection: binding) {
                ForEach(WorkMode.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.inline)
        } else {
            Picker("工作模式", selection: binding) {
                ForEach(WorkMode.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).fixedSize()
        }
    }
}
