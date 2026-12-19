import Foundation

/// Unified fleet health & triage projection for the Command Center and sidebar
/// badges. Pure aggregation over the data `ConfigStore` already holds in memory.
enum TriageCategory: String, CaseIterable, Identifiable {
    case security = "Security"
    case mcp = "MCP"
    case drift = "Drift"
    case orca = "Orca"
    case external = "External"

    var id: String { rawValue }
}

enum TriageSeverity: Int, Comparable {
    case info = 0
    case warning = 1
    case error = 2

    static func < (lhs: TriageSeverity, rhs: TriageSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .error: "High"
        case .warning: "Warning"
        case .info: "Info"
        }
    }
}

struct TriageItem: Identifiable, Hashable {
    let id: String
    let category: TriageCategory
    let severity: TriageSeverity
    let badgeText: String
    let title: String
    let subtitle: String
    let agentName: String
    let agentID: String?
    let filePath: String?
    let sourcePath: String?
    let mcpServerName: String?
    let ruleID: String?
    let timestamp: Date?
    let codeSnippet: String?
    let explanation: String
    let layerProvenance: String
}

struct FleetAgentCardSummary: Identifiable {
    let id: String
    let agent: Agent
    let displayName: String
    let fileCount: Int
    let mcpCount: Int
    let issueCount: Int
    let mcpErrorCount: Int
    let driftCount: Int
    let estimatedTokens: Int
    let tokenThreshold: Int
    let isOrca: Bool
    let isSelectedOrca: Bool
    let isReadOnly: Bool

    var tokenRatio: Double {
        guard tokenThreshold > 0 else { return 0 }
        return min(1.0, Double(estimatedTokens) / Double(tokenThreshold))
    }
}

struct FleetHealthSummary {
    let projectRoot: String
    let securityCount: Int
    let lintErrorCount: Int
    let mcpHealthyCount: Int
    let mcpTotalCount: Int
    let mcpErrorCount: Int
    let driftCount: Int
    let externalChangeCount: Int
    let highestContextTokens: Int
    let tokenThreshold: Int
    let triageItems: [TriageItem]
    let agentCards: [FleetAgentCardSummary]

    func count(for category: TriageCategory) -> Int {
        triageItems.filter { $0.category == category }.count
    }
}

@MainActor
enum FleetHealthBuilder {

