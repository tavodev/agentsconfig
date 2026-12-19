import SwiftUI
import AppKit

// MARK: - Key-path helpers for mutating JSON trees

enum Seg: Hashable {
    case key(String)
    case idx(Int)

    var pathComponent: String {
        switch self {
        case .key(let k): return k
        case .idx(let i): return "[\(i)]"
        }
    }
}

func pathLabel(_ segs: [Seg]) -> String {
    var out = ""
    for s in segs {
        switch s {
        case .key(let k): out = out.isEmpty ? k : "\(out).\(k)"
        case .idx(let i): out += "[\(i)]"
        }
    }
    return out
}

func getAt(_ root: Any?, _ segs: [Seg]) -> Any? {
    var cur = root
    for s in segs {
        switch s {
        case .key(let k): cur = (cur as? [String: Any])?[k]
        case .idx(let i):
            guard let a = cur as? [Any], i < a.count else { return nil }
            cur = a[i]
        }
    }
    return cur
}

func setAt(_ root: inout [String: Any], _ segs: [Seg], _ value: Any?) {
    guard let first = segs.first else { return }
    if segs.count == 1 {
        switch first {
        case .key(let k): root[k] = value
        case .idx: break
        }
        return
    }
    guard case .key(let k) = first else { return }
    var child = root[k]
    setAtAny(&child, Array(segs.dropFirst()), value)
    root[k] = child
}

private func setAtAny(_ node: inout Any?, _ segs: [Seg], _ value: Any?) {
    guard let first = segs.first else { node = value; return }
    switch first {
    case .key(let k):
        var dict = node as? [String: Any] ?? [:]
        var child = dict[k]
        setAtAny(&child, Array(segs.dropFirst()), value)
        dict[k] = child
        node = dict
    case .idx(let i):
        var arr = node as? [Any] ?? []
        while arr.count <= i { arr.append(NSNull()) }
        var child: Any? = arr[i]
        setAtAny(&child, Array(segs.dropFirst()), value)
        arr[i] = child as Any
        node = arr
    }
}

func removeAt(_ root: inout [String: Any], _ segs: [Seg]) {
    func rec(_ node: inout Any?, _ remaining: ArraySlice<Seg>) {
        guard let first = remaining.first else { return }
        switch first {
        case .key(let k):
            var dict = node as? [String: Any] ?? [:]
            if remaining.count == 1 {
                dict.removeValue(forKey: k)
            } else {
                var child = dict[k]
                rec(&child, remaining.dropFirst())
                dict[k] = child
            }
            node = dict
        case .idx(let i):
            var arr = node as? [Any] ?? []
            if remaining.count == 1 {
                if i < arr.count { arr.remove(at: i) }
            } else if i < arr.count {
                var child: Any? = arr[i]
                rec(&child, remaining.dropFirst())
                arr[i] = child as Any
            }
            node = arr
        }
    }
    var any: Any? = root
    rec(&any, segs[...])
    if let d = any as? [String: Any] { root = d }
}

/// Plain lists of text (empty lists included), editable as one field.
func isStringList(_ list: [Any]) -> Bool {
    list.count <= 500 && list.allSatisfy { $0 is String }
}

