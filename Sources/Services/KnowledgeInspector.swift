import Foundation

@MainActor enum KnowledgeInspector {
    private static let skillNameRegex = try! NSRegularExpression(pattern: "^[a-z0-9]+(?:-[a-z0-9]+)*$")
    private static let importsRegex = try! NSRegularExpression(pattern: #"(?m)(?:^|\s)@([^\s`<>()]+)"#)
    private static let resourceRefsRegex = try! NSRegularExpression(pattern: #"(?:\]\(([^)\s]+)\)|\b((?:scripts|references|assets|examples)/[^\s`<>()]+))"#)

    static func build(context: AnalysisContext, agents: [Agent], configuration: ConfigurationAnalysis,
                      read: (String) -> String?) -> KnowledgeAnalysis {
        DiscoveryTree.withCache {
            buildCached(context: context, agents: agents, configuration: configuration, read: read)
        }
    }

    private static func buildCached(context: AnalysisContext, agents: [Agent], configuration: ConfigurationAnalysis,
                                    read: (String) -> String?) -> KnowledgeAnalysis {
        var output = KnowledgeAnalysis()
        let root = context.projectRoot
        let cwd = context.workingDirectory.isEmpty ? root : context.workingDirectory
        guard let directories = root.isEmpty ? [] : ConfigurationResolver.ancestors(root: root, directory: cwd) else {
            output.notices.append("The working directory must be inside the selected project."); return output
        }
        let familyAgents = agents.filter {
            $0.id.components(separatedBy: "::").first == context.agentID && ($0.projectRoot == nil || $0.projectRoot == root)
        }
        // Pre-index consumers per file path once: O(total files) instead of O(skills × agents × files).
        var consumersByPath: [String: Set<String>] = [:]
        for agent in agents {
            let shortName = agent.name.components(separatedBy: " (").first ?? agent.name
            for file in agent.files where file.role == .skills {
                consumersByPath[file.path, default: []].insert(shortName)
            }
        }
        var canonicalCache: [String: String?] = [:]
        func cachedCanonical(_ p: String) -> String? {
            if let hit = canonicalCache[p] { return hit }
            let val = AppPaths.canonicalPath(p)
            canonicalCache[p] = val
            return val
        }
        var seen = Set<String>()
        for file in familyAgents.flatMap(\.files) where file.exists && file.role == .skills {
            guard seen.insert(file.path).inserted, seen.count <= 1_000, let text = read(file.path) else { continue }
            let folder = DiscoveryTree.parent(file.path) ?? (file.path as NSString).deletingLastPathComponent
            let folderName = URL(fileURLWithPath: folder).lastPathComponent
            let local = !root.isEmpty && file.path.hasPrefix(root + "/")
            let markers = ["/.agents/skills/", "/.claude/skills/", "/.gemini/skills/", "/.opencode/skills/"]
            if local, let marker = markers.first(where: { file.path.contains($0) }), let range = file.path.range(of: marker) {
                let declaring = String(file.path[..<range.lowerBound])
                if cwd != declaring && !cwd.hasPrefix(declaring + "/") { continue }
            }
            let parsed = Frontmatter.parse(text)
            let header = parsed.header
            let name = header?.name ?? folderName
            var issues: [String] = []
            if let issue = parsed.issue { issues.append(issue) }
            if header == nil { issues.append("A skill requires YAML frontmatter with name and description.") }
            if name.count > 64 || skillNameRegex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) == nil {
                issues.append("Skill name must use lowercase letters, digits and single hyphens, up to 64 characters.")
            }
            if header?.name != nil, name != folderName { issues.append("Skill name differs from its folder name.") }
            if header?.description?.isEmpty != false || (header?.description?.count ?? 0) > 1_024 { issues.append("Skill description is missing or exceeds 1,024 characters.") }
            var lineBreaks = 0
            for b in parsed.body.utf8 where b == 0x0A {
                lineBreaks += 1
                if lineBreaks >= 500 { break }
            }
            if lineBreaks >= 500 { issues.append("Consider moving long instructions into referenced resources.") }
            let tree = DiscoveryTree.scan(root: folder)
            if tree.truncated { issues.append("Package inspection reached its traversal limit.") }
            if tree.skippedLinks > 0 { issues.append("Package contains links that were not traversed.") }
            var resources: [KnowledgeResource] = []
            var resourcePaths = Set<String>()
            for resPath in tree.files where resPath != file.path {
                guard resources.count < 500 else { break }
                resourcePaths.insert(resPath)
                resources.append(KnowledgeResource(path: resPath, name: String(resPath.dropFirst(folder.count + 1)), state: "Available"))
            }
            for ref in references(in: parsed.body, importsOnly: false).prefix(500) {
                let path = DiscoveryTree.join(folder, ref)
                guard !resourcePaths.contains(path) else { continue }
                let safe = safeReference(ref, base: folder, boundary: folder, canonical: cachedCanonical)
                let finalPath = safe ?? path
                resourcePaths.insert(path)
                resources.append(.init(path: finalPath, name: ref, state: safe == nil ? "Outside scope" :
                    FileManager.default.fileExists(atPath: safe!) ? "Available" : "Missing"))
            }
            let consumers = (consumersByPath[file.path] ?? []).sorted()
            let plugin = SkillGrouping.isPlugin(path: file.path)
            let system = file.readOnly && !plugin
            var metadata: [String: String] = [:]
            if let header {
                metadata["License"] = header.license
                metadata["Compatibility"] = header.compatibility
                metadata["Allowed tools"] = header.allowedTools?.values.joined(separator: ", ")
                metadata["User invocable"] = header.userInvocable.map { String($0) }
                metadata["Automatic invocation disabled"] = header.disableModelInvocation.map { String($0) }
            }
            metadata = metadata.mapValues { Secrets.displayText($0, masking: true) }
            let rank = context.agentID == "claude-code" ? (system ? 40 : plugin ? 10 : local ? 20 : 30) : (system ? 5 : plugin ? 10 : local ? 30 : 20)
            let bodyPreview = parsed.body.count > 20_000 ? String(parsed.body.prefix(20_000)) : parsed.body
            output.skills.append(.init(path: file.path, name: Secrets.displayText(name, masking: true),
                description: Secrets.displayText(header?.description ?? "", masking: true), metadata: metadata, consumers: consumers,
                state: plugin ? "Activation not verified" : header?.disableModelInvocation == true ? "Manual invocation" : "Discovered",
                readOnly: file.readOnly, issues: issues, resources: resources, bytes: text.utf8.count,
                body: Secrets.maskText(bodyPreview, format: .markdown, masking: true),
                rank: rank + (file.path.contains("/.agents/skills/") && context.agentID == "gemini-cli" ? 1 : 0)))
        }
        let groups = Dictionary(grouping: output.skills.indices, by: { output.skills[$0].name })
        for indices in groups.values where indices.count > 1 {
            let highest = indices.map { output.skills[$0].rank }.max()!
            let winners = indices.filter { output.skills[$0].rank == highest }
            for index in indices {
                if context.agentID == "codex" {
                    output.skills[index].issues.append("Duplicate name: Codex can expose both skills; definitions are not merged.")
                } else if ["claude-code", "gemini-cli"].contains(context.agentID), winners.count == 1 {
                    output.skills[index].state = index == winners[0] ? "Preferred by scope" : "Shadowed by scope"
                } else { output.skills[index].issues.append("Duplicate name: precedence is not established for this client and scope.") }
            }
        }
        if seen.count > 1_000 { output.notices.append("Skill inspection limited to 1,000 packages.") }
        output.skills.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        let configuredLimit = configuration.settings.first { $0.key == ["project_doc_max_bytes"] }.flatMap { Int($0.value) }
        let byteLimit = context.agentID == "codex" ? min(2_000_000, max(0, configuredLimit ?? 32_768)) : 2_000_000
        func configuredStrings(_ key: [String]) -> [String] {
            guard let value = configuration.settings.first(where: { $0.key == key })?.value else { return [] }
            if let data = value.data(using: .utf8), let strings = try? JSONSerialization.jsonObject(with: data) as? [String] { return strings }
            return [value]
        }
        let exclusions = context.agentID == "claude-code" ? configuredStrings(["claudeMdExcludes"]) : []
        let claudeMode = context.agentID == "claude-code" ? claudeInstructionFiles(configuration, version: context.version) : nil
        let managedOnly = claudeMode == .managedOnly
        let managedOnlyReason = "Project instructions is managed-only: only managed CLAUDE.md and auto memory load at launch."
        var consumed = 0
        var instructionSeen = Set<String>()
        func add(_ path: String, state: String = "Candidate", reason: String = "", boundary: String, importedBy: String? = nil, depth: Int = 0, canExclude: Bool = true) {
            guard output.instructions.count < 100 else { return }
            guard let canonicalTarget = AppPaths.canonicalPath(path), let canonicalBoundary = AppPaths.canonicalPath(boundary),
                  canonicalTarget.hasPrefix(canonicalBoundary + "/") else {
                output.instructions.append(.init(path: path, state: "Outside scope", reason: "Instruction path leaves its allowed root.", bytes: 0, includedBytes: 0, text: "", importedBy: importedBy)); return
            }
            if canExclude && exclusions.contains(where: { KnowledgeGlob.matches(path, pattern: $0) == true || KnowledgeGlob.matches(canonicalTarget, pattern: $0) == true }) {
                output.instructions.append(.init(path: path, state: "Excluded", reason: "Matched claudeMdExcludes.", bytes: 0, includedBytes: 0, text: "", importedBy: importedBy)); return
            }
            guard let text = read(path) else {
                if importedBy != nil { output.instructions.append(.init(path: path, state: "Missing", reason: "Referenced instruction was not read.", bytes: 0, includedBytes: 0, text: "", importedBy: importedBy)) }
                return
            }
            let canonical = AppPaths.canonicalPath(path) ?? path
            guard instructionSeen.insert(canonical).inserted else {
                output.instructions.append(.init(path: path, state: "Already included", reason: "Repeated reference or import cycle.", bytes: 0, includedBytes: 0, text: "", importedBy: importedBy)); return
            }
            let parsed = Frontmatter.parse(text)
            var status = state
            var explanation = reason
            // A setting-driven exclusion stands; only path-scoped rules still load on demand.
            let fixed = state == "Excluded"
            if let issue = parsed.issue, !fixed { status = "Unresolved"; explanation = issue }
            let patterns = parsed.header?.paths?.values ?? parsed.header?.globs?.values ?? parsed.header?.applyTo?.values.flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } } ?? []
            if !patterns.isEmpty && (!fixed || path.contains("/rules/")) {
                if context.targetFile.isEmpty { status = "Conditional"; explanation = "Path-scoped instructions need a target file." }
                else {
                    let matches = patterns.map { KnowledgeGlob.matches(context.targetFile, pattern: $0) }
                    status = matches.contains(true) ? "Candidate" : matches.contains(nil) ? "Conditional" : "Not applicable"
                    explanation = "Path patterns: " + patterns.joined(separator: ", ")
                }
            }
            if parsed.header?.alwaysApply == false && patterns.isEmpty && !fixed { status = "Conditional"; explanation = "Manual or model-selected rule." }
            let bytes = text.utf8.count
            let eligible = !["Not applicable", "Replaced", "Unresolved", "Outside scope", "Excluded", "Not loaded"].contains(status)
            let included = eligible ? min(bytes, max(0, byteLimit - consumed)) : 0
            if eligible && included < bytes { status = "Truncated"; explanation = "Instruction byte budget reached." }
            consumed += included
            output.instructions.append(.init(path: path, state: status, reason: explanation, bytes: bytes, includedBytes: included,
                text: Secrets.maskText(String(text.prefix(20_000)), format: .markdown, masking: true), importedBy: importedBy))
            // Claude Code documents at most four import hops; the other clients keep the previous five-level cap.
            let claudeHops = context.agentID == "claude-code"
            guard included > 0, depth < 5 || claudeHops, ["claude-code", "gemini-cli", "copilot-cli", "antigravity"].contains(context.agentID) else { return }
            for ref in references(in: parsed.body, importsOnly: true).prefix(100) {
                guard output.instructions.count < 100 else { break }
                guard let target = safeReference(ref, base: (path as NSString).deletingLastPathComponent, boundary: boundary) else {
                    output.instructions.append(.init(path: ref, state: "Outside scope", reason: "External import is shown but was not read.",
                        bytes: 0, includedBytes: 0, text: "", importedBy: path)); continue
                }
                if claudeHops && depth >= claudeImportHops {
                    output.instructions.append(.init(path: target, state: "Not loaded", reason: "Import depth limit reached: Claude Code follows at most four hops.",
                        bytes: 0, includedBytes: 0, text: "", importedBy: path)); continue
                }
                add(target, boundary: boundary, importedBy: path, depth: depth + 1)
            }
        }
        let user = AgentCatalog.root(for: context.agentID)
        if context.agentID == "claude-code" {
            // Managed memory loads before user/project memory, including in managed-only mode.
            // Unlike other CLAUDE.md files, claudeMdExcludes cannot exclude this policy file.
            let managed = AppPaths.systemPath("/Library/Application Support/ClaudeCode")
            let inlineSources = configuration.context == context ? configuration.sources.filter { source in
                guard source.label == "Managed", !["Missing", "Excluded"].contains(source.state), source.tree?["claudeMd"] != nil else { return false }
                return source.path == managed + "/managed-settings.json" ||
                    ((source.path as NSString).deletingLastPathComponent == managed + "/managed-settings.d" && source.path.hasSuffix(".json"))
            } : []
            let coexist = inlineSources.contains { $0.tree?["claudeMd"] is String } && read(managed + "/CLAUDE.md") != nil
            let coexistReason = "Managed CLAUDE.md and inline claudeMd coexist. Their relative order and combined activation are not established; both are conditional."
            let managedStart = output.instructions.count
            add(managed + "/CLAUDE.md", state: coexist ? "Conditional" : "Candidate",
                reason: coexist ? coexistReason : "Managed instructions are read before user and project instructions.",
                boundary: managed, canExclude: false)
            if coexist {
                // Imports share their parent's uncertain activation; they must
                // not enter the counted budget through the recursive default.
                for index in managedStart..<output.instructions.count
                    where ["Candidate", "Truncated", "Conditional"].contains(output.instructions[index].state) {
                    output.instructions[index].state = "Conditional"
                    output.instructions[index].reason = coexistReason
                }
                output.notices.append(coexistReason)
            }
            for source in inlineSources {
                guard output.instructions.count < 100 else { break }
                let text = source.tree?["claudeMd"] as? String
                var state = source.state == "Applied" && inlineSources.count == 1 ? (coexist ? "Conditional" : "Candidate") : "Unresolved"
                var reason = state == "Unresolved" ? "Managed claudeMd composition is unresolved. " + source.reason :
                    coexist ? coexistReason : "Observed Managed setting claudeMd; instructions load before user and project instructions. Session loading is not verified."
                let inside = AppPaths.canonicalPath(source.path).flatMap { path in
                    AppPaths.canonicalPath(managed).map { path.hasPrefix($0 + "/") }
                } == true
                if !inside { state = "Outside scope"; reason = "Managed claudeMd source leaves its allowed root." }
                else if text == nil { state = "Unresolved"; reason = "Managed claudeMd must be a string." }
                let bytes = text?.utf8.count ?? 0
                let included = ["Candidate", "Conditional"].contains(state) ? min(bytes, max(0, byteLimit - consumed)) : 0
                if state == "Candidate" && included < bytes { state = "Truncated"; reason = "Instruction byte budget reached." }
                consumed += included
                output.instructions.append(.init(path: source.path, state: state, reason: reason, bytes: bytes, includedBytes: included,
                    text: inside ? Secrets.maskText(String((text ?? "").prefix(20_000)), format: .markdown, masking: true) : "",
                    importedBy: nil, keyPath: ["claudeMd"]))
                // The memory reference does not establish expansion rules or a base directory for inline imports.
                if let text, !references(in: text, importsOnly: true).isEmpty {
                    output.notices.append("Import expansion for inline managed claudeMd is unresolved; referenced files were not read.")
                }
            }
            if configuration.context != context { output.notices.append("Inline managed instructions were not inspected because the configuration belongs to another context.") }
        }
        if context.agentID == "codex" {
            for directory in [user] + directories {
                var names = ["AGENTS.override.md", "AGENTS.md"]
                if let array = configuration.settings.first(where: { $0.key == ["project_doc_fallback_filenames"] })?.value,
                   let data = array.data(using: .utf8), let fallback = try? JSONSerialization.jsonObject(with: data) as? [String] {
                    names += fallback.filter { !$0.contains("/") && !$0.contains("\\") && $0 != ".." }
                }
                let present = names.filter { read(directory + "/" + $0)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
                for (index, name) in present.enumerated() {
                    add(directory + "/" + name, state: index == 0 ? "Candidate" : "Replaced",
                        reason: index == 0 ? "First nonempty instruction file in this directory." : "An override or earlier filename takes precedence.",
                        boundary: directory == user ? user : root)
                }
            }
        } else {
            let name = context.agentID == "claude-code" ? "CLAUDE.md" : ["gemini-cli", "antigravity"].contains(context.agentID) ? "GEMINI.md" : "AGENTS.md"
            let geminiNames = configuredStrings(["context", "fileName"])
            let names: [String]
            if context.agentID == "antigravity" {
                names = ["AGENTS.md", name]
            } else if context.agentID == "gemini-cli", !geminiNames.isEmpty {
                names = geminiNames.filter { !$0.contains("/") && !$0.contains("\\") && $0 != ".." }
            } else {
                names = [name]
            }
            if context.agentID == "antigravity" {
                let home = AppPaths.expand("~/.gemini")
                for name in names { add(home + "/" + name, boundary: home) }
            } else if context.agentID == "copilot-cli" {
                add(user + "/copilot-instructions.md", boundary: user)
                output.notices.append("Copilot CLI combines instruction sources without a general precedence order.")
            } else { for name in names { add(user + "/" + name, state: managedOnly ? "Excluded" : "Candidate", reason: managedOnly ? managedOnlyReason : "", boundary: user) } }
            // Claude Code: AGENTS.md and .claude/AGENTS.md per directory, after that directory's CLAUDE files
            // (memory docs, "Project instructions"). Only the CLAUDE files from the project root down are observed.
            let agentsFiles = claudeMode == nil ? [] : directories.flatMap { [$0 + "/AGENTS.md", $0 + "/.claude/AGENTS.md"] }.filter { read($0) != nil }
            let claudeFiles = claudeMode == nil ? false : directories.contains { directory in
                ["/CLAUDE.md", "/.claude/CLAUDE.md", "/CLAUDE.local.md"].contains { read(directory + $0) != nil }
            }
            var agentsPlacement: (state: String, reason: String, inline: Bool)?
            switch claudeMode {
            case nil: agentsPlacement = nil
            case .claudeOrAgents?:
                agentsPlacement = claudeFiles
                    ? ("Replaced", "A CLAUDE.md, .claude/CLAUDE.md or CLAUDE.local.md in the working folder or above takes precedence over AGENTS.md.", false)
                    : ("Candidate", "No CLAUDE.md, .claude/CLAUDE.md or CLAUDE.local.md in the working folder or above: Claude Code reads AGENTS.md instead.", true)
                if !claudeFiles && !agentsFiles.isEmpty {
                    output.notices.append("Claude Code reads AGENTS.md because no CLAUDE file was found from the project root to the working folder. Folders above the project root are not inspected.")
                }
            case .claudeAndAgents?: agentsPlacement = ("Candidate", "Project instructions is claude-md-and-agents-md: AGENTS.md loads after this folder's CLAUDE files.", true)
            case .claudeOnly?: agentsPlacement = ("Excluded", "Project instructions is claude-md: AGENTS.md is not read.", false)
            case .managedOnly?: agentsPlacement = ("Excluded", managedOnlyReason, false)
            case .unsupportedVersion?: agentsPlacement = ("Excluded", "Reading AGENTS.md directly requires Claude Code 2.1.277 or later.", false)
            case .unresolved?:
                agentsPlacement = ("Conditional", "The Project instructions value is not documented or differs between plugin IDs; confirm it in /config.", true)
                if !agentsFiles.isEmpty { output.notices.append("Claude Code's Project instructions setting could not be resolved; AGENTS.md is shown as conditional.") }
            }
            for directory in directories {
                let claudeState = managedOnly ? "Excluded" : "Candidate", claudeReason = managedOnly ? managedOnlyReason : ""
                for name in names { add(directory + "/" + name, state: claudeState, reason: claudeReason, boundary: root) }
                if context.agentID == "claude-code" {
                    add(directory + "/.claude/CLAUDE.md", state: claudeState, reason: claudeReason, boundary: root)
                    add(directory + "/CLAUDE.local.md", state: claudeState, reason: claudeReason, boundary: root)
                    if let placement = agentsPlacement, placement.inline {
                        for path in [directory + "/AGENTS.md", directory + "/.claude/AGENTS.md"] where agentsFiles.contains(path) {
                            add(path, state: placement.state, reason: placement.reason, boundary: root)
                        }
                    }
                }
                if context.agentID == "copilot-cli" {
                    for relative in [".github/copilot-instructions.md", "CLAUDE.md", ".claude/CLAUDE.md", "GEMINI.md"] { add(directory + "/" + relative, boundary: root) }
                }
            }
            // Files the client does not read are listed after the chain; one already imported keeps its import row.
            if let placement = agentsPlacement, !placement.inline {
                for path in agentsFiles where !instructionSeen.contains(AppPaths.canonicalPath(path) ?? path) {
                    add(path, state: placement.state, reason: placement.reason, boundary: root)
                }
            }
            for file in familyAgents.flatMap(\.files) where file.role == .instructions && file.exists {
                if file.path.contains("/rules/") || file.path.contains("/instructions/") {
                    let local = !root.isEmpty && file.path.hasPrefix(root + "/")
                    add(file.path, state: managedOnly ? "Excluded" : "Conditional",
                        reason: managedOnly ? managedOnlyReason : "Activation depends on the client's rule discovery.",
                        boundary: local ? root : (file.path as NSString).deletingLastPathComponent)
                }
            }
        }
        if context.agentID == "opencode", !root.isEmpty {
            for pattern in configuredStrings(["instructions"]) {
                if pattern.contains("*") || pattern.contains("?") {
                    for path in DiscoveryTree.projectFolders(root: root).files where KnowledgeGlob.matches(String(path.dropFirst(root.count + 1)), pattern: pattern) == true {
                        add(path, reason: "Configured instruction pattern.", boundary: root)
                    }
                } else if let path = safeReference(pattern, base: root, boundary: root) {
                    add(path, reason: "Configured instruction file.", boundary: root)
                } else { output.notices.append("An external instruction reference was not read.") }
            }
        }
        if output.instructions.count >= 100 { output.notices.append("Instruction inspection limited to 100 entries.") }
        output.notices.append("Instruction order and candidate status do not confirm what a model actually loaded. Previews are capped at 20,000 characters.")
        return output
    }
    /// Claude Code memory docs: "a maximum depth of four hops" for `@` imports.
    static let claudeImportHops = 4
    /// Built-in plugin that reads AGENTS.md; `agents-md@builtin` is its ID before Claude Code 2.1.285.
    static let claudeAgentsPluginIDs = ["cc-plugin-agents-md@builtin", "agents-md@builtin"]
    enum ClaudeInstructionFiles: Equatable { case claudeOrAgents, claudeAndAgents, claudeOnly, managedOnly, unsupportedVersion, unresolved }
    /// "Project instructions" (`pluginConfigs.<plugin>.options.instructionFiles`). Project and local
    /// entries arrive already `Excluded` from `SettingMerger`; 2.1.285+ reads either plugin ID.
    static func claudeInstructionFiles(_ configuration: ConfigurationAnalysis, version: String) -> ClaudeInstructionFiles {
        guard ConfigurationResolver.version(version, atLeast: "2.1.277") else { return .unsupportedVersion }
        let ids = ConfigurationResolver.version(version, atLeast: "2.1.285") ? claudeAgentsPluginIDs : ["agents-md@builtin"]
        let values = Set(ids.compactMap { id in
            configuration.settings.first { $0.key == ["pluginConfigs", id, "options", "instructionFiles"] &&
                ["Estimated", "Conditional"].contains($0.state) && $0.value != "—" }?.value
        })
        guard values.count <= 1 else { return .unresolved }
        switch values.first {
        case nil, "claude-md-or-agents-md"?: return .claudeOrAgents
        case "claude-md-and-agents-md"?: return .claudeAndAgents
        case "claude-md"?: return .claudeOnly
        case "managed-only"?: return .managedOnly
        default: return .unresolved
        }
    }
    static func safeReference(_ reference: String, base: String, boundary: String) -> String? {
        safeReference(reference, base: base, boundary: boundary, canonical: AppPaths.canonicalPath)
    }