    static func build(store: ConfigStore, projectRoot: String, tokenThreshold: Int) -> FleetHealthSummary {
        let scopedAgents = store.agents.filter { agent in
            if projectRoot.isEmpty { return agent.projectRoot == nil }
            return agent.projectRoot == nil || agent.projectRoot == projectRoot
        }
        let selectedOrcaIDs = store.selectedOrcaAgentIDs
        let readOnlyIDs = SidebarGrouping.inventoryIDs

        var items: [TriageItem] = []
        var seenFileIssues = Set<String>()
        var securityCount = 0
        var lintErrorCount = 0
        // Memoize snippet extraction & Orca source path per file: a single file
        // with 130+ lint findings used to run Secrets.maskText 130+ times!
        var snippetByPath: [String: String?] = [:]
        var orcaSourceByPath: [String: String?] = [:]

        // 1. Security & Lint findings across scoped files
        for agent in scopedAgents {
            for file in agent.files where !file.issues.isEmpty {
                let isOrcaIssue = OrcaIntegration.isOrcaAgentID(agent.id)
                let provenance = "\(file.projectScopeLabel(projectRoot: agent.projectRoot)) · \(tilde(file.path))"
                let snippet: String?
                if let cached = snippetByPath[file.path] {
                    snippet = cached
                } else {
                    let computed = extractSnippet(for: file.path, in: store)
                    snippetByPath[file.path] = computed
                    snippet = computed
                }
                let sourcePath: String?
                if let cached = orcaSourceByPath[file.path] {
                    sourcePath = cached
                } else {
                    let computed = isOrcaIssue ? OrcaIntegration.sourcePath(for: file.path) : nil
                    orcaSourceByPath[file.path] = computed
                    sourcePath = computed
                }
                for (idx, issue) in file.issues.enumerated() {
                    let dedupKey = "\(file.path)|\(issue.ruleID ?? "")|\(issue.message)"
                    guard seenFileIssues.insert(dedupKey).inserted else { continue }
                    let severity: TriageSeverity = switch issue.severity {
                    case .error: .error
                    case .warning: .warning
                    case .info: .info
                    }
                    if severity == .error { lintErrorCount += 1 }
                    if issue.ruleID != nil || severity >= .warning { securityCount += 1 }
                    let category: TriageCategory = isOrcaIssue && issue.ruleID == nil ? .orca : .security
                    let badge = category == .orca
                        ? "Orca · Sync"
                        : (severity == .error ? "Security · High" : severity == .warning ? "Lint · Warning" : "Lint · Info")
                    items.append(TriageItem(
                        id: "lint:\(file.path):\(idx):\(issue.ruleID ?? "core")",
                        category: category,
                        severity: severity,
                        badgeText: badge,
                        title: "\(agent.shortDisplayName) · \(file.displayName)",
                        subtitle: issue.message,
                        agentName: agent.shortDisplayName,
                        agentID: agent.id,
                        filePath: file.path,
                        sourcePath: sourcePath,
                        mcpServerName: nil,
                        ruleID: issue.ruleID,
                        timestamp: file.mtime,
                        codeSnippet: snippet,
                        explanation: issue.message,
                        layerProvenance: provenance
                    ))
                }
            }
        }

        // 2. MCP static health checks across contextual servers
        let expectedFilter = projectRoot.isEmpty ? "__all__" : projectRoot
        let allMcpSources = store.mcpProjectFilter == expectedFilter
            ? store.comparedMcpSources
            : McpComparison.sources(
                store.mcpIndex,
                project: projectRoot.isEmpty ? nil : projectRoot,
                profile: store.mcpProfileFilter
            )
        let mcpSources = allMcpSources.filter { $0.state != "Outside context" }
        let mcpByName = Dictionary(grouping: mcpSources.map(\.entry), by: \.name)
        var mcpErrorCount = 0
        var mcpUnhealthyCount = 0
        var mcpErrorByFamily: [String: Int] = [:]

        for (serverName, entries) in mcpByName.sorted(by: { $0.key < $1.key }) {
            let nonMirror = entries.filter { !store.isOrcaMirror($0) }
            let findings = nonMirror.flatMap { entry -> [(McpServerEntry, McpCheckFinding)] in
                store.mcpChecks(for: entry).filter { $0.severity > .info }.map { (entry, $0) }
            }
            guard !findings.isEmpty else { continue }
            mcpUnhealthyCount += 1
            let worst = findings.map { $0.1.severity }.max() ?? .warning
            let sev: TriageSeverity = worst == .error ? .error : .warning
            if sev == .error { mcpErrorCount += 1 }
            let affectedAgents = Array(Set(findings.map { $0.0.agentName })).sorted()
            for (entry, _) in findings {
                mcpErrorByFamily[ConfigStore.mcpMatrixFamily(entry.agentID), default: 0] += 1
            }
            let first = findings[0]
            items.append(TriageItem(
                id: "mcp:\(serverName)",
                category: .mcp,
                severity: sev,
                badgeText: sev == .error ? "MCP · Error" : "MCP · Warning",
                title: "\(serverName) — \(first.1.message)",
                subtitle: L("Affected: %@", affectedAgents.joined(separator: ", ")),
                agentName: affectedAgents.joined(separator: ", "),
                agentID: first.0.agentID,
                filePath: first.0.sourcePath,
                sourcePath: nil,
                mcpServerName: serverName,
                ruleID: nil,
                timestamp: nil,
                codeSnippet: first.0.command ?? first.0.url,
                explanation: findings.map { "\($0.0.agentName): \($0.1.message)" }.joined(separator: "\n"),
                layerProvenance: tilde(first.0.sourcePath)
            ))
        }

        let mcpTotal = mcpByName.count
        let mcpHealthy = max(0, mcpTotal - mcpUnhealthyCount)

        // 3. Cross-agent Drift (Instructions, Skills, MCP)
        let projectDrift = projectRoot.isEmpty ? [] : store.divergences(projectRoot: projectRoot)
        let globalDrift = store.divergences(projectRoot: "")
        let allDrift = projectDrift + globalDrift
        var driftByFamily: [String: Int] = [:]
        for div in allDrift {
            for member in div.members {
                driftByFamily[member.family, default: 0] += 1
            }
            for missing in div.missingFamilies {
                driftByFamily[missing, default: 0] += 1
            }
            let members = div.members.map(\.familyName).joined(separator: ", ")
            items.append(TriageItem(
                id: "drift:\(div.id)",
                category: .drift,
                severity: .warning,
                badgeText: "Drift · \(div.kind.rawValue)",
                title: "\(div.subject) — \(L(div.kind.rawValue))",
                subtitle: L(div.summary),
                agentName: members,
                agentID: div.members.first?.family,
                filePath: div.members.first?.path,
                sourcePath: nil,
                mcpServerName: div.kind == .mcp ? div.subject : nil,
                ruleID: nil,
                timestamp: nil,
                codeSnippet: div.members.map { "\($0.familyName): \(tilde($0.path))" }.joined(separator: "\n"),
                explanation: L(div.summary),
                layerProvenance: div.scope.isEmpty ? L("Global") : store.projectLabel(div.scope)
            ))
        }

        // 4. External Changes (live watcher)
        let externalEntries = store.externalChanges.sorted { $0.value.date > $1.value.date }
        for (path, change) in externalEntries {
            let fileName = URL(fileURLWithPath: path).lastPathComponent
            let ownerAgent = store.agents.first { $0.files.contains { $0.path == path } }
            let agentName = ownerAgent?.shortDisplayName ?? L("Agent")
            let summary = change.isDeletion ? L("File deleted on disk") : DiffEngine.summary(change.changes)
            let diffPreview = change.changes.prefix(6).map { c in
                let op = c.kind == .added ? "+" : c.kind == .removed ? "−" : "~"
                return "\(op) \(c.keyPath): \(c.newValue ?? c.oldValue ?? "")"
            }.joined(separator: "\n")
            items.append(TriageItem(
                id: "external:\(path)",
                category: .external,
                severity: .info,
                badgeText: "External",
                title: "\(fileName) \(L("modified externally"))",
                subtitle: "\(agentName) · \(summary)",
                agentName: agentName,
                agentID: ownerAgent?.id,
                filePath: path,
                sourcePath: nil,
                mcpServerName: nil,
                ruleID: nil,
                timestamp: change.date,
                codeSnippet: diffPreview.isEmpty ? nil : diffPreview,
                explanation: summary,
                layerProvenance: tilde(path)
            ))
        }

        // Sort triage items: highest severity first, then Security > MCP > Orca > Drift > External
        let categoryRank: [TriageCategory: Int] = [.security: 0, .mcp: 1, .orca: 2, .drift: 3, .external: 4]
        items.sort { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
            let lc = categoryRank[lhs.category] ?? 9
            let rc = categoryRank[rhs.category] ?? 9
            if lc != rc { return lc < rc }
            return (lhs.timestamp ?? .distantPast) > (rhs.timestamp ?? .distantPast)
        }

        // 5. Fleet agent summary cards (deduplicated per primary family + Orca)
        let primaryAgents = scopedAgents.filter { $0.projectRoot == nil }
        var cards: [FleetAgentCardSummary] = []
        var highestTokens = 0

        for agent in primaryAgents {
            let familyID = ConfigStore.mcpMatrixFamily(agent.id)
            let isOrca = OrcaIntegration.isOrcaAgentID(agent.id)
            let isSelectedOrca = isOrca && selectedOrcaIDs.contains(agent.id)
            let isReadOnly = readOnlyIDs.contains(familyID)

            // Include matching project-local files for the active project
            let projectSiblings = projectRoot.isEmpty ? [] : scopedAgents.filter {
                $0.projectRoot == projectRoot && ConfigStore.mcpMatrixFamily($0.id) == familyID && !isOrca
            }
            let combinedFiles = agent.files.filter { store.listsFile($0) }
                + projectSiblings.flatMap { $0.files.filter { store.listsFile($0) } }
            let issueCount = agent.issueCount + projectSiblings.reduce(0) { $0 + $1.issueCount }
            let mcpCount = Set(mcpSources.filter {
                isOrca ? $0.entry.agentID == agent.id : ConfigStore.mcpMatrixFamily($0.entry.agentID) == familyID
            }.map(\.entry.name)).count

            // Lightweight instruction + skill token estimate (bytes ÷ 4) without heavy re-resolution
            let approxBytes = combinedFiles.reduce(0) { acc, f in
                guard f.exists else { return acc }
                if f.role == .instructions { return acc + Int(min(f.size, 200_000)) }
                if f.role == .skills { return acc + 240 } // ~60 tokens name+description metadata
                return acc
            }
            let estTokens = approxBytes / 4
            if !isOrca && !isReadOnly { highestTokens = max(highestTokens, estTokens) }

            cards.append(FleetAgentCardSummary(
                id: agent.id,
                agent: agent,
                displayName: agent.shortDisplayName,
                fileCount: combinedFiles.count,
                mcpCount: mcpCount,
                issueCount: issueCount,
                mcpErrorCount: isOrca ? 0 : (mcpErrorByFamily[familyID] ?? 0),
                driftCount: isOrca ? 0 : (driftByFamily[familyID] ?? 0),
                estimatedTokens: estTokens,
                tokenThreshold: tokenThreshold,
                isOrca: isOrca,
                isSelectedOrca: isSelectedOrca,
                isReadOnly: isReadOnly
            ))
        }

        return FleetHealthSummary(
            projectRoot: projectRoot,
            securityCount: securityCount,
            lintErrorCount: lintErrorCount,
            mcpHealthyCount: mcpHealthy,
            mcpTotalCount: mcpTotal,
            mcpErrorCount: mcpErrorCount,
            driftCount: allDrift.count,
            externalChangeCount: externalEntries.count,
            highestContextTokens: highestTokens,
            tokenThreshold: tokenThreshold,
            triageItems: items,
            agentCards: cards
        )
    }

    private static func extractSnippet(for path: String, in store: ConfigStore) -> String? {
        let safe = store.maskedText(for: path, masking: true)
        guard !safe.isEmpty else { return nil }
        var lineCount = 0
        var cut = safe.endIndex
        var idx = safe.startIndex
        while idx < safe.endIndex {
            if safe[idx] == "\n" {
                lineCount += 1
                if lineCount == 14 { cut = idx; break }
            }
            idx = safe.index(after: idx)
        }
        let joined = String(safe[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    private static func tilde(_ path: String) -> String {
        path.replacingOccurrences(of: AppPaths.home, with: "~")
    }
}

extension Agent {
    /// Clean agent name without redundant project folder suffix.
    var shortDisplayName: String {
        guard projectRoot != nil,
              let suffix = name.range(of: " (", options: .backwards) else { return name }
        return String(name[..<suffix.lowerBound])
    }
}

private extension TrackedFile {
    func projectScopeLabel(projectRoot: String?) -> String {
        guard let projectRoot else { return L("User") }
        return L("Project") + " · " + URL(fileURLWithPath: projectRoot).lastPathComponent
    }
}
