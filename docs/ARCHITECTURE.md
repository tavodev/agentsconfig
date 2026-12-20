# Architecture

Deep architectural reference for AgentsConfig subsystems that do not have a
dedicated contract in `docs/`. For focused subsystem contracts see
[ORCA.md](ORCA.md), [PRECEDENCE.md](PRECEDENCE.md),
[MCP-SCHEMAS.md](MCP-SCHEMAS.md), [TOML-EDITING.md](TOML-EDITING.md),
[HISTORY-ENCRYPTION.md](HISTORY-ENCRYPTION.md),
[HISTORY-RECOVERY.md](HISTORY-RECOVERY.md), [RELEASING.md](RELEASING.md), and
[VERIFICATION.md](VERIFICATION.md).

## Catalog, projects, and submodules

- `Sources/Services/AgentRegistry.swift` and `AgentCatalog.swift` — declarative
  source catalog and detection. `AgentCatalog` extends the base catalog, splits
  Gemini CLI from Antigravity, adds read-only inventory adapters (Cursor, GitHub
  Copilot CLI, Windsurf / Devin Desktop, Claude Desktop) and managed sources,
  and applies custom root folders from Settings.
- `AgentDefinition.localSources` declares project-relative files
  (`.claude/settings.json`, `.mcp.json`, `AGENTS.md`, etc.);
  `detectLocal(projectRoot:)` resolves them into synthetic agents
  (`id: "<agentID>::<projectRoot>"`) via `resolveFiles`.
- `Sources/Services/SubmoduleDiscovery.swift` — discovers git submodules from
  `.gitmodules` (`submodulePaths`/`directSubmodulePaths`, bounded to 4 levels /
  200 entries like `skillTree`) without invoking `git`, validating syntax,
  canonical containment, aliases, and cycles. Each submodule with config gets
  its own synthetic agent distinguished by `Agent.submodulePath`.
- `Sources/Services/OrcaIntegration.swift` (+ `OrcaMirror.swift`,
  `OrcaMcp.swift`, `OrcaDetection.swift`, `OrcaLayerNotes.swift`) — models
  per-account Orca homes (`claude-profiles`, `codex-accounts`,
  `codex-runtime-home`). See [ORCA.md](ORCA.md) for the full contract.

## Store, parallel scan, and watchers

- `Sources/Services/ConfigStore.swift` — `@Observable` store managing documents,
  edit buffers, external change tracking (`selfWriteHashes`), histories, MCP
  index, atomic conflict-checked saves, and registered local projects
  (`projectRoots` stored verbatim as `[String]` in `UserDefaults`). Local
  project MCP entries appear read-only in the cross-agent comparator (never
  valid MCP copy/add destinations). `skillExpansion` keeps session-only expand
  state; `setSkillExpanded` reassigns the struct so `@Observable` publishes.
- **Scan pipeline**: `refresh()` = `apply(scan(input))`. `scan` is
  `nonisolated` (detection, projects, watch plan, read/parse/hash/preload
  history, volatile MCP, parallel lint); `apply` mutates state on `MainActor`.
  `refresh()` stays synchronous for tests and model code; UI, launch
  (`ConfigStore(backgroundScan: true)`), and watcher events use
  `scheduleRefresh()` (coalescing + generation drop; `waitForRefresh()` for
  tests). Adding a project is synchronous on purpose.
- `scan` reads the catalog once per pass and parallelizes via
  `ConfigStore.parallelMap`, re-binding `DiscoveryTree`'s task-local cache across
  `concurrentPerform` threads. It lints all documents (`ScanResult.lint`), loads
  histories under a single root lock (`SnapshotStore.loadHistories`), and writes
  initial baselines in batches of 32 (`recordBaselines`, only when the index is
  still empty, using `keepsHistory`). `apply` and `rescan` reuse `lintMemo`
  while hash, muted rules, and language match; lint results that inspected disk
  (`Linter.dependsOnDisk`: hook targets, `~/.orca`, Orca baseline) are only
  reused when publishing the scan that produced them. The history permission
  audit runs after the first scan (holds the root lock).
