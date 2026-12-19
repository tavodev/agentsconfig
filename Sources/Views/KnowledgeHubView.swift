import SwiftUI
import AppKit

/// Unified **Instructions, Skills & Context Budget** hub replacing the buried
/// sub-tabs of `WorkspaceAnalysisView`: always-visible Pre-Task Context Budget
/// meter at top, focused 3-tab switcher (`Instructions & Drift`, `Skills Library`,
/// `Effective Precedence`), and compact Simulation Options popover.
struct KnowledgeHubView: View {
    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @AppStorage("contextBudgetThreshold", store: AppSettings.defaults) private var budgetThreshold = 8_000

    @State private var context = AnalysisContext()
    @State private var analysis = ConfigurationAnalysis(context: AnalysisContext())
    @State private var knowledge = KnowledgeAnalysis()
    @State private var budget = ContextBudget(threshold: 8_000)
    @State private var selectedTab = "Instructions"
    @State private var query = ""
    @State private var showSimulationOptions = false

    private var theme: CPTheme { CPTheme(scheme: scheme) }

    private var editableAgentIDs: [AgentDefinition] {
        store.editableCatalogDefinitions
    }

    private func recomputeBudget() {
        let contextMcp = McpComparison.sources(
            store.mcpIndex.filter { McpComparison.family($0) == context.agentID },
            project: context.projectRoot,
            profile: context.profile
        )
        budget = ContextBudget.build(knowledge: knowledge, mcp: contextMcp, threshold: budgetThreshold)
    }

    private func update() {
        context.projectRoot = store.activeProjectRoot
        if context.workingDirectory.isEmpty || (!context.projectRoot.isEmpty && !context.workingDirectory.hasPrefix(context.projectRoot)) {
            context.workingDirectory = context.projectRoot
        }
        analysis = store.configurationAnalysis(context)
        knowledge = store.knowledgeAnalysis(context, configuration: analysis)
        recomputeBudget()
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top Header + Pre-Task Context Budget Bar
            VStack(alignment: .leading, spacing: 14) {
                contextBudgetCard
                tabBar
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)
            .background(theme.canvas)

            Divider().overlay(theme.border)

            // Active Tab Content
            Group {
                switch selectedTab {
                case "Skills":
                    skillsTab
                case "Precedence":
                    precedenceTab
                default:
                    instructionsAndDriftTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.canvas)
        }
        .background(theme.canvas)
        .onAppear {
            if let initial = store.knowledgeInitialTab {
                selectedTab = initial
                store.knowledgeInitialTab = nil
            }
            if !editableAgentIDs.contains(where: { $0.id == context.agentID }), let first = editableAgentIDs.first {
                context.agentID = first.id
            }
            update()
        }
        .onChange(of: store.activeProjectRoot) { _, _ in update() }
        .onChange(of: context) { _, _ in update() }
        .onChange(of: store.analysisRevision) { _, _ in update() }
        .onChange(of: budgetThreshold) { _, _ in recomputeBudget() }
        .onChange(of: store.knowledgeInitialTab) { _, next in
            if let next {
                selectedTab = next
                store.knowledgeInitialTab = nil
            }
        }
    }

    // MARK: - Pre-Task Context Budget Card

