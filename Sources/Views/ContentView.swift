import SwiftUI
import AppKit

/// Redesigned **AgentsConfig Control Plane** root shell:
/// - Persistent 48pt Top Context Bar (unified Global/Project/Submodule switcher,
///   `⌘K` Quick Search command bar, live file watcher pulse, external changes pill)
/// - Clean 3-section Sidebar (`OVERVIEW`, `CROSS-AGENT`, `AGENTS` + `Setup Transfer` & `Settings`)
/// - Unified Main Workspace Canvas with zero jarring column-count jumps.
struct ContentView: View {
    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @AppStorage("contextBudgetThreshold", store: AppSettings.defaults) private var budgetThreshold = 8_000

    @State private var inspectorSheetVisible = false
    @State private var importDirectory: URL?

    private var theme: CPTheme { CPTheme(scheme: scheme) }

    private var health: FleetHealthSummary {
        store.fleetHealth(projectRoot: store.activeProjectRoot, tokenThreshold: budgetThreshold)
    }

    var body: some View {
        @Bindable var store = store
        GeometryReader { geometry in
            VStack(spacing: 0) {
                TopContextBar(onAddProject: pickAndSelectProject)
                Divider().overlay(theme.border)
                HStack(spacing: 0) {
                    ControlPlaneSidebar(
                        health: health,
                        onExportSetup: { store.showSetupExport = true },
                        onImportSetup: pickImportDirectory
                    )
                    .frame(width: 228)
                    Divider().overlay(theme.border)
                    mainDestination
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(theme.canvas)
                }
            }
            .background(theme.canvas)
            .environment(\.workspaceWidth, geometry.size.width)
        }
        .environment(\.locale, Locale(identifier: Loc.shared.lang.rawValue))
        .environment(\.inspectorSheetVisibility, $inspectorSheetVisible)
        .sheet(isPresented: $store.showCommandPalette) {
            CommandPaletteView()
        }
        .sheet(isPresented: $store.showSetupExport) {
            SetupExportSheet()
        }
        .sheet(item: Binding(
            get: { importDirectory.map(ImportFolderRequest.init) },
            set: { importDirectory = $0?.directory }
        )) { req in
            SetupImportSheet(directory: req.directory)
        }
        .sheet(item: Binding(get: { inspectorSheetVisible ? nil : store.pendingSaveReview }, set: { if $0 == nil { store.cancelSaveReview() } })) { review in
            SaveReviewSheet(review: review)
        }
        .sheet(item: Binding(get: { inspectorSheetVisible ? nil : store.pendingMcpReview }, set: { if $0 == nil { store.cancelMcpReview() } })) { review in
            McpReviewSheet(review: review)
        }
        .alert(L("MCP operation failed"), isPresented: Binding(
            get: { !inspectorSheetVisible && store.actionError != nil },
            set: { if !$0 { store.clearActionError() } }
        )) {
            Button(L("OK")) { store.clearActionError() }
        } message: { Text(store.actionError ?? "") }
        .confirmationDialog(L("Remove history versions?"), isPresented: Binding(
            get: { store.pendingHistoryRemoval != nil },
            set: { if !$0 { store.cancelHistoryRemoval() } }
        ), titleVisibility: .visible, presenting: store.pendingHistoryRemoval) { _ in
            Button(L("Remove versions"), role: .destructive) { store.confirmHistoryRemoval() }
            Button(L("Cancel"), role: .cancel) { store.cancelHistoryRemoval() }
        } message: { request in
            Text(L("Remove %d recorded version(s) for this file? This cannot be undone. The config file and legacy backups are kept; future changes may create new versions.", request.ids.count))
        }
        .sheet(item: Binding(get: { inspectorSheetVisible ? nil : store.pendingRestore }, set: { if $0 == nil { store.cancelRestore() } })) { request in
            RestoreReviewSheet(request: request)
        }
        .onAppear {
            if store.selectedAgentID == nil { store.selectedAgentID = ConfigStore.overviewID }
        }
    }

