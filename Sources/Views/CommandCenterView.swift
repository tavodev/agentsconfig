import SwiftUI

/// Hybrid A+B Command Center: instant fleet health KPIs + prioritized Needs Attention
/// triage queue + compact Agent Fleet grid, paired with a docked Live Action Inspector
/// for immediate inspection and remediation without leaving Home.
struct CommandCenterView: View {
    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.workspaceWidth) private var workspaceWidth
    @AppStorage("contextBudgetThreshold", store: AppSettings.defaults) private var budgetThreshold = 8_000

    @State private var selectedFilter: TriageCategory? = nil
    @State private var selectedItemID: String? = nil
    @State private var inspectorOpen = true

    private var theme: CPTheme { CPTheme(scheme: scheme) }

    private var health: FleetHealthSummary {
        store.fleetHealth(projectRoot: store.activeProjectRoot, tokenThreshold: budgetThreshold)
    }

    private var filteredItems: [TriageItem] {
        guard let selectedFilter else { return health.triageItems }
        return health.triageItems.filter { $0.category == selectedFilter }
    }

    private var selectedItem: TriageItem? {
        if let id = selectedItemID, let item = filteredItems.first(where: { $0.id == id }) {
            return item
        }
        return filteredItems.first
    }

    private var showDockedInspector: Bool {
        inspectorOpen && selectedItem != nil && workspaceWidth >= 1060
    }

    var body: some View {
        HStack(spacing: 0) {
            // Main Command Center Scroll Pane
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    headerRow
                    kpiStrip
                    triageSection
                    fleetSection
                }
                .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.canvas)

            // Docked Live Action Inspector (Option B hybrid)
            if showDockedInspector, let item = selectedItem {
                Divider().overlay(theme.border)
                LiveActionInspector(item: item, onClose: { inspectorOpen = false })
                    .frame(width: 340)
                    .background(theme.card)
            }
        }
        .background(theme.canvas)
        .onChange(of: filteredItems.map(\.id)) { _, ids in
            if let current = selectedItemID, !ids.contains(current) {
                selectedItemID = ids.first
            } else if selectedItemID == nil {
                selectedItemID = ids.first
            }
        }
        .onAppear {
            if selectedItemID == nil { selectedItemID = filteredItems.first?.id }
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(L("Command Center"))
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(theme.inkPrimary)
                    StatusPill(
                        text: store.activeProjectRoot.isEmpty
                            ? L("Global")
                            : store.projectLabel(store.activeProjectRoot),
                        icon: store.activeProjectRoot.isEmpty ? "globe" : "folder",
                        tone: .neutral
                    )
                }
                Text(L("Fleet health, prioritized triage queue, and live configuration status."))
                    .font(.system(size: 12))
                    .foregroundStyle(theme.inkSecondary)
            }
            Spacer()
            if !inspectorOpen && selectedItem != nil {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) { inspectorOpen = true }
                } label: {
                    Label(L("Show Inspector"), systemImage: "sidebar.trailing")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Button {
                store.scheduleRefresh()
            } label: {
                if store.isScanning {
                    ProgressView().controlSize(.small)
                } else {
                    Label(L("Run Audit"), systemImage: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(store.isScanning)
        }
    }

    // MARK: - 4 KPI Summary Strip

    private var kpiStrip: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            kpiCard(
                title: L("Security & Lint"),
                icon: "shield.lefthalf.filled",
                iconTone: health.lintErrorCount > 0 ? .error : (health.securityCount > 0 ? .warning : .success),
                value: health.securityCount == 0
                    ? L("Clean")
                    : (health.securityCount == 1 ? L("1 warning") : L("%d warnings", health.securityCount)),
                detail: health.lintErrorCount > 0
                    ? L("%d high severity", health.lintErrorCount)
                    : (health.securityCount == 0 ? L("No active lint findings") : L("Click to filter findings")),
                detailTone: health.lintErrorCount > 0 ? .error : .neutral
            ) {
                selectedFilter = .security
                inspectorOpen = true
            }

            kpiCard(
                title: L("MCP Health"),
                icon: "server.rack",
                iconTone: health.mcpErrorCount > 0 ? .error : .success,
                value: health.mcpTotalCount == 0
                    ? L("No servers")
                    : "\(health.mcpHealthyCount) / \(health.mcpTotalCount) \(L("healthy"))",
                detail: health.mcpErrorCount > 0
                    ? (health.mcpErrorCount == 1 ? L("1 server check failed") : L("%d server checks failed", health.mcpErrorCount))
                    : L("Static checks passing"),
                detailTone: health.mcpErrorCount > 0 ? .error : .neutral
            ) {
                store.selectedAgentID = ConfigStore.mcpID
            }

            kpiCard(
                title: L("Cross-Agent Drift"),
                icon: "arrow.triangle.branch",
                iconTone: health.driftCount > 0 ? .warning : .success,
                value: health.driftCount == 0
                    ? L("In sync")
                    : L("%d out of sync", health.driftCount),
                detail: health.driftCount == 0
                    ? L("Instructions, skills & MCP match")
                    : L("Review & align across agents"),
                detailTone: health.driftCount > 0 ? .warning : .neutral
            ) {
                store.knowledgeInitialTab = "Instructions"
                store.selectedAgentID = ConfigStore.knowledgeID
            }

            let ratio = health.tokenThreshold > 0 ? Double(health.highestContextTokens) / Double(health.tokenThreshold) : 0
            let pct = Int(round(ratio * 100))
            let ctxTone: SemanticTone = ratio >= 1.0 ? .error : (ratio >= 0.75 ? .warning : .accent)
            kpiCard(
                title: L("Pre-Task Context"),
                icon: "gauge.with.needle",
                iconTone: ctxTone,
                value: "~\(health.highestContextTokens.formatted()) / \(health.tokenThreshold.formatted())",
                detail: L("est. tokens · %d%% of budget", pct),
                detailTone: ratio >= 1.0 ? .error : .neutral,
                progress: min(1.0, ratio),
                progressTone: ctxTone
            ) {
                store.selectedAgentID = ConfigStore.knowledgeID
            }
        }
    }

    private func kpiCard(
        title: String,
        icon: String,
        iconTone: SemanticTone,
        value: String,
        detail: String,
        detailTone: SemanticTone,
        progress: Double? = nil,
        progressTone: SemanticTone = .accent,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.inkSecondary)
                    Spacer()
                    Image(systemName: icon)
                        .font(.system(size: 13))
                        .foregroundStyle(theme.tone(iconTone).fg)
                }
                Text(value)
                    .font(.system(size: 17, weight: .bold).monospacedDigit())
                    .foregroundStyle(theme.inkPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if let progress {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(theme.elevated)
                            Capsule()
                                .fill(theme.tone(progressTone).fg)
                                .frame(width: max(4, geo.size.width * progress))
                        }
                    }
                    .frame(height: 5)
                }
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(detailTone == .neutral ? theme.inkMuted : theme.tone(detailTone).fg)
                    .lineLimit(1)
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Needs Attention Triage Queue

    private var triageSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Card Header + Filter Pills
            HStack(spacing: 8) {
                Text(L("Needs Attention"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.inkPrimary)
                StatusPill(text: "\(health.triageItems.count)", tone: health.triageItems.isEmpty ? .success : .neutral)
                Spacer()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        CPFilterPill(title: L("All"), count: health.triageItems.count, selected: selectedFilter == nil) {
                            selectedFilter = nil
                        }
                        ForEach(TriageCategory.allCases) { cat in
                            let count = health.count(for: cat)
                            if count > 0 || selectedFilter == cat {
                                CPFilterPill(title: L(cat.rawValue), count: count, selected: selectedFilter == cat) {
                                    selectedFilter = cat
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            Divider().overlay(theme.subtleBorder)

            if filteredItems.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(theme.success)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Everything looks clean in this scope"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.inkPrimary)
                        Text(L("No active security warnings, broken MCP checks, cross-agent drift, or pending external changes."))
                            .font(.system(size: 12))
                            .foregroundStyle(theme.inkSecondary)
                    }
                    Spacer()
                }
                .padding(18)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(filteredItems.prefix(12).enumerated()), id: \.element.id) { idx, item in
                        triageRow(item, selected: selectedItem?.id == item.id)
                        if idx < min(filteredItems.count, 12) - 1 {
                            Divider().overlay(theme.subtleBorder)
                        }
                    }
                }
            }
        }
        .background(theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
    }

    private func triageRow(_ item: TriageItem, selected: Bool) -> some View {
        let tone = badgeTone(for: item)
        return HStack(spacing: 10) {
            StatusPill(text: L(item.badgeText), tone: tone)
                .frame(minWidth: 104, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(item.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            rowQuickAction(for: item)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(selected ? theme.accentContainer.opacity(theme.isDark ? 0.55 : 0.75) : Color.clear)
        .overlay(alignment: .leading) {
            if selected {
                Rectangle().fill(theme.accent).frame(width: 3)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            selectedItemID = item.id
            inspectorOpen = true
        }
    }

    @ViewBuilder
    private func rowQuickAction(for item: TriageItem) -> some View {
        switch item.category {
        case .mcp:
            Button(L("Open in MCP Hub")) {
                store.selectedMcpName = item.mcpServerName
                store.selectedAgentID = ConfigStore.mcpID
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        case .drift:
            Button(L("Compare & Align")) {
                if let mcp = item.mcpServerName {
                    store.selectedMcpName = mcp
                    store.selectedAgentID = ConfigStore.mcpID
                } else {
                    store.knowledgeInitialTab = "Instructions"
                    store.selectedAgentID = ConfigStore.knowledgeID
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        case .orca:
            if let source = item.sourcePath {
                Button(L("Open Source")) { store.openFile(source) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else if let path = item.filePath {
                Button(L("Inspect")) { store.openFile(path) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        case .external:
            HStack(spacing: 6) {
                Button(L("View Diff")) {
                    store.activityOriginFilter = .external
                    store.selectedAgentID = ConfigStore.activityID
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                if let path = item.filePath {
                    Button(L("Revert")) { store.requestRevertExternal(path) }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                }
            }
        case .security:
            if let path = item.filePath {
                Button(L("Inspect")) { store.openFile(path) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }

    // MARK: - Agent Fleet Grid

    private var fleetSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            let editableCount = health.agentCards.filter { !$0.isReadOnly }.count
            let roCount = health.agentCards.filter(\.isReadOnly).count
            CPSectionHeader(
                title: L("Agent Fleet"),
                trailing: L("%d managed · %d read-only", editableCount, roCount)
            )

            if health.agentCards.isEmpty {
                CPCard {
                    Text(L("No agents detected yet."))
                        .font(.system(size: 12))
                        .foregroundStyle(theme.inkSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 10)], spacing: 10) {
                    ForEach(health.agentCards) { card in
                        fleetCard(card)
                    }
                }
            }
        }
    }

    private func fleetCard(_ card: FleetAgentCardSummary) -> some View {
        let tone: SemanticTone = card.mcpErrorCount > 0 ? .error
            : (card.issueCount > 0 || card.driftCount > 0 ? .warning
               : (card.isReadOnly ? .neutral : (card.isOrca ? .accent : .success)))
        let badgeLabel: String = {
            if card.mcpErrorCount > 0 { return L("%d MCP error", card.mcpErrorCount) }
            if card.issueCount > 0 { return card.issueCount == 1 ? L("1 issue") : L("%d issues", card.issueCount) }
            if card.driftCount > 0 { return L("%d drift", card.driftCount) }
            if card.isReadOnly { return L("Inventory") }
            if card.isOrca { return card.isSelectedOrca ? L("Active Orca") : L("Orca home") }
            return L("Healthy")
        }()

        return Button {
            // If a project is active and has a local agent of this family, open it; otherwise open global agent.
            if !store.activeProjectRoot.isEmpty,
               let projectAgent = store.agents.first(where: {
                   $0.projectRoot == store.activeProjectRoot && ConfigStore.mcpMatrixFamily($0.id) == ConfigStore.mcpMatrixFamily(card.id)
               }) {
                store.selectedAgentID = projectAgent.id
                store.selectedPath = projectAgent.files.first(where: { store.listsFile($0) })?.path
            } else {
                store.selectedAgentID = card.id
                store.selectedPath = card.agent.files.first(where: { store.listsFile($0) })?.path
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    AgentProductIcon(agent: card.agent, size: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(card.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(theme.inkPrimary)
                            .lineLimit(1)
                        if let email = card.agent.accountEmail {
                            Text(email)
                                .font(.system(size: 10.5))
                                .foregroundStyle(theme.inkMuted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer()
                    StatusDot(tone: tone, size: 7)
                }
                .help(card.agent.accountEmail.map { "\(card.displayName)\n\($0)" } ?? card.displayName)

                Text("\(L("%d files", card.fileCount)) · \(card.mcpCount) MCP")
                    .font(.system(size: 11))
                    .foregroundStyle(theme.inkMuted)
                    .lineLimit(1)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.elevated)
                        Capsule()
                            .fill(theme.tone(card.tokenRatio >= 0.85 ? .warning : tone == .neutral ? .neutral : .accent).fg)
                            .frame(width: max(4, geo.size.width * max(0.08, card.tokenRatio)))
                    }
                }
                .frame(height: 4)

                HStack {
                    StatusPill(text: badgeLabel, tone: tone)
                    Spacer()
                    if card.estimatedTokens > 0 {
                        Text("~\(card.estimatedTokens.formatted()) tok")
                            .font(.system(size: 10.5, design: .monospaced).monospacedDigit())
                            .foregroundStyle(theme.inkMuted)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func badgeTone(for item: TriageItem) -> SemanticTone {
        switch item.category {
        case .security: item.severity == .error ? .error : .warning
        case .mcp:      item.severity == .error ? .error : .warning
        case .drift:    .warning
        case .orca:     .accent
        case .external: .accent
        }
    }
}

// MARK: - Live Action Inspector (Docked Right Pane)

private struct LiveActionInspector: View {
    let item: TriageItem
    let onClose: () -> Void

    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    private var theme: CPTheme { CPTheme(scheme: scheme) }

    private var tone: SemanticTone {
        switch item.category {
        case .security, .mcp: item.severity == .error ? .error : .warning
        case .drift: .warning
        case .orca, .external: .accent
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Header
                    HStack(alignment: .top) {
                        StatusPill(text: L(item.badgeText), tone: tone)
                        if let rule = item.ruleID {
                            Text(rule)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(theme.inkMuted)
                        }
                        Spacer()
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(theme.inkMuted)
                        }
                        .buttonStyle(.plain)
                        .help(L("Hide Inspector"))
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(theme.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(item.agentName)
                            .font(.system(size: 12))
                            .foregroundStyle(theme.inkSecondary)
                    }

                    // Provenance card
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("LAYER PROVENANCE"))
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.4)
                            .foregroundStyle(theme.inkMuted)
                        Text(item.layerProvenance)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(theme.inkPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.border, lineWidth: 1))

                    // Code / Diff Snippet Well
                    if let snippet = item.codeSnippet {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L("REDACTED PREVIEW"))
                                .font(.system(size: 10, weight: .semibold))
                                .tracking(0.4)
                                .foregroundStyle(theme.inkMuted)
                            ScrollView(.horizontal, showsIndicators: false) {
                                Text(snippet)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(theme.inkPrimary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(10)
                            .background(theme.codeWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                        }
                    }

                    // Explanation
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("Why this is flagged"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(theme.inkPrimary)
                        Text(item.explanation)
                            .font(.system(size: 12))
                            .foregroundStyle(theme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
            }

            Divider().overlay(theme.border)

            // Pinned Action Footer
            VStack(spacing: 8) {
                primaryActionButton
                HStack(spacing: 8) {
                    if let path = item.filePath {
                        Button {
                            store.openFile(path)
                        } label: {
                            Label(L("Open in Editor"), systemImage: "doc.text")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if let ruleID = item.ruleID, let path = item.filePath {
                        Button {
                            store.setLintRuleMuted(true, ruleID: ruleID, for: path)
                        } label: {
                            Label(L("Mute rule"), systemImage: "bell.slash")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else if item.category == .external, let path = item.filePath {
                        Button {
                            store.acknowledgeExternal(path: path)
                        } label: {
                            Label(L("Dismiss"), systemImage: "checkmark")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            .padding(14)
            .background(theme.sidebar)
        }
    }

    @ViewBuilder
    private var primaryActionButton: some View {
        switch item.category {
        case .mcp:
            Button {
                store.selectedMcpName = item.mcpServerName
                store.selectedAgentID = ConfigStore.mcpID
            } label: {
                Text(L("Inspect & Fix in MCP Hub"))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)

        case .drift:
            Button {
                if let mcp = item.mcpServerName {
                    store.selectedMcpName = mcp
                    store.selectedAgentID = ConfigStore.mcpID
                } else {
                    store.knowledgeInitialTab = "Instructions"
                    store.selectedAgentID = ConfigStore.knowledgeID
                }
            } label: {
                Text(L("Compare & Align"))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)

        case .external:
            if let path = item.filePath {
                Button {
                    store.requestRevertExternal(path)
                } label: {
                    Text(L("Revert to previous"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }

        case .orca:
            if let source = item.sourcePath {
                Button {
                    store.openFile(source)
                } label: {
                    Text(L("Open Original Source"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }

        case .security:
            if let path = item.filePath {
                Button {
                    store.openFile(path)
                } label: {
                    Text(L("Review & Fix in Editor"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
        }
    }
}