- `Sources/Services/DiscoveryTree.swift` — uses `readdir`/`d_type`, native Swift
  `String` paths (avoiding `NSString` copies), byte-order sorting, and per-pass
  caching (`withCache`). Timing logs:
  `log stream --info --predicate 'subsystem == "com.tavodev.agentsconfig"'` or
  Points of Interest.
- `Sources/Services/FileWatcher.swift` — DispatchSource vnode watcher with
  configurable debounce and reconnect backoff (150 ms → 15 s) after
  rename/delete or missing files; `onAttachedCount` reports active watchers.
  Watches **files** (and not-yet-existing source directories) within an fd budget
  (`maxSources` = ¾ of the soft `RLIMIT_NOFILE` raised to 10,240 at launch);
  exhausting fds aborts `NSApplication.init`.
- `Sources/Services/TreeWatcher.swift` — single FSEvents stream over
  `minimalRoots` for project trees and skill/plugin roots.
  `ConfigStore.handleTreeEvents` reacts only to structural changes: new
  non-excluded directory (`DiscoveryTree.projectSkipNames`) or config marker
  (`projectMarkerNames`: first path components of `localSources` +
  `.gitmodules`) triggers `scheduleRefresh()`; entries inside a source directory
  trigger `rescan(agentID:)` unless the filename matches neither source globs
  nor declared filenames (`sourceDirectoryGlobs`; skills and recursive sources
  use `"*"`), avoiding rescans on client temp files in `~/.codex`. Code edits,
  builds, and `node_modules` do not trigger rescans.

## Parsers, large files, diffing, and history

- `Sources/Services/Parsers.swift` — JSON/JSONC via `JSONSerialization`, TOML
  via `TOMLKit` (`TOMLTable.convert(to: .json)` → Foundation tree for read-only
  inspection).
- `Sources/Services/TOMLScalarEditor.swift` — UTF-8 range edits for existing
  TOML scalars and string-list updates with full-tree re-parse validation. See
  [TOML-EDITING.md](TOML-EDITING.md).
- `Sources/Services/LargeFileWorker.swift` and `Sources/Views/LargeSourceEditor.swift`
  — structured inspection up to 2 MB; 2–16 MB read/validate/save off-MainActor
  with paginated Source editing (no split characters, per-page undo/search,
  visible paste limit, excluded from MCP index with omitted detailed diff);
  >16 MB rejected.
- `Sources/Services/DiffEngine.swift` — semantic key-path diff (max 500 entries)
  with line-diff fallback (max 2,000 lines per side); secret keys are masked for
  all consumers.
- `Sources/Services/AtomicWriter.swift` — atomic temp-file (`0600`) + rename
  preserving POSIX permissions, writing through valid symlinks, rejecting
  dangling/cyclic links, and cleaning temp files on success or failure.
  Pre-check + rename is not CAS: external edits landing after the backup can
  still be lost.
- `Sources/Services/SnapshotStore.swift` — content-addressed history under
  `~/Library/Application Support/AgentsConfig/History/<sha256(path)>/`
  (`index.json` format 2 + `objects/<sha256(content)>`, `.index.lock`, lazy
  non-destructive migration of legacy `a__b` folders; dirs `0700`, files
  `0600`). Global purge (`purgeSummary`/`purgeAll`,
  `requestHistoryPurge`/`confirmHistoryPurge`/`retryHistoryPurge`) empties
  format-2 folders under `.index.lock` using `O_NOFOLLOW` and post-`flock` inode
  checks, never follows symlinks, refuses symlinked `History` roots, blocks
  while saves are in flight, and preserves encryption mode/key. See
  [HISTORY-ENCRYPTION.md](HISTORY-ENCRYPTION.md) and
  [HISTORY-RECOVERY.md](HISTORY-RECOVERY.md).