    private var contextBudgetCard: some View {
        let instTok = budget.tokens(.instruction)
        let skillTok = budget.tokens(.skill)
        let total = max(0, budget.total)
        let limit = max(1, budget.threshold)
        let ratio = min(1.0, Double(total) / Double(limit))
        let instRatio = total > 0 ? ratio * (Double(instTok) / Double(total)) : 0
        let skillRatio = total > 0 ? ratio * (Double(skillTok) / Double(total)) : 0
        let pct = Int(round((Double(total) / Double(limit)) * 100))
        let pctTone: SemanticTone = budget.exceedsThreshold ? .error : (pct >= 75 ? .warning : .accent)

        return CPCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "gauge.with.needle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.accent)
                    Text(L("Pre-Task Context Budget"))
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(theme.inkPrimary)
                    Text("·")
                        .foregroundStyle(theme.inkMuted)
                    Picker(L("Agent"), selection: $context.agentID) {
                        ForEach(editableAgentIDs, id: \.id) { def in
                            Text(def.name).tag(def.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(maxWidth: 160)

                    Spacer()

                    HStack(spacing: 6) {
                        Text("~\(total.formatted()) / \(budget.threshold.formatted()) \(L("est. tokens"))")
                            .font(.system(size: 13, weight: .bold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(theme.inkPrimary)
                        StatusPill(text: "\(pct)%", tone: pctTone)
                    }
                }

                // Segmented progress bar
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.elevated)
                        HStack(spacing: 2) {
                            if instRatio > 0 {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(theme.accentFill)
                                    .frame(width: max(4, geo.size.width * instRatio))
                            }
                            if skillRatio > 0 {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(theme.purple)
                                    .frame(width: max(4, geo.size.width * skillRatio))
                            }
                        }
                    }
                }
                .frame(height: 7)

                HStack(spacing: 16) {
                    legendDot(color: theme.accentFill, label: "\(L("Instructions")) (~\(instTok.formatted()))")
                    legendDot(color: theme.purple, label: "\(L("Skills metadata")) (~\(skillTok.formatted()))")
                    legendDot(color: theme.inkMuted, label: "\(budget.mcpServers) \(L("MCP servers"))")
                    Spacer()
                    let conditional = budget.tokens(nil, .conditional)
                    Text(conditional > 0
                         ? L("Approximate (bytes ÷ 4) · Conditional rules could add ~%d", conditional)
                         : L("Approximate (bytes ÷ 4, not a tokenizer)"))
                        .font(.system(size: 11))
                        .foregroundStyle(theme.inkMuted)
                }
            }
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(theme.inkSecondary)
        }
    }

    // MARK: - Sub-navigation + Compact Controls

    private var tabBar: some View {
        let projectDrift = store.activeProjectRoot.isEmpty ? [] : store.divergences(projectRoot: store.activeProjectRoot)
        let globalDrift = store.divergences(projectRoot: "")
        let driftTotal = projectDrift.count + globalDrift.count

        return HStack(spacing: 8) {
            tabButton(id: "Instructions", icon: "doc.text", title: L("Instructions & Drift"), badge: driftTotal > 0 ? "\(driftTotal)" : nil, badgeTone: .warning)
            tabButton(id: "Skills", icon: "sparkles", title: L("Skills Library"), badge: "\(knowledge.skills.count)", badgeTone: .neutral)
            tabButton(id: "Precedence", icon: "slider.horizontal.3", title: L("Effective Precedence"), badge: "\(analysis.settings.count)", badgeTone: .neutral)

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(theme.inkMuted)
                TextField(L("Filter…"), text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .frame(width: 150)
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

            Button {
                showSimulationOptions.toggle()
            } label: {
                Label(L("Context options"), systemImage: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .popover(isPresented: $showSimulationOptions, arrowEdge: .bottom) {
                simulationOptionsPopover
            }
        }
    }

    private func tabButton(id: String, icon: String, title: String, badge: String?, badgeTone: SemanticTone) -> some View {
        let active = selectedTab == id
        return Button {
            selectedTab = id
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                Text(title)
                    .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                if let badge {
                    StatusPill(text: badge, tone: active ? .accent : badgeTone)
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

    private var simulationOptionsPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Simulation assumptions"))
                .font(.system(size: 13, weight: .bold))
            Text(L("These controls simulate an analysis context. They do not change client settings or grant permissions."))
                .font(.system(size: 11.5))
                .foregroundStyle(theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Text(L("Working folder")).font(.caption.weight(.semibold))
                HStack {
                    Text(context.workingDirectory.isEmpty ? L("Global") : context.workingDirectory)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(L("Choose…")) {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        if panel.runModal() == .OK, let path = panel.url?.path {
                            context.workingDirectory = path
                        }
                    }
                    .controlSize(.small)
                    .disabled(context.projectRoot.isEmpty)
                }
            }

            TextField(L("Client version (optional)"), text: $context.version)
                .textFieldStyle(.roundedBorder)
            TextField(L("Codex profile (optional)"), text: $context.profile)
                .textFieldStyle(.roundedBorder)
                .disabled(context.agentID != "codex")
            TextField(L("Target file for path rules (relative, optional)"), text: $context.targetFile)
                .textFieldStyle(.roundedBorder)

            Picker(L("Trust assumption"), selection: $context.trust) {
                ForEach(AnalysisContext.Trust.allCases, id: \.self) {
                    Text(L($0.rawValue)).tag($0)
                }
            }
        }
        .padding(16)
        .frame(width: 360)
    }

    // MARK: - Tab 1: Instructions & Drift

    private var instructionsAndDriftTab: some View {
        let filteredInstructions = knowledge.instructions.filter {
            query.isEmpty || $0.path.localizedCaseInsensitiveContains(query) || $0.text.localizedCaseInsensitiveContains(query)
        }

        return HStack(alignment: .top, spacing: 0) {
            // Left: Cross-Agent Alignment (Divergences)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(L("Cross-Agent Alignment"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.inkPrimary)
                    Spacer()
                    Text(L("Diff preview before any change"))
                        .font(.system(size: 11))
                        .foregroundStyle(theme.inkMuted)
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 8)

                DivergenceView(projectRoot: store.activeProjectRoot, query: query)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().overlay(theme.border)

            // Right: Active Instruction Chain (with Open buttons!)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    CPSectionHeader(
                        title: L("Active Instruction Chain"),
                        trailing: L("%d sources · load order", filteredInstructions.count)
                    )

                    if !knowledge.notices.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(knowledge.notices, id: \.self) { notice in
                                Text(L(notice))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(theme.inkSecondary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.card, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.border, lineWidth: 1))
                    }

                    if filteredInstructions.isEmpty {
                        CPCard {
                            Text(L("No instructions found for this context."))
                                .font(.system(size: 12))
                                .foregroundStyle(theme.inkSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        LazyVStack(spacing: 8) {
                            ForEach(Array(filteredInstructions.enumerated()), id: \.offset) { index, item in
                                instructionCard(index: index + 1, item: item)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .frame(width: 420)
            .background(theme.sidebar.opacity(0.45))
        }
    }

    private func instructionCard(index: Int, item: InstructionSource) -> some View {
        let estTokens = item.includedBytes / 4
        let stateTone: SemanticTone = item.state == "Candidate" || item.state == "Included" ? .success
            : (item.state == "Excluded" || item.state == "Missing" ? .neutral : .warning)

        return CPCard(padding: 11) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("\(index)")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(theme.inkMuted)
                        .frame(width: 20, height: 20)
                        .background(theme.elevated, in: RoundedRectangle(cornerRadius: 5))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(URL(fileURLWithPath: item.path).lastPathComponent)
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(theme.inkPrimary)
                            .lineLimit(1)
                        Text(item.path.replacingOccurrences(of: AppPaths.home, with: "~"))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(theme.inkMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Text("~\(estTokens.formatted()) tok")
                        .font(.system(size: 11, design: .monospaced).monospacedDigit())
                        .foregroundStyle(theme.inkSecondary)
                }

                HStack(spacing: 6) {
                    StatusPill(text: L(item.state), tone: stateTone)
                    if let importedBy = item.importedBy {
                        Text("@import ← \(URL(fileURLWithPath: importedBy).lastPathComponent)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(theme.inkMuted)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button(L("Open")) { store.openFile(item.path) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
            }
        }
    }

    // MARK: - Tab 2: Skills Library

    private var skillsTab: some View {
        let filtered = knowledge.skills.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.description.localizedCaseInsensitiveContains(query)
        }
        return SkillPackagesView(
            packages: filtered,
            projectRoot: store.activeProjectRoot.isEmpty ? nil : store.activeProjectRoot
        )
    }

    // MARK: - Tab 3: Effective Precedence & Sources

    private var precedenceTab: some View {
        let filteredSettings = analysis.settings.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                || $0.value.localizedCaseInsensitiveContains(query)
                || $0.state.localizedCaseInsensitiveContains(query)
        }

        return HStack(spacing: 0) {
            // Resolved effective settings
            List {
                if !analysis.notices.isEmpty {
                    Section {
                        ForEach(analysis.notices, id: \.self) {
                            Text(L($0)).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                if filteredSettings.isEmpty {
                    ContentUnavailableView(
                        L("No settings found"),
                        systemImage: "slider.horizontal.3",
                        description: Text(L("Inspect layer sources on the right for missing or unobserved configuration."))
                    )
                }
                ForEach(filteredSettings) { setting in
                    DisclosureGroup {
                        ForEach(Array(setting.origins.enumerated()), id: \.offset) { _, origin in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    StatusPill(text: L(origin.state), tone: origin.state == "Applied" ? .success : (origin.state == "Restricted" ? .warning : .neutral))
                                    Text(origin.source.replacingOccurrences(of: AppPaths.home, with: "~"))
                                        .font(.caption.monospaced())
                                        .textSelection(.enabled)
                                    Spacer()
                                    Button(L("Open")) { store.openFile(origin.source) }
                                        .controlSize(.small)
                                }
                                Text(origin.value).font(.caption.monospaced()).textSelection(.enabled)
                                if !origin.reason.isEmpty {
                                    Text(L(origin.reason)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Text(setting.name)
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                .frame(minWidth: 160, maxWidth: 260, alignment: .leading)
                            Text(setting.value)
                                .font(.system(size: 12.5, design: .monospaced))
                                .lineLimit(2)
                                .textSelection(.enabled)
                            Spacer()
                            StatusPill(
                                text: L(setting.state),
                                tone: setting.state == "Restricted" ? .warning : (setting.state == "Applied" ? .success : .neutral)
                            )
                        }
                    }
                    .accessibilityIdentifier("resolved:" + setting.id)
                }
            }
            .listStyle(.inset)

            Divider().overlay(theme.border)

            // Precedence Sources Rail
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    CPSectionHeader(title: L("Layer Sources"), trailing: "\(analysis.sources.count)")
                    ForEach(analysis.sources) { source in
                        CPCard(padding: 11) {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(L(source.label))
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(theme.inkPrimary)
                                    Spacer()
                                    StatusPill(
                                        text: L(source.state),
                                        tone: source.state == "Missing" ? .neutral : (source.state == "Invalid" ? .error : .success)
                                    )
                                }
                                Text(source.path.replacingOccurrences(of: AppPaths.home, with: "~"))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(theme.inkSecondary)
                                    .textSelection(.enabled)
                                if !source.reason.isEmpty {
                                    Text(L(source.reason))
                                        .font(.system(size: 11))
                                        .foregroundStyle(theme.inkMuted)
                                }
                                if source.state != "Missing" {
                                    Button(L("Open file")) { store.openFile(source.path) }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
            .frame(width: 340)
            .background(theme.sidebar.opacity(0.45))
        }
    }
}
