import SwiftUI

enum EditorTab: String, CaseIterable {
    case structured = "Structured"
    case effective = "Effective Precedence"
    case source = "Source"
    case history = "History"
}

struct EditorView: View {
    @AppStorage("maskSecrets", store: AppSettings.defaults) private var maskSecrets = true
    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @AppStorage("editorMode", store: AppSettings.defaults) private var tab: EditorTab = .structured
    @State private var showDiff = false
    @State private var showAddMcp = false

    private var theme: CPTheme { CPTheme(scheme: scheme) }

    private var selectedAgent: Agent? {
        store.agents.first { $0.id == store.selectedAgentID }
    }

    private var agentListedFiles: [TrackedFile] {
        guard let agent = selectedAgent else { return [] }
        return agent.files.filter { store.listsFile($0) }
    }

    private var path: String? {
        if let p = store.selectedPath,
           selectedAgent == nil || agentListedFiles.contains(where: { $0.path == p }) || store.trackedFile(for: p) != nil {
            return p
        }
        return agentListedFiles.first?.path
    }

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            if let agent = selectedAgent {
                AgentFileStrip(agent: agent, files: agentListedFiles, activePath: path)
                Divider().overlay(theme.border)
            }
            if let path {
                VStack(spacing: 0) {
                    header(path: path)
                    Divider().overlay(theme.border)
                    banners(path: path)
                    content(path: path)
                        .id(path)
                    Divider().overlay(theme.border)
                    footer(path: path)
                }
                .adaptiveInspector(isPresented: $store.showInspector, title: L("File information"), panelThreshold: 1120) {
                    FileInspectorView(path: path)
                }
                .sheet(isPresented: $showDiff) {
                    if let change = store.externalChanges[path] {
                        DiffSheet(path: path, change: change)
                    }
                }
            } else {
                ContentUnavailableView(
                    L("No configuration files"),
                    systemImage: "doc.text.magnifyingglass",
                    description: Text(L("No tracked configuration files were found for this agent in the current scope."))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.canvas)
            }
        }
        .background(theme.canvas)
        .onAppear { syncPathToAgent() }
        .onChange(of: store.selectedAgentID) { _, _ in syncPathToAgent() }
        .onChange(of: store.requestedTab) { _, t in
            if let t { tab = t; store.requestedTab = nil }
        }
        .onChange(of: store.selectedPath) { _, newPath in
            showAddMcp = false
            if let p = newPath {
                let f = store.format(for: p)
                if f != .json && f != .jsonc && f != .toml && f != .markdown
                    && tab == .structured {
                    tab = .source
                }
            }
        }
    }

    private func syncPathToAgent() {
        guard let agent = selectedAgent else { return }
        if let current = store.selectedPath, agent.files.contains(where: { $0.path == current }) {
            return
        }
        store.selectedPath = agent.files.first(where: { store.listsFile($0) })?.path
    }

    // MARK: header

    private func header(path: String) -> some View {
        @Bindable var store = store
        let fileDoc = DocsCatalog.fileDoc(for: path)
        return HStack(alignment: .center, spacing: 12) {
            modePicker
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                if let fd = fileDoc {
                    FileDocButton(doc: fd)
                }
                Text(fileContext(path))
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.inkMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("editor-context")
            }
            if let docsURL = fileDoc?.docsURL {
                Link(destination: docsURL) {
                    Label(L("Official docs"), systemImage: "arrow.up.right.square")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .pointerStyle(.link)
                .help(docsURL.absoluteString)
                .accessibilityIdentifier("file-official-docs")
            }
            mcpAction(path)
            Button {
                store.showInspector.toggle()
            } label: {
                Label(L("File Info"), systemImage: "sidebar.trailing")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(L("File information") + " (⌥⌘0)")
            .accessibilityIdentifier("file-inspector")
            Menu {
                Button(L("Show in Finder")) { store.revealInFinder(path) }
                Button(L("Copy path")) { store.copyPath(path) }
                Button(L("Open with default app")) { store.openInDefaultApp(path) }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(theme.inkSecondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(L("File actions"))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(theme.canvas)
    }

    private var modePicker: some View {
        HStack(spacing: 3) {
            ForEach(EditorTab.allCases, id: \.self) { t in
                let label = t == .structured && path.map { store.format(for: $0) == .markdown } == true
                    ? L("Preview") : L(t.rawValue)
                let active = tab == t
                Button {
                    tab = t
                } label: {
                    Text(label)
                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? theme.inkPrimary : theme.inkSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(active ? theme.card : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(active ? theme.border : Color.clear, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(theme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityIdentifier("editor-mode")
    }

    @ViewBuilder private func mcpAction(_ path: String) -> some View {
        if store.isMcpDestination(path) {
            Button(L("Add MCP server"), systemImage: "plus") { showAddMcp = true }
                .accessibilityIdentifier("add-mcp")
                .popover(isPresented: $showAddMcp, arrowEdge: .trailing) {
                    McpAddForm(path: path) { showAddMcp = false }
                }
        }
    }

    private func fileInfo(_ path: String) -> TrackedFile? {
        store.trackedFile(for: path)
    }

    private func fileContext(_ path: String) -> String {
        // Resolve ownership from the file in O(1), never from the sidebar's current filter.
        let owners = store.ownerAgents(for: path)
        guard let agent = owners.first else {
            return path.replacingOccurrences(of: AppPaths.home, with: "~")
        }
        let name = owners.map { $0.name.components(separatedBy: " (").first ?? $0.name }.joined(separator: " / ")
        let emailPart = owners.count == 1 ? agent.accountEmail : nil
        guard let project = agent.projectRoot else {
            return [name, emailPart, L("Global")].compactMap { $0 }.joined(separator: " · ")
        }
        return [name, emailPart, L("Project") + " " + URL(fileURLWithPath: project).lastPathComponent,
                agent.submodulePath ?? L("Project root")].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: banners

    @ViewBuilder
    private func banners(path: String) -> some View {
        if store.conflicts.contains(path) {
            ConflictBanner(
                deleted: store.externalChanges[path]?.isDeletion ?? false,
                onKeepMine: { store.requestSave(path: path, overwrite: true) },
                onTakeDisk: { store.resolveConflictUseDisk(path: path) }
            )
        } else if let change = store.externalChanges[path] {
            ExternalBanner(
                change: change,
                volatile: fileInfo(path)?.volatile ?? false,
                onDiff: { showDiff = true },
                onRevert: { store.requestRevertExternal(path) },
                onDismiss: { store.acknowledgeExternal(path: path) }
            )
        }
        if let file = fileInfo(path), !file.managedBlocks.isEmpty {
            ManagedBanner(blocks: file.managedBlocks)
        }
    }

    // MARK: content

    @ViewBuilder
    private func content(path: String) -> some View {
        let doc = store.document(for: path)
        let format = store.format(for: path)
        if store.loadingPaths.contains(path) && doc == nil {
            ProgressView(L("Loading and validating file…"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
        switch tab {
        case .structured:
            if store.usesBackgroundProcessing(path) {
                VStack(spacing: 12) {
                    Text(L("Large files use Source editing. Validation and saving run in the background; structured inspection and MCP indexing are omitted."))
                        .font(.callout).multilineTextAlignment(.center)
                    Button(L("Go to Source")) { tab = .source }
                }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if format == .markdown {
                MarkdownPreview(text: store.maskedText(for: path, masking: maskSecrets),
                                fileExists: fileInfo(path)?.exists ?? FileManager.default.fileExists(atPath: path),
                                editSource: { tab = .source })
            } else if format != .json && format != .jsonc && format != .toml {
                NonStructuredHint(format: format) { tab = .source }
            } else {
                StructuredView(path: path, doc: doc, format: format,
                               readOnly: store.isReadOnly(path))
            }
        case .effective:
            InlineEffectivePrecedenceView(
                agentID: ConfigStore.mcpMatrixFamily(selectedAgent?.id ?? "claude-code"),
                projectRoot: selectedAgent?.projectRoot ?? store.activeProjectRoot
            )
        case .source:
            if store.usesBackgroundProcessing(path) {
                LargeSourceEditor(path: path, readOnly: store.isReadOnly(path))
            } else if store.isReadOnly(path) {
                // read-only: show masked text — never editable (cached in store)
                CodeEditor(
                    documentID: path,
                    text: .constant(store.usesBackgroundProcessing(path) && maskSecrets
                        ? Secrets.maskedValue : store.maskedText(for: path, masking: maskSecrets)),
                    format: format,
                    readOnly: true,
                    refreshToken: doc.map { $0.hash.hashValue ^ $0.loadedAt.hashValue } ?? 0,
                    findToken: store.findRequest
                )
            } else {
                Label(L("Source shows real values, including secrets. Edits are saved exactly as entered."), systemImage: "eye.trianglebadge.exclamationmark")
                    .font(.callout).foregroundStyle(.orange).padding(8)
                CodeEditor(
                    documentID: path,
                    text: Binding(
                        get: { store.text(for: path) },
                        set: { store.updateEdit(path: path, text: $0) }
                    ),
                    format: format,
                    readOnly: store.savingPaths.contains(path),
                    refreshToken: doc.map { $0.hash.hashValue ^ $0.loadedAt.hashValue } ?? 0,
                    findToken: store.findRequest
                )
            }
        case .history:
            HistoryView(path: path)
        }
        }
    }

    // MARK: footer

    private func footer(path: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let err = store.saveErrors[path] {
                Label(err, systemImage: "exclamationmark.octagon.fill")
                    .font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if store.dirtyPaths.contains(path) {
                        Button(L("Retry")) { store.requestSave(path: path) }
                    }
                    Button(L("Dismiss")) { store.clearSaveError(path: path) }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack {
                    fileStatus(path)
                    Spacer(minLength: 12)
                    saveActions(path)
                }
                VStack(alignment: .leading, spacing: 8) {
                    fileStatus(path)
                    saveActions(path)
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(theme.sidebar)
    }

    @ViewBuilder private func fileStatus(_ path: String) -> some View {
        Group {
            if store.conflicts.contains(path) {
                Label(L("Conflict with disk"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if store.dirtyPaths.contains(path) {
                Label(L("Unsaved"), systemImage: "circle.fill")
            } else if let error = store.document(for: path)?.parseError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            } else if fileInfo(path)?.exists == false {
                Label(L("Not found on disk"), systemImage: "questionmark.circle")
            } else if store.saveErrors[path] == nil {
                Label(L("In sync with disk"), systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .accessibilityIdentifier("editor-status")
    }

    @ViewBuilder private func saveActions(_ path: String) -> some View {
        HStack(spacing: 10) {
            if store.savingPaths.contains(path) { ProgressView().controlSize(.small) }
            if store.preparingSavePath == path {
                ProgressView(L("Preparing review…")).controlSize(.small)
                Button(L("Cancel")) { store.cancelSaveReview() }
            } else if store.dirtyPaths.contains(path) {
                Button(L("Discard")) { store.discardEdit(path: path) }
                    .disabled(store.savingPaths.contains(path))
                Button(L("Review and save…")) { store.requestSave(path: path) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("review-save")
                    .disabled(store.savingPaths.contains(path))
            }
            if let file = fileInfo(path), !file.issues.isEmpty {
                IssuesButton(issues: file.issues)
            }
        }
    }

}

// MARK: - File doc popover

/// ⓘ "¿Qué es este archivo?" — explains purpose + links official docs.
struct FileDocButton: View {
    let doc: DocsCatalog.FileDoc
    @State private var show = false

    var body: some View {
        Button { show.toggle() } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help(L("What is this file?"))
        .popover(isPresented: $show, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text(doc.localizedTitle)
                    .font(.system(size: 13, weight: .semibold))
                Text(doc.localizedBody)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let url = doc.docsURL {
                    Link(L("Official docs") + " ↗", destination: url)
                        .font(.callout)
                }
            }
            .padding(14)
            .frame(maxWidth: 380)
        }
    }
}

// MARK: - Structured-tab fallbacks

/// Dead-end card for formats without a structured view.
struct NonStructuredHint: View {
    let format: ConfigFormat
    let goToSource: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "doc.plaintext")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text(L("No structured view for %@", format.badge))
                .font(.system(size: 14, weight: .semibold))
            Text(L("This format is edited as text."))
                .font(.callout)
                .foregroundStyle(.secondary)
            Button(L("Go to Source"), action: goToSource)
                .controlSize(.regular)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Banners

struct ExternalBanner: View {
    let change: ExternalChange
    var volatile: Bool
    var onDiff: () -> Void
    var onRevert: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 1) {
                Text(L("Modified outside the app"))
                    .font(.system(size: 13, weight: .semibold))
                Text("\(L(DiffEngine.summary(change.changes))) · \(change.date, style: .relative)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !change.changes.isEmpty {
                Button(L("View diff"), action: onDiff).controlSize(.small)
            }
            if !volatile, change.previousContent != nil {
                Button(L("Revert"), action: onRevert).controlSize(.small)
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.callout)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color.blue.opacity(0.08))
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

struct ConflictBanner: View {
    var deleted = false
    var onKeepMine: () -> Void
    var onTakeDisk: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(L("Edit conflict"))
                    .font(.system(size: 13, weight: .semibold))
                Text(deleted
                     ? L("The file was deleted on disk while you had unsaved edits.")
                     : L("The file changed on disk while you had unsaved edits."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(L("Keep mine"), action: onKeepMine).controlSize(.small)
            Button(L("Use disk version"), action: onTakeDisk).controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color.orange.opacity(0.1))
    }
}

struct ManagedBanner: View {
    let blocks: [ManagedBlock]

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield")
                .foregroundStyle(.purple)
            VStack(alignment: .leading, spacing: 1) {
                Text(L("Managed by a third party"))
                    .font(.system(size: 13, weight: .semibold))
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                    Text("\(b.owner) — \(b.detail)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color.purple.opacity(0.07))
    }
}

struct IssuesButton: View {
    let issues: [FileIssue]
    @State private var show = false

    var body: some View {
        Button { show.toggle() } label: {
            Label("\(issues.count)", systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $show) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Issues detected")).font(.headline)
                ForEach(Array(issues.enumerated()), id: \.offset) { _, issue in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: issue.severity == .error ? "xmark.octagon.fill" :
                                        issue.severity == .warning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                            .foregroundStyle(issue.severity == .error ? .red :
                                                issue.severity == .warning ? .orange : .blue)
                        Text(issue.message).font(.callout)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: 420)
        }
    }
}


// MARK: - Horizontal Agent File Strip (replaces wasted 280px middle column)

private struct AgentFileStrip: View {
    let agent: Agent
    let files: [TrackedFile]
    let activePath: String?
    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    private var theme: CPTheme { CPTheme(scheme: scheme) }

    private var primaryFiles: [TrackedFile] {
        files.filter { $0.role != .skills }
    }

    private var skillFiles: [TrackedFile] {
        files.filter { $0.role == .skills }
    }

    private var activeSkill: TrackedFile? {
        guard let activePath else { return nil }
        return skillFiles.first { $0.path == activePath }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    AgentProductIcon(agent: agent, size: 18)
                    Text(agent.shortDisplayName)
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(theme.inkPrimary)
                    if let email = agent.accountEmail {
                        Text(email)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(theme.inkMuted)
                            .lineLimit(1)
                    }
                }
                .help(agent.accountEmail.map { "\(agent.shortDisplayName) · \($0)" } ?? agent.shortDisplayName)
                .padding(.trailing, 6)

                ForEach(primaryFiles) { file in
                    filePill(file)
                }

                if !skillFiles.isEmpty {
                    Menu {
                        let groups = SkillGrouping.group(skillFiles, path: \.path, readOnly: \.readOnly, projectRoot: agent.projectRoot)
                        ForEach(groups) { group in
                            Section(L(group.origin.label)) {
                                ForEach(group.items) { skill in
                                    Button {
                                        store.selectedPath = skill.path
                                    } label: {
                                        if skill.path == activePath {
                                            Label(skill.displayName, systemImage: "checkmark")
                                        } else {
                                            Text(skill.displayName)
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 11))
                                Text(activeSkill.map { "\(L("Skills")): \($0.displayName)" } ?? "\(L("Skills")) (\(skillFiles.count))")
                                    .font(.system(size: 12, weight: activeSkill != nil ? .semibold : .medium))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(theme.inkMuted)
                            }
                            .frame(minHeight: 19)
                            .foregroundStyle(activeSkill != nil ? theme.inkPrimary : theme.inkSecondary)
                            Text(L("Reusable instructions"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(activeSkill != nil ? theme.inkSecondary : theme.inkMuted)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(activeSkill != nil ? theme.card : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(activeSkill != nil ? theme.border : theme.subtleBorder, lineWidth: 1))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(L("Skills package reusable instructions and resources that the agent loads when needed."))
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
        }
        .background(theme.sidebar.opacity(0.65))
    }

    private func filePill(_ file: TrackedFile) -> some View {
        let selected = file.path == activePath
        let hasExternal = store.externalChanges[file.path] != nil
        let isDirty = store.dirtyPaths.contains(file.path)
        let fileDoc = DocsCatalog.fileDoc(for: file.path)
        let brief = DocsCatalog.briefPurpose(for: file)
        let displayPath = file.path.replacingOccurrences(of: AppPaths.home, with: "~")
        let tooltip: String = {
            if let doc = fileDoc {
                let firstParagraph = doc.localizedBody.components(separatedBy: "\n\n").first ?? doc.localizedBody
                return "\(doc.localizedTitle) — \(firstParagraph)\n\(displayPath)"
            }
            return "\(brief)\n\(displayPath)"
        }()
        return Button {
            store.selectedPath = file.path
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(file.displayName)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium, design: .monospaced))
                        .foregroundStyle(selected ? theme.inkPrimary : theme.inkSecondary)
                    if isDirty {
                        StatusDot(tone: .accent, size: 6)
                    }
                    if hasExternal {
                        StatusPill(text: L("External"), tone: .accent)
                    } else if !file.issues.isEmpty {
                        let hasError = file.issues.contains { $0.severity == .error }
                        StatusPill(
                            text: file.issues.count == 1 ? L("1 warning") : L("%d warnings", file.issues.count),
                            tone: hasError ? .error : .warning
                        )
                    } else if file.readOnly {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(theme.inkMuted)
                    }
                }
                .frame(minHeight: 19)
                Text(brief)
                    .font(.system(size: 10.5))
                    .foregroundStyle(selected ? theme.inkSecondary : theme.inkMuted)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(selected ? theme.card : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(selected ? theme.border : Color.clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .contextMenu {
            Button(L("Show in Finder")) { store.revealInFinder(file.path) }
            Button(L("Open with default app")) { store.openInDefaultApp(file.path) }
            Button(L("Copy path")) { store.copyPath(file.path) }
            Divider()
            Button(L("Restore previous version")) { store.requestRestorePrevious(file.path) }
                .disabled(store.history(for: file.path).isEmpty || file.readOnly)
        }
        .accessibilityIdentifier("file-row:\(file.path)")
    }
}

// MARK: - Inline Effective Precedence Tab inside Editor

private struct InlineEffectivePrecedenceView: View {
    let agentID: String
    let projectRoot: String
    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    private var theme: CPTheme { CPTheme(scheme: scheme) }

    var body: some View {
        let context = AnalysisContext(agentID: agentID, projectRoot: projectRoot, workingDirectory: projectRoot)
        let analysis = store.configurationAnalysis(context)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                CPSectionHeader(
                    title: L("Resolved Settings & Precedence"),
                    trailing: projectRoot.isEmpty ? L("Global scope") : store.projectLabel(projectRoot)
                )

                if analysis.settings.isEmpty {
                    CPCard {
                        Text(L("No resolved settings found for this agent in this scope."))
                            .font(.system(size: 12))
                            .foregroundStyle(theme.inkSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(analysis.settings.enumerated()), id: \.element.id) { idx, setting in
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(Array(setting.origins.enumerated()), id: \.offset) { _, origin in
                                        HStack {
                                            StatusPill(text: L(origin.state), tone: origin.state == "Applied" ? .success : (origin.state == "Restricted" ? .warning : .neutral))
                                            Text(origin.source.replacingOccurrences(of: AppPaths.home, with: "~"))
                                                .font(.system(size: 11.5, design: .monospaced))
                                                .foregroundStyle(theme.inkSecondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Spacer()
                                            Text(origin.value)
                                                .font(.system(size: 11.5, design: .monospaced))
                                                .foregroundStyle(theme.inkPrimary)
                                                .lineLimit(1)
                                            Button(L("Open")) { store.openFile(origin.source) }
                                                .buttonStyle(.bordered)
                                                .controlSize(.mini)
                                        }
                                    }
                                }
                                .padding(.top, 6)
                            } label: {
                                HStack(spacing: 10) {
                                    Text(setting.name)
                                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(theme.inkPrimary)
                                        .frame(minWidth: 180, alignment: .leading)
                                    Text(setting.value)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(theme.inkSecondary)
                                        .lineLimit(1)
                                    Spacer()
                                    StatusPill(
                                        text: L(setting.state),
                                        tone: setting.state == "Restricted" ? .warning : (setting.state == "Applied" ? .success : .neutral)
                                    )
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            if idx < analysis.settings.count - 1 {
                                Divider().overlay(theme.subtleBorder)
                            }
                        }
                    }
                    .background(theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                }
            }
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(20)
        }
        .background(theme.canvas)
    }
}