- `Sources/Services/Secrets.swift` — single token list drives `isSecretKey`,
  `maskText` (JSON/TOML/shell), and `maskLine`; `isSecretKey`, `isSensitive`,
  `displayText`, and `maskLine` are `nonisolated`.

## Analysis, linting, docs catalog, and transfers

- `Sources/Models/WorkspaceAnalysis.swift`, `KnowledgeAnalysis.swift`,
  `Sources/Services/ConfigurationResolver.swift`, `SettingMerger.swift`,
  `KnowledgeInspector.swift`, `Frontmatter.swift` — on-disk precedence,
  instruction chains, bounded `@` imports (4 hops in Claude Code; 5 in Gemini
  CLI, Copilot CLI, Antigravity), YAML frontmatter (64 KiB cap), redacted
  previews (20,000 chars cap, 100 instructions cap), shared skills, and
  collisions. Unverified plugins do not participate in precedence; unsupported
  globs stay `Conditional`. See [PRECEDENCE.md](PRECEDENCE.md).
- `Sources/Services/LayerNotes.swift` — `LayerNote` environment (`\.layerNotes`)
  powered by `ConfigurationResolver` for standard settings files, delegating
  Orca homes to `orcaLayerNotes(for:)` (`OrcaLayerNotes.swift`) while keeping
  `layerContext` nil for Orca.
- `Sources/Models/SkillOrigin.swift` — pure skill classification by origin and
  owner from path + `readOnly` + optional project root. Precedence: plugins
  (`/plugins/`, `/extensions/`, `/.copilot/installed-plugins/`) → project (under
  registered root, even if `readOnly`) → personal (user skill markers
  `/.agents|.claude|.codex|.gemini|.opencode|.cursor|.copilot/skills/`, beating
  `readOnly` for Cursor/Copilot CLI per issue #10) → system (remaining
  `readOnly`, e.g. Windsurf/Devin) → personal. Single-owner origins flatten;
  rows sort by folder name (`localizedStandardCompare`).
- `Sources/Models/Divergence.swift` — pure `DivergenceDetector` comparing root
  instructions (whitespace-normalized; `@import`-only stubs count as aligned),
  writable skills by folder name, and MCP definitions by family ignoring
  `clientOptions:*`. Alignment reuses `McpReview` (`alignText` edits buffer
  only; `copySkill` uses `AtomicWriter.createNew` and rejects skill bundles with
  extra resources; MCP uses `copyMcpServer`).
- `Sources/Models/ContextBudget.swift` — pure approximate pre-task token budget
  (`bytes ÷ 4`) from `KnowledgeAnalysis` (included instruction/import bytes +
  skill `name`/`description` only) and `McpComparison.sources` (server count),
  checked against `AppSettings.contextBudgetThreshold` (default `8_000`).
- `Sources/Models/HookMap.swift` — event × matcher hook matrix across layers and
  agents, flagging orphans via `Linter.referencedPaths` and tagging Orca roles
  (`OrcaHookRole`). Listing order is reading order, not execution order.
- `Sources/Services/McpComparison.swift` and `McpStaticCheck.swift` — scope,
  shadowing, semantic diff, and static checks (PATH/executable, `${VAR}`,
  empty env, `cwd`, arg paths, `${file:}`, URL) without spawning MCP processes.
  `comparedMcpSources`, `mcpMatrixSummary`, and `divergences(projectRoot:)` are
  memoized on `ConfigStore` (`workspaceRevision` / `mcpIndex` revision). Login
  shell env probing (`AppSettings.mcpLoginShellEnvironment`) never runs in
  isolated runs or with `AppPaths.overrideHome`.