func isBool(_ v: Any) -> Bool {
    (v as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? (v is Bool)
}

// MARK: - Structured view

struct StructuredView: View {
    let path: String
    let doc: ConfigDocument?
    let format: ConfigFormat
    var readOnly: Bool

    @Environment(ConfigStore.self) private var store
    @State private var showingAddSetting = false
    @State private var layerNotes: [String: LayerNote] = [:]

    private var canWriteStructured: Bool {
        format == .json || format == .jsonc
    }

    /// An empty TOML parses to an empty (non-nil) table and an empty JSON
    /// string parses to nil/an error — either way there's nothing to show,
    /// so this is checked first and short-circuits both of those cases with
    /// one clear message instead of a confusing blank card or parse error.
    private func isEmptyText(_ text: String) -> Bool {
        !text.utf8.contains { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }
    }

    private func mutate(_ block: (inout [String: Any]) -> Void) {
        var r = store.parsedTree(for: path, format: format) ?? [:]
        block(&r)
        let s: String? = switch format {
        case .toml: Parsers.serializeTOML(r)
        default: Parsers.serializeJSON(r)
        }
        if let s { store.updateEdit(path: path, text: s) }
    }

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = CPTheme(scheme: scheme)
        let currentText = store.text(for: path)
        let emptyOrMissing = isEmptyText(currentText)
        let tracked = store.trackedFile(for: path)
        let fileExists = tracked?.exists ?? FileManager.default.fileExists(atPath: path)
        // Resolve the parsed tree ONCE per body evaluation (reusing `doc.tree`
        // or the cached parse, never re-parsing 8× per render).
        let parsedRoot: [String: Any]? = emptyOrMissing ? nil : store.parsedTree(for: path, format: format)
        let isEditable = !readOnly && canWriteStructured && parsedRoot != nil
        let canAdd = !readOnly && parsedRoot != nil && (canWriteStructured || format == .toml)
            && !store.isReadOnly(path) && !store.savingPaths.contains(path) && !store.loadingPaths.contains(path)
        let catalog = canAdd ? DocsCatalog.settingsCatalog(filePath: path) : nil
        let keyLookup = DocsCatalog.keyLookup(for: path)
        let fileDoc = DocsCatalog.fileDoc(for: path)
        let tomlInspection: TOMLScalarEditor.Inspection? = (!readOnly && format == .toml && !emptyOrMissing)
            ? (try? TOMLScalarEditor.inspect(currentText)) : nil
        let tomlExcludedPaths: Set<[String]> = {
            guard let insp = tomlInspection else { return [] }
            return Set(insp.fields.prefix(200).map(\.path) + insp.stringLists.prefix(100).map(\.path))
        }()
        let addCtx: AddSettingContext? = catalog.map { entries in
            AddSettingContext(catalog: entries,
                              isDefined: { keys in getAt(parsedRoot, keys.map(Seg.key)) != nil },
                              add: { keys, entry, value in addSetting(keys, entry: entry, value: value, currentRoot: parsedRoot, canAdd: canAdd) })
        }

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                // Inline Security & Lint callouts right where the user edits
                if let file = tracked, !file.issues.isEmpty {
                    inlineIssuesBanner(file: file, theme: theme)
                }

                if let fileDoc {
                    fileHelpCard(fileDoc, theme: theme)
                }

                if !emptyOrMissing && parsedRoot?.isEmpty == true {
                    addSettingBar(catalog: catalog, currentRoot: parsedRoot, canAdd: canAdd)
                    ContentUnavailableView(L("No settings yet"), systemImage: "slider.horizontal.3",
                        description: Text(store.isMcpDestination(path)
                            ? L("This configuration is empty. Add a documented setting, add an MCP server, or use Source.")
                            : L("This configuration contains no settings yet.")))
                } else if emptyOrMissing {
                    Card {
                        Label(fileExists ? L("Empty file — nothing to show yet.")
                                         : L("This file doesn't exist on disk yet."),
                              systemImage: fileExists ? "doc" : "doc.badge.ellipsis")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else if let err = doc?.parseError {
                    Card {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(theme.error)
                        Text(L("Fix the error in the Source tab to enable the structured view."))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } else if let root = parsedRoot {
                    if readOnly {
                        Card {
                            Label(L("Read-only configuration — edits are disabled for this file (%@ format).", format.badge),
                                  systemImage: "lock")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    addSettingBar(catalog: catalog, currentRoot: root, canAdd: canAdd)
                    if !readOnly && format == .toml {
                        TOMLScalarEditingView(path: path, text: currentText, precomputed: tomlInspection,
                                              keyLookup: keyLookup, fallbackDocsURL: fileDoc?.docsURL)
                    }
                    specialCards(root: root, editable: isEditable, keyLookup: keyLookup, fallbackDocsURL: fileDoc?.docsURL)
                    GenericInspector(filePath: path, root: root,
                                     editable: isEditable, excludedKeys: handledTopLevelKeys(root: root),
                                     excludedPaths: tomlExcludedPaths, mutate: mutate,
                                     addContext: addCtx, keyLookup: keyLookup,
                                     fallbackDocsURL: fileDoc?.docsURL)
                } else {
                    Card {
                        Label(L("This file is not a structured JSON/TOML object."),
                              systemImage: "info.circle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(20)
        }
        .background(theme.canvas)
        .environment(\.layerNotes, layerNotes)
        .task(id: path + "|" + (doc?.hash ?? "") + "|" + store.activeProjectRoot) {
            layerNotes = store.layerNotes(for: path)
        }
    }

    @ViewBuilder
    private func fileHelpCard(_ doc: DocsCatalog.FileDoc, theme: CPTheme) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "book.closed")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(theme.accent)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(doc.localizedTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.inkPrimary)
                Text(doc.localizedBody)
                    .font(.callout)
                    .foregroundStyle(theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let url = doc.docsURL {
                Link(destination: url) {
                    Label(L("Official docs"), systemImage: "arrow.up.right.square")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .pointerStyle(.link)
                .help(url.absoluteString)
                .accessibilityIdentifier("structured-file-docs")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
    }

    @ViewBuilder
    private func inlineIssuesBanner(file: TrackedFile, theme: CPTheme) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                StatusPill(
                    text: file.issues.count == 1 ? L("1 issue detected") : L("%d issues detected", file.issues.count),
                    icon: "exclamationmark.triangle.fill",
                    tone: file.issues.contains(where: { $0.severity == .error }) ? .error : .warning
                )
                Spacer()
                Text(L("Inline static audit"))
                    .font(.system(size: 11))
                    .foregroundStyle(theme.inkMuted)
            }
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(Array(file.issues.enumerated()), id: \.offset) { _, issue in
                    let isErr = issue.severity == .error
                    let t = theme.tone(isErr ? .error : .warning)
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: isErr ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(t.fg)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(issue.message)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(theme.inkPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let ruleID = issue.ruleID {
                                Text(ruleID)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(theme.inkMuted)
                            }
                        }
                        Spacer()
                        if let ruleID = issue.ruleID {
                            Button(L("Mute")) {
                                store.setLintRuleMuted(true, ruleID: ruleID, for: file.path)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(t.bg, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(t.border, lineWidth: 1))
                }
            }
        }
        .padding(12)
        .background(theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
    }

    // MARK: add setting

    @ViewBuilder
    private func addSettingBar(catalog: [SettingCatalogEntry]?, currentRoot: [String: Any]?, canAdd: Bool) -> some View {
        if canAdd, let catalog {
            HStack {
                Button {
                    showingAddSetting = true
                } label: {
                    Label(L("Add setting"), systemImage: "plus.circle")
                }
                .pointerStyle(.link)
                .accessibilityIdentifier("add-setting")
                Text(L("%@ documented settings available", String(catalog.count)))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            .sheet(isPresented: $showingAddSetting) {
                AddSettingSheet(entries: catalog,
                                isDefined: { keys in getAt(currentRoot, keys.map(Seg.key)) != nil },
                                add: { keys, entry, value in addSetting(keys, entry: entry, value: value, currentRoot: currentRoot, canAdd: canAdd) })
                    .environment(store)
            }
        }
    }

    /// Writes a new key into the edit buffer. JSON goes through the tree;
    /// TOML is inserted as text so comments and formatting survive.
    private func addSetting(_ keys: [String], entry: SettingCatalogEntry, value: Any,
                            currentRoot: [String: Any]?, canAdd: Bool) -> String? {
        guard canAdd else { return L("This file can't be edited right now.") }
        let root = currentRoot ?? store.parsedTree(for: path, format: format)
        let segs = keys.map(Seg.key)
        guard getAt(root, segs) == nil else { return L("This setting is already set in this file.") }
        for length in 1..<keys.count {
            if let parent = getAt(root, Array(segs.prefix(length))), !(parent is [String: Any]) {
                return L("“%@” isn't a table, so this setting can't go inside it. Use Source.",
                         keys.prefix(length).joined(separator: "."))
            }
        }
        if format == .toml {
            let newValue: TOMLScalarEditor.NewValue
            switch value {
            case let b as Bool: newValue = .scalar(.bool(b))
            case let s as String: newValue = .scalar(.string(s))
            case let i as Int: newValue = .scalar(.integer(Int64(i)))
            case let d as Double: newValue = .scalar(.float(d))
            case is [Any]: newValue = .emptyArray
            default: newValue = .table
            }
            do {
                store.updateEdit(path: path, text: try TOMLScalarEditor.inserting(in: store.text(for: path), path: keys, value: newValue))
            } catch {
                return L(error.localizedDescription)
            }
        } else {
            mutate { r in setAt(&r, segs, value) }
        }
        return nil
    }

    // MARK: special sections

    /// Top-level keys already rendered by a card in `specialCards` — kept
    /// out of the generic "All keys" tree below so nothing shows twice.
    private func handledTopLevelKeys(root r: [String: Any]) -> Set<String> {
        var keys: Set<String> = []
        if let mcpKey = ["mcpServers", "mcp", "mcp_servers"].first(where: { r[$0] is [String: Any] }) {
            keys.insert(mcpKey)
        }
        if r["permissions"] is [String: Any] { keys.insert("permissions") }
        if r["hooks"] is [String: Any] { keys.insert("hooks") }
        if r["enabledPlugins"] is [String: Any] { keys.insert("enabledPlugins") }
        if r["env"] is [String: Any] { keys.insert("env") }
        return keys
    }

    @ViewBuilder
    private func specialCards(root r: [String: Any], editable: Bool,
                              keyLookup: DocsCatalog.KeyLookup, fallbackDocsURL: URL?) -> some View {
        if let mcpKey = ["mcpServers", "mcp", "mcp_servers"].first(where: { r[$0] is [String: Any] }),
           let servers = r[mcpKey] as? [String: Any] {
            MCPCard(filePath: path, keyPath: [Seg.key(mcpKey)], servers: servers,
                    editable: editable, mutate: mutate,
                    doc: keyLookup.doc(for: [mcpKey]), fallbackDocsURL: fallbackDocsURL)
        }
        if let perms = r["permissions"] as? [String: Any] {
            PermissionsCard(keyPath: [.key("permissions")], perms: perms,
                            editable: editable, mutate: mutate,
                            keyLookup: keyLookup, fallbackDocsURL: fallbackDocsURL)
        }
        if let hooks = r["hooks"] as? [String: Any] {
            HooksCard(hooks: hooks, keyLookup: keyLookup, fallbackDocsURL: fallbackDocsURL)
        }
        if let plugins = r["enabledPlugins"] as? [String: Any] {
            BoolMapCard(title: L("Enabled plugins"), icon: "puzzlepiece",
                        keyPath: [.key("enabledPlugins")], map: plugins,
                        editable: editable, mutate: mutate,
                        doc: keyLookup.doc(for: ["enabledPlugins"]), fallbackDocsURL: fallbackDocsURL)
        }
        if let env = r["env"] as? [String: Any] {
            StringMapCard(title: L("Environment variables"), icon: "terminal",
                          keyPath: [.key("env")], map: env,
                          editable: editable, mutate: mutate,
                          doc: keyLookup.doc(for: ["env"]), fallbackDocsURL: fallbackDocsURL)
        }
    }
}

// MARK: - Card container

struct Card<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewBuilder var content: Content
    var body: some View {
        let theme = CPTheme(scheme: scheme)
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(contrast == .increased ? theme.inkPrimary : theme.border,
                                  lineWidth: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            )
    }
}

struct CardHeader: View {
    let title: String
    let icon: String
    var doc: DocsCatalog.KeyDoc? = nil
    var fallbackDocsURL: URL? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(.secondary)
                Text(title).font(.headline)
                if let doc {
                    KeyDocButton(doc: doc)
                }
                Spacer()
                if let url = doc?.docsURL ?? fallbackDocsURL {
                    KeyDocsLink(url: url, compact: false)
                }
            }
            if let doc {
                Text(doc.attributedSummary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Direct 1-click button to open a setting's official documentation.
struct KeyDocsLink: View {
    let url: URL
    var compact: Bool = true

    var body: some View {
        Link(destination: url) {
            HStack(spacing: 3) {
                Text(compact ? L("Docs") : L("Official docs"))
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.10), in: Capsule())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help(L("Open official docs") + " — " + url.absoluteString)
        .accessibilityLabel(L("Official docs"))
        .accessibilityIdentifier("key-doc-direct-link")
    }
}

/// ⓘ button → popover explaining what a config key does.
struct KeyDocButton: View {
    let doc: DocsCatalog.KeyDoc
    @State private var show = false

    var body: some View {
        Button { show.toggle() } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help(doc.plainSummary)
        .accessibilityLabel(doc.plainSummary)
        .accessibilityIdentifier("key-doc")
        .popover(isPresented: $show, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 8) {
                Text(doc.attributedSummary)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if let values = doc.localizedValues, !values.isEmpty {
                    Divider()
                    ForEach(values.keys.sorted(), id: \.self) { v in
                        HStack(alignment: .top, spacing: 8) {
                            Text(v)
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .frame(minWidth: 110, alignment: .leading)
                            Text(values[v] ?? "")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if let def = doc.defaultValue {
                    Divider()
                    Text(L("Default: %@", def))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if let url = doc.docsURL {
                    Divider()
                    Link(L("Official docs") + " ↗", destination: url)
                        .font(.callout)
                        .pointerStyle(.link)
                        .help(url.absoluteString)
                        .accessibilityIdentifier("key-doc-link")
                }
            }
            .padding(12)
            .frame(maxWidth: 340)
        }
    }
}

// MARK: - MCP servers card

struct MCPCard: View {
    let filePath: String
    @Environment(ConfigStore.self) private var store
    let keyPath: [Seg]
    let servers: [String: Any]
    let editable: Bool
    let mutate: ((inout [String: Any]) -> Void) -> Void
    var doc: DocsCatalog.KeyDoc? = nil
    var fallbackDocsURL: URL? = nil
    @State private var showAdd = false
    private var names: [String] { servers.keys.sorted() }

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 8) {
                CardHeader(title: L("MCP servers"), icon: "network", doc: doc, fallbackDocsURL: fallbackDocsURL)
                if store.isMcpDestination(filePath) {
                    Button { showAdd = true } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                    .accessibilityLabel(L("Add MCP server"))
                    .popover(isPresented: $showAdd) { McpAddForm(path: filePath) { showAdd = false } }
                }
            }
            ForEach(names, id: \.self) { name in
                MCPServerRow(name: name, spec: servers[name],
                             editable: editable,
                             onToggleEnabled: { enabled in
                                 mutate { r in
                                     var sp = getAt(r, keyPath + [.key(name)]) as? [String: Any] ?? [:]
                                     if sp["enabled"] != nil { sp["enabled"] = enabled }
                                     if sp["disabled"] != nil { sp["disabled"] = !enabled }
                                     setAt(&r, keyPath + [.key(name)], sp)
                                 }
                             },
                             onDelete: {
                                 mutate { r in removeAt(&r, keyPath + [.key(name)]) }
                             })
            }
        }
    }

}

struct MCPServerRow: View {
    @AppStorage("maskSecrets", store: AppSettings.defaults) private var maskSecrets = true
    let name: String
    let spec: Any?
    let editable: Bool
    var onToggleEnabled: (Bool) -> Void
    var onDelete: () -> Void

    private var dict: [String: Any] { spec as? [String: Any] ?? [:] }
    private var enabled: Bool {
        if let e = dict["enabled"] as? Bool { return e }
        if let d = dict["disabled"] as? Bool { return !d }
        return true
    }
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: enabled ? "checkmark.circle" : "minus.circle")
                .foregroundStyle(.secondary)
                .accessibilityLabel(L(enabled ? "enabled" : "disabled"))
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 13, weight: .medium))
                Text(Secrets.mcpEndpoint(dict, masking: maskSecrets))
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if dict["enabled"] != nil || dict["disabled"] != nil {
                Toggle(L("Enable server %@", name), isOn: Binding(
                    get: { enabled },
                    set: { onToggleEnabled($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .disabled(!editable)
            }
            if editable {
                Button(action: onDelete) {
                    Label(L("Remove server %@", name), systemImage: "trash")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Permissions card

struct PermissionsCard: View {
    let keyPath: [Seg]
    let perms: [String: Any]
    let editable: Bool
    let mutate: ((inout [String: Any]) -> Void) -> Void
    var keyLookup: DocsCatalog.KeyLookup? = nil
    var fallbackDocsURL: URL? = nil
    @State private var newAllow = ""
    @State private var newDeny = ""

    var body: some View {
        Card {
            CardHeader(title: L("Permissions"), icon: "lock.shield",
                       doc: keyLookup?.doc(for: ["permissions"]),
                       fallbackDocsURL: fallbackDocsURL)
            if let mode = perms["defaultMode"] as? String {
                let modeDoc = keyLookup?.doc(for: ["permissions", "defaultMode"])
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("defaultMode").font(.callout.monospaced()).foregroundStyle(.secondary)
                        Text(mode).font(.system(size: 13, weight: .medium, design: .monospaced))
                        if let modeDoc { KeyDocButton(doc: modeDoc) }
                        Spacer()
                        if let url = modeDoc?.docsURL { KeyDocsLink(url: url) }
                    }
                    if let modeDoc {
                        Text(modeDoc.attributedSummary).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            StringListEditor(title: "allow", keyPath: keyPath + [.key("allow")],
                             values: perms["allow"] as? [Any] ?? [],
                             newValue: $newAllow, editable: editable, mutate: mutate,
                             doc: keyLookup?.doc(for: ["permissions", "allow"]))
            StringListEditor(title: "deny", keyPath: keyPath + [.key("deny")],
                             values: perms["deny"] as? [Any] ?? [],
                             newValue: $newDeny, editable: editable, mutate: mutate,
                             doc: keyLookup?.doc(for: ["permissions", "deny"]))
        }
    }
}

struct StringListEditor: View {
    @AppStorage("maskSecrets", store: AppSettings.defaults) private var maskSecrets = true
    let title: String
    let keyPath: [Seg]
    let values: [Any]
    @Binding var newValue: String
    let editable: Bool
    let mutate: ((inout [String: Any]) -> Void) -> Void
    var doc: DocsCatalog.KeyDoc? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 13, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary)
                if let doc { KeyDocButton(doc: doc) }
                Spacer()
                if let url = doc?.docsURL { KeyDocsLink(url: url) }
            }
            if let doc {
                Text(doc.attributedSummary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(values.enumerated()), id: \.offset) { i, v in
                HStack(spacing: 6) {
                    Text(Secrets.displayText(String(describing: v), path: pathLabel(keyPath), masking: maskSecrets))
                        .font(.system(size: 13, design: .monospaced))
                        .lineLimit(1)
                    Spacer()
                    if editable {
                        Button {
                            mutate { r in removeAt(&r, keyPath + [.idx(i)]) }
                        } label: {
                            Image(systemName: "minus.circle").frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless).foregroundStyle(.secondary)
                        .accessibilityLabel(L("Remove rule %d from %@", i + 1, title))
                    }
                }
            }
            if editable {
                HStack(spacing: 6) {
                    TextField(L("Add rule…"), text: $newValue)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13))
                        .onSubmit(add)
                    Button(action: add) {
                        Image(systemName: "plus.circle.fill").frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L("Add rule to %@", title))
                        .disabled(newValue.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func add() {
        let v = newValue.trimmingCharacters(in: .whitespaces)
        guard !v.isEmpty else { return }
        mutate { r in
            var arr = getAt(r, keyPath) as? [Any] ?? []
            arr.append(v)
            setAt(&r, keyPath, arr)
        }
        newValue = ""
    }
}

// MARK: - Hooks health card (read-only)

struct HooksCard: View {
    let hooks: [String: Any]
    var keyLookup: DocsCatalog.KeyLookup? = nil
    var fallbackDocsURL: URL? = nil

    private var events: [String] { hooks.keys.sorted() }

    var body: some View {
        Card {
            CardHeader(title: L("Hooks"), icon: "hook",
                       doc: keyLookup?.doc(for: ["hooks"]),
                       fallbackDocsURL: fallbackDocsURL)
            ForEach(events, id: \.self) { event in
                let eventDoc = keyLookup?.doc(for: ["hooks", event])
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(event).font(.system(size: 13, weight: .semibold))
                        if let eventDoc { KeyDocButton(doc: eventDoc) }
                        Spacer()
                        if let url = eventDoc?.docsURL { KeyDocsLink(url: url) }
                    }
                    if let eventDoc {
                        Text(eventDoc.attributedSummary)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(Array(commands(for: event).enumerated()), id: \.offset) { _, cmd in
                        HookCommandRow(command: cmd)
                    }
                }
            }
        }
    }

    private func commands(for event: String) -> [String] {
        var out: [String] = []
        func walk(_ v: Any) {
            switch v {
            case let d as [String: Any]:
                for (k, val) in d {
                    if k == "command", let s = val as? String { out.append(s) }
                    else { walk(val) }
                }
            case let a as [Any]: a.forEach(walk)
            default: break
            }
        }
        walk(hooks[event] ?? [])
        return out
    }
}

struct HookCommandRow: View {
    @AppStorage("maskSecrets", store: AppSettings.defaults) private var maskSecrets = true
    let command: String

    private var missingPaths: [String] {
        Linter.referencedPaths(in: command)
            .filter { !FileManager.default.fileExists(atPath: $0) }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Circle()
                .fill(missingPaths.isEmpty ? Color.green : Color.red)
                .frame(width: 7, height: 7)
                .padding(.top, 4)
            Text(Secrets.displayText(command, path: "command", masking: maskSecrets))
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(missingPaths.isEmpty ? Color.primary : Color.red)
                .lineLimit(3)
                .textSelection(.enabled)
        }
        .help(missingPaths.isEmpty ? L("Command available") : L("Missing path: %@", Secrets.displayText(missingPaths.joined(separator: ", "), masking: maskSecrets)))
    }
}

// MARK: - Bool map card (plugins, features)

struct BoolMapCard: View {
    let title: String
    let icon: String
    let keyPath: [Seg]
    let map: [String: Any]
    let editable: Bool
    let mutate: ((inout [String: Any]) -> Void) -> Void
    var doc: DocsCatalog.KeyDoc? = nil
    var fallbackDocsURL: URL? = nil

    private var boolKeys: [String] {
        map.keys.filter { isBool(map[$0]!) }.sorted()
    }

    var body: some View {
        Card {
            CardHeader(title: title, icon: icon, doc: doc, fallbackDocsURL: fallbackDocsURL)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ForEach(boolKeys, id: \.self) { k in
                    Toggle(k, isOn: Binding(
                        get: { (map[k] as? NSNumber)?.boolValue ?? false },
                        set: { v in mutate { r in setAt(&r, keyPath + [.key(k)], v) } }
                    ))
                    .font(.system(size: 13))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!editable)
                }
            }
        }
    }
}

// MARK: - String map card (env)

struct StringMapCard: View {
    @AppStorage("maskSecrets", store: AppSettings.defaults) private var maskSecrets = true
    let title: String
    let icon: String
    let keyPath: [Seg]
    let map: [String: Any]
    let editable: Bool
    let mutate: ((inout [String: Any]) -> Void) -> Void
    var doc: DocsCatalog.KeyDoc? = nil
    var fallbackDocsURL: URL? = nil

    var body: some View {
        Card {
            CardHeader(title: title, icon: icon, doc: doc, fallbackDocsURL: fallbackDocsURL)
            ForEach(map.keys.sorted(), id: \.self) { k in
                VStack(alignment: .leading, spacing: 6) {
                    Text(k)
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .frame(minWidth: 140, alignment: .leading)
                    let value = map[k] as? String ?? "\(map[k] ?? "")"
                    if maskSecrets && Secrets.isSensitive(value, path: pathLabel(keyPath + [.key(k)])) {
                        SecretValueRow(value: value, editable: editable) { v in
                            mutate { r in setAt(&r, keyPath + [.key(k)], v) }
                        }
                    } else {
                        TextField(k, text: Binding(
                            get: { value },
                            set: { v in mutate { r in setAt(&r, keyPath + [.key(k)], v) } }
                        ))
                        .font(.system(size: 13, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                        .disabled(!editable)
                    }
                }
            }
        }
    }
}

// MARK: - Generic inspector

/// What a row needs to add documented keys below an existing object.
/// Pre-indexes catalog prefixes so checking whether a row has documented
/// children is O(1) instead of scanning 300+ entries on every row render.
struct AddSettingContext {
    let catalog: [SettingCatalogEntry]
    let isDefined: ([String]) -> Bool
    let add: (_ path: [String], _ entry: SettingCatalogEntry, _ value: Any) -> String?
    private let exactPrefixes: Set<[String]>
    private let wildcardEntries: [SettingCatalogEntry]

    init(catalog: [SettingCatalogEntry],
         isDefined: @escaping ([String]) -> Bool,
         add: @escaping (_ path: [String], _ entry: SettingCatalogEntry, _ value: Any) -> String?) {
        self.catalog = catalog
        self.isDefined = isDefined
        self.add = add
        var prefixes = Set<[String]>()
        var wildcards: [SettingCatalogEntry] = []
        for entry in catalog where entry.segments.count > 1 {
            let segs = entry.segments
            if segs.dropLast().contains(where: SettingCatalogEntry.isPlaceholder) {
                wildcards.append(entry)
            } else {
                for len in 1..<segs.count {
                    prefixes.insert(Array(segs.prefix(len)))
                }
            }
        }
        self.exactPrefixes = prefixes
        self.wildcardEntries = wildcards
    }

    func hasChildren(for prefix: [String]) -> Bool {
        if exactPrefixes.contains(prefix) { return true }
        guard !wildcardEntries.isEmpty else { return false }
        for entry in wildcardEntries {
            let segs = entry.segments
            guard segs.count > prefix.count else { continue }
            var matched = true
            for (seg, key) in zip(segs, prefix) where seg != key && !SettingCatalogEntry.isPlaceholder(seg) {
                matched = false; break
            }
            if matched { return true }
        }
        return false
    }
}

struct GenericInspector: View {
    let filePath: String
    let root: [String: Any]
    let editable: Bool
    var excludedKeys: Set<String> = []
    var excludedPaths: Set<[String]> = []
    let mutate: ((inout [String: Any]) -> Void) -> Void
    var addContext: AddSettingContext? = nil
    var keyLookup: DocsCatalog.KeyLookup? = nil
    var fallbackDocsURL: URL? = nil

    @AppStorage("hideInternalConfigKeys", store: AppSettings.defaults) private var hideInternalKeys = true
    @State private var expandedIDs: Set<String> = []
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private struct VisibleRow: Identifiable {
        let id: String
        let node: TreeNode
        let depth: Int
        let isExpandable: Bool
    }

    var body: some View {
        // Virtualized lazy disclosure tree: nested dictionaries/arrays are ONLY
        // traversed when expanded, and LazyVStack only instantiates rows in the
        // viewport — turning 500-key `.claude.json` opens from hundreds of ms into <5 ms.
        let lookup = keyLookup ?? DocsCatalog.keyLookup(for: filePath)
        let (rows, internalTopLevelCount) = buildRows(lookup: lookup)
        if !rows.isEmpty || internalTopLevelCount > 0 {
            let theme = CPTheme(scheme: scheme)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "list.bullet.indent").foregroundStyle(.secondary)
                    Text(L("All keys")).font(.headline)
                    Spacer()
                    if internalTopLevelCount > 0 {
                        Button {
                            hideInternalKeys.toggle()
                        } label: {
                            Label(
                                hideInternalKeys
                                    ? L("Show %d internal", internalTopLevelCount)
                                    : L("Hide %d internal", internalTopLevelCount),
                                systemImage: hideInternalKeys ? "eye" : "eye.slash"
                            )
                            .font(.system(size: 11.5, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .pointerStyle(.link)
                        .help(L("Hide internal state, caches and counters that are rarely edited manually"))
                        .accessibilityIdentifier("toggle-internal-keys")
                    }
                    if let url = fallbackDocsURL {
                        KeyDocsLink(url: url, compact: false)
                    }
                }
                if rows.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "eye.slash")
                            .foregroundStyle(.secondary)
                        Text(L("All remaining keys are internal runtime state (caches, counters, timestamps)."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(rows) { row in
                            HStack(alignment: .top, spacing: 6) {
                                if row.isExpandable {
                                    let expanded = expandedIDs.contains(row.id)
                                    Button {
                                        if expanded { expandedIDs.remove(row.id) } else { expandedIDs.insert(row.id) }
                                    } label: {
                                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 16, height: 22)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(expanded ? L("Collapse %@", row.node.label) : L("Expand %@", row.node.label))
                                } else {
                                    Color.clear.frame(width: 16, height: 1)
                                }
                                NodeRow(node: row.node, filePath: filePath, editable: editable, mutate: mutate,
                                        addContext: addContext, keyLookup: lookup, fallbackDocsURL: fallbackDocsURL)
                            }
                            .padding(.leading, CGFloat(row.depth) * 16)
                        }
                    }
                }
                if hideInternalKeys && internalTopLevelCount > 0 {
                    Divider()
                    HStack(spacing: 6) {
                        Image(systemName: "eye.slash")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.inkMuted)
                        Text(L("%d internal keys hidden (caches, counters, timestamps)", internalTopLevelCount))
                            .font(.caption)
                            .foregroundStyle(theme.inkMuted)
                        Spacer()
                        Button(L("Show internal")) {
                            hideInternalKeys = false
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.accent)
                        .pointerStyle(.link)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(contrast == .increased ? theme.inkPrimary : theme.border, lineWidth: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            )
        }
    }

    private func buildRows(lookup: DocsCatalog.KeyLookup) -> (rows: [VisibleRow], internalTopLevelCount: Int) {
        var out: [VisibleRow] = []
        let hasExclusions = !excludedPaths.isEmpty

        func stringKeys(_ segs: [Seg]) -> [String]? {
            let keys = segs.compactMap { if case .key(let k) = $0 { return k }; return nil }
            return keys.count == segs.count ? keys : nil
        }

        func isHiddenInternal(_ segs: [Seg]) -> Bool {
            guard hideInternalKeys, let keys = stringKeys(segs) else { return false }
            return lookup.isInternalState(for: keys)
        }

        func hasVisibleContent(segs: [Seg], value: Any) -> Bool {
            if isHiddenInternal(segs) { return false }
            if hasExclusions, let keys = stringKeys(segs), excludedPaths.contains(keys) { return false }
            if let d = value as? [String: Any] {
                if (!hasExclusions && !hideInternalKeys) || d.isEmpty { return true }
                return d.contains { hasVisibleContent(segs: segs + [.key($0.key)], value: $0.value) }
            }
            return true
        }

        func appendNode(key: String, value: Any, segs: [Seg], depth: Int) {
            guard hasVisibleContent(segs: segs, value: value) else { return }
            let id = pathLabel(segs)
            let expandable: Bool
            if let d = value as? [String: Any] {
                expandable = !d.isEmpty
            } else if let a = value as? [Any], !isStringList(a) {
                expandable = !a.isEmpty
            } else {
                expandable = false
            }
            let node = TreeNode(label: key, segs: segs, value: value, children: nil)
            out.append(VisibleRow(id: id, node: node, depth: depth, isExpandable: expandable))
            guard expandable, expandedIDs.contains(id) else { return }
            if let d = value as? [String: Any] {
                for childKey in d.keys.sorted() {
                    appendNode(key: childKey, value: d[childKey] ?? NSNull(), segs: segs + [.key(childKey)], depth: depth + 1)
                }
            } else if let a = value as? [Any] {
                for (index, element) in a.enumerated() {
                    appendNode(key: "[\(index)]", value: element, segs: segs + [.idx(index)], depth: depth + 1)
                }
            }
        }

        var internalCount = 0
        for k in root.keys.sorted() where !excludedKeys.contains(k) {
            if lookup.isInternalState(for: [k]) {
                internalCount += 1
                if hideInternalKeys { continue }
            }
            appendNode(key: k, value: root[k] ?? NSNull(), segs: [.key(k)], depth: 0)
        }
        return (out, internalCount)
    }
}

struct TreeNode: Identifiable {
    var id: String { pathLabel(segs) }
    let label: String
    let segs: [Seg]
    let value: Any
    var children: [TreeNode]?

    static func build(key: String, value: Any, segs: [Seg]) -> TreeNode {
        if let d = value as? [String: Any] {
            let kids = d.keys.sorted().map {
                TreeNode.build(key: $0, value: d[$0] ?? NSNull(), segs: segs + [.key($0)])
            }
            return TreeNode(label: key, segs: segs, value: value, children: kids)
        }
        // Lists of text are edited in place as one row (StringListField).
        if let a = value as? [Any], isStringList(a) {
            return TreeNode(label: key, segs: segs, value: value, children: nil)
        }
        if let a = value as? [Any] {
            let kids = a.enumerated().map {
                TreeNode.build(key: "[\($0.offset)]", value: $0.element, segs: segs + [.idx($0.offset)])
            }
            return TreeNode(label: key, segs: segs, value: value, children: kids)
        }
        return TreeNode(label: key, segs: segs, value: value, children: nil)
    }
}

struct NodeRow: View {
    @AppStorage("maskSecrets", store: AppSettings.defaults) private var maskSecrets = true
    let node: TreeNode
    let filePath: String
    let editable: Bool
    let mutate: ((inout [String: Any]) -> Void) -> Void
    var addContext: AddSettingContext? = nil
    var keyLookup: DocsCatalog.KeyLookup? = nil
    var fallbackDocsURL: URL? = nil
    @Environment(\.layerNotes) private var layerNotes
    @State private var draft: String = ""
    @State private var numberProblem: String?

    private var keyPath: [String]? {
        let keys = node.segs.compactMap { if case .key(let k) = $0 { return k }; return nil }
        return keys.count == node.segs.count ? keys : nil
    }

    private func resolvedDoc() -> DocsCatalog.KeyDoc? {
        let keys = node.segs.compactMap { if case .key(let k) = $0 { return k }; return nil }
        if let keyLookup { return keyLookup.doc(for: keys) }
        return DocsCatalog.keyDoc(filePath: filePath, keyPath: keys)
    }

    var body: some View {
        let doc = resolvedDoc()
        let pathText = pathLabel(node.segs)
        let directDocsURL = doc?.docsURL ?? (node.segs.count == 1 ? fallbackDocsURL : nil)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(Secrets.displayText(node.label, masking: maskSecrets))
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                if let doc {
                    KeyDocButton(doc: doc)
                    DefaultBadge(spec: doc.spec)
                    if doc.isInternalState {
                        Text(L("Internal"))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                    }
                }
                Spacer(minLength: 0)
                if let url = directDocsURL {
                    KeyDocsLink(url: url)
                }
                if let addContext, let keyPath, node.value is [String: Any], addContext.hasChildren(for: keyPath) {
                    AddChildSettingButton(prefix: keyPath, catalog: addContext.catalog,
                                          isDefined: addContext.isDefined, add: addContext.add)
                }
                if editable, let doc, doc.spec != nil, keyPath != nil {
                    ResetToDefaultButton(spec: doc.spec) {
                        mutate { r in removeAt(&r, node.segs) }
                    }
                }
            }
            if let doc {
                Text(doc.attributedSummary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if node.segs.count == 1 {
                Text(L("Undocumented or internal key."))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            if let keyPath, !layerNotes.isEmpty, let note = layerNotes[keyPath.joined(separator: ".")] {
                LayerNoteView(note: note)
            }
            valueView(doc: doc, pathText: pathText)
                .padding(.top, 4)
        }
        .padding(.vertical, 5)
        .onAppear { draft = scalarText(node.value) }
    }

    @ViewBuilder
    private func valueView(doc: DocsCatalog.KeyDoc?, pathText: String) -> some View {
        let v = node.value
        if maskSecrets && Secrets.isSensitive(v, path: pathText), !(v is String) {
            Text(Secrets.maskedValue).font(.system(size: 13, design: .monospaced))
        } else if isBool(v) {
            Toggle(Secrets.displayText(pathText, masking: maskSecrets), isOn: Binding(
                get: { (v as? NSNumber)?.boolValue ?? false },
                set: { n in mutate { r in setAt(&r, node.segs, n) } }
            ))
            .toggleStyle(.switch).controlSize(.small).labelsHidden()
            .disabled(!editable)
        } else if let list = v as? [Any], isStringList(list) {
            StringListField(label: pathText, values: list.compactMap { $0 as? String },
                            doc: doc, editable: editable) { updated in
                mutate { r in setAt(&r, node.segs, updated) }
            }
        } else if v is NSNull {
            Text("null").font(.system(size: 13, design: .monospaced)).foregroundStyle(.secondary)
        } else if let s = v as? String {
            if maskSecrets && Secrets.isSensitive(s, path: pathText) {
                SecretValueRow(value: s, editable: editable) { n in
                    mutate { r in setAt(&r, node.segs, n) }
                }
            } else {
                SettingChoiceField(label: Secrets.displayText(pathText, masking: maskSecrets),
                                   doc: doc,
                                   text: Binding(
                                       get: { s },
                                       set: { n in mutate { r in setAt(&r, node.segs, n) } }
                                   ))
                .disabled(!editable)
            }
        } else if let n = v as? NSNumber {
            TextField(Secrets.displayText(pathText, masking: maskSecrets), text: Binding(
                get: { n.stringValue },
                set: { txt in
                    guard let v = NodeRow.parseNumber(txt) else { return }
                    if let problem = doc?.spec?.rangeProblem((v as? NSNumber)?.doubleValue ?? 0) {
                        numberProblem = problem
                        return
                    }
                    numberProblem = nil
                    mutate { r in setAt(&r, node.segs, v) }
                }
            ))
            .font(.system(size: 13, design: .monospaced))
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 140)
            .disabled(!editable)
            if let numberProblem {
                Text(numberProblem).font(.caption).foregroundStyle(.red)
            }
        } else {
            Text(DiffEngine.display(v))
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    /// Int only when the value is finite, integral and in Int64 range;
    /// everything else stays a Double. `Int(d)` would trap on "1e300"/"inf".
    static func parseNumber(_ txt: String) -> Any? {
        if let integer = Int(txt) { return integer }
        guard let d = Double(txt), d.isFinite else { return nil }
        return d
    }

    private func scalarText(_ v: Any) -> String {
        switch v {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return ""
        }
    }
}

/// Masked value with reveal + copy + edit.
struct SecretValueRow: View {
    let value: String
    let editable: Bool
    let onChange: @MainActor (String) -> Void
    @State private var revealed = false

    var body: some View {
        HStack(spacing: 6) {
            if revealed {
                TextField(L("Secret value"), text: Binding(get: { value }, set: { n in
                    MainActor.assumeIsolated { onChange(n) }
                }))
                    .font(.system(size: 13, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 320)
                    .disabled(!editable)
            } else {
                Text("••••••••")
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Button { revealed.toggle() } label: {
                Image(systemName: revealed ? "eye.slash" : "eye")
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.borderless).foregroundStyle(.secondary)
            .help(revealed ? L("Hide value") : L("Reveal value"))
            .accessibilityLabel(revealed ? L("Hide value") : L("Reveal value"))
            .accessibilityIdentifier("reveal-secret")
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.borderless).foregroundStyle(.secondary)
            .help(L("Copy value"))
            .accessibilityLabel(L("Copy value"))
        }
    }
}
