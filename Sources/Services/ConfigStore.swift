import Foundation
import SwiftUI
import AppKit
import os

/// Scan timings: `log stream --info --predicate 'subsystem == "com.tavodev.agentsconfig"'`,
/// or the "Points of Interest" track in Instruments.
private let scanLog = Logger(subsystem: "com.tavodev.agentsconfig", category: "scan")
private let scanSignposts = OSSignposter(subsystem: "com.tavodev.agentsconfig", category: .pointsOfInterest)

@Observable
@MainActor
final class ConfigStore {

    // MARK: published state
    private(set) var agents: [Agent] = [] { didSet { workspaceRevision &+= 1 } }
    var selectedAgentID: String?
    var selectedPath: String?

    private(set) var documents: [String: ConfigDocument] = [:] { didSet { workspaceRevision &+= 1 } }
    private(set) var edits: [String: String] = [:]          // unsaved buffers
    /// Content each edit buffer diverged from, captured at first edit and
    /// never updated by the watcher — the base any save is verified against.
    private var editBases: [String: DiskState] = [:]
    private(set) var dirtyPaths: Set<String> = []
    private(set) var conflicts: Set<String> = []            // dirty buffer + disk changed
    private(set) var externalChanges: [String: ExternalChange] = [:]
    private(set) var excludedHistoryPaths = Set(AppSettings.defaults.stringArray(forKey: "excludedHistoryPaths") ?? [])
    /// Security-audit `LintRule` ids silenced per file (`FileIssuesButton`).
    /// Persisted as `[path: [ruleID]]` — a rule's core diagnostics (parse
    /// errors, unknown keys, …) never end up here since they have no `ruleID`.
    private(set) var mutedLintRules: [String: Set<String>] =
        (AppSettings.defaults.dictionary(forKey: "mutedLintRules") as? [String: [String]] ?? [:])
            .mapValues(Set.init)
    private(set) var histories: [String: [FileVersion]] = [:]
    private(set) var saveErrors: [String: String] = [:]
    /// History paths whose index is corrupt or ambiguous (never overwritten).
    private(set) var historyErrors: [String: String] = [:]
    /// Visible failure of the last MCP copy or similar action.
    private(set) var actionError: String?
    /// A restore/revert action awaiting explicit user confirmation.
    /// Set by every restore entry point (history, context menu, inspector,
    /// external-change banner); the single dialog in ContentView acts on it.
    var pendingRestore: RestoreRequest?
    /// History paths whose legacy permissions could not be tightened.
    private(set) var permissionWarnings: [String] = []
    private(set) var lastEventAt: Date?
    private(set) var watchedCount = 0
    private(set) var activity: [ActivityEvent] = []
    private(set) var mcpIndex: [McpServerEntry] = [] { didSet { mcpIndexRevision += 1; workspaceRevision &+= 1 } }
    @ObservationIgnored private var mcpIndexRevision = 0
    /// Bumped by every change to agents, documents or the MCP index: memo
    /// key for whole-workspace analyses that views read on each render.
    @ObservationIgnored private var workspaceRevision = 0
    @ObservationIgnored private var lintMemo: [String: ScannedLint] = [:]
    /// True inside `apply`: the scan's own lint is fresh, disk checks included.
    @ObservationIgnored private var publishingScan = false
    /// From the last full scan: see `ScanResult.sourceDirectoryGlobs`.
    @ObservationIgnored private var sourceDirectoryGlobs: [String: Set<String>] = [:]
    /// Watched source directories per agent, so one agent's rescan does not
    /// walk every other agent's skill trees again.
    @ObservationIgnored private var agentWatchDirectories: [String: [String]] = [:]
    @ObservationIgnored private var divergenceCache: [String: (revision: Int, value: [Divergence])] = [:]
    @ObservationIgnored private var mcpMatrixCache: (revision: Int, project: String, profile: String, value: McpMatrixSummary)?
    @ObservationIgnored private var comparedMcpCache: (revision: Int, project: String, profile: String, value: [McpComparedSource])?
    @ObservationIgnored private var fleetHealthCache: (revision: Int, project: String, threshold: Int, externalCount: Int, mutedCount: Int, value: FleetHealthSummary)?
    @ObservationIgnored private var configurationAnalysisCache: [AnalysisContext: (revision: Int, value: ConfigurationAnalysis)] = [:]
    @ObservationIgnored private var knowledgeAnalysisCache: [AnalysisContext: (analysisRev: Int, workspaceRev: Int, configSig: Int, value: KnowledgeAnalysis)] = [:]
    @ObservationIgnored private var hookMapCache: [String: (revision: Int, value: [HookMapEntry])] = [:]
    @ObservationIgnored var layerNotesCache: [String: (revision: Int, project: String, value: [String: LayerNote])] = [:]
    @ObservationIgnored private var lazyParsedCache: [String: (text: String, format: ConfigFormat, tree: [String: Any]?)] = [:]
    @ObservationIgnored private var maskedTextCache: [String: (hash: String, masking: Bool, text: String)] = [:]
    @ObservationIgnored var orcaMcpSourceByID: [String: McpServerEntry] = [:]
    @ObservationIgnored var orcaMcpMirrorsBySourceID: [String: [McpServerEntry]] = [:]
    /// Global agent definitions from the last scan/init in catalog order —
    /// avoids re-running Orca disk I/O via `AgentRegistry.definitions` on UI renders.
    private(set) var catalogDefinitions: [AgentDefinition] = []
    /// Non-Orca agent definitions in catalog order (for pickers/analysis).
    var editableCatalogDefinitions: [AgentDefinition] {
        catalogDefinitions.filter { !OrcaIntegration.isOrcaAgentID($0.id) }
    }
    /// Selected Orca Claude agent IDs resolved during scan (zero disk I/O in views).
    private(set) var selectedOrcaAgentIDs: Set<String> = []
    /// Cached `agentID → displayName` map from `catalogDefinitions`.
    @ObservationIgnored private var definitionNamesByID: [String: String] = [:]

    func agentDisplayName(for familyID: String) -> String {
        definitionNamesByID[familyID] ?? familyID
    }
    /// Unified workspace scope across Command Center, MCP Hub, Knowledge, Security & Agents.
    /// Empty string means Global; otherwise a registered `projectRoots` path.
    var activeProjectRoot: String = {
        let saved = AppSettings.defaults.string(forKey: "sidebarProject") ?? ""
        let roots = AppSettings.defaults.stringArray(forKey: "projectRoots") ?? []
        return roots.contains(saved) ? saved : ""
    }()
    var activeSubmodulePath: String? = nil
    var showCommandPalette = false
    var showSetupExport = false
    var activityOriginFilter: FileVersion.Origin? = nil
    var knowledgeInitialTab: String? = nil
    /// Registered project/repository roots inspected for local config,
    /// in addition to the global (home-rooted) agents.
    private(set) var projectRoots: [String] = AppSettings.defaults.stringArray(forKey: "projectRoots") ?? []
    private(set) var projectDiscoveryNotices: [String: [SubmoduleDiscovery.Notice]] = [:]
    private var projectScanDirectories: Set<String> = []
    var selectedEventID: UUID?
    var selectedMcpName: String?
    var mcpProjectFilter = "__all__"
    var mcpProfileFilter = ""
    /// Read once per matrix cell: memoized per index revision and filter (the reads keep observation tracking).
    var comparedMcpSources: [McpComparedSource] {
        let index = mcpIndex, project = mcpProjectFilter, profile = mcpProfileFilter
        if let cached = comparedMcpCache, cached.revision == mcpIndexRevision, cached.project == project, cached.profile == profile {
            return cached.value
        }
        let value = McpComparison.sources(index, project: project == "__all__" ? nil : project, profile: profile)
        comparedMcpCache = (mcpIndexRevision, project, profile, value)
        return value
    }
    var contextualMcpIndex: [McpServerEntry] { mcpMatrixSummary.contextual }

    /// What the MCP matrix shows per server name, computed once per index
    /// revision and filters: rows and cells used to filter the whole index each.
    struct McpMatrixSummary {
        var contextual: [McpServerEntry] = []
        var contextualByName: [String: [McpServerEntry]] = [:]
        /// Name → matrix family (`mcpMatrixFamily`) → comparison states in context.
        var states: [String: [String: Set<String>]] = [:]
        var diverging: Set<String> = []
    }

    /// Agent family as the matrix columns group it (`claude-code:orca:x` → `claude-code`).
    nonisolated static func mcpMatrixFamily(_ agentID: String) -> String {
        String(agentID.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first ?? Substring(agentID))
    }

    var mcpMatrixSummary: McpMatrixSummary {
        let compared = comparedMcpSources
        _ = orcaMcpOrigins
        let key = (mcpProjectFilter, mcpProfileFilter)
        if let cached = mcpMatrixCache, cached.revision == workspaceRevision, cached.project == key.0, cached.profile == key.1 {
            return cached.value
        }
        var summary = McpMatrixSummary()
        var inContext: [String: [McpComparedSource]] = [:]
        for source in compared {
            if source.state != "Outside context" {
                summary.contextual.append(source.entry)
                summary.contextualByName[source.entry.name, default: []].append(source.entry)
            }
            if !["Outside context", "Shadowed"].contains(source.state) {
                summary.states[source.entry.name, default: [:]][Self.mcpMatrixFamily(source.entry.agentID), default: []].insert(source.state)
                if !isOrcaMirror(source.entry) { inContext[source.entry.name, default: []].append(source) }
            }
        }
        // Orca mirrors repeat their source's definition: one voice per definition.
        for (name, rows) in inContext {
            let byFamily = Dictionary(grouping: rows, by: { McpComparison.family($0.entry) })
            if byFamily.count > 1,
               Set(byFamily.values.compactMap { $0.first.map { DivergenceDetector.comparableSignature($0.entry) } }).count > 1 {
                summary.diverging.insert(name)
            }
        }
        mcpMatrixCache = (workspaceRevision, key.0, key.1, summary)
        return summary
    }
    var mcpContextPaths: [String] { Array(Set(projectRoots + mcpIndex.compactMap(\.projectPath))).sorted() }

    var requestedTab: EditorTab?
    var findRequest = 0
    var showInspector = false

    /// Session disclosure state for skill origin/owner groups, shared by the
    /// file list and Configuration → Skills so toggles survive switching
    /// agents or leaving Files. Session-only: never persisted.
    var skillExpansion = SkillGroupExpansion()

    /// Reassigns `skillExpansion` so `@Observable` publishes the change —
    /// `SkillGroupExpansion` is a value type with mutating setters.
    func setSkillExpanded(_ origin: SkillOrigin, _ value: Bool) {
        var expansion = skillExpansion
        expansion.set(origin, value)
        skillExpansion = expansion
    }
    func setSkillExpanded(_ origin: SkillOrigin, owner: String, _ value: Bool) {
        var expansion = skillExpansion
        expansion.set(origin, owner: owner, value)
        skillExpansion = expansion
    }
    func setSkillSearchExpanded(_ origin: SkillOrigin, owner: String? = nil, _ value: Bool) {
        var expansion = skillExpansion
        expansion.setForSearch(origin, owner: owner, value)
        skillExpansion = expansion
    }
    /// Drops the toggles made while the file list was filtered.
    func endSkillSearch() {
        var expansion = skillExpansion
        expansion.endSearch()
        skillExpansion = expansion
    }

    static let overviewID = "__overview__"
    static let activityID = "__activity__"
    static let mcpID = "__mcp__"
    static let knowledgeID = "__knowledge__"
    static let securityID = "__security__"
    static let settingsID = "__settings__"
    static let analysisID = "__analysis__"
    static let searchID = "__search__"

    func setActiveScope(projectRoot: String, submodule: String? = nil) {
        activeProjectRoot = projectRoot
        activeSubmodulePath = projectRoot.isEmpty ? nil : submodule
        AppSettings.defaults.set(projectRoot, forKey: "sidebarProject")
        mcpProjectFilter = projectRoot.isEmpty ? "__all__" : projectRoot
    }

    func dismissAllExternalChanges() {
        for path in Array(externalChanges.keys) {
            acknowledgeExternal(path: path)
        }
    }

    func fleetHealth(projectRoot: String, tokenThreshold: Int = 8_000) -> FleetHealthSummary {
        let _ = agents
        let _ = documents
        let _ = mcpIndex
        let extCount = externalChanges.count
        let mutedCount = mutedLintRules.values.reduce(0) { $0 + $1.count }
        if let cached = fleetHealthCache,
           cached.revision == workspaceRevision,
           cached.project == projectRoot,
           cached.threshold == tokenThreshold,
           cached.externalCount == extCount,
           cached.mutedCount == mutedCount {
            return cached.value
        }
        let summary = FleetHealthBuilder.build(store: self, projectRoot: projectRoot, tokenThreshold: tokenThreshold)
        fleetHealthCache = (workspaceRevision, projectRoot, tokenThreshold, extCount, mutedCount, summary)
        return summary
    }
    private(set) var analysisRevision = 0

    // MARK: internals
    private var snapshots: SnapshotStore
    @ObservationIgnored private let historyKeyProvider: (any HistoryKeyProvider)?
    private let notifier: Notifier?
    private var selfWriteHashes: [String: String] = [:]
    private var fileOwners: [String: String] = [:]          // path → agentID
    private var dirOwners: [String: String] = [:]           // dir path → agentID
    private var fileSource: [String: ConfigSource] = [:]    // file path → source spec
    private let largeWorker = LargeFileWorker()
    private(set) var loadingPaths: Set<String> = []
    private(set) var savingPaths: Set<String> = []
    @ObservationIgnored private var largeLoads: [String: Task<Void, Never>] = [:]
    private var loadTokens: [String: UUID] = [:]
    @ObservationIgnored private var reviewTask: Task<Void, Never>?
    private var reviewToken: UUID?
    @ObservationIgnored private var saveTasks: [String: Task<Void, Never>] = [:]
    private var definitions: [String: AgentDefinition] = [:]
    /// Ids in `definitions` synthesized for project-local agents — rebuilt
    /// on every `refresh()` so removed/renamed projects don't leave stale
    /// entries behind.
    private var projectDefinitionIDs: Set<String> = []

    @ObservationIgnored private let watcher = FileWatcher(onChange: { _ in })
    /// Directory trees (project folders, skill/plugin folders) via FSEvents;
    /// `watcher` keeps one vnode source per tracked file.
    @ObservationIgnored private let treeWatcher = TreeWatcher()