- `Sources/Services/Linter.swift` — base diagnostics (parse errors, unknown
  keys, types — non-mutable) plus per-file mutable `LintRule` security checks
  (`UserDefaults["mutedLintRules"]`): unbounded Bash permissions, approval
  bypass modes (including `profiles.*`), unpinned `npx`/`uvx` MCP commands
  (including `@latest`), download-and-execute hooks (`curl … | sh`, masked and
  truncated), hooks pointing outside repo/config home, literal secrets in secret
  keys (excluding `${VAR}`/`env://…` and `apiKeyHelper`), and third-party
  managed blocks. Runs off-MainActor with precompiled regexes and byte
  prefilters (`containsBytes`); `L(...)` uses `Loc.backgroundLanguage` off the
  main thread.
- `Sources/Services/DocsCatalog.swift` and `SettingSpec.swift` — file and key
  help matched by **relative path suffix** (`pathSuffixDocs`/`keySources`) so
  project copies inherit global docs. Official Claude Code, Codex, Gemini, and
  OpenCode schemas live in `scripts/docs-reference/*.json`; run
  `python3 scripts/generate-docs-reference.py` to regenerate
  `DocsCatalogReference.swift`, or `python3 scripts/refresh-docs-reference.py`
  to pull upstream updates while preserving Spanish translations.
- `Sources/Services/SetupBundle.swift` and `DiagnosticReportBuilder.swift` —
  redacted setup export/import (`manifest.json` + `files/global|projects/…`,
  `0600`, untrusted manifest paths rejected, `restoringRedactions` restores or
  omits local secrets, every file staged via `McpReview`) and anonymized
  JSON/Markdown diagnostic reports. In-app search runs over loaded redacted
  documents (2 MB/file, 100 results, cancellable between files).

## UI, Control Plane, and updates

- `Sources/Views/` — Control Plane UI (`ContentView`, `CommandCenterView`,
  `CommandPaletteView`, `ControlPlaneTheme`, `FleetHealth`, `KnowledgeHubView`,
  `SecurityHooksView`, `McpView`, `EditorView`, `StructuredView`,
  `WorkspaceAnalysisView`, `HistoryView`, `DiagnosticsView`, `SetupTransferView`,
  `MenuBarView`).
  - `ContentView.swift` hosts the 3-section `ControlPlaneSidebar` and persists
    hidden agents in `AppSettings.defaults` via `sidebarHiddenAgents`
    (newline-separated). `SidebarGrouping` supplies `inventoryIDs` and nested
    Orca `displayName`.
  - `WorkspaceStyle.swift` adapts inspectors between side panel (`>= 1450 pt`)
    and dismissible sheet without crushing the editor; root review dialogs wait
    for compact inspector dismissal rather than dropping pending review state.
  - Editor ownership resolves from the file itself, never from the sidebar
    filter. `StructuredView.GenericInspector` omits keys already shown in cards;
    `MarkdownPreview` parses full `PresentationIntent` blocks, distinguishes
    missing vs empty files, and widens GFM tables with surplus cells
    (`MarkdownTableWidening`) only when non-table AST parses identically.
- `Sources/Views/SettingsView.swift` — `AppSettingsView` lives outside
  `AgentsConfigApp.swift` so `AgentsConfigTests` can compile it; reused in the
  native Settings scene (`Cmd+,`, 620 × 620 pt) and as an in-app sidebar
  destination (`ConfigStore.settingsID`).
- `Sources/Services/AppUpdates.swift` — Sparkle 2 auto-update (`UpdaterPolicy`,
  pure and unit-tested, requires Release bundle ID `com.tavodev.agentsconfig`,
  HTTPS `SUFeedURL`, `SUPublicEDKey`, and no `AGENTSCONFIG_HOME`,
  `AGENTSCONFIG_DEFAULTS_SUITE`, or XCTest env vars). `SparkleUpdaterBackend`
  (the only `import Sparkle`) lives in `AgentsConfigApp.swift`, keeping Sparkle
  out of `AgentsConfigTests`. `AgentsConfigUITestHost` links Sparkle only
  because it compiles `AgentsConfigApp.swift`, and never starts it.
- `Sources/Services/Notifier.swift` — macOS background external-change
  notifications (click selects file); injectable via `ConfigStore(notifier:)`.