    @ViewBuilder
    private var mainDestination: some View {
        switch store.selectedAgentID ?? ConfigStore.overviewID {
        case ConfigStore.overviewID:
            CommandCenterView()
        case ConfigStore.activityID:
            ActivityHistoryView()
        case ConfigStore.mcpID:
            McpMatrixView()
        case ConfigStore.knowledgeID, ConfigStore.analysisID:
            KnowledgeHubView()
        case ConfigStore.securityID:
            SecurityHooksView()
        case ConfigStore.searchID:
            CatalogSearchView()
        case ConfigStore.settingsID:
            ScrollView {
                AppSettingsView()
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .background(theme.canvas)
        default:
            EditorView()
        }
    }

    private func pickAndSelectProject() {
        let existing = Set(store.projectRoots)
        store.pickAndAddProject()
        if let added = store.projectRoots.last(where: { !existing.contains($0) }) {
            store.setActiveScope(projectRoot: added)
        }
    }

    private func pickImportDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK { importDirectory = panel.url }
    }
}

private struct ImportFolderRequest: Identifiable {
    var id: String { directory.path }
    let directory: URL
}

// MARK: - Persistent Top Context Bar

private struct TopContextBar: View {
    let onAddProject: () -> Void
    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    private var theme: CPTheme { CPTheme(scheme: scheme) }

    private var activeSubmodules: [String] {
        guard !store.activeProjectRoot.isEmpty else { return [] }
        return Array(Set(store.agents
            .filter { $0.projectRoot == store.activeProjectRoot }
            .compactMap(\.submodulePath))).sorted()
    }

    private var scopeTitle: String {
        if store.activeProjectRoot.isEmpty { return L("Global") }
        let proj = store.projectLabel(store.activeProjectRoot)
        if let sub = store.activeSubmodulePath { return "\(proj) / \(sub)" }
        return "\(L("Project")): \(proj)"
    }

