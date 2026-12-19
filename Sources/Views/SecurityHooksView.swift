import SwiftUI
import AppKit

/// Unified **Security & Hooks** audit center: fleet-wide security/lint findings
/// with per-rule mute & direct jump, cross-layer Hooks Matrix (Event × Layer × Orca),
/// and Diagnostics / Setup Transfer export.
struct SecurityHooksView: View {
    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    @State private var selectedTab = "Security"
    @State private var showMuted = false
    @State private var query = ""
    @State private var selectedAgentForDiagnostics = "claude-code"

    private var theme: CPTheme { CPTheme(scheme: scheme) }

    private struct AuditRow: Identifiable {
        let id: String
        let agentName: String
        let filePath: String
        let fileDisplay: String
        let issue: FileIssue
    }

    private var scopedAgents: [Agent] {
        store.agents.filter { agent in
            if store.activeProjectRoot.isEmpty { return agent.projectRoot == nil }
            return agent.projectRoot == nil || agent.projectRoot == store.activeProjectRoot
        }
    }

    private var activeFindings: [AuditRow] {
        var rows: [AuditRow] = []
        var seen = Set<String>()
        for agent in scopedAgents {
            for file in agent.files {
                for (idx, issue) in file.issues.enumerated() {
                    let key = "\(file.path)|\(issue.ruleID ?? "")|\(issue.message)"
                    guard seen.insert(key).inserted else { continue }
                    if !query.isEmpty {
                        let matches = issue.message.localizedCaseInsensitiveContains(query)
                            || (issue.ruleID ?? "").localizedCaseInsensitiveContains(query)
                            || file.path.localizedCaseInsensitiveContains(query)
                            || agent.name.localizedCaseInsensitiveContains(query)
                        guard matches else { continue }
                    }
                    rows.append(AuditRow(
                        id: "\(file.path):\(idx)",
                        agentName: agent.shortDisplayName,
                        filePath: file.path,
                        fileDisplay: file.displayName,
                        issue: issue
                    ))
                }
            }
        }
        return rows.sorted { lhs, rhs in
            severityRank(lhs.issue.severity) > severityRank(rhs.issue.severity)
        }
    }

    private var mutedEntries: [(path: String, ruleID: String)] {
        store.mutedLintRules
            .flatMap { path, rules in rules.sorted().map { (path: path, ruleID: $0) } }
            .sorted { $0.path < $1.path }
    }

