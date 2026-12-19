import SwiftUI

/// Cross-agent **Alignment / Drift** list for instructions, skills, and MCP
/// definitions that differ across agents. Every action stages a diff review first.
struct DivergenceView: View {
    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    let projectRoot: String
    let query: String

    private var theme: CPTheme { CPTheme(scheme: scheme) }

    private func filtered(_ items: [Divergence]) -> [Divergence] {
        items.filter { query.isEmpty || $0.subject.localizedCaseInsensitiveContains(query)
            || $0.members.contains { $0.path.localizedCaseInsensitiveContains(query) } }
    }

    var body: some View {
        let project = projectRoot.isEmpty ? [] : filtered(store.divergences(projectRoot: projectRoot))
        let global = filtered(store.divergences(projectRoot: ""))

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("Files and definitions that should match across agents but differ. Nothing is synchronized automatically: each action shows a diff first."))
                    .font(.system(size: 12))
                    .foregroundStyle(theme.inkSecondary)

                if project.isEmpty && global.isEmpty {
                    CPCard(padding: 18) {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(theme.success)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("No divergences"))
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(theme.inkPrimary)
                                Text(L("Instructions, skills and MCP servers agree across agents in this context."))
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.inkSecondary)
                            }
                            Spacer()
                        }
                    }
                }

                if !project.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        CPSectionHeader(title: L("This project"), trailing: "\(project.count)")
                        ForEach(project) { DivergenceRow(divergence: $0) }
                    }
                }

                if !global.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        CPSectionHeader(title: L("Global"), trailing: "\(global.count)")
                        ForEach(global) { DivergenceRow(divergence: $0) }
                    }
                }
            }
            .padding(16)
        }
        .background(theme.canvas)
    }
}

private struct DivergenceRow: View {
    @Environment(ConfigStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    let divergence: Divergence
    @State private var expanded = false
    @State private var basePath = ""
    @State private var otherPath = ""

    private var theme: CPTheme { CPTheme(scheme: scheme) }

    private var base: Divergence.Member? {
        divergence.members.first { $0.path == basePath } ?? divergence.members.first
    }
    private var other: Divergence.Member? {
        divergence.members.first { $0.path == otherPath && $0.path != base?.path }
            ?? divergence.members.first { $0.path != base?.path }
    }

    private var kindTone: SemanticTone {
        switch divergence.kind {
        case .instructions: .warning
        case .skills: .purple
        case .mcp: .accent
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Clickable Header Row
            Button {
                withAnimation(.easeOut(duration: 0.14)) { expanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.inkMuted)
                        .frame(width: 14)
                    StatusPill(text: L(divergence.kind.rawValue), tone: kindTone)
                    Text(divergence.subject)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(theme.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(divergence.members.map(\.familyName).joined(separator: ", "))
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.inkSecondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Divider().overlay(theme.subtleBorder)

                VStack(alignment: .leading, spacing: 12) {
                    Text(L(divergence.summary))
                        .font(.system(size: 12))
                        .foregroundStyle(theme.inkSecondary)

                    // Member file rows
                    VStack(spacing: 6) {
                        ForEach(divergence.members) { member in
                            HStack(spacing: 8) {
                                StatusPill(text: member.familyName, tone: .neutral)
                                Text(member.path.replacingOccurrences(of: AppPaths.home, with: "~"))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(theme.inkPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                                Spacer()
                                Button(L("Open")) { store.openFile(member.path) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                    }

                    if !divergence.missingFamilies.isEmpty, let source = divergence.members.first {
                        HStack(spacing: 8) {
                            Text(L("Missing for"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(theme.inkSecondary)
                            ForEach(divergence.missingFamilies, id: \.self) { family in
                                Button(L("Copy to %@", AgentRegistry.definitions.first { $0.id == family }?.name ?? family)) {
                                    store.copySkill(from: source.path, to: family, scope: divergence.scope)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .accessibilityIdentifier("copy-skill:" + divergence.subject + ":" + family)
                            }
                        }
                    }

                    if divergence.kind == .mcp {
                        Button(L("Compare in MCP")) {
                            store.selectedMcpName = divergence.subject
                            store.selectedAgentID = ConfigStore.mcpID
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    } else if divergence.members.count > 1, let base, let other {
                        compareSection(base: base, other: other)
                    }
                }
                .padding(14)
            }
        }
        .background(theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
        .accessibilityIdentifier("divergence:" + divergence.id)
    }

    @ViewBuilder
    private func compareSection(base: Divergence.Member, other: Divergence.Member) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Text(L("Reference"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                    Picker(L("Reference"), selection: Binding(get: { base.path }, set: { basePath = $0 })) {
                        ForEach(divergence.members) { Text($0.familyName).tag($0.path) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 150)
                }
                HStack(spacing: 6) {
                    Text(L("Compare with"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.inkSecondary)
                    Picker(L("Compare with"), selection: Binding(get: { other.path }, set: { otherPath = $0 })) {
                        ForEach(divergence.members.filter { $0.path != base.path }) { Text($0.familyName).tag($0.path) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 150)
                }
                Spacer()
            }

            // Bounded, scrollable, clipped diff box so tall diffs never overflow sibling controls
            ScrollView([.vertical]) {
                CompareView(
                    baseText: base.text,
                    baseLabel: base.familyName,
                    otherText: other.text,
                    otherLabel: other.familyName,
                    format: .markdown
                )
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 120, maxHeight: 280)
            .background(theme.codeWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
            .clipped()

            HStack(spacing: 8) {
                Button(L("Make %@ match %@", other.familyName, base.familyName)) {
                    store.alignText(target: other.path, toMatch: base.path)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(store.isReadOnly(other.path))
                .accessibilityIdentifier("align:" + other.path)

                let sameFolder = URL(fileURLWithPath: other.path).deletingLastPathComponent() == URL(fileURLWithPath: base.path).deletingLastPathComponent()
                if divergence.kind == .instructions, sameFolder,
                   ["CLAUDE.md", "GEMINI.md"].contains(URL(fileURLWithPath: other.path).lastPathComponent) {
                    Button(L("Import %@ instead", URL(fileURLWithPath: base.path).lastPathComponent)) {
                        store.alignText(target: other.path, toMatch: base.path, importOnly: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isReadOnly(other.path))
                    .help(L("Replace the file with a single @import line so both agents read the same text."))
                }
                Spacer()
            }
        }
    }
}
