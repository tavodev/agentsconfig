import Testing
import Foundation

/// Opt-in benchmark of the scan, rescans and per-render analyses over a large
/// fictitious home (issues #34–#36). Skipped unless the runner sets
/// `AGENTSCONFIG_BENCH=1`; `docs/VERIFICATION.md` has the command. Prints
/// `BENCH <name>: <ms>` lines; it asserts nothing about timings.
extension AgentsConfigTestSuite {
@Suite("Scan benchmark", .serialized, .enabled(if: ProcessInfo.processInfo.environment["AGENTSCONFIG_BENCH"] == "1"))
@MainActor
struct ScanBenchmarkTests {

    private func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }

    private func report(_ name: String, _ samples: [Duration]) {
        let sorted = samples.map(milliseconds).sorted()
        print(String(format: "BENCH %@: %.2f ms (median of %d)", name, sorted[sorted.count / 2], sorted.count))
    }

    private func measure(_ name: String, runs: Int, _ body: () -> Void) {
        let clock = ContinuousClock()
        report(name, (0..<runs).map { _ in clock.measure(body) })
    }

    /// Fictitious data only: skills, MCP servers, a large `~/.claude.json`
    /// and projects with many folders and nested instruction files.
    private func makeFixture(_ env: TestEnvironment) throws -> [URL] {
        try env.installClaude(settingsJSON: #"{"permissions":{"allow":["Bash(git *)"]},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"~/.claude/hooks/lint.sh"}]}]}}"#)
        try env.installCodex()
        try env.installGemini()
        try env.installOpenCode()
        var servers: [String] = []
        var toml = "model = \"gpt-fake\"\n"
        for index in 0..<40 {
            servers.append("\"srv\(index)\":{\"command\":\"npx\",\"args\":[\"-y\",\"@fake/srv\(index)@1.0.\(index)\"]}")
            toml += "\n[mcp_servers.srv\(index)]\ncommand = \"npx\"\nargs = [\"-y\", \"@fake/srv\(index)@1.0.\(index % 3 == 0 ? 9 : index)\"]\n"
        }
        try env.write(".codex/config.toml", toml)
        var projects: [String] = []
        for index in 0..<600 {
            projects.append("\"/fake/work/repo-\(index)\":{\"allowedTools\":[],\"history\":[\"" + String(repeating: "x", count: 300) + "\"],\"mcpServers\":{}}")
        }
        try env.write(".claude.json", "{\"mcpServers\":{" + servers.joined(separator: ",") + "},\"projects\":{" + projects.joined(separator: ",") + "}}")
        try env.write(".claude/CLAUDE.md", "# Global\n\nUse the shared rules.\n")
        try env.write(".codex/AGENTS.md", "# Global\n\nUse the codex rules.\n")
        for index in 0..<150 {
            let body = "---\nname: skill-\(index)\ndescription: Fictitious skill \(index)\n---\n\n" + String(repeating: "Step.\n", count: 40)
            try env.write(".claude/skills/skill-\(index)/SKILL.md", body)
            try env.write(".codex/skills/skill-\(index)/SKILL.md", index % 10 == 0 ? body + "Changed.\n" : body)
            if index < 100 { try env.write(".agents/skills/shared-\(index)/SKILL.md", body) }
        }
        var roots: [URL] = []
        for project in 0..<3 {
            let root = try env.makeProjectRoot("bench-\(project)")
            try env.write(root: root, ".claude/settings.json", #"{"permissions":{"allow":["Read"]}}"#)
            try env.write(root: root, ".mcp.json", "{\"mcpServers\":{\"srv1\":{\"command\":\"npx\",\"args\":[\"other\"]}}}")
            try env.write(root: root, "AGENTS.md", "# Project \(project)\n")
            for folder in 0..<300 {
                let path = "packages/group-\(folder % 15)/module-\(folder)/src"
                try env.write(root: root, path + "/main.swift", "print(\(folder))\n")
                if folder % 10 == 0 { try env.write(root: root, "packages/group-\(folder % 15)/module-\(folder)/AGENTS.md", "# Module \(folder)\n") }
            }
            roots.append(root)
        }
        return roots
    }

    /// First launch with an empty history: the background scan plus the
    /// main-actor `apply` that publishes it (baselines included).
    @Test func firstLaunchMainActorCost() async throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        let roots = try makeFixture(env)
        defer { roots.forEach { try? FileManager.default.removeItem(at: $0) } }
        AppSettings.defaults.set(roots.map(\.path), forKey: "projectRoots")
        let clock = ContinuousClock()
        let start = clock.now
        let store = ConfigStore(notifier: nil, backgroundScan: true)
        await store.waitForRefresh()
        report("first launch, background: until published", [clock.now - start])
        report("first launch, background: main-actor apply", [store.lastPhaseDurations["apply"] ?? .zero])
        print("BENCH first launch documents: \(store.documents.count), with history: \(store.documents.keys.filter { !store.history(for: $0).isEmpty }.count)")
    }

    @Test func scanAndRenderCosts() async throws {
        let env = try TestEnvironment()
        defer { env.teardown() }
        let roots = try makeFixture(env)
        defer { roots.forEach { try? FileManager.default.removeItem(at: $0) } }
        let clock = ContinuousClock()

        var store: ConfigStore!
        report("first refresh (store + 3 projects, records baselines)", [clock.measure {
            store = env.makeStore()
            for root in roots { store.addProject(path: root.path) }
        }])
        print("BENCH tracked files: \(Set(store.agents.flatMap(\.files).map(\.path)).count), documents: \(store.documents.count)")

        measure("full refresh, synchronous", runs: 5) { store.refresh() }
        var background: [Duration] = []
        for _ in 0..<5 {
            let start = clock.now
            store.scheduleRefresh()
            await store.waitForRefresh()
            background.append(clock.now - start)
        }
        report("full refresh, background scan + apply", background)

        measure("agent rescan (watched skills folder event)", runs: 10) {
            store.handleWatchEvent(env.path(".claude/skills"))
        }
        measure("re-check of 150 unchanged skill files", runs: 10) {
            for index in 0..<150 { store.handleFileChanged(env.path(".claude/skills/skill-\(index)/SKILL.md")) }
        }
        let churn = (0..<50).map { TreeWatcher.Event(path: env.path(".codex/.tmp-\($0)"), isDirectory: false, structural: true, mustRescan: false) }
        measure("50 temp-file events in ~/.codex", runs: 5) { store.handleTreeEvents(churn) }

        measure("sidebar render: divergences (global + 1 project)", runs: 30) {
            _ = store.divergences(projectRoot: "").count + store.divergences(projectRoot: roots[0].path).count
        }

        store.mcpProjectFilter = roots[0].path
        let agents = store.agents.filter { $0.projectRoot == nil }
        measure("MCP matrix render (rows × agent cells)", runs: 30) {
            let summary = store.mcpMatrixSummary
            for name in Set(summary.contextual.map(\.name)) {
                _ = summary.contextualByName[name]?.count
                _ = summary.diverging.contains(name)
                for agent in agents { _ = summary.states[name]?[ConfigStore.mcpMatrixFamily(agent.id)] }
            }
        }

        // Menu-click & heavy-config paths (StructuredView, KnowledgeHub, SecurityHooks, FleetHealth, TOML)
        let claudeState = env.path(".claude.json")
        let claudeSettings = env.path(".claude/settings.json")
        let codexConfig = env.path(".codex/config.toml")
        measure("click .claude.json: parsedTree + settingsCatalog + 100 keyDocs", runs: 30) {
            _ = store.parsedTree(for: claudeState, format: .json)
            _ = DocsCatalog.settingsCatalog(filePath: claudeSettings)
            let lookup = DocsCatalog.keyLookup(for: claudeSettings)
            for i in 0..<100 { _ = lookup.doc(for: [i % 2 == 0 ? "model" : "unknown_\(i)"]) }
        }
        let tomlText = store.text(for: codexConfig)
        measure("TOML inspect (cached)", runs: 30) {
            _ = try? TOMLScalarEditor.inspect(tomlText)
        }
        let ctx = AnalysisContext(agentID: "claude-code", projectRoot: roots[0].path, workingDirectory: roots[0].path)
        measure("click Instructions & Skills (cached config + knowledge)", runs: 30) {
            let a = store.configurationAnalysis(ctx)
            _ = store.knowledgeAnalysis(ctx, configuration: a)
        }
        measure("click Security & Hooks (cached hookMap)", runs: 30) {
            _ = store.hookMap(projectRoot: roots[0].path)
        }
        measure("Command Center / sidebar fleetHealth (cached)", runs: 30) {
            _ = store.fleetHealth(projectRoot: roots[0].path)
        }
        measure("FleetHealthBuilder.build (uncached)", runs: 5) {
            _ = FleetHealthBuilder.build(store: store, projectRoot: roots[0].path, tokenThreshold: 8_000)
        }
        measure("Secrets.maskText across 150 skills", runs: 5) {
            for index in 0..<150 {
                let p = env.path(".claude/skills/skill-\(index)/SKILL.md")
                _ = Secrets.maskText(store.text(for: p), format: .markdown, masking: true)
            }
        }
    }
}
}
