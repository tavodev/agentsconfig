# AgentsConfig

Native macOS 15+ (Swift 6 / SwiftUI) app for inspecting, editing, and auditing
global, project, and Orca configurations for Claude Code, Codex, Gemini CLI,
Antigravity, and OpenCode, with read-only inventory for Cursor, GitHub Copilot
CLI, Windsurf / Devin Desktop, and Claude Desktop.

This is the single agent instruction file for this repository. **Do not append
changelogs or per-module essays here:** document subsystem contracts in `docs/`
and link them; keep this file under 150 lines (~10 KB) so it never truncates in
Codex (32 KiB `project_doc_max_bytes`) or stricter agent harnesses.

## Build, tests, and scripts

```bash
# 1. Regenerate AgentsConfig.xcodeproj after adding/removing files in Sources/ or Tests/
xcodegen generate

# 2. Build Debug app
xcodebuild -project AgentsConfig.xcodeproj -scheme AgentsConfig \
  -configuration Debug -destination 'platform=macOS' \
  -onlyUsePackageVersionsFromResolvedFile build

# 3. Full hostless unit suite (never launches app, never scans real ~ or requests notifications)
xcodebuild -project AgentsConfig.xcodeproj -scheme AgentsConfig \
  -configuration Debug -destination 'platform=macOS' \
  -onlyUsePackageVersionsFromResolvedFile test

# 4. Single Swift Testing suite (MUST include AgentsConfigTestSuite/ or 0 tests run silently)
xcodebuild -project AgentsConfig.xcodeproj -scheme AgentsConfig \
  -configuration Debug -destination 'platform=macOS' \
  -onlyUsePackageVersionsFromResolvedFile \
  -only-testing:'AgentsConfigTests/AgentsConfigTestSuite/<SuiteStruct>' test
```

- **Scan benchmark** (opt-in): prepend `TEST_RUNNER_AGENTSCONFIG_BENCH=1` and
  build with `SWIFT_OPTIMIZATION_LEVEL=-O` (`docs/VERIFICATION.md`).
- **Isolated demo / UI run**: `scripts/run-demo.py --app /path/AgentsConfigUITestHost.app --wait`
  (sets `AGENTSCONFIG_HOME` + `AGENTSCONFIG_DEFAULTS_SUITE` and disables `Notifier`).
  `AGENTSCONFIG_HOME=/tmp/demo-home ...` alone only redirects paths.
- **UI tests (`AgentsConfigUI`)**: compile with `build-for-testing`; run only in
  an unlocked graphical session against `AgentsConfigUITestHost`
  (`com.tavodev.agentsconfig.ui-fixture`). **Never claim UI tests passed from
  compilation alone.**
- **Verification & generator scripts**:
  - `python3 scripts/check-agents-md.py` — enforces `AGENTS.md` size budget (`<= 150` lines / 12 KiB), `CLAUDE.md` shim, and doc links.
  - `scripts/verify-history-processes.py` — 4-process concurrent storage probe.
  - `python3 scripts/audit-publication.py` / `python3 scripts/test-audit-publication.py` — leak and secret audit.
  - `python3 scripts/test-export-legacy-history.py` — legacy history export tests.
  - `python3 scripts/generate-docs-reference.py` — regenerates `DocsCatalogReference.swift` after editing `scripts/docs-reference/*.json`.
  - `python3 scripts/refresh-docs-reference.py` — refreshes specs from upstream docs while preserving Spanish translations.

## Boundaries (Always / Ask First / Never)

### Always
- **Paths & test isolation**: resolve `~` and Application Support via `AppPaths`; read preferences via `AppSettings.defaults`; isolate every unit test with `TestEnvironment` inside `extension AgentsConfigTestSuite` (`.serialized` — serializing sibling suites separately does not prevent overlap across `await`).
- **Reviewed UI saves & restores**: route UI saves through `ConfigStore.requestSave` + review/confirmation (Retry/Keep mine) and restores through `pendingRestore` + confirmation in `ContentView`. Before discarding a dirty buffer on restore, archive it to history (abort if archiving fails; block dirty restore when history is disabled or excluded). Confirm dirty buffers on quit via `AppDelegate.applicationShouldTerminate`.
- **Safe writes**: write via `AtomicWriter` (preserves POSIX permissions, follows valid symlinks, rejects dangling/cyclic links, creates new files as `0600`). Edit existing TOML scalars with `TOMLScalarEditor` (and Codex MCP add/copy via native TOML tree with reviewed diff).
- **Redaction & empty states**: emit all diffs redacted (`Secrets`), reset reveal state when switching files, and distinguish missing vs empty files in views.
- **Code, localization & commits**: use English for code, docs, and PRs; keep both English and Spanish UI strings in `Sources/Services/Loc.swift`; format commits as `<gitmoji> <English summary>`; keep `Package.resolved` pinned; commit regenerated `AgentsConfig.xcodeproj` together with added/removed files.

### Ask first
- Adding any outbound network request (the only permitted network traffic is Sparkle in Release builds, toggleable in Settings; any new request requires updating the privacy section in `README.md` and `SECURITY.md`).
- Bumping `exactVersion`-pinned dependencies (`Sparkle`, `Yams`).
- Releases, tags, repository visibility changes, or closing `release` issues.