    /// `notifier: nil` disables UserNotifications entirely — tests pass nil so
    /// constructing a store never touches the real notification center.
    /// `backgroundScan` (the app) returns before the first scan: the window
    /// appears at once and state is published when the scan lands.
    init(notifier: Notifier? = .shared, backgroundScan: Bool = false,
         historyKeyProvider: (any HistoryKeyProvider)? = nil) {
        self.notifier = notifier
        self.historyKeyProvider = historyKeyProvider
        let initialCatalog = AgentRegistry.definitions
        var tracked = Set<String>()
        for def in initialCatalog {
            for src in def.sources { tracked.insert(src.expandedPath) }
        }
        snapshots = SnapshotStore(keyProvider: historyKeyProvider, isPathTracked: {
            tracked.contains($0) || FileManager.default.fileExists(atPath: $0)
        })
        watcher.onChange = { [weak self] path in
            Task { @MainActor in self?.handleWatchEvent(path) }
        }
        treeWatcher.onEvents = { [weak self] events in
            Task { @MainActor in self?.handleTreeEvents(events) }
        }
        // the real number of attached watchers (missing files don't count)
        watcher.onAttachedCount = { [weak self] n in
            Task { @MainActor in self?.watchedCount = n }
        }
        catalogDefinitions = initialCatalog
        definitionNamesByID = Dictionary(initialCatalog.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        for def in initialCatalog { definitions[def.id] = def }
        notifier?.configure()
        notifier?.onSelect = { [weak self] path in self?.openFile(path) }
        // One-time audit: tighten permissions on history written by older
        // versions; failures surface as warnings (no content is deleted).
        reloadMcpCheckEnvironment()
        guard backgroundScan else {
            permissionWarnings = snapshots.secureExistingPermissions()
            refresh()
            seedActivity()
            return
        }
        scheduleRefresh()
        let audit = UncheckedSendable(snapshots)
        Task { [weak self] in
            // The audit holds the history root lock: run it after the first
            // scan, whose history reads would otherwise queue behind it.
            await self?.waitForRefresh()
            self?.seedActivity()
            let warnings = await Task.detached(priority: .utility) { audit.value.secureExistingPermissions() }.value
            self?.permissionWarnings = warnings
        }
    }

    /// Files that get on-disk history. Volatile state files and sources
    /// flagged `excludeFromHistory` (may hold secrets) are never snapshotted.
    private func keepsHistory(_ tf: TrackedFile?) -> Bool {
        AppSettings.historyEnabled && !(tf?.volatile ?? false) && !(tf?.excludeFromHistory ?? false)
            && !(tf.map { excludedHistoryPaths.contains($0.path) } ?? false)
    }

    /// File-list membership. Missing declared paths stay out of the list
    /// unless the user still has work or an error attached to them.
    func listsFile(_ file: TrackedFile) -> Bool {
        file.appearsInFileList(
            dirty: dirtyPaths.contains(file.path),
            pendingExternal: externalChanges[file.path] != nil,
            hasSaveError: saveErrors[file.path] != nil)
    }

    func historyPolicyAllowsRecording(_ path: String) -> Bool {
        guard let file = trackedFile(for: path) else { return false }
        return !file.volatile && !file.excludeFromHistory
    }

    func setHistoryEnabled(_ enabled: Bool, for path: String) {
        guard historyPolicyAllowsRecording(path) else { return }
        if enabled { excludedHistoryPaths.remove(path) } else { excludedHistoryPaths.insert(path) }
        AppSettings.defaults.set(excludedHistoryPaths.sorted(), forKey: "excludedHistoryPaths")
    }

    /// Silences (or restores) one `LintRule` id for a single file. Persisted
    /// immediately; the file's cached diagnostics are also recomputed so the
    /// UI updates without waiting for the next edit/watch event.
    func setLintRuleMuted(_ muted: Bool, ruleID: String, for path: String) {
        var rules = mutedLintRules[path] ?? []
        if muted { rules.insert(ruleID) } else { rules.remove(ruleID) }
        mutedLintRules[path] = rules.isEmpty ? nil : rules
        AppSettings.defaults.set(mutedLintRules.mapValues { Array($0).sorted() }, forKey: "mutedLintRules")
        guard let doc = documents[path], let tf = trackedFile(for: path) else { return }
        let lint = memoizedLint(path: path, text: doc.text, tree: doc.tree, parseError: doc.parseError,
                                hash: doc.hash, format: tf.format)
        updateFileMeta(path: path) { f in f.issues = lint.issues }
    }

    struct HistoryRemoval: Identifiable {
        let id = UUID()
        let path: String
        let ids: Set<String>
        let expectedIDs: Set<String>
    }
    private(set) var pendingHistoryRemoval: HistoryRemoval?
    private(set) var historyRemovalErrors: [String: String] = [:]

    func requestHistoryRemoval(path: String, version: FileVersion? = nil) {
        guard !historyEncryptionBusy else { return }
        refreshHistory(path: path)
        guard historyErrors[path] == nil else { return }
        let all = Set(history(for: path).map(\.id))
        let ids = version.map { Set([$0.id]) } ?? all
        guard !ids.isEmpty, ids.isSubset(of: all) else { return }
        pendingHistoryRemoval = HistoryRemoval(path: path, ids: ids, expectedIDs: all)
    }

    func cancelHistoryRemoval() { pendingHistoryRemoval = nil }

    func retryHistoryCleanup(path: String) {
        guard !historyEncryptionBusy else { return }
        do {
            try snapshots.cleanupOrphans(for: path)
            historyRemovalErrors.removeValue(forKey: path)
        } catch { historyRemovalErrors[path] = error.localizedDescription }
    }

    func confirmHistoryRemoval() {
        guard !historyEncryptionBusy else { return }
        guard let request = pendingHistoryRemoval else { return }
        pendingHistoryRemoval = nil
        do {
            try snapshots.removeVersions(for: request.path, ids: request.ids, expectedIDs: request.expectedIDs)
            historyRemovalErrors.removeValue(forKey: request.path)
        } catch { historyRemovalErrors[request.path] = L(error.localizedDescription) }
        refreshHistory(path: request.path)
    }

    // MARK: global history purge

    /// A reviewed request to delete all local history (Settings → Privacy).
    /// Independent of `historyEnabled`: disabling recording never purges.
    struct HistoryPurge: Identifiable {
        let id = UUID()
        let summary: SnapshotStore.PurgeSummary
    }
    private(set) var pendingHistoryPurge: HistoryPurge?
    /// Visible, retriable failure of the last purge.
    private(set) var historyPurgeError: String?
    /// Outcome of the last purge request when there is no error.
    private(set) var historyPurgeNotice: String?
    /// A save may depend on the backup it just recorded; purge waits for it.
    var historyPurgeBlocked: Bool { !savingPaths.isEmpty || historyEncryptionBusy }

    // MARK: history encryption

    struct HistoryEncryptionReview: Identifiable {
        let id = UUID()
        let enabled: Bool
    }
    private(set) var pendingHistoryEncryption: HistoryEncryptionReview?
    private(set) var historyEncryptionStatus: HistoryEncryption.Status?
    private(set) var historyEncryptionError: String?
    private(set) var historyEncryptionBusy = false
    @ObservationIgnored private var historyEncryptionTask: Task<Void, Never>?
    @ObservationIgnored private var lastEncryptionTarget: Bool?

    func loadHistoryEncryptionStatus() {
        guard !historyEncryptionBusy else { return }
        do {
            historyEncryptionStatus = try snapshots.encryptionStatus()
            historyEncryptionError = nil
        } catch {
            historyEncryptionStatus = nil
            historyEncryptionError = L(error.localizedDescription)
        }
    }

    func requestHistoryEncryption(enabled: Bool) {
        guard !historyPurgeBlocked else { return }
        loadHistoryEncryptionStatus()
        guard historyEncryptionError == nil, historyEncryptionStatus?.needsResume != true else { return }
        pendingHistoryEncryption = .init(enabled: enabled)
    }

    func cancelHistoryEncryption() { pendingHistoryEncryption = nil }

    func confirmHistoryEncryption() {
        guard let review = pendingHistoryEncryption, !historyPurgeBlocked else { return }
        pendingHistoryEncryption = nil
        lastEncryptionTarget = review.enabled
        changeHistoryEncryption(resume: false)
    }

    func retryHistoryEncryption() {
        guard !historyPurgeBlocked else { return }
        if historyEncryptionStatus?.needsResume == true {
            changeHistoryEncryption(resume: true)
        } else if lastEncryptionTarget != nil {
            changeHistoryEncryption(resume: false)
        } else {
            loadHistoryEncryptionStatus()
        }
    }

    /// Awaited by tests before tearing down their temporary home and keys.
    func waitForHistoryEncryption() async { await historyEncryptionTask?.value }

    private func changeHistoryEncryption(resume: Bool) {
        guard !historyPurgeBlocked else { return }
        let input = snapshots.encryptionWorkerInput()
        let target = lastEncryptionTarget ?? historyEncryptionStatus?.enabled ?? false
        cancelSaveReview()
        cancelRestore()
        pendingHistoryRemoval = nil
        pendingHistoryPurge = nil
        historyEncryptionBusy = true
        historyEncryptionError = nil
        historyEncryptionTask = Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) { () -> (HistoryEncryption.Status?, String?) in
                do {
                    let status: HistoryEncryption.Status
                    if resume { status = try input.resumeEncryption() }
                    else { status = try input.setEncryption(enabled: target) }
                    return (status, nil)
                } catch { return (nil, error.localizedDescription) }
            }.value
            guard let self else { return }
            self.historyEncryptionBusy = false
            self.historyEncryptionStatus = outcome.0 ?? (try? self.snapshots.encryptionStatus())
            self.historyEncryptionError = outcome.1.map { L($0) }
            self.histories = [:]
            self.historyErrors = [:]
            self.historyRemovalErrors = [:]
            self.scheduleRefresh()
        }
    }

    func requestHistoryPurge() {
        guard !historyPurgeBlocked else { return }
        let summary = snapshots.purgeSummary()
        if summary.isEmpty {
            pendingHistoryPurge = nil
            historyPurgeError = nil
            historyPurgeNotice = L("There is no local history to delete.")
            return
        }
        historyPurgeNotice = nil
        pendingHistoryPurge = HistoryPurge(summary: summary)
    }

    func cancelHistoryPurge() { pendingHistoryPurge = nil }

    func confirmHistoryPurge() {
        guard pendingHistoryPurge != nil else { return }
        pendingHistoryPurge = nil
        purgeHistory()
    }

    /// Removes whatever the previous, already confirmed purge left behind.
    func retryHistoryPurge() {
        guard historyPurgeError != nil else { return }
        purgeHistory()
    }

    private func purgeHistory() {
        guard !historyPurgeBlocked else {
            historyPurgeError = L("A save is in progress. Try again when it finishes.")
            return
        }
        // Reviews that point at versions about to disappear are invalidated.
        if pendingRestore?.version != nil { cancelRestore() }
        pendingHistoryRemoval = nil
        do {
            try snapshots.purgeAll()
            historyPurgeError = nil
            historyPurgeNotice = L("Local history deleted.")
        } catch SnapshotStore.HistoryError.incompletePurge(let paths) {
            historyPurgeError = L("%d history item(s) could not be deleted. Retry to remove the rest.", paths.count)
            historyPurgeNotice = nil
        } catch SnapshotStore.HistoryError.unsafeHistoryRoot {
            historyPurgeError = L("The history folder is not a regular folder (for example, a symbolic link); nothing was deleted.")
            historyPurgeNotice = nil
        } catch {
            historyPurgeError = L(error.localizedDescription)
            historyPurgeNotice = nil
        }
        // Published state is rebuilt from disk lazily: anything a partial
        // purge left (including a corrupt index) surfaces again on read.
        histories = [:]
        historyErrors = [:]
        historyRemovalErrors = [:]
        activity = []
        selectedEventID = nil
        permissionWarnings = permissionWarnings.filter {
            var info = stat()
            return lstat($0, &info) == 0
        }
        loadHistoryEncryptionStatus()
    }

    /// History reads that surface corrupt/ambiguous indexes instead of
    /// silently treating them as empty.
    private func safeLoadHistory(_ path: String) -> [FileVersion] {
        do {
            let h = try snapshots.loadHistory(for: path)
            historyErrors.removeValue(forKey: path)
            return h
        } catch {
            historyErrors[path] = error.localizedDescription
            return []
        }
    }

    /// Seed the activity feed from persisted snapshot indexes (recent history).
    private func seedActivity() {
        var events: [ActivityEvent] = []
        var seenPaths = Set<String>()
        for agent in agents {
            for f in agent.files where keepsHistory(f) {
                guard seenPaths.insert(f.path).inserted else { continue }
                // The scan just loaded most histories; don't read them again.
                for v in (histories[f.path] ?? safeLoadHistory(f.path)).prefix(15) {
                    events.append(ActivityEvent(
                        date: v.date, path: f.path, agentID: agent.id,
                        agentName: agent.name, origin: v.origin,
                        summary: v.summary, changeCount: v.changeCount
                    ))
                }
            }
        }
        activity = events.sorted { $0.date > $1.date }.prefix(300).map { $0 }
    }

    private func logActivity(path: String, origin: FileVersion.Origin,
                             changes: [SemanticChange]) {
        let agentID = fileOwners[path]
        let name = agents.first { $0.id == agentID }?.name ?? "?"
        activity.insert(ActivityEvent(
            date: Date(), path: path, agentID: agentID, agentName: name,
            origin: origin, summary: DiffEngine.summary(changes),
            changeCount: changes.count, changes: changes
        ), at: 0)
        if activity.count > 300 { activity.removeLast(activity.count - 300) }
    }

    func knowledgeAnalysis(_ context: AnalysisContext, configuration: ConfigurationAnalysis) -> KnowledgeAnalysis {
        let aRev = analysisRevision
        let wRev = workspaceRevision
        let _ = agents
        let _ = documents
        var hasher = Hasher()
        hasher.combine(configuration.context)
        hasher.combine(configuration.settings.count)
        for src in configuration.sources {
            hasher.combine(src.path)
            hasher.combine(src.state)
        }
        let configSig = hasher.finalize()
        if let cached = knowledgeAnalysisCache[context],
           cached.analysisRev == aRev, cached.workspaceRev == wRev, cached.configSig == configSig {
            return cached.value
        }
        let value = KnowledgeInspector.build(context: context, agents: agents, configuration: configuration) { path in
            self.documents[path]?.text ?? (try? Parsers.readText(at: path))
        }
        if knowledgeAnalysisCache.count > 24 { knowledgeAnalysisCache.removeAll(keepingCapacity: true) }
        knowledgeAnalysisCache[context] = (aRev, wRev, configSig, value)
        return value
    }

    func searchCatalog(_ query: String) async -> [CatalogSearchHit] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        var hits: [CatalogSearchHit] = []
        var seen = Set<String>()
        for file in agents.flatMap(\.files) where file.exists && seen.insert(file.path).inserted {
            guard !Task.isCancelled, hits.count < 100 else { break }
            let pathMatch = file.path.localizedCaseInsensitiveContains(query)
            let safe: String
            if let document = documents[file.path], document.text.utf8.count <= Parsers.maximumFileBytes {
                safe = Secrets.maskText(document.text, format: file.format, masking: true)
            } else { safe = "" }
            if let range = safe.range(of: query, options: .caseInsensitive) {
                let start = safe.index(range.lowerBound, offsetBy: -80, limitedBy: safe.startIndex) ?? safe.startIndex
                let end = safe.index(range.upperBound, offsetBy: 120, limitedBy: safe.endIndex) ?? safe.endIndex
                hits.append(.init(path: file.path, excerpt: String(safe[start..<end])))
            } else if pathMatch { hits.append(.init(path: file.path, excerpt: L(file.role.label))) }
            await Task.yield()
        }
        return hits
    }

    var preferredAnalysisProject: String {
        let saved = AppSettings.defaults.string(forKey: "sidebarProject") ?? ""
        return projectRoots.contains(saved) ? saved : projectRoots.first ?? ""
    }
    func projectLabel(_ path: String) -> String {
        let name = URL(fileURLWithPath: path).lastPathComponent
        return projectRoots.filter { URL(fileURLWithPath: $0).lastPathComponent == name }.count > 1
            ? name + " — " + path.replacingOccurrences(of: AppPaths.home, with: "~") : name
    }

    func configurationAnalysis(_ context: AnalysisContext) -> ConfigurationAnalysis {
        let rev = analysisRevision
        let _ = documents
        if let cached = configurationAnalysisCache[context], cached.revision == rev {
            return cached.value
        }
        let value = ConfigurationResolver.analyze(context) { path in
            if let document = self.documents[path] { return document }
            guard let text = try? Parsers.readText(at: path) else { return nil }
            let parsed = Parsers.parse(text, format: AgentRegistry.inferFormat(path: path))
            return ConfigDocument(text: text, tree: parsed.tree, parseError: parsed.error,
                                  loadedAt: Date(), hash: SnapshotStore.sha256(text))
        }
        if configurationAnalysisCache.count > 32 { configurationAnalysisCache.removeAll(keepingCapacity: true) }
        configurationAnalysisCache[context] = (rev, value)
        return value
    }

    /// Hooks of every agent for the global context (`projectRoot` empty) or
    /// a registered project plus the global layers it inherits (issue #22).
    func hookMap(projectRoot: String) -> [HookMapEntry] {
        let _ = agents
        let _ = documents
        let rev = workspaceRevision
        if let cached = hookMapCache[projectRoot], cached.revision == rev {
            return cached.value
        }
        var seen = Set<String>()
        var sources: [HookMapSource] = []
        let names = definitionNamesByID
        for agent in agents where agent.projectRoot == nil || agent.projectRoot == projectRoot {
            let family = agent.id.components(separatedBy: "::")[0]
            let name = names[family] ?? agent.name
            for file in agent.files where file.exists && file.format.isStructured
                && seen.insert(family + "|" + file.path).inserted {
                guard let tree = documents[file.path]?.tree as? [String: Any] else { continue }
                let standaloneDevinHooks = family == "windsurf"
                    && ConfigFileContext.matches(file.path, suffix: ".devin/hooks.v1.json")
                let hookDocument = standaloneDevinHooks ? ["hooks": tree] : tree
                guard hookDocument["hooks"] is [String: Any] else { continue }
                sources.append(.init(agentID: family, agentName: name, path: file.path, tree: hookDocument,
                                     orca: orcaHookSource(for: file.path, agentID: agent.id)))
            }
        }
        let result = HookMap.build(sources, projectRoot: projectRoot.isEmpty ? nil : projectRoot)
        if hookMapCache.count > 16 { hookMapCache.removeAll(keepingCapacity: true) }
        hookMapCache[projectRoot] = (rev, result)
        return result
    }

    /// Account and origin of a hooks file inside an Orca home: copied files
    /// (`settings.json`) are compared with their original so inherited hooks
    /// are not shown as new ones.
    private func orcaHookSource(for path: String, agentID: String) -> OrcaHookSource? {
        guard let home = OrcaIntegration.home(containing: path) else { return nil }
        let selected = home.kind == .claude && selectedOrcaAgentIDs.contains(agentID)
        let relation = OrcaIntegration.relation(for: path)
        let origin = relation == .mirroredCopy || relation == .mergedState ? OrcaIntegration.sourcePath(for: path) : nil
        return OrcaHookSource(account: OrcaIntegration.accountLabel(home), selected: selected, originPath: origin,
                              originCommands: origin.flatMap { parsedObject(at: $0) }.map(HookMap.commandKeys))
    }

    /// Loaded document tree, or the file read and parsed now (nil when absent or unparsable).
    func parsedObject(at path: String) -> [String: Any]? {
        if let tree = documents[path]?.tree as? [String: Any] { return tree }
        guard let text = try? Parsers.readText(at: path) else { return nil }
        return Parsers.parse(text, format: AgentRegistry.inferFormat(path: path)).tree as? [String: Any]
    }

    /// Cached parsed root object for the current text of `path` (reusing
    /// `doc.tree` when unedited, or parsing at most once per unique text).
    func parsedTree(for path: String, format: ConfigFormat? = nil) -> [String: Any]? {
        let fmt = format ?? self.format(for: path)
        if let draft = edits[path] {
            if let hit = lazyParsedCache[path], hit.format == fmt, hit.text == draft {
                return hit.tree
            }
            let tree = Parsers.parse(draft, format: fmt).tree as? [String: Any]
            if lazyParsedCache.count > 32 { lazyParsedCache.removeAll(keepingCapacity: true) }
            lazyParsedCache[path] = (draft, fmt, tree)
            return tree
        }
        guard let doc = documents[path] else { return nil }
        if let tree = doc.tree as? [String: Any] { return tree }
        guard doc.parseError == nil, fmt.isStructured else { return nil }
        // Heavy volatile file skipped scan-time parsing: parse once and cache.
        if let hit = lazyParsedCache[path], hit.format == fmt, hit.text == doc.text {
            return hit.tree
        }
        let tree = Parsers.parse(doc.text, format: fmt).tree as? [String: Any]
        if lazyParsedCache.count > 32 { lazyParsedCache.removeAll(keepingCapacity: true) }
        lazyParsedCache[path] = (doc.text, fmt, tree)
        return tree
    }

    /// Cached masked text for read-only / preview views, reusing the already
    /// parsed tree so JSON/TOML files are never re-parsed on render.
    func maskedText(for path: String, masking: Bool) -> String {
        let raw = text(for: path)
        guard masking, !raw.isEmpty else { return raw }
        let doc = documents[path]
        let isEdited = edits[path] != nil
        let keyHash = isEdited ? SnapshotStore.sha256(raw) : (doc?.hash ?? SnapshotStore.sha256(raw))
        if let hit = maskedTextCache[path], hit.hash == keyHash, hit.masking == masking {
            return hit.text
        }
        let fmt = format(for: path)
        let preTree = isEdited ? nil : doc?.tree
        let masked = Secrets.maskText(raw, format: fmt, masking: masking, preParsedTree: preTree)
        if maskedTextCache.count > 64 { maskedTextCache.removeAll(keepingCapacity: true) }
        maskedTextCache[path] = (keyHash, masking, masked)
        return masked
    }

    // MARK: - scanning

    /// Main-actor state a scan depends on, captured so the disk work can run
    /// off the main thread.
    struct ScanInput: Sendable {
        var generation: Int
        var projectRoots: [String]
        var selectedPath: String?
        /// Texts already in `documents`: not re-read, reused for volatile MCP.
        var knownTexts: [String: String]
        /// Documents already loaded, re-linted off the main actor.
        var knownDocuments: UncheckedSendable<[String: ConfigDocument]>
        /// Previous scan's lint memos: reused for unchanged documents whose
        /// lint does not consult disk (hooks, `~/.orca`, Orca Codex baseline).
        var knownLintMemo: UncheckedSendable<[String: ScannedLint]>
        /// Cached volatile MCP extraction keyed by `agentID|path`, reused when
        /// the file's hash hasn't changed (avoids reparsing huge `.claude.json`).
        var knownVolatileMcp: UncheckedSendable<[String: (hash: String, entries: [McpServerEntry], projectKeys: Set<String>?)]>
        var mutedLintRules: [String: Set<String>]
        /// Histories already in memory are not re-read.
        var knownHistories: Set<String>
        var snapshots: UncheckedSendable<SnapshotStore>
        /// `keepsHistory` inputs: files that get a baseline snapshot.
        var historyEnabled: Bool
        var excludedHistoryPaths: Set<String>
    }

    /// A tracked file read and parsed off the main actor.
    struct PreloadedDocument: @unchecked Sendable {
        var text: String
        var tree: Any?
        var parseError: String?   // unlocalized, as `parseInBackground` returns it
        var hash: String
        /// Loaded under the index lock off the main actor; nil when the
        /// history was already in memory at scan time.
        var history: Result<[FileVersion], HistoryReadError>?
    }

    struct HistoryReadError: Error { var message: String }

    /// Lint computed by a scan for one document version (`hash`) and muted
    /// rule set; `apply` uses it only while both still match.
    struct ScannedLint {
        var hash: String
        var muted: Set<String>
        var language: AppLanguage
        /// The result consulted the disk (`Linter.dependsOnDisk`): reused only
        /// while publishing the scan that computed it.
        var dependsOnDisk = false
        var issues: [FileIssue]
        var managed: [ManagedBlock]

        static func compute(path: String, text: String, tree: Any?, parseError: String?, hash: String,
                            format: ConfigFormat, muted: Set<String>) -> ScannedLint {
            let language = Loc.backgroundLanguage
            let lint = Linter.lint(path: path, text: text, tree: tree, parseError: parseError,
                                   format: format, mutedRuleIDs: muted)
            return ScannedLint(hash: hash, muted: muted, language: language,
                               dependsOnDisk: Linter.dependsOnDisk(path: path, text: text, tree: tree, format: format),
                               issues: lint.issues, managed: lint.managed)
        }
    }

    /// Everything `refresh()` learns from disk. Built by `scan(_:)` without
    /// touching store state; `apply(_:)` publishes it on the main actor.
    struct ScanResult: @unchecked Sendable {
        var generation: Int
        var catalogDefinitions: [AgentDefinition] = []
        var selectedOrcaAgentIDs: Set<String> = []
        var definitions: [String: AgentDefinition] = [:]
        var projectDefinitionIDs: Set<String> = []
        var agents: [Agent] = []
        var projectDiscoveryNotices: [String: [SubmoduleDiscovery.Notice]] = [:]
        var projectScanDirectories: Set<String> = []
        /// Directories of each agent's directory sources, in source order.
        var sourceDirectories: [String: [String]] = [:]
        /// Name patterns whose entries can change a directory's file list
        /// ("*": any entry, for skill trees and recursive sources).
        var sourceDirectoryGlobs: [String: Set<String>] = [:]
        var preloaded: [String: PreloadedDocument] = [:]
        var lint: [String: ScannedLint] = [:]
        var readErrors: [String: String] = [:]
        var volatileMcpEntries: [McpServerEntry] = []
        /// `projects` keys of each parsed volatile state file (Orca MCP origins).
        var volatileProjectKeys: [String: Set<String>] = [:]
        var volatileMcpCache: [String: (hash: String, entries: [McpServerEntry], projectKeys: Set<String>?)] = [:]
        /// Watch plan, computed here so `apply` does no filesystem checks.
        var treeRoots: [String] = []
        var missingSourceDirectories: Set<String> = []
    }

    /// True while a background scan is in flight (drives the sidebar spinner).
    private(set) var isScanning = false
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshQueued = false

    private func scanInput() -> ScanInput {
        refreshGeneration += 1
        return ScanInput(generation: refreshGeneration, projectRoots: projectRoots,
                         selectedPath: selectedPath, knownTexts: documents.mapValues(\.text),
                         knownDocuments: UncheckedSendable(documents),
                         knownLintMemo: UncheckedSendable(lintMemo),
                         knownVolatileMcp: UncheckedSendable(volatileMcpScanCache),
                         mutedLintRules: mutedLintRules,
                         knownHistories: Set(histories.keys), snapshots: UncheckedSendable(snapshots),
                         historyEnabled: AppSettings.historyEnabled, excludedHistoryPaths: excludedHistoryPaths)
    }

    /// Synchronous scan: tests and model-level callers rely on the state
    /// being current when it returns. UI and watcher paths use `scheduleRefresh()`.
    func refresh() {
        guard !historyEncryptionBusy else { return }
        let result = Self.scan(scanInput())
        measured("apply") { apply(result) }
    }

    /// Main-actor duration of the last `apply` / `rescan` (benchmark seam;
    /// the same values go to the `scan` log and Points of Interest).
    @ObservationIgnored private(set) var lastPhaseDurations: [String: Duration] = [:]

    private func measured(_ phase: StaticString, _ body: () -> Void) {
        let state = scanSignposts.beginInterval(phase)
        let start = ContinuousClock.now
        body()
        scanSignposts.endInterval(phase, state)
        let elapsed = ContinuousClock.now - start
        lastPhaseDurations["\(phase)"] = elapsed
        scanLog.info("\(phase, privacy: .public) \(elapsed.formatted(.units(allowed: [.milliseconds])), privacy: .public)")
    }

    /// Scans on a background thread and publishes on the main actor. Requests
    /// arriving mid-scan coalesce into one follow-up pass; a result is dropped
    /// if a synchronous `refresh()` published newer state meanwhile.
    func scheduleRefresh() {
        guard !historyEncryptionBusy else { return }
        guard refreshTask == nil else { refreshQueued = true; return }
        isScanning = true
        refreshQueued = false
        // The first pass starts now, not after the task below first runs on
        // the main actor: at launch that waited ~300 ms behind window layout.
        let first = Self.startScan(scanInput())
        refreshTask = Task { [weak self] in
            var next: Task<ScanResult, Never>? = first
            while let scan = next {
                let result = await scan.value
                guard let self else { return }
                if result.generation == self.refreshGeneration { self.measured("apply") { self.apply(result) } }
                next = nil
                if self.refreshQueued {
                    self.refreshQueued = false
                    next = Self.startScan(self.scanInput())
                }
            }
            self?.refreshTask = nil
            self?.isScanning = false
        }
    }

    private static func startScan(_ input: ScanInput) -> Task<ScanResult, Never> {
        Task.detached(priority: .userInitiated) { scan(input) }
    }

    /// Awaits any scheduled scan (test and startup seam).
    func waitForRefresh() async {
        while let task = refreshTask { await task.value }
    }

    nonisolated static func scan(_ input: ScanInput) -> ScanResult {
        let state = scanSignposts.beginInterval("scan")
        let start = ContinuousClock.now
        defer {
            scanSignposts.endInterval("scan", state)
            scanLog.info("scan \((ContinuousClock.now - start).formatted(.units(allowed: [.milliseconds])), privacy: .public)")
        }
        return DiscoveryTree.withCache {
            var result = ScanResult(generation: input.generation)
            // The catalog is rebuilt with Orca I/O on every access: once per pass.
            let catalog = AgentRegistry.definitions
            result.catalogDefinitions = catalog
            result.definitions = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
            // Global agents and each registered project are independent trees:
            // discover them concurrently (index 0 = global, then projects).
            struct ProjectScan {
                var notices: [SubmoduleDiscovery.Notice]
                var directories: Set<String>
                var found: [(def: AgentDefinition, agent: Agent)]
            }
            let roots = input.projectRoots
            let discovered: [(global: [Agent], project: ProjectScan?)] = parallelMap(roots.count + 1) { index in
                guard index > 0 else { return (AgentRegistry.detect(definitions: catalog), nil) }
                let root = roots[index - 1]
                let scan = SubmoduleDiscovery.scan(root: root)
                let trees = parallelMap(scan.directories.count) {
                    DiscoveryTree.projectFolders(root: scan.directories[$0], collectFiles: false)
                }
                var directories = Set(scan.directories)
                var folders: [String: DiscoveryTree.Result] = [:]
                for (directory, tree) in zip(scan.directories, trees) {
                    folders[directory] = tree
                    directories.formUnion(tree.directories)
                }
                let found = AgentRegistry.detectLocal(projectRoot: root, submodules: scan, folders: folders,
                                                      definitions: catalog)
                return ([], ProjectScan(notices: scan.notices, directories: directories, found: found))
            }
            result.agents = discovered[0].global
            let orcaRoot = OrcaIntegration.root
            if let selectedHome = OrcaIntegration.selectedClaudeHome(root: orcaRoot) {
                let canonicalSelected = AppPaths.canonicalPath(selectedHome) ?? (selectedHome as NSString).standardizingPath
                for agent in result.agents where OrcaIntegration.isOrcaAgentID(agent.id) && agent.id.hasPrefix("claude-code") {
                    if agent.detectionPath == selectedHome ||
                        (AppPaths.canonicalPath(agent.detectionPath) ?? (agent.detectionPath as NSString).standardizingPath) == canonicalSelected {
                        result.selectedOrcaAgentIDs.insert(agent.id)
                    }
                }
            }
            for (root, entry) in zip(roots, discovered.dropFirst()) {
                guard let project = entry.project else { continue }
                result.projectDiscoveryNotices[root] = Array(Set(project.notices)).sorted { ($0.manifest, $0.problem.rawValue) < ($1.manifest, $1.problem.rawValue) }
                result.projectScanDirectories.formUnion(project.directories)
                for (def, agent) in project.found {
                    result.definitions[agent.id] = def
                    result.projectDefinitionIDs.insert(agent.id)
                    result.agents.append(agent)
                }
            }
            var existingDirectories: [String] = []
            var fileNamesByDirectory: [String: Set<String>] = [:]
            for agent in result.agents {
                guard let def = result.definitions[agent.id] else { continue }
                var directories: [String] = []
                for source in def.sources {
                    let watched = AgentRegistry.watchDirectories(for: source)
                    let glob = source.recursive || (source.glob ?? "").contains("/") ? "*" : source.glob ?? "*"
                    for directory in watched { result.sourceDirectoryGlobs[directory, default: []].insert(glob) }
                    directories += watched
                }
                result.sourceDirectories[agent.id] = directories
                // Declared files inside a source folder (`~/.codex/AGENTS.md`
                // next to `*.config.toml`) are entries its events must match too.
                for source in def.sources where !source.isDirectory {
                    let path = source.expandedPath
                    fileNamesByDirectory[(path as NSString).deletingLastPathComponent, default: []].insert((path as NSString).lastPathComponent)
                }
                for directory in directories {
                    var st = stat()
                    if stat(directory, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR {
                        existingDirectories.append(directory)
                    } else { result.missingSourceDirectories.insert(directory) }
                }
            }
            for (directory, names) in fileNamesByDirectory where result.sourceDirectoryGlobs[directory] != nil {
                result.sourceDirectoryGlobs[directory]?.formUnion(names)   // file names hold no `*`/`?`
            }
            result.treeRoots = TreeWatcher.minimalRoots(existingDirectories + Array(result.projectScanDirectories))
            // Preload all tracked files so external changes can be diffed even
            // before the user opens them. Skip anything over ~2MB. The first
            // agent listing a path decides its format, as `format(for:)` does.
            var seen = Set<String>()
            var tracked: [TrackedFile] = []
            for agent in result.agents {
                for f in agent.files where f.exists && f.size < 2_000_000 && seen.insert(f.path).inserted {
                    tracked.append(f)
                }
            }
            let toRead = tracked.filter { input.knownTexts[$0.path] == nil }
            let reads: [Result<PreloadedDocument, Error>] = parallelMap(toRead.count) { index in
                let f = toRead[index]
                return Result {
                    let text = try Parsers.readText(at: f.path)
                    // Same throttle as handleFileChanged: skip parsing huge
                    // volatile files unless the user is looking at them.
                    let heavyVolatile = f.volatile && text.utf8.count > 300_000 && f.path != input.selectedPath
                    let parsed = heavyVolatile ? (tree: Any?.none, error: String?.none)
                                               : Parsers.parseInBackground(text, format: f.format)
                    return PreloadedDocument(text: text, tree: parsed.tree, parseError: parsed.error,
                                             hash: SnapshotStore.sha256(text), history: nil)
                }
            }
            for (f, read) in zip(toRead, reads) {
                switch read {
                case .success(let document): result.preloaded[f.path] = document
                case .failure(let error):
                    if FileManager.default.fileExists(atPath: f.path) { result.readErrors[f.path] = error.localizedDescription }
                }
            }
            // Histories of the preloaded files load under a single root-lock
            // hold while every document is linted off the main actor: new ones
            // as preloaded, loaded ones again (hook targets may have changed).
            let historyPaths = result.preloaded.keys.filter { !input.knownHistories.contains($0) }.sorted()
            let preloaded = result.preloaded
            let lintTargets = tracked.filter { input.knownDocuments.value[$0.path] != nil || preloaded[$0.path] != nil }
            var histories: [String: Result<[FileVersion], Error>] = [:]
            // New files get their baseline here too, off the main actor
            // (`installParsed` records it otherwise): same `keepsHistory` rule.
            let firstListing = Dictionary(tracked.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            func keepsHistory(_ path: String) -> Bool {
                guard input.historyEnabled, let f = firstListing[path] else { return false }
                return !f.volatile && !f.excludeFromHistory && !input.excludedHistoryPaths.contains(path)
            }
            let currentLanguage = Loc.backgroundLanguage
            let knownMemos = input.knownLintMemo.value
            let lints: [ScannedLint] = parallelMap(lintTargets.count + 1) { index in
                if index == lintTargets.count {
                    histories = input.snapshots.value.loadHistories(for: historyPaths)
                    let baselines = historyPaths.compactMap { path -> (path: String, content: String)? in
                        guard keepsHistory(path), (try? histories[path]?.get().isEmpty) == true,
                              let text = preloaded[path]?.text else { return nil }
                        return (path, text)
                    }
                    histories.merge(input.snapshots.value.recordBaselines(baselines)) { _, recorded in recorded }
                    return ScannedLint(hash: "", muted: [], language: .en, issues: [], managed: [])
                }
                let f = lintTargets[index]
                let muted = input.mutedLintRules[f.path] ?? []
                let source: (text: String, tree: Any?, error: String?, hash: String)
                if let doc = input.knownDocuments.value[f.path] {
                    // Reuse prior lint when content, muted rules, and language
                    // are unchanged and the file's lint does not consult disk.
                    if let memo = knownMemos[f.path], !memo.dependsOnDisk,
                       memo.hash == doc.hash, memo.muted == muted, memo.language == currentLanguage {
                        return memo
                    }
                    source = (doc.text, doc.tree, doc.parseError, doc.hash)
                } else {
                    let pre = preloaded[f.path]!
                    source = (pre.text, pre.tree, Parsers.localizedError(pre.parseError), pre.hash)
                }
                return ScannedLint.compute(path: f.path, text: source.text, tree: source.tree, parseError: source.error,
                                           hash: source.hash, format: f.format, muted: muted)
            }
            for (f, lint) in zip(lintTargets, lints) { result.lint[f.path] = lint }
            for (path, history) in histories {
                result.preloaded[path]?.history = history.mapError { HistoryReadError(message: $0.localizedDescription) }
            }
            // Parse volatile files once per scan so their MCP entries appear in
            // the index (we skip per-event reparsing of these heavy files).
            // A loaded or preloaded tree is reused; unchanged files reuse the
            // prior scan's extracted MCP entries without reparsing.
            let prevVolatileCache = input.knownVolatileMcp.value
            var volatileTrees: [String: [String: Any]?] = [:]
            for agent in result.agents {
                for f in agent.files where f.exists && f.volatile {
                    let cacheKey = agent.id + "|" + f.path
                    let currentHash = input.knownDocuments.value[f.path]?.hash ?? result.preloaded[f.path]?.hash
                    if let currentHash, let hit = prevVolatileCache[cacheKey], hit.hash == currentHash {
                        result.volatileMcpEntries += hit.entries
                        if let keys = hit.projectKeys { result.volatileProjectKeys[f.path] = keys }
                        result.volatileMcpCache[cacheKey] = hit
                        continue
                    }
                    if volatileTrees[f.path] == nil {
                        let known = input.knownDocuments.value[f.path]
                        let text = known?.text ?? result.preloaded[f.path]?.text ?? (try? Parsers.readText(at: f.path))
                        if let text, text.utf8.count <= Parsers.maximumFileBytes {
                            let reused = known != nil ? known?.tree : result.preloaded[f.path]?.tree
                            volatileTrees[f.path] = (reused ?? Parsers.parseInBackground(text, format: f.format).tree) as? [String: Any]
                        } else { volatileTrees[f.path] = .some(nil) }
                    }
                    guard let tree = volatileTrees[f.path] ?? nil else { continue }
                    let entries = mcpEntries(in: tree, agentID: agent.id,
                                             agentName: agent.name, sourcePath: f.path)
                    let pKeys = projectKeys(in: tree)
                    result.volatileMcpEntries += entries
                    result.volatileProjectKeys[f.path] = pKeys
                    if let currentHash {
                        result.volatileMcpCache[cacheKey] = (currentHash, entries, pKeys)
                    }
                }
            }
            return result
        }
    }

    /// `concurrentPerform` with results in index order. Workers inherit the
    /// pass's `DiscoveryTree` cache, which a task-local does not propagate.
    nonisolated static func parallelMap<T>(_ count: Int, _ body: (Int) -> T) -> [T] {
        guard count > 1 else { return count == 1 ? [body(0)] : [] }
        let cache = DiscoveryTree.cache
        let slots = UnsafeMutableBufferPointer<T?>.allocate(capacity: count)
        slots.initialize(repeating: nil)
        defer { slots.deinitialize(); slots.deallocate() }
        // Each iteration writes only its own slot, and `concurrentPerform`
        // returns after all of them: the unchecked box is sound.
        withoutActuallyEscaping(body) { body in
            let shared = UncheckedSendable((slots: slots, body: body))
            DispatchQueue.concurrentPerform(iterations: count) { index in
                shared.value.slots[index] = DiscoveryTree.$cache.withValue(cache) { shared.value.body(index) }
            }
        }
        return slots.map { $0! }
    }

    private func apply(_ result: ScanResult) {
        publishingScan = true
        defer { publishingScan = false }
        catalogDefinitions = result.catalogDefinitions
        definitionNamesByID = Dictionary(result.catalogDefinitions.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        selectedOrcaAgentIDs = result.selectedOrcaAgentIDs
        definitions = result.definitions
        projectDefinitionIDs = result.projectDefinitionIDs
        projectDiscoveryNotices = result.projectDiscoveryNotices
        projectScanDirectories = result.projectScanDirectories
        lintMemo = result.lint
        sourceDirectoryGlobs = result.sourceDirectoryGlobs
        agentWatchDirectories = result.sourceDirectories

        // Batch-prepare documents, histories, and file diagnostics in local
        // containers before publishing once — avoids 500+ CoW copies of `agents`
        // and 500+ `@Observable` mutations during first launch.
        var nextAgents = result.agents
        var nextDocuments = documents
        var nextHistories = histories
        var nextHistoryErrors = historyErrors
        var nextSaveErrors = saveErrors
        var fallbackLoadPaths: [String] = []
        var baselinePaths: [(path: String, text: String)] = []
        let now = Date()

        fileOwners.removeAll(); dirOwners.removeAll(); fileSource.removeAll()
        var watchPaths: [String] = []
        var sourceDirectories: [String] = []
        for ai in nextAgents.indices {
            let agentID = nextAgents[ai].id
            for p in result.sourceDirectories[agentID] ?? [] {
                dirOwners[p] = agentID
                sourceDirectories.append(p)
            }
            for fi in nextAgents[ai].files.indices {
                let f = nextAgents[ai].files[fi]
                registerFilePolicy(f, agentID: agentID)
                watchPaths.append(f.path)
                guard f.exists else { continue }
                if f.size < 2_000_000, nextDocuments[f.path] == nil {
                    if let pre = result.preloaded[f.path] {
                        let doc = ConfigDocument(
                            text: pre.text, tree: pre.tree,
                            parseError: Parsers.localizedError(pre.parseError),
                            loadedAt: now, hash: pre.hash
                        )
                        nextDocuments[f.path] = doc
                        if nextHistories[f.path] == nil, let history = pre.history {
                            switch history {
                            case .success(let versions):
                                nextHistories[f.path] = versions
                                nextHistoryErrors.removeValue(forKey: f.path)
                            case .failure(let error):
                                nextHistories[f.path] = []
                                nextHistoryErrors[f.path] = error.message
                            }
                        }
                        if keepsHistory(f), nextHistoryErrors[f.path] == nil,
                           (nextHistories[f.path]?.isEmpty ?? true) {
                            baselinePaths.append((f.path, pre.text))
                        }
                    } else if let error = result.readErrors[f.path] {
                        nextSaveErrors[f.path] = L(error)
                    } else {
                        fallbackLoadPaths.append(f.path)
                    }
                }
                if let doc = nextDocuments[f.path] {
                    let lint = memoizedLint(path: f.path, text: doc.text, tree: doc.tree,
                                            parseError: doc.parseError, hash: doc.hash, format: f.format)
                    nextAgents[ai].files[fi].issues = lint.issues
                    nextAgents[ai].files[fi].managedBlocks = lint.managed
                }
            }
        }

        documents = nextDocuments
        histories = nextHistories
        historyErrors = nextHistoryErrors
        saveErrors = nextSaveErrors
        agents = nextAgents
        rebuildFileIndex()
        analysisRevision += 1

        watcher.watch(watchPaths + sourceDirectories.filter(result.missingSourceDirectories.contains))
        treeWatcher.watch(result.treeRoots)
        if selectedAgentID == nil { selectedAgentID = Self.overviewID }

        for (path, text) in baselinePaths where historyErrors[path] == nil && (histories[path]?.isEmpty ?? true) {
            do {
                try recordSnapshot(path: path, content: text, origin: .baseline, changes: [])
            } catch {
                historyErrors[path] = error.localizedDescription
            }
        }
        for path in fallbackLoadPaths where documents[path] == nil {
            _ = load(path)
        }

        volatileMcpEntries = result.volatileMcpEntries
        volatileProjectKeys = result.volatileProjectKeys
        volatileMcpScanCache = result.volatileMcpCache
        rebuildMcpIndex()
    }

    // MARK: - Projects (local per-repository config)

    /// Registers a project root for local-config inspection (idempotent) and
    /// rescans. History for its files is content-addressed by absolute path,
    /// so nothing special is needed to start/resume tracking it.
    func addProject(path: String, background: Bool = false) {
        // No `standardizingPath`/realpath normalization: kept exactly as
        // given so it matches the resolved `TrackedFile` paths built from it
        // (which are plain string concatenations, like the global sources).
        guard !projectRoots.contains(path) else { return }
        projectRoots.append(path)
        AppSettings.defaults.set(projectRoots, forKey: "projectRoots")
        if background { scheduleRefresh() } else { refresh() }
    }

    /// Unregisters a project: stops watching/showing it. Its on-disk history
    /// is retained (same policy as elsewhere — purging is always manual) and
    /// resumes automatically if the same root is re-added later.
    func removeProject(path: String, background: Bool = false) {
        guard let idx = projectRoots.firstIndex(of: path) else { return }
        projectRoots.remove(at: idx)
        AppSettings.defaults.set(projectRoots, forKey: "projectRoots")
        guard background else { refresh(); return }
        // Hide it right away; the scan then rebuilds owners and watch lists.
        agents.removeAll { $0.projectRoot == path }
        rebuildFileIndex()
        scheduleRefresh()
    }

    /// Presents a folder picker and registers the chosen directory as a
    /// project, if any.
    func pickAndAddProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("Add")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Synchronous on purpose: the sidebar selects the new project's
        // first agent right after this returns.
        addProject(path: url.path)
    }

    func setConfigurationRoot(agentID: String, path: String?) {
        guard dirtyPaths.isEmpty, savingPaths.isEmpty else {
            actionError = L("Save or discard drafts before changing configuration roots."); return
        }
        var roots = AppSettings.defaults.dictionary(forKey: "agentConfigRoots") as? [String: String] ?? [:]
        roots[agentID] = path
        AppSettings.defaults.set(roots, forKey: "agentConfigRoots")
        selectedPath = nil
        refresh()
    }

    /// Shows or hides the Claude Code / Codex homes managed by Orca.
    func setOrcaIntegration(enabled: Bool) {
        guard dirtyPaths.isEmpty, savingPaths.isEmpty else {
            actionError = L("Save or discard drafts before changing configuration roots."); return
        }
        AppSettings.defaults.set(enabled, forKey: "orcaIntegration")
        selectedPath = nil
        refresh()
    }

    /// Orca's data folder for detection (nil: `ORCA_USER_DATA_PATH` or the default).
    func setOrcaDataFolder(path: String?) {
        guard dirtyPaths.isEmpty, savingPaths.isEmpty else {
            actionError = L("Save or discard drafts before changing configuration roots."); return
        }
        if let path, !path.isEmpty {
            AppSettings.defaults.set(path, forKey: OrcaIntegration.dataPathKey)
        } else {
            AppSettings.defaults.removeObject(forKey: OrcaIntegration.dataPathKey)
        }
        selectedPath = nil
        refresh()
    }

    func pickOrcaDataFolder() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setOrcaDataFolder(path: url.path)
    }

    func pickConfigurationRoot(agentID: String) {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setConfigurationRoot(agentID: agentID, path: url.path)
    }

    // MARK: - MCP index (cross-agent)

    private nonisolated static let mcpContainerKeys = ["mcpServers", "mcp_servers", "mcp", "servers"]

    private var volatileMcpEntries: [McpServerEntry] = []
    @ObservationIgnored private var volatileProjectKeys: [String: Set<String>] = [:]
    @ObservationIgnored private var volatileMcpScanCache: [String: (hash: String, entries: [McpServerEntry], projectKeys: Set<String>?)] = [:]

    /// Origin of each MCP server of an Orca home (keyed by entry id),
    /// recomputed with the index.
    private(set) var orcaMcpOrigins: [String: OrcaIntegration.McpOrigin] = [:] { didSet { workspaceRevision &+= 1 } }

    private nonisolated static func projectKeys(in tree: [String: Any]) -> Set<String>? {
        (tree["projects"] as? [String: Any]).map { Set($0.keys) }
    }

    // MARK: - MCP static checks (issue #21)

    /// Search path and variable names the static checks resolve against.
    /// Assigning drops every cached result.
    var mcpCheckEnvironment = McpCheckEnvironment.app() {
        didSet { mcpCheckCache = [:] }
    }
    private(set) var mcpLoginShellFailed = false
    @ObservationIgnored private var mcpCheckCache: [String: [McpCheckFinding]] = [:]

    /// Cached per index entry until the index or the environment changes.
    func mcpChecks(for entry: McpServerEntry) -> [McpCheckFinding] {
        if let cached = mcpCheckCache[entry.id] { return cached }
        let findings = McpStaticCheck.check(entry, environment: mcpCheckEnvironment)
        mcpCheckCache[entry.id] = findings
        return findings
    }

    /// Applies `AppSettings.mcpLoginShellEnvironment`: the opt-in login-shell
    /// read runs off the main actor; isolated runs never read the host shell.
    func reloadMcpCheckEnvironment() {
        guard AppSettings.mcpLoginShellEnvironment, !AppSettings.isIsolatedRun, AppPaths.overrideHome == nil else {
            mcpLoginShellFailed = false
            mcpCheckEnvironment = .app()
            return
        }
        Task.detached(priority: .utility) {
            let environment = McpCheckEnvironment.loginShell()
            await MainActor.run {
                guard AppSettings.mcpLoginShellEnvironment else { return }
                self.mcpLoginShellFailed = environment == nil
                self.mcpCheckEnvironment = environment ?? .app()
            }
        }
    }

    func rebuildMcpIndex() {
        mcpCheckCache = [:]
        var out = volatileMcpEntries
        for agent in agents {
            for f in agent.files where f.exists && !f.volatile {
                guard let tree = documents[f.path]?.tree as? [String: Any] else { continue }
                out += Self.mcpEntries(in: tree, agentID: agent.id,
                                       agentName: agent.name, sourcePath: f.path)
            }
        }
        mcpIndex = out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        orcaMcpOrigins = out.contains { OrcaIntegration.isOrcaAgentID($0.agentID) }
            ? OrcaIntegration.mcpOrigins(out, sourceProjects: { [volatileProjectKeys, documents] path in
                volatileProjectKeys[path] ?? (documents[path]?.tree as? [String: Any]).flatMap(Self.projectKeys(in:))
            }, baseline: OrcaIntegration.readCodexBaseline(home:))
            : [:]
        // Pre-index Orca source ↔ mirror relationships in O(N) so views never scan `mcpIndex` per card.
        orcaMcpSourceByID.removeAll(keepingCapacity: true)
        orcaMcpMirrorsBySourceID.removeAll(keepingCapacity: true)
        if !orcaMcpOrigins.isEmpty {
            struct SourceKey: Hashable { let path: String; let keyPath: [String]; let name: String }
            var regularByKey: [SourceKey: McpServerEntry] = [:]
            for entry in mcpIndex where !OrcaIntegration.isOrcaAgentID(entry.agentID) {
                let k = SourceKey(path: entry.sourcePath, keyPath: entry.sourceKeyPath, name: entry.name)
                if regularByKey[k] == nil { regularByKey[k] = entry }
            }
            for entry in mcpIndex where OrcaIntegration.isOrcaAgentID(entry.agentID) {
                guard let sourcePath = OrcaIntegration.sourcePath(for: entry.sourcePath) else { continue }
                let k = SourceKey(path: sourcePath, keyPath: entry.sourceKeyPath, name: entry.name)
                if let regular = regularByKey[k] {
                    orcaMcpSourceByID[entry.id] = regular
                    if orcaMcpOrigins[entry.id] == .mirrored {
                        orcaMcpMirrorsBySourceID[regular.id, default: []].append(entry)
                    }
                }
            }
        }
    }

    /// Extract MCP entries from a parsed tree.
    private nonisolated static func mcpEntries(in tree: [String: Any], agentID: String,
                                   agentName: String, sourcePath: String) -> [McpServerEntry] {
        var out: [McpServerEntry] = []
        for key in mcpContainerKeys {
            guard let servers = tree[key] as? [String: Any] else { continue }
            for (name, raw) in servers {
                guard let spec = raw as? [String: Any] else { continue }
                var entry = normalizeMcp(name: name, spec: spec,
                                        agentID: agentID, agentName: agentName,
                                        sourcePath: sourcePath, container: key)
                entry.sourceKeyPath = [key]
                let filename = URL(fileURLWithPath: sourcePath).lastPathComponent
                if agentID == "codex", filename.hasSuffix(".config.toml") {
                    entry.profileName = String(filename.dropLast(".config.toml".count)); entry.scope = "Profile"
                }
                if let separator = agentID.range(of: "::") {
                    entry.projectPath = String(agentID[separator.upperBound...]); entry.scope = "Project"
                } else if SkillGrouping.isPlugin(path: sourcePath) { entry.scope = "Extension" }
                else if sourcePath.hasPrefix(AppPaths.systemPath("/etc/") ) || sourcePath.hasPrefix(AppPaths.systemPath("/Library/")) { entry.scope = "Managed" }
                out.append(entry)
            }
        }
        // Orca Claude profiles keep per-project servers in their own `.claude.json`.
        if OrcaIntegration.baseAgentID(agentID) == "claude-code", let projects = tree["projects"] as? [String: Any] {
            for (project, value) in projects.sorted(by: { $0.key < $1.key }) {
                guard let record = value as? [String: Any], let servers = record["mcpServers"] as? [String: Any] else { continue }
                for (name, raw) in servers {
                    guard let raw = raw as? [String: Any] else { continue }
                    var entry = normalizeMcp(name: name, spec: raw, agentID: agentID, agentName: agentName,
                                             sourcePath: sourcePath, container: "mcpServers")
                    entry.projectPath = project; entry.scope = "Private project"
                    entry.sourceKeyPath = ["projects", project, "mcpServers"]
                    out.append(entry)
                }
            }
        }
        return out
    }

    /// Re-extract a volatile file's MCP entries after it changed on disk or
    /// was written by us — otherwise the index would keep stale servers until
    /// the next full scan.
    private func refreshVolatileMcp(path: String) {
        guard let tf = trackedFile(for: path), tf.volatile else { return }
        volatileMcpEntries.removeAll { $0.sourcePath == path }
        volatileProjectKeys.removeValue(forKey: path)
        guard let text = documents[path]?.text,
              let tree = Parsers.parse(text, format: tf.format).tree as? [String: Any],
              let agent = agents.first(where: { $0.id == fileOwners[path] })
        else { return }
        volatileProjectKeys[path] = Self.projectKeys(in: tree)
        volatileMcpEntries += Self.mcpEntries(in: tree, agentID: agent.id,
                                              agentName: agent.name,
                                              sourcePath: path)
    }

    private nonisolated static func normalizeMcp(name: String, spec: [String: Any],
                                     agentID: String, agentName: String,
                                     sourcePath: String, container: String) -> McpServerEntry {
        var command: String? = spec["command"] as? String
        var args = (spec["args"] as? [Any])?.compactMap { $0 as? String } ?? []
        if let arr = spec["command"] as? [Any] {   // opencode local: command is an array
            command = arr.first as? String
            args += arr.dropFirst().compactMap { $0 as? String }
        }
        let url = spec["url"] as? String ?? spec["serverUrl"] as? String ?? spec["httpUrl"] as? String
        let env = (spec["env"] ?? spec["environment"]) as? [String: Any]
        var enabled = spec["enabled"] as? Bool
        if enabled == nil, let d = spec["disabled"] as? Bool { enabled = !d }
        let transport = spec["transport"] as? String ?? spec["type"] as? String
        let isRemote = url != nil || transport == "sse" || transport == "http"
            || transport == "remote" || transport == "streamable_http"
        return McpServerEntry(
            name: name, agentID: agentID, agentName: agentName,
            sourcePath: sourcePath, containerKey: container,
            isRemote: isRemote, command: command, args: args, url: url,
            envKeys: env?.keys.sorted() ?? [], enabled: enabled, raw: spec
        )
    }

    var mcpNames: [String] {
        Array(Set(mcpIndex.map(\.name))).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    func mcpEntries(for name: String) -> [McpServerEntry] {
        mcpIndex.filter { $0.name == name }
    }

    /// Known user-scope destinations, independent of existing MCP entries.
    /// Multiple existing files require an explicit selection instead of guessing
    /// precedence. If none exists, offer only the declared default path.
    func mcpTargetFiles(for agentID: String) -> [TrackedFile] {
        guard let agent = agents.first(where: { $0.id == agentID }),
              let definition = definitions[agentID] else { return [] }
        let paths = definition.mcpDestinationPaths.map(AppPaths.expand)
        let candidates = paths.compactMap { path in agent.files.first { $0.path == path && !$0.readOnly } }
        let existing = candidates.filter { $0.exists }
        let selected = existing.isEmpty ? Array(candidates.prefix(1)) : existing
        return selected.filter { !usesBackgroundProcessing($0.path) }
    }

    func mcpTargetFile(for agentID: String) -> TrackedFile? {
        let candidates = mcpTargetFiles(for: agentID)
        return candidates.count == 1 ? candidates.first : nil
    }

    func isMcpDestination(_ path: String) -> Bool {
        guard let agentID = fileOwners[path], !isReadOnly(path), !usesBackgroundProcessing(path) else { return false }
        return definitions[agentID]?.mcpDestinationPaths.map(AppPaths.expand).contains(path) == true
    }

    struct McpReview: Identifiable {
        let id = UUID()
        let path: String
        let agentID: String
        let name: String
        let originalText: String
        let proposedText: String
        let format: ConfigFormat
        let replacesExisting: Bool
        let warnings: [String]
        /// Divergence alignment (issue #19) reuses this review: a custom
        /// title, and `createsFile` for a skill copied where none exists.
        var title: String? = nil
        var createsFile = false
    }
    private(set) var pendingMcpReview: McpReview?
    private var mcpReviewDisk: DiskState?

    /// Stages an operation. Neither the disk nor the edit buffer changes until
    /// the user approves the concrete diff in McpReviewSheet.
    @discardableResult
    func copyMcpServer(_ entry: McpServerEntry, to agentID: String, targetPath: String? = nil) -> Bool {
        actionError = nil
        let selectedTarget = targetPath.flatMap { path in mcpTargetFiles(for: agentID).first { $0.path == path } }
            ?? (targetPath == nil ? mcpTargetFile(for: agentID) : nil)
        guard let target = selectedTarget,
              let sourceDialect = McpAdapter.dialect(agentID: OrcaIntegration.baseAgentID(entry.agentID), path: entry.sourcePath),
              let targetDialect = McpAdapter.dialect(agentID: agentID, path: target.path) else {
            actionError = L("No supported MCP source or destination for this operation.")
            return false
        }
        do {
            let converted = try McpAdapter.convert(entry.raw, from: sourceDialect, to: targetDialect)
            return try prepareMcpReview(path: target.path, agentID: agentID,
                name: entry.name, spec: converted.spec, warnings: converted.warnings)
        } catch { actionError = error.localizedDescription; return false }
    }

    /// Regular destination a server of an Orca home can be promoted to:
    /// `~/.claude.json` or `~/.codex/config.toml` (the file Orca copies from),
    /// only for user-scope servers that exist in this account alone.
    func orcaPromotionTarget(for entry: McpServerEntry) -> TrackedFile? {
        guard orcaMcpOrigins[entry.id] == .accountOnly, entry.projectPath == nil,
              let path = OrcaIntegration.promotionTarget(for: entry) else { return nil }
        let agentID = OrcaIntegration.baseAgentID(entry.agentID)
        return mcpTargetFiles(for: agentID).first { $0.path == path }
    }

    /// Stages copying an account-only server of an Orca home to the regular
    /// config through the usual MCP review. Orca homes are never destinations.
    @discardableResult
    func promoteOrcaMcpServer(_ entry: McpServerEntry) -> Bool {
        actionError = nil
        let agentID = OrcaIntegration.baseAgentID(entry.agentID)
        guard let target = orcaPromotionTarget(for: entry),
              let dialect = McpAdapter.dialect(agentID: agentID, path: target.path) else {
            actionError = L("No supported MCP source or destination for this operation.")
            return false
        }
        do {
            let converted = try McpAdapter.convert(entry.raw, from: dialect, to: dialect)
            return try prepareMcpReview(path: target.path, agentID: agentID, name: entry.name, spec: converted.spec,
                warnings: converted.warnings + [L("Orca copies the promoted definition back to every account on its next launch; this account's entry is then replaced by it.")])
        } catch { actionError = error.localizedDescription; return false }
    }

    @discardableResult
    func addMcpServer(path: String, name: String, transport: McpAdapter.Transport,
                      command: String, args: [String], url: String) -> Bool {
        actionError = nil
        guard isMcpDestination(path), let agentID = fileOwners[path],
              let dialect = McpAdapter.dialect(agentID: agentID, path: path) else {
            actionError = L("This file has no supported MCP adapter.")
            return false
        }
        do {
            let spec = try McpAdapter.makeSpec(dialect: dialect, transport: transport,
                                             command: command, args: args, url: url)
            return try prepareMcpReview(path: path, agentID: agentID, name: name,
                                        spec: spec, warnings: [])
        } catch { actionError = error.localizedDescription; return false }
    }

    private func prepareMcpReview(path: String, agentID: String, name: String,
                                  spec: [String: Any], warnings: [String]) throws -> Bool {
        pendingMcpReview = nil
        mcpReviewDisk = nil
        guard isMcpDestination(path), let target = trackedFile(for: path), !target.readOnly,
              let dialect = McpAdapter.dialect(agentID: agentID, path: path) else {
            throw McpAdapter.Failure(message: L("Read-only file"))
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw McpAdapter.Failure(message: L("An MCP server name is required."))
        }
        let disk = readDiskState(path)
        guard disk != .unreadable else { throw McpAdapter.Failure(message: L("Could not read the current file")) }
        let original = edits[path] ?? disk.text ?? ""
        let root: [String: Any]
        if disk == .missing && edits[path] == nil { root = [:] }
        else {
            guard let parsed = Parsers.parse(original, format: target.format).tree as? [String: Any] else {
                throw McpAdapter.Failure(message: L("The destination must contain a valid configuration object."))
            }
            root = parsed
        }
        let container = dialect.container
        guard root[container] == nil || root[container] is [String: Any] else {
            throw McpAdapter.Failure(message: L("The MCP container must be an object."))
        }
        var servers = root[container] as? [String: Any] ?? [:]
        let replacing = servers[name] != nil
        servers[name] = spec
        var proposedRoot = root
        proposedRoot[container] = servers
        let proposed: String
        var notices = warnings
        if target.format == .toml {
            proposed = try Parsers.updatingTOMLMcp(original, container: container, name: name, spec: spec)
            notices.append(L("TOML comments and formatting will be normalized. Unrelated values keep their TOML types."))
        } else {
            guard let serialized = Parsers.serializeJSON(proposedRoot) else {
                throw McpAdapter.Failure(message: L("Cannot serialize %@", URL(fileURLWithPath: path).lastPathComponent))
            }
            proposed = serialized
            if target.format == .jsonc { notices.append(L("JSONC comments and formatting will be normalized.")) }
        }
        if !keepsHistory(target) {
            notices.append(L("History is disabled for this destination; saving will not create a backup."))
        }
        // Refresh an unedited document to the exact state used by this review.
        if edits[path] == nil {
            if let text = disk.text { installDocument(path, text: text) }
            else { documents.removeValue(forKey: path) }
        }
        pendingMcpReview = McpReview(path: path, agentID: agentID, name: name,
            originalText: original, proposedText: proposed, format: target.format,
            replacesExisting: replacing, warnings: notices)
        mcpReviewDisk = disk
        return true
    }

    func cancelMcpReview() { pendingMcpReview = nil; mcpReviewDisk = nil }

    @discardableResult
    func confirmMcpReview() -> Bool {
        guard let review = pendingMcpReview, let disk = mcpReviewDisk else { return false }
        // A new file is checked against the disk only: a stale cached
        // document of a deleted file must not block (or feed) its creation.
        guard review.createsFile || (!isReadOnly(review.path) && text(for: review.path) == review.originalText),
              readDiskState(review.path) == disk else {
            actionError = L("The destination changed during review. Review the operation again.")
            cancelMcpReview()
            return false
        }
        if review.createsFile {
            do { try AtomicWriter.createNew(review.proposedText, atPath: review.path) }
            catch {
                actionError = L("The destination changed during review. Review the operation again.")
                cancelMcpReview(); return false
            }
            cancelMcpReview()
            documents.removeValue(forKey: review.path)
            refresh()
            selectedAgentID = fileOwners[review.path] ?? review.agentID
            selectedPath = review.path
            requestedTab = .source
            return true
        }
        updateEdit(path: review.path, text: review.proposedText)
        selectedAgentID = review.agentID
        selectedPath = review.path
        requestedTab = review.format.isStructured ? .structured : .source
        cancelMcpReview()
        return true
    }

    // MARK: - Divergences (issue #19)

    /// Instructions, skills and MCP definitions that differ between agent
    /// families in the global scope (`projectRoot` empty) or a project.
    /// Memoized per workspace revision: the sidebar reads it on every render.
    func divergences(projectRoot: String) -> [Divergence] {
        // Read the observed inputs first so views keep tracking them on a cache hit.
        let agents = agents, documents = documents, index = mcpIndex
        _ = orcaMcpOrigins
        if let cached = divergenceCache[projectRoot], cached.revision == workspaceRevision { return cached.value }
        let value = DivergenceDetector.detect(agents: agents, scope: projectRoot,
                                              mcp: McpComparison.sources(index.filter { !isOrcaMirror($0) }, project: projectRoot),
                                              agentNames: definitionNamesByID) { documents[$0]?.text }
        divergenceCache[projectRoot] = (workspaceRevision, value)
        return value
    }

    /// Matrix indicator: the selected context defines `name` differently
    /// in two or more agent families.
    func mcpDefinitionsDiverge(_ name: String) -> Bool {
        mcpMatrixSummary.diverging.contains(name)
    }

    /// Stages replacing `target`'s buffer with `source`'s text — or, with
    /// `importOnly`, with a single `@file` import of it. Applies to the
    /// editor only after review; saving is the usual reviewed save.
    @discardableResult
    func alignText(target: String, toMatch source: String, importOnly: Bool = false) -> Bool {
        actionError = nil
        pendingMcpReview = nil; mcpReviewDisk = nil
        guard let sourceText = documents[source]?.text ?? (try? Parsers.readText(at: source)) else {
            actionError = L("Could not read the current file"); return false
        }
        let proposed: String
        if importOnly {
            let base = URL(fileURLWithPath: target).deletingLastPathComponent().path
            guard URL(fileURLWithPath: source).deletingLastPathComponent().path == base else {
                actionError = L("An import is offered only for files in the same folder."); return false
            }
            proposed = "@" + URL(fileURLWithPath: source).lastPathComponent + "\n"
        } else { proposed = sourceText }
        return stageReplacement(target: target, proposed: proposed,
            title: L("Review alignment of %@", URL(fileURLWithPath: target).lastPathComponent),
            warnings: [L("Content is copied as text; agent-specific wording, imports and paths are not translated.")])
    }

    /// Shared by alignment and setup import: stages replacing a tracked,
    /// writable file's buffer with `proposed` through the review sheet.
    private func stageReplacement(target: String, proposed: String, title: String, warnings: [String]) -> Bool {
        guard let file = trackedFile(for: target), !isReadOnly(target), let owner = fileOwners[target] else {
            actionError = L("Read-only file"); return false
        }
        let disk = readDiskState(target)
        guard disk != .unreadable else { actionError = L("Could not read the current file"); return false }
        if edits[target] == nil {
            if let text = disk.text { installDocument(target, text: text) } else { documents.removeValue(forKey: target) }
        }
        var notices = warnings
        if !keepsHistory(file) { notices.append(L("History is disabled for this destination; saving will not create a backup.")) }
        pendingMcpReview = McpReview(path: target, agentID: owner, name: URL(fileURLWithPath: target).lastPathComponent,
            originalText: edits[target] ?? disk.text ?? "", proposedText: proposed, format: file.format,
            replacesExisting: false, warnings: notices, title: title)
        mcpReviewDisk = disk
        return true
    }

    /// Stages creating a file that does not exist yet; confirming writes it
    /// with `AtomicWriter.createNew`, which never replaces an existing file.
    private func stageCreation(target: String, agentID: String, proposed: String, format: ConfigFormat,
                               title: String, warnings: [String]) -> Bool {
        guard readDiskState(target) == .missing else { actionError = L("Could not read the current file"); return false }
        pendingMcpReview = McpReview(path: target, agentID: agentID, name: URL(fileURLWithPath: target).lastPathComponent,
            originalText: "", proposedText: proposed, format: format, replacesExisting: false,
            warnings: warnings, title: title, createsFile: true)
        mcpReviewDisk = .missing
        return true
    }

    // MARK: - Setup export / import (issue #24)

    func setupExportCandidates(_ options: SetupExportOptions) -> [SetupBundle.Candidate] {
        SetupBundle.candidates(agents: agents, projectRoots: projectRoots, options: options)
    }

    @discardableResult
    func exportSetup(to directory: URL, options: SetupExportOptions) throws -> SetupManifest {
        try SetupBundle.export(setupExportCandidates(options), to: directory) { path in
            self.documents[path]?.text ?? (try? Parsers.readText(at: path))
        }
    }

    func setupImportItems(from directory: URL) throws -> [SetupImportItem] {
        let manifest = try SetupBundle.readManifest(directory)
        return SetupBundle.importItems(manifest, directory: directory, projectRoots: projectRoots) { self.localText($0) }
    }

    /// The draft or current text of a file that exists on disk; nil when the
    /// file is gone even if a stale document is still cached.
    private func localText(_ path: String) -> String? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return edits[path] ?? documents[path]?.text ?? (try? Parsers.readText(at: path))
    }

    /// Stages one imported file for review. Redacted values are restored
    /// from the local file or dropped (listed in the review), never written.
    @discardableResult
    func stageSetupImport(_ item: SetupImportItem, from directory: URL) -> Bool {
        actionError = nil
        pendingMcpReview = nil; mcpReviewDisk = nil
        guard let target = item.target, item.status != .tampered, item.status != .unmapped,
              let imported = try? String(contentsOf: SetupBundle.bundlePath(directory, scope: item.file.scope,
                  project: item.file.project, path: item.file.path), encoding: .utf8) else {
            actionError = L("This file cannot be imported."); return false
        }
        let format = ConfigFormat(rawValue: item.file.format) ?? .text
        let local = localText(target)
        let merged = SetupBundle.restoringRedactions(imported, local: local, format: format)
        var warnings = [L("Redaction is best-effort; review every value before saving.")]
        if !merged.dropped.isEmpty {
            warnings.append(L("Redacted values without a local counterpart were left out: %@", merged.dropped.joined(separator: ", ")))
        }
        let title = L("Review import of %@", item.file.path)
        if local == nil {
            let owner = item.file.scope == "global" ? item.file.agent
                : projectRoots.first { target.hasPrefix($0 + "/") }.map { item.file.agent + "::" + $0 } ?? item.file.agent
            return stageCreation(target: target, agentID: owner, proposed: merged.text, format: format, title: title, warnings: warnings)
        }
        return stageReplacement(target: target, proposed: merged.text, title: title, warnings: warnings)
    }

    /// Stages copying a skill package's SKILL.md to `family` in the
    /// divergence's scope. Packages with other files are refused: their
    /// resources would be left behind.
    @discardableResult
    func copySkill(from source: String, to family: String, scope: String) -> Bool {
        actionError = nil
        pendingMcpReview = nil; mcpReviewDisk = nil
        let folder = URL(fileURLWithPath: source).deletingLastPathComponent()
        guard let target = DivergenceDetector.skillDestination(family: family, name: folder.lastPathComponent, scope: scope) else {
            actionError = L("This agent has no supported skills folder."); return false
        }
        let extra = DiscoveryTree.scan(root: folder.path).files.filter { $0 != source && !$0.hasSuffix("/.DS_Store") }
        guard extra.isEmpty else {
            actionError = L("This skill has other files; copy its folder manually so its resources come along."); return false
        }
        guard let text = documents[source]?.text ?? (try? Parsers.readText(at: source)) else {
            actionError = L("Could not read the current file"); return false
        }
        if trackedFile(for: target) != nil && readDiskState(target) != .missing { return alignText(target: target, toMatch: source) }
        return stageCreation(target: target, agentID: scope.isEmpty ? family : family + "::" + scope, proposed: text,
            format: .markdown, title: L("Review new skill %@", folder.lastPathComponent),
            warnings: [L("Creates a new file. Agent-specific frontmatter fields are copied as they are.")])
    }

    func clearActionError() { actionError = nil }

    /// Re-resolve one agent's file list (called when a watched dir changes).
    /// Uses the existing agent's `name`/`projectRoot` rather than `def`'s,
    /// since a project-local agent's display name (with its folder suffix)
    /// and `projectRoot` only live on the resolved `Agent`, not on the
    /// synthetic `AgentDefinition` registered for it.
    private func rescan(agentID: String) {
        // One cached pass: resolving files and the watch list walk the same trees.
        measured("rescan") { DiscoveryTree.withCache { rescanUncached(agentID: agentID) } }
    }

    private func rescanUncached(agentID: String) {
        guard let def = definitions[agentID],
              let idx = agents.firstIndex(where: { $0.id == agentID }) else { return }
        let oldPaths = Set(agents[idx].files.map(\.path))
        let refreshedEmail = OrcaIntegration.isOrcaAgentID(def.id)
            ? OrcaIntegration.accountEmail(forAgentID: def.id, homePath: agents[idx].detectionPath)
            : agents[idx].accountEmail
        let updated = Agent(
            id: def.id, name: agents[idx].name, symbol: def.symbol, color: def.color,
            files: AgentRegistry.resolveFiles(def).map { applyingDocumentDiagnostics($0) }, detectionPath: agents[idx].detectionPath,
            notes: def.notes, projectRoot: agents[idx].projectRoot, submodulePath: agents[idx].submodulePath,
            accountEmail: refreshedEmail
        )
        agents[idx] = updated
        rebuildFileIndex()
        for f in updated.files where !oldPaths.contains(f.path) {
            fileOwners[f.path] = agentID
        }
        refreshWatchList(rescanned: agentID)
    }

    /// Rebuilding the catalog must not erase diagnostics for cached documents.
    private func applyingDocumentDiagnostics(_ file: TrackedFile) -> TrackedFile {
        guard file.exists, let doc = documents[file.path] else { return file }
        var result = file
        let lint = memoizedLint(path: file.path, text: doc.text, tree: doc.tree, parseError: doc.parseError,
                                hash: doc.hash, format: file.format)
        result.issues = lint.issues
        result.managedBlocks = lint.managed
        return result
    }

    /// Lint of one document version. Reused while the content hash, muted
    /// rules and language match: an agent rescan used to re-lint every one
    /// of its documents on the main actor. Each full scan recomputes it all
    /// off the main actor (hook targets on disk may have changed).
    private func memoizedLint(path: String, text: String, tree: Any?, parseError: String?,
                              hash: String, format: ConfigFormat) -> ScannedLint {
        let muted = mutedLintRules[path] ?? []
        if let memo = lintMemo[path], memo.hash == hash, memo.muted == muted, memo.language == Loc.shared.lang,
           !memo.dependsOnDisk || publishingScan {
            return memo
        }
        let lint = ScannedLint.compute(path: path, text: text, tree: tree, parseError: parseError,
                                       hash: hash, format: format, muted: muted)
        lintMemo[path] = lint
        return lint
    }

    private func registerFilePolicy(_ file: TrackedFile, agentID: String) {
        var source = ConfigSource(path: file.path, format: file.format, role: file.role,
            volatile: file.volatile, excludeFromHistory: file.excludeFromHistory, readOnly: file.readOnly, note: file.note)
        if let previous = fileSource[file.path] {
            let protected = previous.role == .state || file.role == .state ||
                previous.note?.hasPrefix("Managed system source") == true || file.note?.hasPrefix("Managed system source") == true
            source.readOnly = protected ? (previous.readOnly || file.readOnly) : previous.readOnly && file.readOnly
            source.volatile = previous.volatile || file.volatile
            source.excludeFromHistory = previous.excludeFromHistory || file.excludeFromHistory
            if previous.readOnly && !file.readOnly && !protected { fileOwners[file.path] = agentID }
        } else { fileOwners[file.path] = agentID }
        fileSource[file.path] = source
    }

    private func refreshWatchList(rescanned agentID: String) {
        dirOwners.removeAll(); fileOwners.removeAll(); fileSource.removeAll()
        for agent in agents {
            let directories: [String]
            if agent.id != agentID, let known = agentWatchDirectories[agent.id] {
                directories = known
            } else {
                directories = (definitions[agent.id]?.sources ?? []).flatMap(AgentRegistry.watchDirectories(for:))
                agentWatchDirectories[agent.id] = directories
            }
            for path in directories { dirOwners[path] = agent.id }
        }
        var files: [String] = []
        for agent in agents {
            files.append(contentsOf: agent.files.map(\.path))
            for f in agent.files {
                registerFilePolicy(f, agentID: agent.id)
            }
        }
        applyWatchLists(files: files, directories: Array(dirOwners.keys))
        rebuildMcpIndex()
    }

    /// Tracked files get vnode sources (listed first: they matter most under
    /// the descriptor budget). Existing directories are covered by one
    /// FSEvents stream; a directory that does not exist yet stays on the
    /// vnode watcher, whose retry picks up its creation without holding an fd.
    private func applyWatchLists(files: [String], directories: [String]) {
        var existing: [String] = []
        var missing: [String] = []
        for directory in directories {
            var st = stat()
            if stat(directory, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR {
                existing.append(directory)
            } else { missing.append(directory) }
        }
        watcher.watch(files + missing)
        treeWatcher.watch(TreeWatcher.minimalRoots(existing + Array(projectScanDirectories)))
    }

    /// First path components of every project-local source (`.claude`,
    /// `AGENTS.md`, `.mcp.json`…) plus `.gitmodules`: the only entry names
    /// whose appearance inside a project folder can change discovery.
    private static let projectMarkerNames: Set<String> = {
        var names: Set<String> = [".gitmodules"]
        for def in AgentRegistry.definitions {
            for source in def.localSources {
                if let first = source.path.split(separator: "/").first { names.insert(String(first)) }
            }
        }
        return names
    }()

    /// FSEvents batch → the same reactions vnode directory events had, but
    /// only for structural changes that matter: a project rescan when its
    /// folder structure or a config marker changes (edits, builds and
    /// dependency folders no longer trigger one), a per-agent rescan when a
    /// watched source directory gains or loses entries.
    func handleTreeEvents(_ events: [TreeWatcher.Event]) {
        var projectChanged = false
        var sourceDirectories: [String] = []
        for event in events {
            if event.mustRescan { projectChanged = true; break }
            guard event.structural else { continue }
            let parent = (event.path as NSString).deletingLastPathComponent
            for directory in [event.path, parent] where dirOwners[directory] != nil && !sourceDirectories.contains(directory) {
                // An entry no source pattern of its folder matches (e.g. a
                // client's temp file in `~/.codex`) cannot change the file list.
                if directory == parent, let globs = sourceDirectoryGlobs[parent], !globs.contains("*") {
                    let name = (event.path as NSString).lastPathComponent
                    guard globs.contains(where: { DiscoveryTree.matches(name, $0) }) else { continue }
                }
                sourceDirectories.append(directory)
            }
            if projectScanDirectories.contains(event.path) { projectChanged = true; continue }
            // Walk up to the nearest scanned folder: a new subfolder there, or
            // anything under a marker entry (e.g. `.claude/settings.json`
            // inside an already existing, unscanned `.claude`), counts.
            var child = event.path, directory = parent
            for depth in 0..<4 {
                if projectScanDirectories.contains(directory) {
                    let name = (child as NSString).lastPathComponent
                    // A new folder counts unless discovery skips it anyway
                    // (node_modules, build, .git…); config markers always count.
                    if (depth == 0 && event.isDirectory && !DiscoveryTree.projectSkipNames.contains(name))
                        || Self.projectMarkerNames.contains(name) { projectChanged = true }
                    break
                }
                child = directory
                directory = (directory as NSString).deletingLastPathComponent
            }
        }
        guard projectChanged || !sourceDirectories.isEmpty else { return }
        lastEventAt = Date()
        if projectChanged { scheduleRefresh(); return }
        for directory in sourceDirectories { handleWatchEvent(directory) }
    }

    func usesBackgroundProcessing(_ path: String) -> Bool {
        (trackedFile(for: path)?.size ?? 0) > Int64(Parsers.maximumFileBytes)
            || (documents[path]?.text.utf8.count ?? 0) > Parsers.maximumFileBytes
            || (edits[path]?.utf8.count ?? 0) > Parsers.maximumFileBytes
    }

    private func backgroundHistory(_ path: String, minimum: Int = 1) -> LargeFileWorker.HistoryPolicy {
        let boundary = AppPaths.applicationSupport
        return .init(root: boundary.appendingPathComponent("AgentsConfig/History"), boundary: boundary,
                     enabled: keepsHistory(trackedFile(for: path)), limit: max(minimum, AppSettings.historyLimit),
                     keyProvider: historyKeyProvider)
    }

    func loadLargeFile(_ path: String) {
        guard !savingPaths.contains(path) else { return }
        largeLoads[path]?.cancel()
        let token = UUID()
        loadTokens[path] = token
        loadingPaths.insert(path)
        let format = format(for: path)
        let previous = documents[path]
        let policy = backgroundHistory(path)
        let worker = largeWorker
        largeLoads[path] = Task { [weak self] in
            do {
                let loaded = try await worker.load(path, format: format, previousHash: previous?.hash, history: policy)
                guard !Task.isCancelled, let self, self.loadTokens[path] == token else { return }
                if let previous, previous.hash != loaded.hash {
                    if self.dirtyPaths.contains(path) { self.flagConflict(path: path, disk: .content(loaded.text)) }
                    else {
                        self.externalChanges[path] = ExternalChange(changes: [], previousContent: previous.text,
                                                                   diskContent: loaded.text)
                    }
                }
                self.installLargeResult(path, loaded)
            } catch {
                guard !Task.isCancelled, let self, self.loadTokens[path] == token else { return }
                self.saveErrors[path] = error.localizedDescription
            }
            guard let self, self.loadTokens[path] == token else { return }
            self.loadingPaths.remove(path)
            self.largeLoads.removeValue(forKey: path)
        }
    }

    private func installLargeResult(_ path: String, _ result: LargeFileWorker.Loaded) {
        updateFileMeta(path: path) { $0.exists = true; $0.size = Int64(result.text.utf8.count) }
        if result.text.utf8.count <= Parsers.maximumFileBytes { installDocument(path, text: result.text) }
        else {
            documents[path] = ConfigDocument(text: result.text, tree: nil, parseError: Parsers.localizedError(result.parseError),
                                            loadedAt: Date(), hash: result.hash)
        }
        saveErrors.removeValue(forKey: path)
        if keepsHistory(trackedFile(for: path)) { histories[path] = safeLoadHistory(path) }
        if let error = result.historyError { historyErrors[path] = error }
        volatileMcpEntries.removeAll { $0.sourcePath == path }
        if result.text.utf8.count <= Parsers.maximumFileBytes { refreshVolatileMcp(path: path) }
        rebuildMcpIndex()
    }

    func waitForBackgroundWork(path: String) async {
        await largeLoads[path]?.value
        await reviewTask?.value
        await restoreTask?.value
        await saveTasks[path]?.value
        await largeLoads[path]?.value
    }

    // MARK: - documents

    func document(for path: String) -> ConfigDocument? {
        if documents[path] == nil {
            if usesBackgroundProcessing(path) {
                if !loadingPaths.contains(path), saveErrors[path] == nil { loadLargeFile(path) }
            } else { load(path) }
        }
        return documents[path]
    }

    func text(for path: String) -> String {
        edits[path] ?? documents[path]?.text ?? ""
    }

    func trackedFile(for path: String) -> TrackedFile? {
        fileLocation(path).map { agents[$0.agent].files[$0.file] }
    }

    /// All agents that list `path`, resolved in O(1) via `pathOwnerAgents`.
    func ownerAgents(for path: String) -> [Agent] {
        if fileIndex.isEmpty && !agents.isEmpty { rebuildFileIndex() }
        guard let indices = pathOwnerAgents[path] else { return [] }
        return indices.compactMap { agents.indices.contains($0) ? agents[$0] : nil }
    }

    /// First (agent, file) position of each tracked path. Validated on every
    /// lookup and rebuilt when `agents` changed shape, so it never returns a
    /// stale entry; turns per-file lookups during preload from O(n) into O(1).
    @ObservationIgnored private var fileIndex: [String: (agent: Int, file: Int)] = [:]
    @ObservationIgnored private var pathOwnerAgents: [String: [Int]] = [:]

    private func rebuildFileIndex() {
        fileIndex.removeAll(keepingCapacity: true)
        pathOwnerAgents.removeAll(keepingCapacity: true)
        for (ai, agent) in agents.enumerated() {
            for (fi, file) in agent.files.enumerated() {
                if fileIndex[file.path] == nil {
                    fileIndex[file.path] = (ai, fi)
                }
                pathOwnerAgents[file.path, default: []].append(ai)
            }
        }
    }

    private func fileLocation(_ path: String) -> (agent: Int, file: Int)? {
        func valid(_ l: (agent: Int, file: Int)) -> Bool {
            agents.indices.contains(l.agent) && agents[l.agent].files.indices.contains(l.file)
                && agents[l.agent].files[l.file].path == path
        }
        if let l = fileIndex[path], valid(l) { return l }
        rebuildFileIndex()
        if let l = fileIndex[path], valid(l) { return l }
        return nil
    }

    func format(for path: String) -> ConfigFormat {
        trackedFile(for: path)?.format ?? AgentRegistry.inferFormat(path: path)
    }

    @discardableResult
    private func load(_ path: String) -> ConfigDocument? {
        do {
            let text = try Parsers.readText(at: path)
            return installDocument(path, text: text)
        } catch {
            if FileManager.default.fileExists(atPath: path) { saveErrors[path] = L(error.localizedDescription) }
            return nil
        }
    }

    @discardableResult
    private func installDocument(_ path: String, text: String) -> ConfigDocument {
        let format = format(for: path)
        // Same throttle as handleFileChanged: skip parsing huge volatile files
        // unless the user is actually looking at them.
        let heavyVolatile = (trackedFile(for: path)?.volatile ?? false)
            && text.utf8.count > 300_000 && path != selectedPath
        let parsed = heavyVolatile ? (tree: Any?.none, error: String?.none)
                                   : Parsers.parse(text, format: format)
        return installParsed(path, text: text, tree: parsed.tree, parseError: parsed.error,
                             hash: SnapshotStore.sha256(text), format: format)
    }

    /// Installs a document read and parsed by a background scan; only the
    /// error localization, lint and history bookkeeping run here.
    @discardableResult
    private func installDocument(_ path: String, preloaded: PreloadedDocument) -> ConfigDocument {
        if histories[path] == nil, let history = preloaded.history {
            switch history {
            case .success(let versions): histories[path] = versions; historyErrors.removeValue(forKey: path)
            case .failure(let error): histories[path] = []; historyErrors[path] = error.message
            }
        }
        return installParsed(path, text: preloaded.text, tree: preloaded.tree,
                      parseError: Parsers.localizedError(preloaded.parseError),
                      hash: preloaded.hash, format: format(for: path))
    }

    private func installParsed(_ path: String, text: String, tree: Any?, parseError: String?,
                               hash: String, format: ConfigFormat) -> ConfigDocument {
        let doc = ConfigDocument(
            text: text, tree: tree, parseError: parseError,
            loadedAt: Date(), hash: hash
        )
        documents[path] = doc
        analysisRevision += 1

        // lint + managed blocks onto the TrackedFile
        let lint = memoizedLint(path: path, text: text, tree: tree, parseError: parseError, hash: hash, format: format)
        updateFileMeta(path: path) { f in
            f.issues = lint.issues
            f.managedBlocks = lint.managed
        }
        if histories[path] == nil { histories[path] = safeLoadHistory(path) }

        // baseline snapshot for files that have none yet (skip volatile/excluded)
        if let tf = trackedFile(for: path), keepsHistory(tf),
           historyErrors[path] == nil, (histories[path]?.isEmpty ?? true) {
            do {
                try recordSnapshot(path: path, content: text, origin: .baseline, changes: [])
            } catch {
                historyErrors[path] = error.localizedDescription
            }
        }
        return doc
    }

    private func recordSnapshot(path: String, content: String, origin: FileVersion.Origin,
                                changes: [SemanticChange]) throws {
        _ = try snapshots.record(path: path, content: content, origin: origin, changes: changes)
        histories[path] = try snapshots.loadHistory(for: path)
        historyErrors.removeValue(forKey: path)
    }

    private func updateFileMeta(path: String, _ mutate: (inout TrackedFile) -> Void) {
        guard let l = fileLocation(path) else { return }
        mutate(&agents[l.agent].files[l.file])
    }

    // MARK: - editing

    func updateEdit(path: String, text: String) {
        guard !savingPaths.contains(path), !loadingPaths.contains(path) else { return }
        if edits[path] == nil {
            // capture the base this buffer diverges from, once — the watcher
            // must not silently rebase an in-flight edit
            editBases[path] = documents[path].map { .content($0.text) }
                ?? readDiskState(path)
        }
        edits[path] = text
        if let doc = documents[path], doc.text == text {
            if dirtyPaths.contains(path) { dirtyPaths.remove(path) }
        } else {
            if !dirtyPaths.contains(path) { dirtyPaths.insert(path) }
        }
    }

    func discardEdit(path: String) {
        guard !savingPaths.contains(path) else { return }
        edits.removeValue(forKey: path)
        editBases.removeValue(forKey: path)
        dirtyPaths.remove(path)
        conflicts.remove(path)
        externalChanges.removeValue(forKey: path)
    }

    var selectedFormat: ConfigFormat {
        guard let p = selectedPath else { return .text }
        return format(for: p)
    }

    var canSaveSelected: Bool {
        guard let p = selectedPath else { return false }
        return dirtyPaths.contains(p) && !savingPaths.contains(p) && !historyEncryptionBusy
    }

    func saveSelected() {
        guard let p = selectedPath else { return }
        requestSave(path: p)
    }

    struct SaveReview: Identifiable {
        let id = UUID()
        let path: String
        let original: String
        let proposed: String
        let format: ConfigFormat
        let overwritesConflict: Bool
        let historyEnabled: Bool
    }
    private(set) var pendingSaveReview: SaveReview?
    private(set) var preparingSavePath: String?
    private var saveReviewDisk: DiskState?

    /// UI entry point: capture a concrete, redacted preview before committing.
    func requestSave(path: String, overwrite: Bool = false) {
        guard !historyEncryptionBusy else { return }
        cancelSaveReview()
        guard let proposed = edits[path], let file = trackedFile(for: path) else { return }
        guard !isReadOnly(path), !savingPaths.contains(path) else { saveErrors[path] = L("Read-only file"); return }
        if usesBackgroundProcessing(path) { requestLargeSave(path: path, proposed: proposed, overwrite: overwrite); return }
        if let error = Parsers.parse(proposed, format: file.format).error {
            saveErrors[path] = error; return
        }
        let disk = readDiskState(path)
        guard disk != .unreadable else { saveErrors[path] = L("Could not read the current file"); return }
        let expected: DiskState?
        if overwrite {
            guard let change = externalChanges[path], conflicts.contains(path) else { return }
            expected = change.isDeletion ? .missing : change.diskContent.map { .content($0) }
        } else { expected = baseFor(path) ?? .missing }
        guard disk == expected else { flagConflict(path: path, disk: disk); return }
        saveErrors.removeValue(forKey: path)
        pendingSaveReview = SaveReview(path: path, original: disk.text ?? "", proposed: proposed,
            format: file.format, overwritesConflict: overwrite, historyEnabled: keepsHistory(file))
        saveReviewDisk = disk
    }

    func cancelSaveReview() {
        pendingSaveReview = nil; saveReviewDisk = nil; preparingSavePath = nil
        reviewTask?.cancel(); reviewTask = nil; reviewToken = nil
    }

    func confirmSaveReview() {
        guard let review = pendingSaveReview, let disk = saveReviewDisk else { return }
        cancelSaveReview()
        guard edits[review.path] == review.proposed,
              keepsHistory(trackedFile(for: review.path)) == review.historyEnabled else {
            saveErrors[review.path] = L("The buffer or history setting changed. Review the save again.")
            return
        }
        if usesBackgroundProcessing(review.path) {
            commitLargeSave(review, disk: disk)
            return
        }
        // commitWrite rechecks this exact disk state, including deletions.
        attemptSave(path: review.path, mode: .force(expected: disk))
    }

    private func requestLargeSave(path: String, proposed: String, overwrite: Bool) {
        let token = UUID()
        reviewToken = token
        preparingSavePath = path
        let format = format(for: path)
        let base = baseFor(path) ?? .missing
        let change = externalChanges[path]
        let expected = overwrite ? (change?.isDeletion == true ? DiskState.missing : change?.diskContent.map { .content($0) }) : base
        let historyEnabled = keepsHistory(trackedFile(for: path))
        let worker = largeWorker
        reviewTask = Task { [weak self] in
            defer { if self?.reviewToken == token { self?.preparingSavePath = nil } }
            do {
                if let error = try await worker.validate(proposed, format: format) {
                    guard let self, self.reviewToken == token else { return }
                    self.saveErrors[path] = Parsers.localizedError(error); return
                }
                let state = try await worker.disk(path)
                guard !Task.isCancelled, let self, self.reviewToken == token, self.edits[path] == proposed else { return }
                let disk: DiskState = switch state { case .missing: .missing; case .content(let text): .content(text) }
                guard disk == expected else { self.flagConflict(path: path, disk: disk); return }
                self.saveErrors.removeValue(forKey: path)
                self.pendingSaveReview = SaveReview(path: path, original: disk.text ?? "", proposed: proposed,
                    format: format, overwritesConflict: overwrite, historyEnabled: historyEnabled)
                self.saveReviewDisk = disk
            } catch {
                guard !Task.isCancelled, let self, self.reviewToken == token else { return }
                self.saveErrors[path] = error.localizedDescription
            }
        }
    }

    private func commitLargeSave(_ review: SaveReview, disk: DiskState,
                                 origin: FileVersion.Origin = .app, draft: String? = nil) {
        guard !isReadOnly(review.path), !savingPaths.contains(review.path) else { return }
        let expected: LargeFileWorker.Disk
        switch disk {
        case .missing: expected = .missing
        case .content(let text): expected = .content(text)
        case .unreadable: saveErrors[review.path] = L("Could not read the current file"); return
        }
        let path = review.path
        largeLoads[path]?.cancel()
        loadTokens.removeValue(forKey: path)
        loadingPaths.remove(path)
        savingPaths.insert(path)
        let policy = backgroundHistory(path, minimum: draft == nil ? 2 : 3)
        let worker = largeWorker
        saveTasks[path] = Task { [weak self] in
            let result = await worker.save(path, proposed: review.proposed, format: review.format, expected: expected, history: policy, origin: origin, draft: draft)
            guard let self else { return }
            self.savingPaths.remove(path)
            switch result {
            case .saved(let loaded):
                self.discardEdit(path: path)
                self.selfWriteHashes[path] = loaded.hash
                self.installLargeResult(path, loaded)
                self.logActivity(path: path, origin: origin, changes: [])
                self.loadLargeFile(path) // detect writes that arrived while the UI was saving
            case .conflict(let state):
                self.flagConflict(path: path, disk: state == .missing ? .missing : {
                    if case .content(let text) = state { return DiskState.content(text) }; return .unreadable
                }())
            case .failed(let error): self.saveErrors[path] = Parsers.localizedError(error)
            }
            self.saveTasks.removeValue(forKey: path)
        }
    }

    /// Commit primitive for model tests. App controls call requestSave instead.
    func save(path: String) {
        attemptSave(path: path, mode: .guarded)
    }

    /// What is actually on disk right now.
    private enum DiskState: Equatable {
        case missing, unreadable, content(String)
        var text: String? {
            if case .content(let s) = self { return s }
            return nil
        }
    }

    /// `.guarded` — write only if the live disk state still equals the base
    /// the buffer diverged from. `.force(expected:)` — the user explicitly
    /// confirmed overwriting a *specific* disk state; a nil expectation
    /// overwrites unconditionally (e.g. a file that never existed).
    private enum WriteMode {
        case guarded
        case force(expected: DiskState?)
    }

    private enum CommitOutcome {
        case written
        case conflict(DiskState)
        case failed(String)
    }

    private func readDiskState(_ path: String) -> DiskState {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return .missing }
        guard !isDirectory.boolValue, let text = try? Parsers.readText(at: path) else { return .unreadable }
        return .content(text)
    }

    /// The base a write is verified against: the buffer's own base when one
    /// exists, else the last document read from disk.
    private func baseFor(_ path: String) -> DiskState? {
        editBases[path] ?? documents[path].map { .content($0.text) }
    }

    /// The single write path for save / restore / revert:
    /// verify the live disk state, back up the content actually found on
    /// disk, atomically replace it, then update in-memory state + history.
    ///
    /// This is *not* a compare-and-swap: a non-cooperative writer landing
    /// between the check and `rename` can still be lost. The window is one
    /// short synchronous stretch; the backup cannot recover a later external write.
    private func commitWrite(path: String, text: String, tf: TrackedFile,
                             origin: FileVersion.Origin, mode: WriteMode,
                             postRecord: Bool) -> CommitOutcome {
        let disk = readDiskState(path)
        let base = baseFor(path)

        switch mode {
        case .guarded:
            if case .unreadable = disk {
                return .failed(L("Could not read the current file"))
            }
            let inSync = base.map { disk == $0 } ?? (disk == .missing)
            guard inSync else { return .conflict(disk) }
        case .force(let expected):
            if case .unreadable = disk {
                return .failed(L("Could not read the current file"))
            }
            if let expected, disk != expected { return .conflict(disk) }
        }

        // Back up the content really found on disk before replacing it;
        // if the required backup fails, abort — never write blind.
        if keepsHistory(tf) {
            do {
                if case .content(let d) = disk, d != text {
                    let fmt = tf.format
                    let ch = DiffEngine.diff(
                        oldText: d, newText: text,
                        oldTree: Parsers.parse(d, format: fmt).tree,
                        newTree: Parsers.parse(text, format: fmt).tree)
                    try recordSnapshot(path: path, content: d, origin: .app, changes: ch)
                } else if disk == .missing, let b = base?.text {
                    // externally deleted — keep the pre-edit base recoverable
                    try recordSnapshot(path: path, content: b, origin: .external, changes: [])
                }
            } catch {
                return .failed(L("Backup failed — not writing: %@",
                                 error.localizedDescription))
            }
        }

        do {
            try writeAtomic(text, to: path)
        } catch {
            return .failed(L("Could not write: %@", error.localizedDescription))
        }

        selfWriteHashes[path] = SnapshotStore.sha256(text)
        edits.removeValue(forKey: path)
        editBases.removeValue(forKey: path)
        dirtyPaths.remove(path)
        conflicts.remove(path)
        externalChanges.removeValue(forKey: path)
        saveErrors.removeValue(forKey: path)
        reload(path, origin: nil)

        var changes: [SemanticChange] = []
        if let d = disk.text, d != text {
            let fmt = format(for: path)
            changes = DiffEngine.diff(
                oldText: d, newText: text,
                oldTree: Parsers.parse(d, format: fmt).tree,
                newTree: Parsers.parse(text, format: fmt).tree)
        }
        if postRecord, keepsHistory(tf) {
            do {
                try recordSnapshot(path: path, content: text, origin: origin, changes: changes)
            } catch {
                historyErrors[path] = error.localizedDescription
            }
        }
        refreshVolatileMcp(path: path)
        rebuildMcpIndex()
        // success activity is logged only after the write really happened
        logActivity(path: path, origin: origin, changes: changes)
        return .written
    }

    /// Mark a detected divergence: keep the buffer, surface a conflict with
    /// the disk content captured so resolution can be verified again later.
    private func flagConflict(path: String, disk: DiskState) {
        conflicts.insert(path)
        var changes: [SemanticChange] = []
        if let d = disk.text, let b = baseFor(path)?.text {
            let f = format(for: path)
            changes = DiffEngine.diff(oldText: b, newText: d,
                                      oldTree: Parsers.parse(b, format: f).tree,
                                      newTree: Parsers.parse(d, format: f).tree)
        }
        externalChanges[path] = ExternalChange(
            changes: changes,
            previousContent: baseFor(path)?.text,
            diskContent: disk.text,
            isDeletion: disk == .missing)
    }

    private func attemptSave(path: String, mode: WriteMode) {
        guard !historyEncryptionBusy else { return }
        guard !savingPaths.contains(path) else { return }
        guard let text = edits[path] else { return }
        guard let tf = trackedFile(for: path) else { return }
        guard !isReadOnly(path) else {
            saveErrors[path] = L("Read-only file")
            return
        }
        let parsed = Parsers.parse(text, format: tf.format)
        if let err = parsed.error {
            saveErrors[path] = err
            return
        }
        saveErrors.removeValue(forKey: path)
        let previousLimit = snapshots.historyLimit
        snapshots.historyLimit = { max(2, previousLimit()) }
        defer { snapshots.historyLimit = previousLimit }
        switch commitWrite(path: path, text: text, tf: tf,
                           origin: .app, mode: mode, postRecord: true) {
        case .written:
            break
        case .conflict(let disk):
            flagConflict(path: path, disk: disk)
        case .failed(let msg):
            saveErrors[path] = msg
        }
    }

    /// Write preserving existing POSIX permissions (configs are often 600);
    /// resolves symlinks to the real target. See `AtomicWriter` for policy.
    private func writeAtomic(_ text: String, to path: String) throws {
        try AtomicWriter.writePreservingPermissions(text, toPath: path)
    }

    // MARK: - watch events

    func handleWatchEvent(_ path: String) {
        lastEventAt = Date()

        if projectScanDirectories.contains(path) {
            refresh()
            return
        }
        if let agentID = dirOwners[path] {
            rescan(agentID: agentID)
            // files inside may have changed too — reload any open docs under it
            for docPath in documents.keys where docPath.hasPrefix(path + "/") {
                handleFileChanged(docPath)
            }
            return
        }
        handleFileChanged(path)
    }

    /// Also a test seam: suites call it directly to simulate watcher events.
    func handleFileChanged(_ path: String) {
        var st = stat()
        guard stat(path, &st) == 0 else {
            largeLoads[path]?.cancel(); loadTokens.removeValue(forKey: path); loadingPaths.remove(path)
            let previous = documents[path]?.text
            updateFileMeta(path: path) {
                $0.exists = false; $0.size = 0; $0.mtime = nil
                $0.issues = []; $0.managedBlocks = []
            }
            if dirtyPaths.contains(path) { flagConflict(path: path, disk: .missing) }
            else if let previous {
                externalChanges[path] = ExternalChange(changes: [], previousContent: previous,
                                                       diskContent: nil, isDeletion: true)
            }
            documents.removeValue(forKey: path)
            selfWriteHashes.removeValue(forKey: path)
            volatileProjectKeys.removeValue(forKey: path)
            volatileMcpEntries.removeAll { $0.sourcePath == path }
            rebuildMcpIndex()
            return
        }
        if savingPaths.contains(path) { return }
        let fileSize = Int64(st.st_size)
        let fileMtime = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)
                             + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000)
        if let existing = trackedFile(for: path),
           existing.exists && existing.size == fileSize && existing.mtime == fileMtime {
            // Avoid mutating `agents` (and bumping `workspaceRevision`) when metadata didn't change.
        } else {
            updateFileMeta(path: path) {
                $0.exists = true
                $0.size = fileSize
                $0.mtime = fileMtime
            }
        }
        if usesBackgroundProcessing(path) { loadLargeFile(path); return }
        let newText: String
        do { newText = try Parsers.readText(at: path) }
        catch {
            saveErrors[path] = L(error.localizedDescription)
            if dirtyPaths.contains(path) { flagConflict(path: path, disk: .unreadable) }
            documents.removeValue(forKey: path)
            volatileProjectKeys.removeValue(forKey: path)
            volatileMcpEntries.removeAll { $0.sourcePath == path }
            rebuildMcpIndex()
            return
        }

        let oldDoc = documents[path]
        let oldText = oldDoc?.text

        // Fast path for unchanged content (touch or folder event re-checking every
        // file in it): avoid SHA-256 + reparsing + revision bumps when identical.
        if let oldDoc, oldText == newText {
            if let pending = selfWriteHashes[path], pending == oldDoc.hash {
                selfWriteHashes.removeValue(forKey: path)
                return
            }
            let format = format(for: path)
            if oldDoc.parseError == nil, oldDoc.tree != nil || ![.json, .jsonc, .toml].contains(format) {
                let muted = mutedLintRules[path] ?? []
                if let memo = lintMemo[path], memo.hash == oldDoc.hash, memo.muted == muted,
                   memo.language == Loc.shared.lang, !memo.dependsOnDisk {
                    return
                }
                let lint = memoizedLint(path: path, text: newText, tree: oldDoc.tree, parseError: nil,
                                        hash: oldDoc.hash, format: format)
                if let current = trackedFile(for: path),
                   current.issues != lint.issues || current.managedBlocks != lint.managed {
                    updateFileMeta(path: path) { f in
                        f.issues = lint.issues
                        f.managedBlocks = lint.managed
                    }
                }
                return
            }
            reload(path, origin: nil)
            return
        }

        let newHash = SnapshotStore.sha256(newText)

        // self-write → silent refresh
        if let pending = selfWriteHashes[path], pending == newHash {
            selfWriteHashes.removeValue(forKey: path)
            let format = format(for: path)
            let tf = trackedFile(for: path)
            let heavyVolatile = (tf?.volatile ?? false) && newText.utf8.count > 300_000 && path != selectedPath
            let parsed = heavyVolatile ? (tree: Any?.none, error: String?.none) : Parsers.parse(newText, format: format)
            _ = installParsed(path, text: newText, tree: parsed.tree, parseError: parsed.error, hash: newHash, format: format)
            return
        }

        // diff vs what we had
        let format = format(for: path)
        let tf = trackedFile(for: path)

        // Throttle: for big volatile files, only compute a tree diff while the
        // user is looking at the file; otherwise record a lightweight marker.
        let heavyVolatile = (tf?.volatile ?? false) && newText.utf8.count > 300_000
            && path != selectedPath

        let newParsed = heavyVolatile ? (tree: Any?.none, error: String?.none)
                                      : Parsers.parse(newText, format: format)
        let changes: [SemanticChange]
        if let oldDoc, !heavyVolatile {
            changes = DiffEngine.diff(oldText: oldDoc.text, newText: newText,
                                      oldTree: oldDoc.tree, newTree: newParsed.tree)
        } else {
            changes = []
        }

        if keepsHistory(tf) {
            do {
                try recordSnapshot(path: path, content: newText, origin: .external, changes: changes)
            } catch {
                historyErrors[path] = error.localizedDescription
            }
        }

        logActivity(path: path, origin: .external, changes: changes)

        externalChanges[path] = ExternalChange(changes: changes,
                                               previousContent: oldText,
                                               diskContent: newText)

        // Reuse the already-read text and parsed tree instead of reading & parsing again via `reload`.
        _ = installParsed(path, text: newText, tree: newParsed.tree, parseError: newParsed.error,
                          hash: newHash, format: format)
        refreshVolatileMcp(path: path)
        rebuildMcpIndex()

        if !(tf?.volatile ?? false), !changes.isEmpty {
            let agentName = agents.first { $0.id == fileOwners[path] }?.name ?? "Agente"
            notifier?.postChange(path: path, agentName: agentName,
                                 summary: DiffEngine.summary(changes))
        }

        // dirty buffer → conflict (don't clobber user's typing)
        if dirtyPaths.contains(path) {
            conflicts.insert(path)
        } else {
            edits.removeValue(forKey: path)
            editBases.removeValue(forKey: path)
        }
    }

    private func reload(_ path: String, origin: FileVersion.Origin?) {
        _ = origin
        documents.removeValue(forKey: path)
        _ = load(path)
        // refresh exists/size/mtime
        if let attrs = try? FileManager.default.attributesOfItem(atPath: path) {
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let mtime = attrs[.modificationDate] as? Date
            updateFileMeta(path: path) { f in
                f.exists = true; f.size = size; f.mtime = mtime
            }
        }
    }

    // MARK: - external change actions

    func acknowledgeExternal(path: String) {
        externalChanges.removeValue(forKey: path)
    }

    /// "Keep mine": overwrite — but only the disk state the conflict was
    /// flagged on. If disk moved again, this re-flags instead of clobbering
    /// the newer change.
    func resolveConflictKeepMine(path: String) {
        let e = externalChanges[path]
        let expected: DiskState? = e?.isDeletion == true
            ? .missing
            : e?.diskContent.map { .content($0) }
        attemptSave(path: path, mode: .force(expected: expected))
    }

    /// Accept one fresh read. A read failure keeps the draft and conflict;
    /// accepting a deletion clears the stale document and MCP entries.
    func resolveConflictUseDisk(path: String) {
        guard !savingPaths.contains(path) else { return }
        if usesBackgroundProcessing(path) { takeLargeDiskVersion(path); return }
        let disk = readDiskState(path)
        switch disk {
        case .unreadable:
            saveErrors[path] = L("Could not read the current file")
            return
        case .content(let text):
            installDocument(path, text: text)
            let attrs = try? FileManager.default.attributesOfItem(atPath: path)
            updateFileMeta(path: path) {
                $0.exists = true
                $0.size = Int64(text.utf8.count)
                $0.mtime = attrs?[.modificationDate] as? Date
            }
        case .missing:
            documents.removeValue(forKey: path)
            updateFileMeta(path: path) {
                $0.exists = false; $0.size = 0; $0.mtime = nil
                $0.issues = []; $0.managedBlocks = []
            }
        }
        discardEdit(path: path)
        saveErrors.removeValue(forKey: path)
        selfWriteHashes.removeValue(forKey: path)
        refreshVolatileMcp(path: path)
        rebuildMcpIndex()
    }

    private func takeLargeDiskVersion(_ path: String) {
        let originalBuffer = edits[path]
        let worker = largeWorker
        let format = format(for: path)
        loadingPaths.insert(path)
        largeLoads[path]?.cancel()
        let token = UUID(); loadTokens[path] = token
        largeLoads[path] = Task { [weak self] in
            do {
                let disk = try await worker.disk(path)
                let parsedError: String?
                if case .content(let text) = disk { parsedError = try await worker.validate(text, format: format) }
                else { parsedError = nil }
                let contentHash: String?
                if case .content(let text) = disk { contentHash = await worker.hash(text) } else { contentHash = nil }
                guard !Task.isCancelled, let self, self.loadTokens[path] == token else { return }
                guard self.edits[path] == originalBuffer else {
                    self.saveErrors[path] = L("The buffer changed while reading disk. Try again.")
                    self.loadingPaths.remove(path); return
                }
                self.discardEdit(path: path)
                switch disk {
                case .content(let text):
                    self.installLargeResult(path, .init(text: text, hash: contentHash!, parseError: parsedError, historyError: nil))
                case .missing:
                    self.documents.removeValue(forKey: path)
                    self.updateFileMeta(path: path) { $0.exists = false; $0.size = 0; $0.mtime = nil }
                    self.volatileProjectKeys.removeValue(forKey: path)
                    self.volatileMcpEntries.removeAll { $0.sourcePath == path }
                    self.rebuildMcpIndex()
                }
            } catch {
                if !Task.isCancelled { self?.saveErrors[path] = error.localizedDescription }
            }
            guard let self, self.loadTokens[path] == token else { return }
            self.loadingPaths.remove(path); self.largeLoads.removeValue(forKey: path)
        }
    }

    func revertExternal(path: String) {
        guard let change = externalChanges[path],
              let prev = change.previousContent else { return }
        let expected: DiskState? = change.isDeletion
            ? .missing
            : change.diskContent.map { .content($0) }
        applyContent(path: path, text: prev, origin: .revert,
                     mode: .force(expected: expected))
    }

    // MARK: - restore confirmation flow

    private(set) var restoreOriginalText = ""
    private(set) var restoreProposedText: String?
    private(set) var preparingRestore = false
    private var restoreDisk: DiskState?
    private var restoreBuffer: String?
    private var restoreHistoryEnabled = false
    @ObservationIgnored private var restoreTask: Task<Void, Never>?

    func requestRestore(path: String, version: FileVersion) {
        prepareRestore(RestoreRequest(kind: .version, path: path, version: version))
    }

    func requestRestorePrevious(_ path: String) {
        guard !historyEncryptionBusy else { return }
        let version = history(for: path).first { $0.hash != documents[path]?.hash }
        prepareRestore(RestoreRequest(kind: .previous, path: path, version: version))
    }

    func requestRevertExternal(_ path: String) {
        prepareRestore(RestoreRequest(kind: .revertExternal, path: path, version: nil))
    }

    private func prepareRestore(_ request: RestoreRequest) {
        guard !historyEncryptionBusy else { return }
        cancelRestore()
        guard !savingPaths.contains(request.path) else { return }
        pendingRestore = request
        restoreBuffer = edits[request.path]
        restoreHistoryEnabled = keepsHistory(trackedFile(for: request.path))
        let previous = externalChanges[request.path]?.previousContent
        if usesBackgroundProcessing(request.path) {
            preparingRestore = true
            let worker = largeWorker
            let policy = backgroundHistory(request.path)
            restoreTask = Task { [weak self] in
                do {
                    let disk = try await worker.disk(request.path)
                    let target: String?
                    if request.kind == .revertExternal { target = previous }
                    else if let version = request.version { target = await worker.versionContent(path: request.path, version: version, history: policy) }
                    else { target = nil }
                    guard !Task.isCancelled, let self, self.pendingRestore?.id == request.id else { return }
                    self.restoreDisk = disk == .missing ? .missing : {
                        if case .content(let text) = disk { return DiskState.content(text) }; return .unreadable
                    }()
                    self.restoreOriginalText = self.restoreDisk?.text ?? ""
                    self.restoreProposedText = target
                } catch { if !Task.isCancelled { self?.saveErrors[request.path] = error.localizedDescription } }
                if self?.pendingRestore?.id == request.id { self?.preparingRestore = false }
            }
        } else {
            restoreDisk = readDiskState(request.path)
            restoreOriginalText = restoreDisk?.text ?? ""
            restoreProposedText = request.kind == .revertExternal ? previous
                : request.version.flatMap { snapshots.content(for: request.path, version: $0) }
        }
    }

    func cancelRestore() {
        pendingRestore = nil; restoreTask?.cancel(); restoreTask = nil
        restoreDisk = nil; restoreProposedText = nil; restoreOriginalText = ""; preparingRestore = false
    }

    /// The preview pins target content, disk and draft; watcher reloads cannot
    /// silently broaden what the user approved while the sheet was open.
    func confirmRestore() {
        guard !historyEncryptionBusy else { return }
        guard let request = pendingRestore, !preparingRestore else { return }
        let target = restoreProposedText
        let expected = restoreDisk
        let originalBuffer = restoreBuffer
        let historyEnabled = restoreHistoryEnabled
        cancelRestore()
        guard !isReadOnly(request.path) else { saveErrors[request.path] = L("Read-only file"); return }
        guard let target, let expected, expected != .unreadable else {
            saveErrors[request.path] = L("Version content unavailable"); return
        }
        guard edits[request.path] == originalBuffer,
              keepsHistory(trackedFile(for: request.path)) == historyEnabled else {
            saveErrors[request.path] = L("The buffer or history setting changed. Review the save again."); return
        }
        applyContent(path: request.path, text: target, origin: .revert, mode: .force(expected: expected))
    }

    /// What the confirm dialog should explain for this request.
    func restoreExplanation(for req: RestoreRequest) -> String {
        let historyEnabled = keepsHistory(trackedFile(for: req.path))
        if dirtyPaths.contains(req.path) {
            return historyEnabled
                ? L("You have unsaved edits — they will be archived as a history snapshot, not lost.")
                : L("Restore is blocked: this file has unsaved edits and history is disabled. Save or discard the edits first.")
        }
        if !historyEnabled {
            return L("History is disabled for this file. Restoring replaces the current disk content without a history backup.")
        }
        if req.kind == .revertExternal {
            return L("The current disk content will be replaced by the previous version.")
        }
        return L("Current content will be kept as another history snapshot.")
    }

    func clearSaveError(path: String) { saveErrors.removeValue(forKey: path) }

    /// Read-only check usable by UI entry points (menus, inspector).
    func isReadOnly(_ path: String) -> Bool {
        (fileSource[path]?.readOnly ?? trackedFile(for: path)?.readOnly ?? false)
            || (trackedFile(for: path)?.size ?? 0) > Int64(Parsers.maximumBackgroundBytes)
    }

    func restoreVersion(path: String, version: FileVersion, overwrite: Bool = false) {
        guard trackedFile(for: path) != nil, !isReadOnly(path) else {
            saveErrors[path] = L("Read-only file")
            return
        }
        guard let content = snapshots.content(for: path, version: version) else {
            saveErrors[path] = L("Version content unavailable")
            return
        }
        if dirtyPaths.contains(path) && !overwrite {
            // never silently drop unsaved work
            saveErrors[path] = L("Unsaved changes — save or discard before restoring")
            return
        }
        applyContent(path: path, text: content, origin: .revert, mode: .guarded)
    }

    private func applyContent(path: String, text: String,
                              origin: FileVersion.Origin, mode: WriteMode) {
        guard !historyEncryptionBusy else { return }
        guard !savingPaths.contains(path) else { return }
        guard let tf = trackedFile(for: path) else { return }
        guard !isReadOnly(path) else {
            saveErrors[path] = L("Read-only file")
            return
        }
        if usesBackgroundProcessing(path) || text.utf8.count > Parsers.maximumFileBytes {
            let draft = dirtyPaths.contains(path) ? edits[path] : nil
            guard draft == nil || keepsHistory(tf) else {
                saveErrors[path] = L("Restore is blocked: this file has unsaved edits and history is disabled. Save or discard the edits first.")
                return
            }
            let expected: DiskState
            switch mode {
            case .guarded: expected = baseFor(path) ?? .missing
            case .force(let state): expected = state ?? baseFor(path) ?? .missing
            }
            let review = SaveReview(path: path, original: expected.text ?? "", proposed: text,
                format: tf.format, overwritesConflict: false, historyEnabled: keepsHistory(tf))
            commitLargeSave(review, disk: expected, origin: origin, draft: draft)
            return
        }
        if let error = Parsers.parse(text, format: tf.format).error {
            saveErrors[path] = error
            return
        }
        let dirty = dirtyPaths.contains(path)
        guard !dirty || keepsHistory(tf) else {
            saveErrors[path] = L("Restore is blocked: this file has unsaved edits and history is disabled. Save or discard the edits first.")
            return
        }
        let previousLimit = snapshots.historyLimit
        snapshots.historyLimit = { max(dirty ? 3 : 2, previousLimit()) }
        defer { snapshots.historyLimit = previousLimit }
        // restoring over a dirty buffer is only reachable via an explicit
        // overwrite — preserve the buffer in history before dropping it
        if dirty, let buf = edits[path] {
            do {
                try recordSnapshot(path: path, content: buf, origin: .app, changes: [])
            } catch {
                historyErrors[path] = error.localizedDescription
                saveErrors[path] = L("Backup failed — not writing: %@", error.localizedDescription)
                return
            }
        }
        switch commitWrite(path: path, text: text, tf: tf,
                           origin: origin, mode: mode, postRecord: true) {
        case .written:
            break
        case .conflict(let disk):
            flagConflict(path: path, disk: disk)
        case .failed(let msg):
            saveErrors[path] = msg
        }
    }

    func history(for path: String) -> [FileVersion] {
        if historyEncryptionBusy { return histories[path] ?? [] }
        if histories[path] == nil { histories[path] = safeLoadHistory(path) }
        return histories[path] ?? []
    }

    /// Re-read persisted history for a path (after external repairs/tests).
    func refreshHistory(path: String) {
        guard !historyEncryptionBusy else { return }
        histories.removeValue(forKey: path)
        histories[path] = safeLoadHistory(path)
    }

    func versionContent(path: String, version: FileVersion) -> String? {
        guard !historyEncryptionBusy else { return nil }
        return snapshots.content(for: path, version: version)
    }

    // MARK: - file actions (context menus, notifications)

    /// Navigate to a file: selects its agent + file in the UI.
    func openFile(_ path: String) {
        if let agentID = fileOwners[path] ?? agentID(forPath: path) {
            selectedAgentID = agentID
            selectedPath = path
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    private func agentID(forPath path: String) -> String? {
        for agent in agents where agent.files.contains(where: { $0.path == path }) {
            return agent.id
        }
        return nil
    }

    func revealInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func openInDefaultApp(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    /// Restore the most recent snapshot that differs from the current content.
    func restorePrevious(_ path: String, overwrite: Bool = false) {
        let currentHash = documents[path]?.hash
        guard let target = history(for: path).first(where: { $0.hash != currentHash }) else { return }
        restoreVersion(path: path, version: target, overwrite: overwrite)
    }

    func requestFind() { findRequest += 1 }

    func setWatchDebounce(_ interval: TimeInterval) { watcher.setDebounce(interval) }
}

/// Hands a value to a detached task when the caller knows it is only read
/// there (e.g. a `SnapshotStore` copy for the permission audit).
struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
