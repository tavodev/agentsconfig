import SwiftUI

/// Global `⌘K` Command Palette & Quick Search across destinations, agents,
/// MCP servers, and redacted configuration files.
struct CommandPaletteView: View {
    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var fileHits: [CatalogSearchHit] = []
    @State private var searching = false
    @FocusState private var searchFocused: Bool

    private var theme: CPTheme { CPTheme(scheme: scheme) }

    private struct QuickAction: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let icon: String
        let badge: String?
        let perform: () -> Void
    }

    private var quickDestinations: [QuickAction] {
        let all: [QuickAction] = [
            QuickAction(id: "nav-overview", title: L("Command Center"), subtitle: L("Fleet health, triage & context overview"), icon: "square.grid.2x2", badge: nil) {
                store.selectedAgentID = ConfigStore.overviewID
            },
            QuickAction(id: "nav-activity", title: L("Activity & History"), subtitle: L("Live file watcher events & rollback"), icon: "clock.arrow.circlepath", badge: store.externalChanges.isEmpty ? nil : "\(store.externalChanges.count)") {
                store.selectedAgentID = ConfigStore.activityID
            },
            QuickAction(id: "nav-mcp", title: L("MCP Hub"), subtitle: L("Cross-agent server matrix & static health checks"), icon: "server.rack", badge: store.mcpNames.isEmpty ? nil : "\(store.mcpNames.count)") {
                store.selectedAgentID = ConfigStore.mcpID
            },
            QuickAction(id: "nav-knowledge", title: L("Instructions & Skills"), subtitle: L("Context budget, drift alignment & skills library"), icon: "doc.text.magnifyingglass", badge: nil) {
                store.selectedAgentID = ConfigStore.knowledgeID
            },
            QuickAction(id: "nav-security", title: L("Security & Hooks"), subtitle: L("Security audit, hooks map & diagnostics export"), icon: "shield.lefthalf.filled", badge: nil) {
                store.selectedAgentID = ConfigStore.securityID
            },
            QuickAction(id: "nav-setup", title: L("Setup Transfer"), subtitle: L("Export or import redacted configuration bundles"), icon: "square.and.arrow.up.on.square", badge: nil) {
                store.showSetupExport = true
            },
            QuickAction(id: "nav-settings", title: L("Settings"), subtitle: L("Appearance, privacy, history encryption & roots"), icon: "gearshape", badge: nil) {
                store.selectedAgentID = ConfigStore.settingsID
            },
        ]
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.subtitle.localizedCaseInsensitiveContains(query)
        }
    }

    private var matchingMcp: [String] {
        guard !query.isEmpty else { return Array(store.mcpNames.prefix(5)) }
        return store.mcpNames.filter { $0.localizedCaseInsensitiveContains(query) }.prefix(8).map { $0 }
    }

    private var matchingAgents: [Agent] {
        let list = store.agents.filter { agent in
            if store.activeProjectRoot.isEmpty { return agent.projectRoot == nil }
            return agent.projectRoot == nil || agent.projectRoot == store.activeProjectRoot
        }
        guard !query.isEmpty else { return Array(list.prefix(6)) }
        return list.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || ($0.accountEmail?.localizedCaseInsensitiveContains(query) ?? false)
        }.prefix(8).map { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Search input header
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(theme.inkMuted)
                TextField(L("Search settings, MCP servers, skills, hooks, files…"), text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(theme.inkPrimary)
                    .focused($searchFocused)
                if searching {
                    ProgressView().controlSize(.small)
                } else if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.inkMuted)
                    }
                    .buttonStyle(.plain)
                }
                Text("ESC")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(theme.inkMuted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(theme.elevated, in: RoundedRectangle(cornerRadius: 4))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background(theme.card)

            Divider().overlay(theme.border)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if !quickDestinations.isEmpty {
                        section(L("Navigation")) {
                            ForEach(quickDestinations) { item in
                                paletteRow(icon: item.icon, title: item.title, subtitle: item.subtitle, trailing: item.badge) {
                                    item.perform()
                                    dismiss()
                                }
                            }
                        }
                    }

                    if !matchingMcp.isEmpty {
                        section(L("MCP servers")) {
                            ForEach(matchingMcp, id: \.self) { name in
                                paletteRow(icon: "server.rack", title: name, subtitle: L("Open in MCP Hub"), trailing: nil, monospaced: true) {
                                    store.selectedMcpName = name
                                    store.selectedAgentID = ConfigStore.mcpID
                                    dismiss()
                                }
                            }
                        }
                    }

                    if !matchingAgents.isEmpty {
                        section(L("Agents")) {
                            ForEach(matchingAgents) { agent in
                                let scopeTag = agent.projectRoot.map { store.projectLabel($0) } ?? L("Global")
                                let subtitle = [agent.accountEmail, scopeTag, L("%d files", agent.files.filter { store.listsFile($0) }.count)]
                                    .compactMap { $0 }.joined(separator: " · ")
                                paletteRow(icon: "cpu", title: agent.shortDisplayName, subtitle: subtitle, trailing: agent.issueCount > 0 ? "\(agent.issueCount)" : nil) {
                                    store.selectedAgentID = agent.id
                                    store.selectedPath = agent.files.first(where: { store.listsFile($0) })?.path
                                    dismiss()
                                }
                            }
                        }
                    }

                    if !query.isEmpty {
                        section(L("Files & redacted content")) {
                            if fileHits.isEmpty && !searching {
                                Text(L("No matching files or keys found."))
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.inkMuted)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                            } else {
                                ForEach(fileHits.prefix(25)) { hit in
                                    paletteRow(
                                        icon: "doc.text",
                                        title: hit.path.replacingOccurrences(of: AppPaths.home, with: "~"),
                                        subtitle: hit.excerpt.replacingOccurrences(of: "\n", with: " "),
                                        trailing: nil,
                                        monospaced: true
                                    ) {
                                        store.openFile(hit.path)
                                        dismiss()
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
            .background(theme.canvas)

            Divider().overlay(theme.border)
            HStack {
                Text(L("Searches redacted content across loaded configs (up to 2 MB/file)."))
                    .font(.system(size: 11))
                    .foregroundStyle(theme.inkMuted)
                Spacer()
                Button(L("Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(theme.sidebar)
        }
        .frame(width: 660, height: 500)
        .onAppear { searchFocused = true }
        .task(id: query) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { fileHits = []; searching = false; return }
            searching = true
            let results = await store.searchCatalog(trimmed)
            guard !Task.isCancelled else { return }
            fileHits = results
            searching = false
        }
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.5)
                .foregroundStyle(theme.inkMuted)
                .padding(.horizontal, 8)
            VStack(spacing: 2) {
                content()
            }
        }
    }

    private func paletteRow(
        icon: String,
        title: String,
        subtitle: String,
        trailing: String?,
        monospaced: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(theme.inkSecondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium, design: monospaced ? .monospaced : .default))
                        .foregroundStyle(theme.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.inkMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer()
                if let trailing {
                    StatusPill(text: trailing, tone: .neutral)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(theme.card, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(theme.subtleBorder, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
