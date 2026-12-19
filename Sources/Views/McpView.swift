import SwiftUI

/// The matrix compares agent *families*, while its detail pane still exposes
/// every global/project source. Project-local configurations have synthetic
/// ids (`codex::/path/to/project`), which must not turn a narrow matrix into
/// one column per project.
private func mcpAgentFamilyID(_ id: String) -> String { ConfigStore.mcpMatrixFamily(id) }

private func mcpMatrixAgents(_ agents: [Agent]) -> [Agent] {
    var families = Set<String>()
    return agents.filter { families.insert(mcpAgentFamilyID($0.id)).inserted }
}

/// Redesigned MCP Hub: interactive Server × Agent matrix on the left with
/// color-coded semantic health indicators, paired with an always-visible
/// instant Server Inspector on the right (no modal sheet friction).
struct McpMatrixView: View {
    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.workspaceWidth) private var workspaceWidth
    @State private var query = ""
    @State private var addPath: String?
    @State private var filterMode: FilterMode = .all
    @State private var showInspectorSheet = false

    private enum FilterMode: String, CaseIterable {
        case all = "All"
        case issues = "Issues"
        case diverging = "Diverging"
        case orca = "Orca Mirrors"
    }

    private var theme: CPTheme { CPTheme(scheme: scheme) }

    private func computeFilteredAndCounts() -> (names: [String], counts: [FilterMode: Int]) {
        let summary = store.mcpMatrixSummary
        let sortedNames = Array(summary.contextualByName.keys).sorted()
        var counts: [FilterMode: Int] = [.all: sortedNames.count, .issues: 0, .diverging: 0, .orca: 0]
        var matched: [String] = []
        matched.reserveCapacity(sortedNames.count)
        for name in sortedNames {
            let entries = summary.contextualByName[name] ?? []
            let nonMirror = entries.filter { !store.isOrcaMirror($0) }
            let hasIssue = nonMirror.contains { entry in
                store.mcpChecks(for: entry).contains { $0.severity > .info }
            }
            let isDiverging = summary.diverging.contains(name)
            let hasOrca = entries.count > nonMirror.count || entries.contains { OrcaIntegration.isOrcaAgentID($0.agentID) }
            if hasIssue { counts[.issues, default: 0] += 1 }
            if isDiverging { counts[.diverging, default: 0] += 1 }
            if hasOrca { counts[.orca, default: 0] += 1 }
            if !query.isEmpty && !name.localizedCaseInsensitiveContains(query) { continue }
            let passesMode: Bool = switch filterMode {
            case .all: true
            case .issues: hasIssue
            case .diverging: isDiverging
            case .orca: hasOrca
            }
            if passesMode { matched.append(name) }
        }
        return (matched, counts)
    }

    private var names: [String] {
        computeFilteredAndCounts().names
    }

    private var agents: [Agent] { mcpMatrixAgents(store.agents) }

    private var dockedInspector: Bool { workspaceWidth >= 1020 }

    var body: some View {
        @Bindable var store = store
        let computed = computeFilteredAndCounts()
        let visibleNames = computed.names
        let modeCounts = computed.counts
        let matrixAgents = agents
        HStack(spacing: 0) {
            // Left: Server × Agent Matrix
            GeometryReader { geometry in
                let columnWidth = max(56, min(92, (geometry.size.width - 230) / CGFloat(max(1, matrixAgents.count))))
                VStack(spacing: 0) {
                    // Header
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("MCP Hub"))
                                    .font(.system(size: 20, weight: .bold))
                                    .foregroundStyle(theme.inkPrimary)
                                Text(L("Cross-agent server matrix and static health verification."))
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.inkSecondary)
                            }
                            Spacer()
                            Menu {
                                ForEach(store.agents) { agent in
                                    ForEach(store.mcpTargetFiles(for: agent.id)) { file in
                                        Button("\(agent.name) — \(URL(fileURLWithPath: file.path).lastPathComponent)") {
                                            addPath = file.path
                                        }
                                    }
                                }
                            } label: {
                                Label(L("Add MCP Server"), systemImage: "plus")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .menuStyle(.borderedButton)
                            .controlSize(.small)
                            .disabled(!store.agents.contains { !store.mcpTargetFiles(for: $0.id).isEmpty })
                        }

                        // Filter pills + search + optional Codex profile
                        HStack(spacing: 6) {
                            ForEach(FilterMode.allCases, id: \.self) { mode in
                                CPFilterPill(title: L(mode.rawValue), count: modeCounts[mode] ?? 0, selected: filterMode == mode) {
                                    filterMode = mode
                                }
                            }
                            Spacer()
                            HStack(spacing: 5) {
                                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(theme.inkMuted)
                                TextField(L("Filter servers…"), text: $query)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 12))
                                    .frame(width: 130)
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

                    if store.mcpIndex.isEmpty {
                        ContentUnavailableView(
                            L("No MCP servers"),
                            systemImage: "server.rack",
                            description: Text(L("No agent declares MCP servers in its config."))
                        )
                    } else if visibleNames.isEmpty {
                        ContentUnavailableView.search(text: query)
                    } else {
                        // Matrix Card
                        VStack(spacing: 0) {
                            HStack(spacing: 0) {
                                Text(L("Server"))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(theme.inkSecondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                ForEach(matrixAgents) { agent in
                                    VStack(spacing: 3) {
                                        AgentProductIcon(agent: agent, size: 18)
                                        Text(agent.shortDisplayName)
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(theme.inkSecondary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                    .frame(width: columnWidth)
                                    .accessibilityElement(children: .combine)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(theme.sidebar.opacity(0.6))

                            Divider().overlay(theme.border)

                            ScrollView {
                                LazyVStack(spacing: 0) {
                                    ForEach(Array(visibleNames.enumerated()), id: \.element) { idx, name in
                                        let isSelected = store.selectedMcpName == name
                                        McpMatrixRow(name: name, agents: matrixAgents, columnWidth: columnWidth, selected: isSelected)
                                            .accessibilityIdentifier("mcp-row:" + name)
                                            .contentShape(Rectangle())
                                            .onTapGesture {
                                                store.selectedMcpName = name
                                                if !dockedInspector { showInspectorSheet = true }
                                            }
                                        if idx < visibleNames.count - 1 {
                                            Divider().overlay(theme.subtleBorder)
                                        }
                                    }
                                }
                            }
                        }
                        .background(theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                        .padding(.horizontal, 20)

                        // Legend + Context Footer
                        HStack(spacing: 14) {
                            legendItem(icon: "checkmark.circle", tone: .success, label: L("Healthy"))
                            legendItem(icon: "exclamationmark.circle", tone: .error, label: L("Error"))
                            legendItem(icon: "exclamationmark.triangle", tone: .warning, label: L("Warning / Differs"))
                            legendItem(icon: "pause.circle", tone: .neutral, label: L("Disabled"))
                            Spacer()
                            if !dockedInspector {
                                Button(L("Server details"), systemImage: "sidebar.trailing") { showInspectorSheet = true }
                                    .disabled(store.mcpEntries(for: store.selectedMcpName ?? "").isEmpty)
                                    .controlSize(.small)
                                    .accessibilityIdentifier("mcp-details")
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                    }
                }
                .background(theme.canvas)
            }

            // Right: Instant Docked Server Inspector
            if dockedInspector {
                Divider().overlay(theme.border)
                McpDetailView()
                    .frame(width: 400)
                    .background(theme.card)
            }
        }
        .background(theme.canvas)
        .onAppear { ensureSelection() }
        .onChange(of: names) { _, _ in ensureSelection() }
        .sheet(isPresented: $showInspectorSheet) {
            VStack(spacing: 0) {
                HStack {
                    Text(L("Server details")).font(.headline)
                    Spacer()
                    Button(L("Done")) { showInspectorSheet = false }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(14)
                Divider()
                McpDetailView()
            }
            .frame(width: 520, height: 600)
        }
        .popover(isPresented: Binding(get: { addPath != nil }, set: { if !$0 { addPath = nil } })) {
            if let path = addPath { McpAddForm(path: path) { addPath = nil } }
        }
    }

    private func ensureSelection() {
        if let current = store.selectedMcpName, names.contains(current) { return }
        // Prefer selecting a server with issues or drift so the inspector is immediately useful.
        let summary = store.mcpMatrixSummary
        let prioritized = names.first { name in
            let entries = (summary.contextualByName[name] ?? []).filter { !store.isOrcaMirror($0) }
            return entries.contains { store.mcpChecks(for: $0).contains { $0.severity > .info } }
                || summary.diverging.contains(name)
        }
        store.selectedMcpName = prioritized ?? names.first
    }

    private func legendItem(icon: String, tone: SemanticTone, label: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(theme.tone(tone).fg)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(theme.inkMuted)
        }
    }
}

/// A family indicates presence, not that all of its sources have equal settings.
struct McpMatrixRow: View {
    let name: String
    let agents: [Agent]
    let columnWidth: CGFloat
    var selected: Bool = false
    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = CPTheme(scheme: scheme)
        let summary = store.mcpMatrixSummary
        let all = summary.contextualByName[name] ?? []
        let entries = all.filter { !store.isOrcaMirror($0) }
        let mirrors = all.count - entries.count
        let ownerIDs = Set(all.map { mcpAgentFamilyID($0.agentID) })
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(theme.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    McpCheckBadge(findings: entries.flatMap { store.mcpChecks(for: $0) })
                }
                HStack(spacing: 6) {
                    Text(entries.count == 1 ? L("1 source") : L("%d sources", entries.count))
                        .font(.system(size: 11))
                        .foregroundStyle(theme.inkMuted)
                    if summary.diverging.contains(name) {
                        StatusPill(text: L("Differs"), tone: .warning)
                            .accessibilityIdentifier("mcp-diverges:" + name)
                    }
                    if mirrors > 0 {
                        StatusPill(text: mirrors == 1 ? L("+1 Orca mirror") : L("+%d Orca mirrors", mirrors), tone: .accent)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(agents) { agent in
                let family = mcpAgentFamilyID(agent.id)
                let has = ownerIDs.contains(family)
                let states = summary.states[name]?[family] ?? []
                let familyFindings = entries
                    .filter { mcpAgentFamilyID($0.agentID) == family }
                    .flatMap { store.mcpChecks(for: $0) }
                    .filter { $0.severity > .info }
                let worstFinding = familyFindings.map(\.severity).max()

                let (icon, tone): (String, SemanticTone) = {
                    if !has { return ("minus", .neutral) }
                    if worstFinding == .error { return ("exclamationmark.circle", .error) }
                    if states.contains("Ambiguous") || worstFinding == .warning { return ("exclamationmark.triangle", .warning) }
                    if states == ["Disabled"] { return ("pause.circle", .neutral) }
                    return ("checkmark.circle", .success)
                }()

                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(has ? theme.tone(tone).fg : theme.inkMuted.opacity(0.45))
                    .frame(width: columnWidth)
                    .accessibilityLabel(agent.name + ": " + (states.isEmpty ? L("not configured") : states.sorted().map { L($0) }.joined(separator: ", ")))
                    .help(states.sorted().map { L($0) }.joined(separator: ", "))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(selected ? theme.accentContainer.opacity(theme.isDark ? 0.5 : 0.7) : Color.clear)
        .overlay(alignment: .leading) {
            if selected { Rectangle().fill(theme.accent).frame(width: 3) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Worst static-check severity of a server's sources (issue #21); nothing
/// when every check passed. Details live in the server's agent cards.
struct McpCheckBadge: View {
    let findings: [McpCheckFinding]
    var body: some View {
        let problems = findings.filter { $0.severity > .info }
        if let worst = problems.map(\.severity).max() {
            StatusPill(
                text: problems.count == 1 ? L("1 check") : L("%d checks", problems.count),
                icon: worst.icon,
                tone: worst == .error ? .error : .warning
            )
            .help(L("Static check without starting the server. See Server details."))
        }
    }
}

/// Detail pane: per-agent spec cards for the selected server + copy actions.
struct McpDetailView: View {
    @Environment(ConfigStore.self) private var store

    private var entries: [McpServerEntry] {
        store.selectedMcpName.flatMap { store.mcpMatrixSummary.contextualByName[$0] } ?? []
    }

    private var agents: [Agent] { mcpMatrixAgents(store.agents) }

    private var configuredAgentCount: Int {
        Set(entries.map { mcpAgentFamilyID($0.agentID) }).count
    }

    var body: some View {
        if let name = store.selectedMcpName, !entries.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Image(systemName: "server.rack")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        Text(name)
                            .font(.system(size: 16, weight: .semibold, design: .monospaced))
                        Spacer()
                        Text(L("%d of %d agents", configuredAgentCount, agents.count))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 16)

                    if let err = store.actionError {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(err).font(.caption)
                            Spacer()
                            Button { store.clearActionError() } label: {
                                Image(systemName: "xmark").font(.callout)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 6)
                    }

                    let distinct = entries.filter { !store.isOrcaMirror($0) }
                    if distinct.count > 1 { McpDefinitionDiffView(entries: distinct) }
                    ForEach(agents) { agent in
                        // Orca mirrors are listed on their source's card when it is shown.
                        let familyEntries = entries.filter { entry in
                            mcpAgentFamilyID(entry.agentID) == mcpAgentFamilyID(agent.id)
                                && !(store.isOrcaMirror(entry) && entries.contains { $0.id == store.orcaMcpSource(of: entry)?.id })
                        }
                        if familyEntries.isEmpty {
                            McpMissingCard(agent: agent, source: entries.first)
                        } else {
                            ForEach(familyEntries) { entry in
                                McpAgentCard(agent: agent, entry: entry)
                            }
                        }
                    }
                }
                .padding(.bottom, 20)
            }

        } else {
            ContentUnavailableView(L("Select a server"),
                                   systemImage: "server.rack",
                                   description: Text(L("Pick an MCP server to compare its configuration across agents.")))
        }
    }
}

struct McpAgentCard: View {
    @AppStorage("maskSecrets", store: AppSettings.defaults) private var maskSecrets = true
    let agent: Agent
    let entry: McpServerEntry
    @Environment(ConfigStore.self) private var store

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    AgentProductIcon(agent: agent, size: 16)
                    Text(OrcaIntegration.isOrcaAgentID(entry.agentID) ? entry.agentName : agent.name)
                        .font(.system(size: 13, weight: .semibold))
                    if OrcaIntegration.isOrcaAgentID(entry.agentID),
                       let email = store.agents.first(where: { $0.id == entry.agentID })?.accountEmail {
                        Text(email)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(L(entry.scope)).font(.caption).foregroundStyle(.secondary)
                    if let origin = store.orcaMcpOrigin(entry) { McpOrcaOriginBadge(origin: origin) }
                    if let compared = store.comparedMcpSources.first(where: { $0.id == entry.id }) {
                        Text(L(compared.state)).font(.caption).foregroundStyle(.secondary).help(L(compared.reason))
                    }
                    if let en = entry.enabled {
                        Text(en ? L("enabled") : L("disabled"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    let others = store.contextualMcpIndex.filter {
                        $0.name == entry.name && McpComparison.family($0) != McpComparison.family(entry)
                            && DivergenceDetector.comparableSignature($0) != DivergenceDetector.comparableSignature(entry)
                    }
                    if !others.isEmpty, store.mcpTargetFiles(for: entry.agentID).contains(where: { $0.path == entry.sourcePath }) {
                        Menu(L("Match")) {
                            ForEach(others) { other in
                                Button(other.agentName + " — " + URL(fileURLWithPath: other.sourcePath).lastPathComponent) {
                                    store.copyMcpServer(other, to: entry.agentID, targetPath: entry.sourcePath)
                                }
                            }
                        }
                        .controlSize(.small)
                        .help(L("Replace this definition with another agent's, after reviewing the diff."))
                    }
                    if let target = store.orcaPromotionTarget(for: entry) {
                        Button(L("Promote to %@", target.path.replacingOccurrences(of: AppPaths.home, with: "~"))) {
                            store.promoteOrcaMcpServer(entry)
                        }
                        .controlSize(.small)
                        .help(L("Copy this account-only server to the regular configuration, after reviewing the diff. Orca then shares it with every account."))
                        .accessibilityIdentifier("mcp-promote:" + entry.id)
                    }
                    Button { store.openFile(entry.sourcePath) } label: {
                        Label(L("Open"), systemImage: "doc.text")
                    }
                    .controlSize(.small)
                }
                let mirrors = store.orcaMirrors(of: entry)
                if !mirrors.isEmpty {
                    Label(L("Also in Orca, same definition: %@", mirrors.map(\.agentName).joined(separator: ", ")),
                          systemImage: "square.on.square")
                        .font(.callout).foregroundStyle(.secondary)
                        .help(L("Orca copies this server to these accounts before each launch."))
                }

                HStack(spacing: 8) {
                    Image(systemName: entry.isRemote ? "network" : "terminal")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(width: 16)
                    Text(Secrets.mcpEndpoint(entry.raw, masking: maskSecrets))
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(3)
                }
                if !entry.envKeys.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "key")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(width: 16)
                        Text(entry.envKeys.joined(separator: ", "))
                            .font(.body.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(store.mcpChecks(for: entry)) { finding in
                    Label(finding.detail.map { L(finding.message, Secrets.displayText($0, masking: maskSecrets)) } ?? L(finding.message),
                          systemImage: finding.severity.icon)
                        .font(.callout)
                        .foregroundStyle(finding.severity == .error ? Color.red : finding.severity == .warning ? Color.orange : Color.secondary)
                        .accessibilityIdentifier("mcp-check:" + finding.id)
                }
                if store.agents.contains(where: { $0.id == entry.agentID && $0.projectRoot != nil }) {
                    Label(L("Project configuration · read-only"), systemImage: "lock")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Text(entry.sourcePath.replacingOccurrences(of: AppPaths.home, with: "~"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18)
    }
}

/// Where a server of an Orca home comes from (mirror or account-only).
struct McpOrcaOriginBadge: View {
    let origin: OrcaIntegration.McpOrigin
    var body: some View {
        let (text, help, icon): (String, String, String) = switch origin {
        case .mirrored:
            ("Orca mirror", "Orca copies this server from the regular configuration before each launch; same definition.", "square.on.square")
        case .mirrorDiffers:
            ("Differs from source", "The regular configuration owns this server but defines it differently or no longer has it; Orca updates this copy on its next launch.", "arrow.triangle.2.circlepath")
        case .accountOnly:
            ("Only in this account", "Only this Orca account has this server and Orca keeps it. Promote it to share it with the regular configuration and every account.", "person.crop.circle")
        }
        Label(L(text), systemImage: icon)
            .font(.caption).foregroundStyle(origin == .mirrorDiffers ? Color.orange : Color.secondary)
            .help(L(help))
            .accessibilityIdentifier("mcp-orca-origin")
    }
}

struct McpMissingCard: View {
    let agent: Agent
    let source: McpServerEntry?
    @Environment(ConfigStore.self) private var store

    var body: some View {
        Card {
            HStack(spacing: 8) {
                AgentProductIcon(agent: agent, size: 16)
                    .opacity(0.55)
                Text(agent.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L("not configured"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let source, !store.mcpTargetFiles(for: agent.id).isEmpty {
                    Menu(L("Copy here")) {
                        ForEach(store.mcpTargetFiles(for: agent.id)) { file in
                            Button(URL(fileURLWithPath: file.path).lastPathComponent) {
                                store.copyMcpServer(source, to: agent.id, targetPath: file.path)
                            }
                        }
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 18)

    }
}

/// Shared add form for the structured inspector and the empty MCP matrix.
struct McpAddForm: View {
    let path: String
    let onClose: () -> Void
    @Environment(ConfigStore.self) private var store
    @State private var name = ""
    @State private var transport: McpAdapter.Transport = .stdio
    @State private var command = ""
    @State private var args: [String] = []
    @State private var url = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Add MCP server")).font(.headline)
            Text(path.replacingOccurrences(of: AppPaths.home, with: "~"))
                .font(.caption).foregroundStyle(.secondary)
            TextField(L("Name"), text: $name).accessibilityIdentifier("mcp-name")
            Picker(L("Transport"), selection: $transport) {
                Text("STDIO").tag(McpAdapter.Transport.stdio)
                Text("HTTP").tag(McpAdapter.Transport.http)
                Text("SSE").tag(McpAdapter.Transport.sse)
            }.pickerStyle(.segmented)
            if transport == .stdio {
                TextField(L("Command (e.g. npx)"), text: $command).accessibilityIdentifier("mcp-command")
                Text(L("Arguments (one row per argument; empty rows are preserved)")).font(.caption)
                ScrollView {
                    VStack {
                        ForEach(args.indices, id: \.self) { index in
                            HStack {
                                TextField(L("Argument"), text: $args[index]).accessibilityIdentifier("mcp-argument-\(index)")
                                Button { args.remove(at: index) } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel(L("Remove argument %d", index + 1))
                            }
                        }
                    }
                }.frame(height: min(150, CGFloat(max(1, args.count)) * 34))
                Button(L("Add argument")) { args.append("") }.accessibilityIdentifier("add-mcp-argument")
            } else { TextField(L("Server URL"), text: $url) }
            HStack {
                Button(L("Cancel"), action: onClose)
                Spacer()
                Button(L("Review change")) {
                    if store.addMcpServer(path: path, name: name, transport: transport,
                                          command: command, args: args, url: url) { onClose() }
                }.accessibilityIdentifier("review-mcp").disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder).padding(16).frame(width: 430)
    }
}

struct McpReviewSheet: View {
    let review: ConfigStore.McpReview
    @Environment(ConfigStore.self) private var store
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(review.title ?? L("Review MCP change")).font(.headline)
            Text(review.path.replacingOccurrences(of: AppPaths.home, with: "~")).font(.caption)
            if review.replacesExisting {
                Label(L("This replaces the existing server named %@.", review.name), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            ForEach(review.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
            Text(review.createsFile ? L("Create writes this new file now; nothing is overwritten. Secret values stay hidden in this diff.")
                 : L("Apply updates the editor only. Save writes the file. Secret values stay hidden in this diff."))
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            ScrollView {
                CompareView(baseText: review.originalText, baseLabel: L("Current"),
                            otherText: review.proposedText, otherLabel: L("Proposed"), format: review.format)
            }
            HStack {
                Button(L("Cancel")) { store.cancelMcpReview() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(review.createsFile ? L("Create file") : L("Apply to editor")) { store.confirmMcpReview() }
                    .accessibilityIdentifier("apply-mcp")
                    .buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(minWidth: 680, minHeight: 440)
    }
}