    var body: some View {
        HStack(spacing: 10) {
            // Unified Workspace Scope Switcher
            Menu {
                Button {
                    store.setActiveScope(projectRoot: "", submodule: nil)
                } label: {
                    if store.activeProjectRoot.isEmpty {
                        Label(L("Global (all user configs)"), systemImage: "checkmark")
                    } else {
                        Label(L("Global (all user configs)"), systemImage: "globe")
                    }
                }
                if !store.projectRoots.isEmpty {
                    Divider()
                    Section(L("Projects")) {
                        ForEach(store.projectRoots, id: \.self) { root in
                            Button {
                                store.setActiveScope(projectRoot: root, submodule: nil)
                            } label: {
                                if store.activeProjectRoot == root && store.activeSubmodulePath == nil {
                                    Label(store.projectLabel(root), systemImage: "checkmark")
                                } else {
                                    Label(store.projectLabel(root), systemImage: "folder")
                                }
                            }
                        }
                    }
                }
                if !activeSubmodules.isEmpty {
                    Divider()
                    Section(L("Submodules")) {
                        ForEach(activeSubmodules, id: \.self) { sub in
                            Button {
                                store.setActiveScope(projectRoot: store.activeProjectRoot, submodule: sub)
                            } label: {
                                if store.activeSubmodulePath == sub {
                                    Label(sub, systemImage: "checkmark")
                                } else {
                                    Label(sub, systemImage: "shippingbox")
                                }
                            }
                        }
                    }
                }
                if !store.activeProjectRoot.isEmpty {
                    Divider()
                    Button(L("Open project in Finder")) {
                        store.revealInFinder(store.activeProjectRoot)
                    }
                    Button(L("Remove project"), role: .destructive) {
                        let removing = store.activeProjectRoot
                        store.removeProject(path: removing, background: true)
                        store.setActiveScope(projectRoot: store.projectRoots.first ?? "", submodule: nil)
                    }
                }
                Divider()
                Button(L("Add project…"), systemImage: "plus", action: onAddProject)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: store.activeProjectRoot.isEmpty ? "globe" : "folder")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.accent)
                    Text(scopeTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(theme.inkMuted)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(theme.card, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityIdentifier("project-selector")

            Button(action: onAddProject) {
                Label(L("Add Project"), systemImage: "plus")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(theme.inkSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("add-project")

            Spacer(minLength: 12)

            // Centered ⌘K Quick Search Trigger
            Button {
                store.showCommandPalette = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.inkMuted)
                    Text(L("Search settings, MCP servers, skills, hooks…"))
                        .font(.system(size: 12))
                        .foregroundStyle(theme.inkMuted)
                        .lineLimit(1)
                    Spacer(minLength: 16)
                    Text("⌘K")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(theme.inkMuted)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(theme.elevated, in: RoundedRectangle(cornerRadius: 4))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .frame(minWidth: 260, maxWidth: 400)
                .background(theme.card, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("destination-search")

            Spacer(minLength: 12)

            // Live Watcher Status Pill
            HStack(spacing: 6) {
                StatusDot(tone: store.isScanning ? .warning : .success, size: 7)
                Text(store.isScanning ? L("Scanning…") : L("Watching %d files", store.watchedCount))
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(theme.inkSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(theme.card, in: Capsule())
            .overlay(Capsule().strokeBorder(theme.border, lineWidth: 1))

            // Clickable External Changes Pill
            if !store.externalChanges.isEmpty {
                Button {
                    store.activityOriginFilter = .external
                    store.selectedAgentID = ConfigStore.activityID
                } label: {
                    StatusPill(
                        text: store.externalChanges.count == 1
                            ? L("1 external change")
                            : L("%d external changes", store.externalChanges.count),
                        tone: .accent
                    )
                }
                .buttonStyle(.plain)
            }

            // Rescan button
            Button { store.scheduleRefresh() } label: {
                if store.isScanning {
                    ProgressView().controlSize(.small)
                        .frame(width: 26, height: 26)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                        .frame(width: 26, height: 26)
                        .background(theme.card, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                }
            }
            .buttonStyle(.plain)
            .disabled(store.isScanning)
            .help(L("Re-scan"))
            .accessibilityIdentifier("rescan")
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .background(theme.sidebar)
    }
}

// MARK: - Clean 3-Section Sidebar

private struct ControlPlaneSidebar: View {
    let health: FleetHealthSummary
    let onExportSetup: () -> Void
    let onImportSetup: () -> Void

    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    @AppStorage("sidebarHiddenAgents", store: AppSettings.defaults) private var savedHidden = ""
    @State private var readOnlyExpanded = true

    private var theme: CPTheme { CPTheme(scheme: scheme) }

    private var hiddenAgents: Set<String> {
        Set(savedHidden.split(separator: "\n").map(String.init))
    }

    private func setHidden(_ id: String, _ hide: Bool) {
        var list = savedHidden.split(separator: "\n").map(String.init).filter { $0 != id }
        if hide { list.append(id) }
        savedHidden = list.joined(separator: "\n")
    }

    /// Agents visible for the active scope: when a project is active, prefers
    /// project-scoped agent rows (plus global agents not present in project).
    private var visibleEditableAgents: [Agent] {
        let base = store.agents.filter { agent in
            guard !hiddenAgents.contains(agent.id) else { return false }
            let family = ConfigStore.mcpMatrixFamily(agent.id)
            if SidebarGrouping.inventoryIDs.contains(family) { return false }
            if OrcaIntegration.isOrcaAgentID(agent.id) { return false }
            if store.activeProjectRoot.isEmpty {
                return agent.projectRoot == nil
            }
            if agent.projectRoot == store.activeProjectRoot {
                return agent.submodulePath == store.activeSubmodulePath
            }
            return agent.projectRoot == nil
        }
        // Deduplicate by family when project scope is active (project agent wins if present, otherwise global).
        if !store.activeProjectRoot.isEmpty {
            var chosen: [String: Agent] = [:]
            for agent in base {
                let family = ConfigStore.mcpMatrixFamily(agent.id)
                if agent.projectRoot != nil || chosen[family] == nil {
                    chosen[family] = agent
                }
            }
            return base.filter { chosen[ConfigStore.mcpMatrixFamily($0.id)]?.id == $0.id }
        }
        return base
    }

    private func orcaChildren(for parent: Agent) -> [Agent] {
        let family = ConfigStore.mcpMatrixFamily(parent.id)
        return store.agents.filter {
            OrcaIntegration.isOrcaAgentID($0.id)
                && OrcaIntegration.baseAgentID($0.id) == family
                && !hiddenAgents.contains($0.id)
        }
    }

    private var readOnlyAgents: [Agent] {
        store.agents.filter { agent in
            let family = ConfigStore.mcpMatrixFamily(agent.id)
            guard SidebarGrouping.inventoryIDs.contains(family), !hiddenAgents.contains(agent.id) else { return false }
            return agent.projectRoot == nil
        }
    }

    private var selectedOrcaIDs: Set<String> {
        store.selectedOrcaAgentIDs
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Section 1: OVERVIEW
                    navGroup(L("OVERVIEW")) {
                        navRow(
                            id: ConfigStore.overviewID,
                            icon: "square.grid.2x2",
                            title: L("Command Center"),
                            badge: nil,
                            badgeTone: .neutral
                        )
                        navRow(
                            id: ConfigStore.activityID,
                            icon: "clock.arrow.circlepath",
                            title: L("Activity & History"),
                            badge: store.externalChanges.isEmpty ? nil : "\(store.externalChanges.count)",
                            badgeTone: .accent
                        )
                        .accessibilityIdentifier("destination-activity")
                    }

                    // Section 2: CROSS-AGENT
                    navGroup(L("CROSS-AGENT")) {
                        navRow(
                            id: ConfigStore.mcpID,
                            icon: "server.rack",
                            title: L("MCP Hub"),
                            badge: health.mcpErrorCount > 0
                                ? (health.mcpErrorCount == 1 ? L("1 error") : L("%d errors", health.mcpErrorCount))
                                : (health.mcpTotalCount > 0 ? "\(health.mcpTotalCount)" : nil),
                            badgeTone: health.mcpErrorCount > 0 ? .error : .neutral
                        )
                        .accessibilityIdentifier("destination-mcp")

                        navRow(
                            id: ConfigStore.knowledgeID,
                            icon: "doc.text.magnifyingglass",
                            title: L("Instructions & Skills"),
                            badge: health.driftCount > 0 ? L("%d drift", health.driftCount) : nil,
                            badgeTone: .warning
                        )
                        .accessibilityIdentifier("destination-analysis")

                        navRow(
                            id: ConfigStore.securityID,
                            icon: "shield.lefthalf.filled",
                            title: L("Security & Hooks"),
                            badge: health.securityCount > 0 ? "\(health.securityCount)" : nil,
                            badgeTone: health.lintErrorCount > 0 ? .error : .warning
                        )
                    }

                    // Section 3: AGENTS
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(L("AGENTS"))
                                .font(.system(size: 10, weight: .semibold))
                                .tracking(0.6)
                                .foregroundStyle(theme.inkMuted)
                            Spacer()
                            if !hiddenAgents.isEmpty {
                                Button(L("Show all")) { savedHidden = "" }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(theme.accent)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 2)

                        if store.isScanning && store.agents.isEmpty {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(L("Scanning…"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.inkMuted)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .accessibilityIdentifier("initial-scan")
                        }

                        ForEach(visibleEditableAgents) { agent in
                            agentSidebarRow(agent, nested: false)
                            ForEach(orcaChildren(for: agent)) { child in
                                agentSidebarRow(child, nested: true)
                            }
                        }

                        if !readOnlyAgents.isEmpty {
                            Button {
                                withAnimation(.easeOut(duration: 0.14)) { readOnlyExpanded.toggle() }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: readOnlyExpanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text(L("Read-Only (%d)", readOnlyAgents.count))
                                        .font(.system(size: 11.5, weight: .medium))
                                    Spacer()
                                }
                                .foregroundStyle(theme.inkMuted)
                                .padding(.horizontal, 10)
                                .padding(.top, 6)
                                .padding(.bottom, 2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if readOnlyExpanded {
                                ForEach(readOnlyAgents) { agent in
                                    agentSidebarRow(agent, nested: true, isInventory: true)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 14)
            }

            Divider().overlay(theme.border)

            // Pinned Bottom Utility Footer (Setup Transfer + Settings)
            VStack(spacing: 2) {
                Menu {
                    Button(L("Export setup…"), systemImage: "square.and.arrow.up", action: onExportSetup)
                    Button(L("Import setup…"), systemImage: "square.and.arrow.down", action: onImportSetup)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "square.and.arrow.up.on.square")
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.inkSecondary)
                            .frame(width: 18)
                        Text(L("Setup Transfer"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(theme.inkPrimary)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9))
                            .foregroundStyle(theme.inkMuted)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)

                navRow(
                    id: ConfigStore.settingsID,
                    icon: "gearshape",
                    title: L("Settings"),
                    badge: nil,
                    badgeTone: .neutral
                )
                .accessibilityIdentifier("destination-settings")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(theme.sidebar)
        }
        .background(theme.sidebar)
    }

    @ViewBuilder
    private func navGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(theme.inkMuted)
                .padding(.horizontal, 10)
                .padding(.bottom, 3)
            content()
        }
    }

    private func navRow(id: String, icon: String, title: String, badge: String?, badgeTone: SemanticTone) -> some View {
        let active = (store.selectedAgentID ?? ConfigStore.overviewID) == id
        return Button {
            store.selectedAgentID = id
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? theme.accent : theme.inkSecondary)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? theme.inkPrimary : theme.inkSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let badge {
                    StatusPill(text: badge, tone: badgeTone)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(active ? theme.card : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(active ? theme.border : Color.clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func agentSidebarRow(_ agent: Agent, nested: Bool, isInventory: Bool = false) -> some View {
        let active = store.selectedAgentID == agent.id
        let isOrca = OrcaIntegration.isOrcaAgentID(agent.id)
        let isSelectedOrca = selectedOrcaIDs.contains(agent.id)
        let dotTone: SemanticTone = {
            if isInventory { return .neutral }
            if agent.files.contains(where: { $0.issues.contains { $0.severity == .error } }) { return .error }
            if agent.issueCount > 0 { return .warning }
            if isOrca { return isSelectedOrca ? .accent : .neutral }
            return .success
        }()
        let label = isOrca
            ? SidebarGrouping.displayName(agent.name, id: agent.id, nested: true) + (isSelectedOrca ? " · " + L("active") : "")
            : agent.shortDisplayName
        let tooltip: String = {
            if let email = agent.accountEmail {
                let title = isSelectedOrca ? "\(agent.name) · \(L("active"))" : agent.name
                return "\(title)\n\(email)"
            }
            return isSelectedOrca ? "\(agent.name) · \(L("active"))" : agent.name
        }()

        return Button {
            store.selectedAgentID = agent.id
            store.selectedPath = agent.files.first(where: { store.listsFile($0) })?.path
        } label: {
            HStack(spacing: 8) {
                if !nested {
                    StatusDot(tone: dotTone, size: 7)
                        .frame(width: 14)
                }
                if isOrca, let email = agent.accountEmail {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(label)
                            .font(.system(size: 12, weight: active ? .semibold : .medium, design: .monospaced))
                            .foregroundStyle(active ? theme.inkPrimary : theme.inkMuted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(email)
                            .font(.system(size: 10.5))
                            .foregroundStyle(theme.inkMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } else {
                    Text(label)
                        .font(.system(size: nested ? 12 : 12.5, weight: active ? .semibold : .medium, design: isOrca ? .monospaced : .default))
                        .foregroundStyle(active ? theme.inkPrimary : (nested ? theme.inkMuted : theme.inkSecondary))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 4)
                if isSelectedOrca {
                    StatusDot(tone: .accent, size: 6)
                } else if agent.issueCount > 0 {
                    Text("\(agent.issueCount)")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(dotTone == .error ? theme.error : theme.warning)
                }
            }
            .padding(.leading, nested ? 26 : 10)
            .padding(.trailing, 10)
            .padding(.vertical, 5.5)
            .background(active ? theme.card : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(active ? theme.border : Color.clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .accessibilityIdentifier("agent-row:\(agent.id)")
        .contextMenu {
            Button(L("Open folder in Finder")) {
                store.revealInFinder(AppPaths.expand(agent.detectionPath))
            }
            Button(L("Re-scan")) { store.scheduleRefresh() }
            Divider()
            Button(L("Hide from sidebar")) { setHidden(agent.id, true) }
        }
    }
}