    private var hooks: [HookMapEntry] {
        store.hookMap(projectRoot: store.activeProjectRoot)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header + Tabs
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("Security & Hooks"))
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(theme.inkPrimary)
                        Text(L("Static security audit across all agents, lifecycle hooks matrix, and portable diagnostics."))
                            .font(.system(size: 12))
                            .foregroundStyle(theme.inkSecondary)
                    }
                    Spacer()
                    Button {
                        store.scheduleRefresh()
                    } label: {
                        Label(L("Run Security Scan"), systemImage: "shield.lefthalf.filled")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(store.isScanning)
                }

                HStack(spacing: 8) {
                    tabButton(id: "Security", icon: "shield.lefthalf.filled", title: L("Security Audit"), count: activeFindings.count, tone: activeFindings.isEmpty ? .success : .error)
                    tabButton(id: "Hooks", icon: "point.3.connected.trianglepath.dotted", title: L("Hooks Map"), count: hooks.count, tone: hooks.contains(where: { !$0.missingPaths.isEmpty }) ? .error : .neutral)
                    tabButton(id: "Diagnostics", icon: "doc.badge.arrow.up", title: L("Diagnostics & Export"), count: nil, tone: .neutral)

                    Spacer()

                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.inkMuted)
                        TextField(L("Filter findings or hooks…"), text: $query)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .frame(width: 180)
                        if !query.isEmpty {
                            Button { query = "" } label: {
                                Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(theme.inkMuted)
                            }.buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(theme.card, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)
            .background(theme.canvas)

            Divider().overlay(theme.border)

            switch selectedTab {
            case "Hooks":
                HookMapView(entries: hooks, selectedAgentID: selectedAgentForDiagnostics, query: query)
            case "Diagnostics":
                diagnosticsTab
            default:
                securityAuditTab
            }
        }
        .background(theme.canvas)
    }

    private func tabButton(id: String, icon: String, title: String, count: Int?, tone: SemanticTone) -> some View {
        let active = selectedTab == id
        return Button {
            selectedTab = id
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 12))
                Text(title).font(.system(size: 12.5, weight: active ? .semibold : .medium))
                if let count {
                    StatusPill(text: "\(count)", tone: active ? .accent : tone)
                }
            }
            .foregroundStyle(active ? theme.inkPrimary : theme.inkSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(active ? theme.card : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(active ? theme.border : Color.clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Security Audit Tab

    private var securityAuditTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Active Findings Card
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(L("Security Audit Findings"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.inkPrimary)
                        let errors = activeFindings.filter { $0.issue.severity == .error }.count
                        let warnings = activeFindings.filter { $0.issue.severity == .warning }.count
                        if errors > 0 { StatusPill(text: L("%d High", errors), tone: .error) }
                        if warnings > 0 { StatusPill(text: L("%d Warning", warnings), tone: .warning) }
                        Spacer()
                        if !mutedEntries.isEmpty {
                            Button(showMuted ? L("Hide muted (%d)", mutedEntries.count) : L("Show muted (%d)", mutedEntries.count)) {
                                showMuted.toggle()
                            }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(theme.accent)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    Divider().overlay(theme.subtleBorder)

                    if activeFindings.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(theme.success)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("No active security or lint findings"))
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(theme.inkPrimary)
                                Text(L("Static checks only. Clean results do not verify runtime permissions or connectivity."))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(theme.inkSecondary)
                            }
                            Spacer()
                        }
                        .padding(18)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(activeFindings.enumerated()), id: \.element.id) { idx, row in
                                findingRow(row)
                                if idx < activeFindings.count - 1 {
                                    Divider().overlay(theme.subtleBorder)
                                }
                            }
                        }
                    }
                }
                .background(theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.border, lineWidth: 1))

                // Muted Rules (when expanded)
                if showMuted && !mutedEntries.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(L("Muted Rules"))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(theme.inkPrimary)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)

                        Divider().overlay(theme.subtleBorder)

                        ForEach(Array(mutedEntries.enumerated()), id: \.offset) { idx, entry in
                            HStack(spacing: 10) {
                                StatusPill(text: entry.ruleID, tone: .neutral, monospaced: true)
                                Text(entry.path.replacingOccurrences(of: AppPaths.home, with: "~"))
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(theme.inkSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button(L("Unmute")) {
                                    store.setLintRuleMuted(false, ruleID: entry.ruleID, for: entry.path)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            if idx < mutedEntries.count - 1 {
                                Divider().overlay(theme.subtleBorder)
                            }
                        }
                    }
                    .background(theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                }

                // Compact Hooks Preview below Security Audit (matching Stitch layout)
                if !hooks.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            CPSectionHeader(title: L("Hooks Summary"), trailing: L("%d declared hooks", hooks.count))
                            Button(L("View Full Hooks Map →")) { selectedTab = "Hooks" }
                                .buttonStyle(.borderless)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(theme.accent)
                        }
                        VStack(spacing: 0) {
                            ForEach(Array(hooks.prefix(6).enumerated()), id: \.element.id) { idx, hook in
                                compactHookRow(hook)
                                if idx < min(hooks.count, 6) - 1 {
                                    Divider().overlay(theme.subtleBorder)
                                }
                            }
                        }
                        .background(theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                    }
                }
            }
            .padding(20)
        }
    }

    private func findingRow(_ row: AuditRow) -> some View {
        let tone: SemanticTone = row.issue.severity == .error ? .error : (row.issue.severity == .warning ? .warning : .accent)
        let label = (row.issue.severity == .error ? L("High") : row.issue.severity == .warning ? L("Warning") : L("Info"))
            + (row.issue.ruleID.map { " · \($0)" } ?? "")

        return HStack(alignment: .center, spacing: 12) {
            StatusPill(text: label, tone: tone)
                .frame(minWidth: 140, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.agentName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                    Text("·")
                        .foregroundStyle(theme.inkMuted)
                    Text(row.filePath.replacingOccurrences(of: AppPaths.home, with: "~"))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(theme.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text(row.issue.message)
                    .font(.system(size: 12))
                    .foregroundStyle(theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Button(L("Open file")) { store.openFile(row.filePath) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                if let ruleID = row.issue.ruleID {
                    Button(L("Mute")) {
                        store.setLintRuleMuted(true, ruleID: ruleID, for: row.filePath)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func compactHookRow(_ entry: HookMapEntry) -> some View {
        let isOrphan = !entry.missingPaths.isEmpty
        return HStack(spacing: 10) {
            Text(entry.event)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(theme.inkPrimary)
                .frame(width: 110, alignment: .leading)
            StatusPill(text: entry.agentName, tone: .neutral)
            StatusPill(text: L(entry.layer.rawValue), tone: .accent)
            Text(Secrets.maskLine(entry.command))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(isOrphan ? theme.error : theme.inkSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            StatusPill(text: isOrphan ? L("Orphan") : L("Active"), tone: isOrphan ? .error : .success)
            Button(L("Open")) { store.openFile(entry.sourcePath) }
                .buttonStyle(.borderless)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(theme.accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    // MARK: - Diagnostics & Export Tab

    private var diagnosticsTab: some View {
        let ctx = AnalysisContext(agentID: selectedAgentForDiagnostics, projectRoot: store.activeProjectRoot)
        let analysis = store.configurationAnalysis(ctx)
        let knowledge = store.knowledgeAnalysis(ctx, configuration: analysis)
        let contextMcp = McpComparison.sources(
            store.mcpIndex.filter { McpComparison.family($0) == selectedAgentForDiagnostics },
            project: store.activeProjectRoot,
            profile: ""
        )
        let files = store.agents.filter {
            $0.id.components(separatedBy: "::").first == selectedAgentForDiagnostics
                && ($0.projectRoot == nil || $0.projectRoot == store.activeProjectRoot)
        }.flatMap(\.files)

        return VStack(spacing: 0) {
            HStack {
                Text(L("Agent for report:"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.inkSecondary)
                Picker(L("Agent"), selection: $selectedAgentForDiagnostics) {
                    ForEach(AgentRegistry.definitions.filter { !OrcaIntegration.isOrcaAgentID($0.id) }, id: \.id) {
                        Text($0.name).tag($0.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 180)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)

            DiagnosticsView(
                configuration: analysis,
                diagnostics: DiagnosticReportBuilder.diagnostics(
                    configuration: analysis,
                    knowledge: knowledge,
                    files: files,
                    mcp: contextMcp
                )
            )
        }
    }

    private func severityRank(_ s: FileIssue.Severity) -> Int {
        switch s {
        case .error: 2
        case .warning: 1
        case .info: 0
        }
    }
}