    private static func safeReference(_ reference: String, base: String, boundary: String,
                                      canonical: (String) -> String?) -> String? {
        guard !reference.contains("://"), !reference.hasPrefix("~"), !reference.hasPrefix("/"),
              let root = canonical(boundary),
              let target = canonical((base as NSString).appendingPathComponent(reference)), target.hasPrefix(root + "/") else { return nil }
        return target
    }

    static func references(in text: String, importsOnly: Bool) -> [String] {
        if importsOnly {
            guard text.utf8.contains(UInt8(ascii: "@")) else { return [] }
        } else {
            let hasLinkOrAsset = Linter.containsBytes(text, "](")
                || Linter.containsBytes(text, "scripts/")
                || Linter.containsBytes(text, "references/")
                || Linter.containsBytes(text, "assets/")
                || Linter.containsBytes(text, "examples/")
            guard hasLinkOrAsset else { return [] }
        }
        var text = text
        if importsOnly && (Linter.containsBytes(text, "```") || Linter.containsBytes(text, "~~~")) {
            var fenced = false
            text = text.components(separatedBy: "\n").compactMap { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { fenced.toggle(); return nil }
                return fenced ? nil : line
            }.joined(separator: "\n")
        }
        let regex = importsOnly ? importsRegex : resourceRefsRegex
        let ns = text as NSString
        var seen = Set<String>()
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            for index in 1..<match.numberOfRanges where match.range(at: index).location != NSNotFound {
                let value = ns.substring(with: match.range(at: index))
                if value.contains("://") || value.hasPrefix("#") { return nil }
                guard let reference = value.components(separatedBy: "#").first, seen.insert(reference).inserted else { return nil }
                return reference
            }
            return nil
        }
    }
}