### Never
- Share bundle IDs between Debug (`com.tavodev.agentsconfig.debug`) and Release (`com.tavodev.agentsconfig`) — they must never share TCC permissions or `UserDefaults`.
- Call `ConfigStore.save(path:)` from UI controls (model-test primitive only).
- Serialize a TOML document back through JSON (`JSONSerialization`).
- Execute fixture MCP servers, commands, or hooks; use real user configs as fixtures; leak credentials, personal paths, or the EdDSA private key (stays in the release owner's keychain only).
- Treat read-only inventory agents, local projects, or Orca homes as valid MCP copy/add destinations.
- Overwrite a corrupt history index (`historyErrors[path]`).

## Architecture map & on-demand docs

- `Sources/Models/` — domain models & pure projections (`Models`, `WorkspaceAnalysis`, `KnowledgeAnalysis`, `FleetHealth`, `ContextBudget`, `Divergence`, `HookMap`, `SkillOrigin`, `SidebarGrouping`).
- `Sources/Services/` — catalog/scan/watchers (`AgentRegistry`, `AgentCatalog`, `SubmoduleDiscovery`, `DiscoveryTree`, `ConfigStore`, `FileWatcher`, `TreeWatcher`), parsing/IO (`Parsers`, `TOMLScalarEditor`, `AtomicWriter`, `LargeFileWorker`), analysis/lint/MCP/docs (`ConfigurationResolver`, `SettingMerger`, `KnowledgeInspector`, `LayerNotes`, `Linter`, `McpAdapter`, `McpComparison`, `McpStaticCheck`, `DocsCatalog`), history (`SnapshotStore`, `HistoryEncryption`, `HistoryKeychain`), Orca (`OrcaIntegration`, `OrcaMirror`, `OrcaMcp`, `OrcaDetection`, `OrcaLayerNotes`), support (`Secrets`, `DiffEngine`, `SetupBundle`, `DiagnosticReportBuilder`, `AppSettings`, `AppUpdates`, `Notifier`, `Loc`).
- `Sources/Views/` — Control Plane UI (`ContentView`, `CommandCenterView`, `CommandPaletteView`, `ControlPlaneTheme`, `EditorView`, `StructuredView`, `McpView`, `KnowledgeHubView`, `SecurityHooksView`, `WorkspaceAnalysisView`, `HistoryView`, `SettingsView`, `InspectorView`, `WorkspaceStyle`).

**Read the relevant doc before modifying its subsystem:**
- `docs/ARCHITECTURE.md` — deep subsystem details (parallel scan, watchers, `SkillOrigin`, `Linter`, `DocsCatalog`, Control Plane UI, Sparkle).
- `docs/ORCA.md` — full Orca account/mirror/MCP/detection/hook/layer-note contract.
- `docs/PRECEDENCE.md` — per-agent precedence rules (update alongside `ConfigurationResolver`, `SettingMerger`, and `KnowledgeInspector`).
- `docs/MCP-SCHEMAS.md` — MCP adapter schemas and valid destinations.
- `docs/TOML-EDITING.md` — `TOMLScalarEditor` and `TOMLScalarEditingView` limits.
- `docs/HISTORY-ENCRYPTION.md` / `docs/HISTORY-RECOVERY.md` — AES-256-GCM encryption, locks, Keychain, and `scripts/export-legacy-history.py`.
- `docs/RELEASING.md` / `docs/VERIFICATION.md` / `CONTRIBUTING.md` — Sparkle appcast (`scripts/make-appcast.py`), dated verification records, and contribution checks.

## Non-obvious gotchas

- **`AgentsConfigTests` excludes `AgentsConfigApp.swift`** (`@main` and the sole `import Sparkle`): unit tests do not link Sparkle or start the app. Keep testable views (like `AppSettingsView` in `SettingsView.swift`) out of `AgentsConfigApp.swift`.
- **Concurrency & hot paths**: `ConfigStore.refresh()` = `apply(scan(input))` is synchronous for tests; UI/launch/events use `scheduleRefresh()` (`waitForRefresh()` in tests). `Linter` and `L(...)` run off-MainActor during parallel scans (use `Loc.backgroundLanguage` and precompiled regexes). `AgentRegistry.definitions` does Orca disk I/O on every access — **never call it inside loops or per row**.
- **Watchers & size limits**: `FileWatcher` (vnode) watches files/missing source dirs under a strict fd budget (exhausting fds aborts `NSApplication.init`); `TreeWatcher` (FSEvents) handles trees. File caps: `<= 2 MB` structured, `2–16 MB` paginated (`LargeFileWorker`), `> 16 MB` rejected.
- **Flags & persisted state**: `volatile: true` = live-watched without history/badges; `excludeFromHistory: true` = never snapshotted (secrets); `selfWriteHashes` distinguishes self-writes from external edits; `sidebarHiddenAgents` is currently the only persisted sidebar key in `ContentView.swift`.
- **Errors & updater guard**: surface save/history errors via `saveErrors[path]` and `historyErrors[path]`. `UpdaterPolicy.shouldStart` blocks Sparkle whenever `AGENTSCONFIG_HOME`, `AGENTSCONFIG_DEFAULTS_SUITE`, XCTest env vars, or a non-Release bundle ID is active.

## GitHub Issues (`tavodev/agentsconfig`)

Source of truth for pending work, decisions, and limitations. In maintainer
sessions use `gh` with account `tavodev` (`gh auth status` / `gh auth switch -u tavodev`); external contributors use their own account.

- **Start**: run `gh issue list -R tavodev/agentsconfig` and read the target issue.
- **Open new issues** (without asking) for out-of-scope bugs, limitations, or debt; search duplicates first (`--search "<terms>" --state all`). Labels: `bug`, `enhancement`, `known-limitation`, `release`, `chore`.
- **Content**: in Spanish; relative repo paths, synthetic data only (never real configs, secrets, or local paths outside the repo), and a closing checklist.
- **Close**: via `Closes #N` in the commit or `gh issue close N -c "<commit + real evidence>"`. Never close without evidence; only the owner closes `release` issues. When a documented limitation in `docs/` no longer applies, close its issue and update the doc in the same commit.
