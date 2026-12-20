import Foundation

/// Inline documentation: what a config file is for, and what each known
/// key does (with accepted values). English is primary; `*ES` fields hold
/// the Spanish text shown when the app language is Spanish.
enum DocsCatalog {

    struct FileDoc {
        let title: String
        let body: String
        let docsURL: URL?
        var titleES: String? = nil
        var bodyES: String? = nil
        /// Concise 2–5 word purpose shown under each file tab in the agent strip.
        var shortPurpose: String? = nil
        var shortPurposeES: String? = nil

        @MainActor var localizedTitle: String { Loc.shared.lang == .es ? (titleES ?? title) : title }
        @MainActor var localizedBody: String { Loc.shared.lang == .es ? (bodyES ?? body) : body }
        @MainActor var localizedShortPurpose: String {
            Loc.shared.lang == .es
                ? (shortPurposeES ?? titleES ?? shortPurpose ?? title)
                : (shortPurpose ?? title)
        }
    }

    struct KeyDoc {
        let summary: String
        var values: [String: String]?   // value → explanation
        var defaultValue: String?
        var summaryES: String? = nil
        var valuesES: [String: String]? = nil
        /// Official page (ideally the key's own anchor) with the full details.
        var docsURL: URL? = nil
        /// Accepted values from the official reference, when it documents them.
        var spec: SettingSpec? = nil
        /// Internal runtime state (caches, counters, timestamps, migrations)
        /// that users rarely edit manually and can be hidden in the UI.
        var isInternalState: Bool = false

        init(_ s: String, es: String? = nil,
             values: [String: String]? = nil, valuesES: [String: String]? = nil,
             def: String? = nil, docsURL: URL? = nil, spec: SettingSpec? = nil,
             internalState: Bool = false) {
            summary = s; summaryES = es
            self.values = values; self.valuesES = valuesES
            defaultValue = def
            self.docsURL = docsURL
            self.spec = spec
            self.isInternalState = internalState
        }

        @MainActor var localizedSummary: String { Loc.shared.lang == .es ? (summaryES ?? summary) : summary }
        /// Summary without Markdown code ticks, for native tooltips and VoiceOver.
        @MainActor var plainSummary: String {
            let text = localizedSummary
            return text.utf8.contains(0x60) ? text.replacingOccurrences(of: "`", with: "") : text
        }
        /// Summary rendered as inline Markdown so `code` spans show as code.
        @MainActor var attributedSummary: AttributedString {
            DocsCatalog.cachedAttributedSummary(localizedSummary)
        }
        @MainActor var localizedValues: [String: String]? {
            Loc.shared.lang == .es ? (valuesES ?? values) : values
        }

        /// Values to offer in a picker or suggestion menu: the reference's
        /// options, plus curated examples unless the list is closed.
        var suggestedValues: [String] {
            let options = spec?.options ?? []
            if spec?.isEnum == true { return options }
            return options + (values?.keys.sorted() ?? []).filter { !options.contains($0) }
        }
    }

    // MARK: - File docs

    /// Concise purpose description shown under a file pill in the agent strip.
    @MainActor static func briefPurpose(for file: TrackedFile) -> String {
        if let doc = fileDoc(for: file.path) {
            return doc.localizedShortPurpose
        }
        return L(defaultRolePurpose(file.role))
    }

    private static func defaultRolePurpose(_ role: TrackedRole) -> String {
        switch role {
        case .settings: return "Agent settings"
        case .instructions: return "Agent instructions"
        case .mcp: return "MCP servers"
        case .hooks: return "Lifecycle hooks"
        case .permissions: return "Permission rules"
        case .skills: return "Reusable skill"
        case .agents: return "Custom sub-agent"
        case .plugins: return "Plugin configuration"
        case .state: return "Runtime state"
        case .other: return "Configuration file"
        }
    }

    static func fileDoc(for path: String) -> FileDoc? {
        if let equivalent = OrcaIntegration.equivalentPath(for: path) { return fileDoc(for: equivalent) }
        let home = AppPaths.home
        let name = URL(fileURLWithPath: path).lastPathComponent
        // Home-only files: no project-local equivalent exists for these.
        switch path {
        case "\(home)/.claude.json":
            return .init(
                title: "Claude Code global state",
                body: "Large file maintained by Claude Code holding global state: known projects, history, account metadata and —inside the mcpServers key— user-level MCP servers.\n\nIt changes constantly: watched live but without history.",
                docsURL: URL(string: "https://code.claude.com/docs/en/settings"),
                titleES: "Estado global de Claude Code",
                bodyES: "Archivo grande mantenido por Claude Code con estado global: proyectos conocidos, historial, metadatos de cuenta y —dentro de la clave mcpServers— los servidores MCP a nivel usuario.\n\nCambia constantemente: se vigila en vivo pero sin historial.",
                shortPurpose: "Global state & user MCP",
                shortPurposeES: "Estado global y MCP"
            )
        case "\(home)/Library/Application Support/Antigravity/User/settings.json":
            return .init(
                title: "Antigravity IDE settings",
                body: "IDE interface preferences (VS Code style): theme, font, editor behavior.",
                docsURL: nil,
                titleES: "Ajustes del IDE Antigravity",
                bodyES: "Preferencias de la interfaz del IDE (estilo VS Code): tema, fuente, comportamiento del editor.",
                shortPurpose: "IDE preferences",
                shortPurposeES: "Preferencias del IDE"
            )
        default:
            break
        }
        // Matched by relative suffix, so the same doc applies whether the
        // file lives under the global agent home or a registered project
        // root (Codex/Claude/Gemini/OpenCode local config).
        if let doc = pathSuffixDocs.first(where: { ConfigFileContext.matches(path, suffix: $0.0) })?.1 {
            return doc
        }
        // Patterns by file name
        switch name {
        case "CLAUDE.md":
            return instructionDoc(path: path, product: "Claude", userPath: ".claude/CLAUDE.md",
                                  url: "https://code.claude.com/docs/en/memory")
        case "CLAUDE.local.md":
            return .init(title: "Claude personal project instructions",
                         body: "Personal instructions for this project, layered on top of CLAUDE.md and typically kept out of version control.",
                         docsURL: URL(string: "https://code.claude.com/docs/en/memory"),
                         titleES: "Instrucciones personales de Claude",
                         bodyES: "Instrucciones personales para este proyecto que se suman a CLAUDE.md y normalmente quedan fuera del control de versiones.",
                         shortPurpose: "Personal project rules",
                         shortPurposeES: "Instrucciones personales")
        case "AGENTS.md":
            let isUser = ConfigFileContext.isUserFile(path, relativePath: ".codex/AGENTS.md")
                || ConfigFileContext.isUserFile(path, relativePath: ".gemini/AGENTS.md")
                || ConfigFileContext.isUserFile(path, relativePath: ".config/opencode/AGENTS.md")
            return .init(title: "Agent instructions",
                         body: "Conventions read by compatible agents (Codex, OpenCode, Devin…) when working. The cross-agent equivalent of CLAUDE.md.",
                         docsURL: URL(string: "https://developers.openai.com/codex/guides/agents-md"),
                         titleES: "Instrucciones para agentes",
                         bodyES: "Convenciones leídas por agentes compatibles (Codex, OpenCode, Devin…) al trabajar. Es el equivalente de CLAUDE.md pero cross-agente.",
                         shortPurpose: isUser ? "Global instructions" : "Project instructions",
                         shortPurposeES: isUser ? "Instrucciones globales" : "Instrucciones del proyecto")
        case "AGENTS.override.md":
            return .init(title: "Agent instruction overrides",
                         body: "Higher-priority instructions that supersede AGENTS.md in the same directory when Codex loads agent context.",
                         docsURL: URL(string: "https://developers.openai.com/codex/guides/agents-md"),
                         titleES: "Instrucciones prioritarias",
                         bodyES: "Instrucciones de mayor prioridad que prevalecen sobre AGENTS.md en el mismo directorio cuando Codex carga el contexto.",
                         shortPurpose: "Override instructions",
                         shortPurposeES: "Instrucciones prioritarias")
        case "GEMINI.md":
            return instructionDoc(path: path, product: "Gemini", userPath: ".gemini/GEMINI.md",
                                  url: "https://geminicli.com/docs/cli/gemini-md/")
        case "SKILL.md":
            return .init(title: "Agent skill",
                         body: "A skill packages instructions + resources the agent invokes when its name/trigger matches. The YAML frontmatter defines when it applies.",
                         docsURL: nil,
                         titleES: "Skill de agente",
                         bodyES: "Una skill empaqueta instrucciones + recursos que el agente invoca cuando el nombre/disparador coincide. El frontmatter YAML define cuándo aplica.",
                         shortPurpose: "Reusable skill",
                         shortPurposeES: "Skill reutilizable")
        case "auth.json", "credentials.json", ".credentials.json":
            return .init(title: "Credentials",
                         body: "Agent authentication tokens. Read-only here — edit only through the agent itself (login/logout). Values are shown masked.",
                         docsURL: nil,
                         titleES: "Credenciales",
                         bodyES: "Tokens de autenticación del agente. Solo lectura aquí — edítalo solo a través del agente (login/logout). Los valores se muestran enmascarados.",
                         shortPurpose: "Session credentials",
                         shortPurposeES: "Credenciales de sesión")
        case "installed_plugins.json":
            return .init(title: "Installed plugins",
                         body: "Registry of plugins installed by the agent's manager. Normally agent-maintained; edit only to force a specific plugin.",
                         docsURL: URL(string: "https://code.claude.com/docs/en/plugins"),
                         titleES: "Plugins instalados",
                         bodyES: "Registro de plugins instalados por el gestor del agente. Normalmente lo mantiene el agente; edítalo solo si sabes qué plugin quieres forzar.",
                         shortPurpose: "Installed plugin registry",
                         shortPurposeES: "Plugins instalados")
        case "statusline.sh":
            return .init(title: "Status line",
                         body: "Script feeding the agent's status bar. It must print to stdout; errors here surface as an empty status.",
                         docsURL: URL(string: "https://code.claude.com/docs/en/statusline"),
                         titleES: "Status line",
                         bodyES: "Script que alimenta la barra de estado del agente. Debe imprimir por stdout; errores aquí se ven como status vacío.",
                         shortPurpose: "Status bar script",
                         shortPurposeES: "Script de barra de estado")
        case "gemini-extension.json":
            return .init(title: "Gemini CLI extension manifest",
                         body: "Metadata and capabilities declared by an installed Gemini CLI extension. Inventoried read-only here.",
                         docsURL: URL(string: "https://geminicli.com/docs/extensions/"),
                         titleES: "Manifiesto de extensión de Gemini CLI",
                         bodyES: "Metadatos y capacidades declarados por una extensión instalada de Gemini CLI. Aquí se inventaría en solo lectura.",
                         shortPurpose: "Extension manifest",
                         shortPurposeES: "Manifiesto de extensión")
        default:
            if name.hasSuffix(".mdc") {
                return .init(title: "Cursor / Grok Build rule (.mdc)",
                             body: "Project rule for the Agents Window (.cursor/rules/*.mdc). Its frontmatter (description, globs, alwaysApply) decides when it is attached; plain .md files in .cursor/rules/ are read by the Grok Build Terminal UI for compatibility. Inventoried read-only here.",
                             docsURL: URL(string: "https://docs.grok.com/build/agents-window/rules"),
                             titleES: "Regla de Cursor / Grok Build (.mdc)",
                             bodyES: "Regla de proyecto para Agents Window (.cursor/rules/*.mdc). Su frontmatter (description, globs, alwaysApply) decide cuándo se adjunta; los .md planos en .cursor/rules/ los lee la Terminal UI de Grok Build por compatibilidad. Aquí se inventaría en solo lectura.",
                             shortPurpose: "Scoped agent rule",
                             shortPurposeES: "Regla de instrucciones")
            }
            if path.contains("/.grok/hooks/") && name.hasSuffix(".json") {
                return .init(title: "Grok Build Terminal UI hooks",
                             body: "Lifecycle hooks for Grok Build Terminal UI (~/.grok/hooks/*.json and .grok/hooks/*.json), using PascalCase events (e.g. PreToolUse). Project hooks require workspace trust; Agents Window uses .cursor/hooks.json instead. Hook scripts are inspected, never executed. Inventoried read-only here.",
                             docsURL: URL(string: "https://docs.grok.com/build/agents-window/hooks"),
                             titleES: "Hooks de Grok Build Terminal UI",
                             bodyES: "Hooks de ciclo de vida de Grok Build Terminal UI (~/.grok/hooks/*.json y .grok/hooks/*.json), con eventos en PascalCase (p. ej. PreToolUse). Los hooks de proyecto requieren confianza del workspace; Agents Window usa .cursor/hooks.json. Los scripts se inspeccionan, nunca se ejecutan. Aquí se inventaría en solo lectura.",
                             shortPurpose: "Lifecycle event scripts",
                             shortPurposeES: "Scripts de ciclo de vida")
            }
            if (path.contains("/.grok/rules/") || path.contains("/.cursor/rules/")) && name.hasSuffix(".md") {
                return .init(title: "Grok Build Terminal UI rule",
                             body: "Markdown rule loaded by Grok Build Terminal UI (.grok/rules/*.md, and .cursor/rules/*.md for compatibility). The Agents Window only loads .mdc rules with frontmatter from .cursor/rules/. Inventoried read-only here.",
                             docsURL: URL(string: "https://docs.grok.com/build/agents-window/rules"),
                             titleES: "Regla de Grok Build Terminal UI",
                             bodyES: "Regla Markdown cargada por Grok Build Terminal UI (.grok/rules/*.md, y .cursor/rules/*.md por compatibilidad). Agents Window solo carga reglas .mdc con frontmatter en .cursor/rules/. Aquí se inventaría en solo lectura.",
                             shortPurpose: "Markdown agent rule",
                             shortPurposeES: "Regla de instrucciones")
            }
            if name.hasSuffix(".instructions.md") {
                return .init(title: "Copilot path-specific instructions",
                             body: "Instructions GitHub Copilot applies to files matching the applyTo glob in the frontmatter. Inventoried read-only here.",
                             docsURL: URL(string: "https://docs.github.com/en/copilot/how-tos/configure-custom-instructions/add-repository-instructions"),
                             titleES: "Instrucciones de Copilot por ruta",
                             bodyES: "Instrucciones que GitHub Copilot aplica a los archivos que coinciden con el glob applyTo del frontmatter. Aquí se inventaría en solo lectura.",
                             shortPurpose: "Path-scoped instructions",
                             shortPurposeES: "Instrucciones por ruta")
            }
            if name.hasSuffix(".agent.md") {
                return .init(title: "Custom agent definition",
                             body: "Markdown definition of a custom sub-agent (persona, tools and instructions).",
                             docsURL: nil,
                             titleES: "Definición de subagente",
                             bodyES: "Definición en Markdown de un subagente personalizado (rol, herramientas e instrucciones).",
                             shortPurpose: "Custom sub-agent",
                             shortPurposeES: "Subagente personalizado")
            }
            if name.hasSuffix(".rules") {
                return .init(title: "Permission rules",
                             body: "Lists of allowed/denied command prefixes (the agent's own DSL). Consulted before running shell commands.",
                             docsURL: nil,
                             titleES: "Reglas de permisos",
                             bodyES: "Listas de prefijos de comandos permitidos/denegados (DSL propio del agente). El agente las consulta antes de ejecutar shell commands.",
                             shortPurpose: "Allowed/denied commands",
                             shortPurposeES: "Comandos permitidos/denegados")
            }
            if path.contains("/.codex/") && name.hasSuffix(".config.toml") {
                return .init(title: "Codex named profile",
                             body: "Alternative Codex configuration profile that can be selected per session without changing config.toml.",
                             docsURL: URL(string: "https://developers.openai.com/codex/config-reference"),
                             titleES: "Perfil de Codex",
                             bodyES: "Perfil alternativo de configuración de Codex que puede seleccionarse por sesión sin modificar config.toml.",
                             shortPurpose: "Named config profile",
                             shortPurposeES: "Perfil de configuración")
            }
            if path.contains("/.codex/") && name.hasPrefix("activity-") && name.hasSuffix(".jsonl") {
                return .init(title: "Codex project activity log",
                             body: "Append-only JSONL log written by Codex during sessions. Read-only and excluded from history.",
                             docsURL: nil,
                             titleES: "Registro de actividad de Codex",
                             bodyES: "Registro JSONL escrito por Codex durante las sesiones. Solo lectura y excluido del historial.",
                             shortPurpose: "Activity log",
                             shortPurposeES: "Registro de actividad")
            }
            if path.contains("/.claude/hooks/") || path.contains("/.codex/hooks/") {
                return .init(title: "Hook script",
                             body: "Script triggered by agent lifecycle hooks. Inspected here, never executed by AgentsConfig.",
                             docsURL: nil,
                             titleES: "Script de hook",
                             bodyES: "Script ejecutado por los hooks del ciclo de vida del agente. Aquí se inspecciona, nunca se ejecuta.",
                             shortPurpose: "Lifecycle hook script",
                             shortPurposeES: "Script de hook")
            }
            if path.contains("/.claude/commands/") || path.contains("/.gemini/commands/") || path.contains("/.opencode/commands/") {
                return .init(title: "Custom slash command",
                             body: "Reusable prompt or command template invoked as a slash command inside the agent.",
                             docsURL: nil,
                             titleES: "Comando personalizado",
                             bodyES: "Plantilla reutilizable que se invoca como comando slash dentro del agente.",
                             shortPurpose: "Custom slash command",
                             shortPurposeES: "Comando personalizado")
            }
            if path.contains("/.codex/prompts/") {
                return .init(title: "Codex prompt template",
                             body: "Reusable prompt template stored in ~/.codex/prompts/ for quick invocation.",
                             docsURL: nil,
                             titleES: "Plantilla de prompt",
                             bodyES: "Plantilla de prompt reutilizable guardada en ~/.codex/prompts/ para invocarla rápidamente.",
                             shortPurpose: "Prompt template",
                             shortPurposeES: "Plantilla de prompt")
            }
            if path.contains("/.gemini/policies/") || path.contains("/GeminiCli/policies/") {
                return .init(title: "Gemini CLI policy",
                             body: "TOML policy controlling which tools and actions Gemini CLI allows, prompts for, or blocks.",
                             docsURL: URL(string: "https://geminicli.com/docs/reference/configuration/"),
                             titleES: "Política de Gemini CLI",
                             bodyES: "Política en TOML que controla qué herramientas y acciones permite, pregunta o bloquea Gemini CLI.",
                             shortPurpose: "Tool permission policy",
                             shortPurposeES: "Política de permisos")
            }
            if path.contains("/.claude/agents/") || path.contains("/.codex/agents/")
                || path.contains("/.gemini/agents/") || path.contains("/.opencode/agents/")
                || path.contains("/.cursor/agents/") {
                return .init(title: "Custom sub-agent",
                             body: "Definition of a specialized sub-agent (instructions, model and tools) the main agent can delegate tasks to.",
                             docsURL: nil,
                             titleES: "Subagente personalizado",
                             bodyES: "Definición de un subagente especializado (instrucciones, modelo y herramientas) al que el agente principal puede delegar tareas.",
                             shortPurpose: "Custom sub-agent",
                             shortPurposeES: "Subagente personalizado")
            }
            if path.contains("/.claude/rules/") || path.contains("/.gemini/config/rules/")
                || path.contains("/.agents/rules/") || path.contains("/.agent/rules/")
                || path.contains("/.devin/rules/") || path.contains("/.windsurf/rules/") {
                return .init(title: "Modular instruction rule",
                             body: "Focused rule file loaded alongside main agent instructions.",
                             docsURL: nil,
                             titleES: "Regla de instrucciones",
                             bodyES: "Archivo de reglas modular que se carga junto con las instrucciones principales del agente.",
                             shortPurpose: "Instruction rule",
                             shortPurposeES: "Regla de instrucciones")
            }
            if path.contains("/.gemini/config/workflows/") || path.contains("/.agents/workflows/")
                || path.contains("/.agent/workflows/") || path.contains("/.devin/workflows/")
                || path.contains("/.windsurf/workflows/") || path.contains("/.codeium/windsurf/global_workflows/") {
                return .init(title: "Agent workflow",
                             body: "Step-by-step reusable procedure the agent follows when invoked.",
                             docsURL: nil,
                             titleES: "Flujo de trabajo",
                             bodyES: "Procedimiento reutilizable paso a paso que el agente sigue al invocarlo.",
                             shortPurpose: "Reusable workflow",
                             shortPurposeES: "Flujo de trabajo")
            }
            if path.contains("/ClaudeCode/managed-settings.d/") && name.hasSuffix(".json") {
                return .init(title: "Managed settings drop-in",
                             body: "System-managed Claude Code settings fragment applied by an administrator. Read-only here.",
                             docsURL: URL(string: "https://code.claude.com/docs/en/settings"),
                             titleES: "Ajustes gestionados (fragmento)",
                             bodyES: "Fragmento de ajustes gestionados de Claude Code aplicado por un administrador. Solo lectura aquí.",
                             shortPurpose: "Managed system settings",
                             shortPurposeES: "Ajustes gestionados")
            }
            return nil
        }
    }

    private static func instructionDoc(path: String, product: String, userPath: String, url: String) -> FileDoc {
        if ConfigFileContext.isUserFile(path, relativePath: userPath) {
            return .init(title: product + " global instructions",
                         body: "User-level instructions shared across projects. Project instructions can contribute additional context; actual loading depends on the client and session.",
                         docsURL: URL(string: url),
                         titleES: "Instrucciones globales de " + product,
                         bodyES: "Instrucciones de usuario compartidas entre proyectos. Las instrucciones del proyecto pueden aportar contexto adicional; la carga real depende del cliente y de la sesión.",
                         shortPurpose: "Global instructions",
                         shortPurposeES: "Instrucciones globales")
        }
        return .init(title: product + " project instructions",
                     body: "Instructions for this project or folder. Their scope depends on directory hierarchy and the client's discovery rules; finding this file does not confirm that a session loaded it.",
                     docsURL: URL(string: url),
                     titleES: "Instrucciones de proyecto de " + product,
                     bodyES: "Instrucciones para este proyecto o carpeta. Su alcance depende de la jerarquía de directorios y de las reglas del cliente; encontrar este archivo no confirma que una sesión lo haya cargado.",
                     shortPurpose: "Project instructions",
                     shortPurposeES: "Instrucciones del proyecto")
    }

    /// (relative suffix, doc) pairs — matched against the end of an absolute
    /// path, so the same entry covers both `~/.codex/config.toml` and any
    /// registered project's `.codex/config.toml`. Order matters only where
    /// one suffix could be a tail of another; none of these overlap.
    private static let devinLocalConfig = FileDoc(
        title: "Devin Local settings",
        body: "JSON with comments for Devin Local settings such as permissions, config imports and hooks. Project-local overrides are stored in .devin/config.local.json.",
        docsURL: URL(string: "https://docs.devin.ai/cli/reference/configuration/config-file"),
        titleES: "Ajustes de Devin Local",
        bodyES: "JSON con comentarios para ajustes de Devin Local como permisos, importación de configuraciones y hooks. Las preferencias locales del proyecto se guardan en .devin/config.local.json.",
        shortPurpose: "Permissions, imports & hooks",
        shortPurposeES: "Permisos, imports y hooks"
    )

    private static let pathSuffixDocs: [(String, FileDoc)] = [
        (".claude/settings.json", .init(
            title: "Claude Code settings",
            body: "Configuration applied to Claude Code sessions: default model, tool permissions, hooks, enabled plugins and environment variables.\n\nPrecedence: managed > CLI > local > project > user. Lists and certain keys have specific merge rules.",
            docsURL: URL(string: "https://code.claude.com/docs/en/settings"),
            titleES: "Ajustes de Claude Code",
            bodyES: "Configuración aplicada a las sesiones de Claude Code: modelo por defecto, permisos de herramientas, hooks, plugins activados y variables de entorno.\n\nPrecedencia: sistema gestionado > CLI > local > proyecto > usuario. Las listas y ciertas claves tienen reglas de combinación específicas.",
            shortPurpose: "Model, permissions & hooks",
            shortPurposeES: "Modelo, permisos y hooks"
        )),
        (".claude/settings.local.json", .init(
            title: "Claude Code local overrides",
            body: "Personal overrides layered on top of settings.json for this project — meant to stay out of version control (usually gitignored), so teammates don't inherit them.",
            docsURL: URL(string: "https://code.claude.com/docs/en/settings"),
            titleES: "Overrides locales de Claude Code",
            bodyES: "Ajustes personales que se superponen a settings.json en este proyecto — pensados para quedar fuera del control de versiones (normalmente en .gitignore), así el equipo no los hereda.",
            shortPurpose: "Personal local overrides",
            shortPurposeES: "Ajustes personales locales"
        )),
        (".claude/mcp.json", .init(
            title: "Claude MCP servers (nonstandard)",
            body: "MCP servers for Claude in a nonstandard location. The standard project file is .mcp.json at the project root.",
            docsURL: URL(string: "https://code.claude.com/docs/en/mcp"),
            titleES: "Servidores MCP de Claude (no estándar)",
            bodyES: "Servidores MCP para Claude en una ubicación no estándar. El archivo estándar de proyecto es .mcp.json en la raíz del proyecto.",
            shortPurpose: "Nonstandard MCP servers",
            shortPurposeES: "Servidores MCP (no estándar)"
        )),
        (".claude/plugins/config.json", .init(
            title: "Claude Code plugin config",
            body: "Configuration and state for Claude Code plugins.",
            docsURL: URL(string: "https://code.claude.com/docs/en/plugins"),
            titleES: "Configuración de plugins",
            bodyES: "Configuración y estado de los plugins de Claude Code.",
            shortPurpose: "Plugin configuration",
            shortPurposeES: "Ajustes de plugins"
        )),
        ("Library/Application Support/ClaudeCode/managed-settings.json", .init(
            title: "Claude Code managed settings",
            body: "Enterprise/administrator-managed settings enforced at the system level. Read-only here.",
            docsURL: URL(string: "https://code.claude.com/docs/en/settings"),
            titleES: "Ajustes gestionados de Claude Code",
            bodyES: "Ajustes gestionados por empresa o administrador a nivel de sistema. Solo lectura aquí.",
            shortPurpose: "Managed system settings",
            shortPurposeES: "Ajustes gestionados"
        )),
        ("Library/Application Support/ClaudeCode/managed-mcp.json", .init(
            title: "Claude Code managed MCP servers",
            body: "Enterprise/administrator-managed MCP server configuration at the system level. Read-only here.",
            docsURL: URL(string: "https://code.claude.com/docs/en/mcp"),
            titleES: "Servidores MCP gestionados",
            bodyES: "Servidores MCP gestionados por empresa o administrador a nivel de sistema. Solo lectura aquí.",
            shortPurpose: "Managed MCP servers",
            shortPurposeES: "MCP gestionados"
        )),
        (".mcp.json", .init(
            title: "Project MCP servers",
            body: "Standard Claude Code file for project-scoped MCP servers. Checked into the repo and shared with the team, unlike user-level servers in ~/.claude.json.",
            docsURL: URL(string: "https://code.claude.com/docs/en/mcp"),
            titleES: "Servidores MCP del proyecto",
            bodyES: "Archivo estándar de Claude Code para servidores MCP a nivel de proyecto. Se versiona y se comparte con el equipo, a diferencia de los servidores a nivel usuario en ~/.claude.json.",
            shortPurpose: "Shared project MCP servers",
            shortPurposeES: "Servidores MCP del proyecto"
        )),
        (".codex/config.toml", .init(
            title: "Codex configuration",
            body: "Codex file (TOML): model and reasoning effort, approval policy, sandbox, MCP servers, subagents and hooks.\n\nA project-level copy overrides the user one for the same keys, and is only loaded if the project is trusted.",
            docsURL: URL(string: "https://developers.openai.com/codex/config-reference"),
            titleES: "Configuración de Codex",
            bodyES: "Archivo de Codex (TOML): modelo y esfuerzo de razonamiento, política de aprobación, sandbox, servidores MCP, subagentes y hooks.\n\nUna copia de proyecto sobrescribe la de usuario para las mismas claves, y solo se carga si el proyecto es de confianza.",
            shortPurpose: "Model, sandbox & MCP",
            shortPurposeES: "Modelo, sandbox y MCP"
        )),
        ("etc/codex/config.toml", .init(
            title: "Codex system configuration",
            body: "System-wide Codex configuration managed outside the user home directory. Read-only here.",
            docsURL: URL(string: "https://developers.openai.com/codex/config-reference"),
            titleES: "Configuración del sistema de Codex",
            bodyES: "Configuración global de Codex gestionada a nivel de sistema. Solo lectura aquí.",
            shortPurpose: "System managed config",
            shortPurposeES: "Configuración del sistema"
        )),
        ("etc/codex/requirements.toml", .init(
            title: "Codex policy requirements",
            body: "Administrator-enforced Codex constraints (e.g. allowed approval policies and sandbox modes). Read-only here.",
            docsURL: URL(string: "https://developers.openai.com/codex/config-reference"),
            titleES: "Requisitos de política de Codex",
            bodyES: "Restricciones obligatorias de Codex aplicadas por administrador (p. ej. políticas de aprobación y sandbox). Solo lectura aquí.",
            shortPurpose: "Admin policy constraints",
            shortPurposeES: "Políticas obligatorias"
        )),
        (".codex/hooks.json", .init(
            title: "Codex hooks",
            body: "Scripts Codex runs on lifecycle events (before/after tools, on session start…). Check that the referenced paths exist — broken hooks fail silently.",
            docsURL: URL(string: "https://developers.openai.com/codex/config-reference"),
            titleES: "Hooks de Codex",
            bodyES: "Scripts que Codex ejecuta en eventos del ciclo de vida (antes/después de herramientas, al iniciar sesión…). Revisa que las rutas apuntadas existan — los hooks rotos fallan en silencio.",
            shortPurpose: "Lifecycle event scripts",
            shortPurposeES: "Scripts de ciclo de vida"
        )),
        (".gemini/settings.json", .init(
            title: "Gemini CLI settings",
            body: "Gemini CLI preferences: selected authentication, theme, IDE integration, checkpoints and MCP servers.\n\nA project-level copy overrides the user one for the same keys.",
            docsURL: URL(string: "https://geminicli.com/docs/reference/configuration/"),
            titleES: "Ajustes de Gemini CLI",
            bodyES: "Preferencias del CLI de Gemini: autenticación seleccionada, tema, integración con IDE, checkpoints y servidores MCP.\n\nUna copia de proyecto sobrescribe la de usuario para las mismas claves.",
            shortPurpose: "Auth, theme & MCP",
            shortPurposeES: "Tema, auth y MCP"
        )),
        (".gemini/trustedFolders.json", .init(
            title: "Gemini CLI trusted folders",
            body: "Folders you have granted or denied trust to in Gemini CLI so project settings and extensions can load.",
            docsURL: URL(string: "https://geminicli.com/docs/reference/configuration/"),
            titleES: "Carpetas de confianza de Gemini CLI",
            bodyES: "Carpetas a las que diste o negaste confianza en Gemini CLI para permitir la carga de ajustes y extensiones de proyecto.",
            shortPurpose: "Trusted workspace folders",
            shortPurposeES: "Carpetas de confianza"
        )),
        ("Library/Application Support/GeminiCli/system-defaults.json", .init(
            title: "Gemini CLI system defaults",
            body: "System-wide default settings for Gemini CLI. Read-only here.",
            docsURL: URL(string: "https://geminicli.com/docs/reference/configuration/"),
            titleES: "Valores por defecto del sistema (Gemini CLI)",
            bodyES: "Ajustes predeterminados del sistema para Gemini CLI. Solo lectura aquí.",
            shortPurpose: "System default settings",
            shortPurposeES: "Valores por defecto"
        )),
        ("Library/Application Support/GeminiCli/settings.json", .init(
            title: "Gemini CLI managed settings",
            body: "System-managed overrides enforced for Gemini CLI. Read-only here.",
            docsURL: URL(string: "https://geminicli.com/docs/reference/configuration/"),
            titleES: "Ajustes gestionados de Gemini CLI",
            bodyES: "Ajustes gestionados por el sistema para Gemini CLI. Solo lectura aquí.",
            shortPurpose: "Managed system settings",
            shortPurposeES: "Ajustes gestionados"
        )),
        (".gemini/antigravity-cli/settings.json", .init(
            title: "Antigravity CLI settings",
            body: "User preferences for the Antigravity CLI. Hooks, keybindings and MCP servers have their own configuration files.",
            docsURL: URL(string: "https://antigravity.google/docs/settings/#antigravity-cli"),
            titleES: "Ajustes de Antigravity CLI",
            bodyES: "Preferencias de usuario de Antigravity CLI. Los hooks, los atajos y los servidores MCP tienen sus propios archivos de configuración.",
            shortPurpose: "CLI preferences",
            shortPurposeES: "Preferencias del CLI"
        )),
        (".gemini/antigravity-cli/keybindings.json", .init(
            title: "Antigravity CLI keybindings",
            body: "User keyboard shortcuts for the Antigravity CLI.",
            docsURL: URL(string: "https://antigravity.google/docs/settings/#other-configuration-files"),
            titleES: "Atajos de Antigravity CLI",
            bodyES: "Atajos de teclado del usuario para Antigravity CLI.",
            shortPurpose: "Keyboard shortcuts",
            shortPurposeES: "Atajos de teclado"
        )),
        (".gemini/config/config.json", .init(
            title: "Antigravity plugins & settings",
            body: "Antigravity plugins and userSettings configuration. Excluded from history because it may contain secrets.",
            docsURL: URL(string: "https://antigravity.google/docs/settings/"),
            titleES: "Plugins y ajustes de Antigravity",
            bodyES: "Configuración de plugins y preferencias de usuario de Antigravity. Excluido del historial porque puede contener secretos.",
            shortPurpose: "Plugins & user settings",
            shortPurposeES: "Plugins y ajustes"
        )),
        (".gemini/config/hooks.json", .init(
            title: "Antigravity user hooks",
            body: "Commands Antigravity runs on agent lifecycle events across workspaces.",
            docsURL: URL(string: "https://antigravity.google/docs/settings/"),
            titleES: "Hooks de usuario de Antigravity",
            bodyES: "Comandos que Antigravity ejecuta en eventos del ciclo de vida en todos los espacios de trabajo.",
            shortPurpose: "Lifecycle event hooks",
            shortPurposeES: "Hooks de ciclo de vida"
        )),
        (".agents/hooks.json", .init(
            title: "Antigravity workspace hooks",
            body: "Workspace-scoped lifecycle hooks for Antigravity.",
            docsURL: URL(string: "https://antigravity.google/docs/settings/"),
            titleES: "Hooks del workspace de Antigravity",
            bodyES: "Hooks de ciclo de vida definidos para este espacio de trabajo de Antigravity.",
            shortPurpose: "Workspace lifecycle hooks",
            shortPurposeES: "Hooks del workspace"
        )),
        (".gemini/config/mcp_config.json", .init(
            title: "Antigravity user MCP servers",
            body: "MCP servers shared across Antigravity workspaces. A workspace can also declare its own servers in .agents/mcp_config.json.",
            docsURL: URL(string: "https://antigravity.google/docs/mcp/"),
            titleES: "Servidores MCP de usuario de Antigravity",
            bodyES: "Servidores MCP compartidos entre los espacios de trabajo de Antigravity. Cada espacio puede declarar sus propios servidores en .agents/mcp_config.json.",
            shortPurpose: "User MCP servers",
            shortPurposeES: "Servidores MCP de usuario"
        )),
        (".agents/mcp_config.json", .init(
            title: "Antigravity workspace MCP servers",
            body: "MCP servers declared for this workspace. The shared user configuration lives in ~/.gemini/config/mcp_config.json.",
            docsURL: URL(string: "https://antigravity.google/docs/mcp/"),
            titleES: "Servidores MCP del espacio de trabajo de Antigravity",
            bodyES: "Servidores MCP declarados para este espacio de trabajo. La configuración compartida del usuario está en ~/.gemini/config/mcp_config.json.",
            shortPurpose: "Workspace MCP servers",
            shortPurposeES: "Servidores MCP del workspace"
        )),
        (".gemini/antigravity/mcp_config.json", .init(
            title: "Antigravity MCP (legacy)",
            body: "Pre-migration location. If ~/.gemini/config/mcp_config.json exists, this file may be ignored — verify before editing.",
            docsURL: nil,
            titleES: "MCP de Antigravity (legacy)",
            bodyES: "Ubicación anterior a la migración. Si existe ~/.gemini/config/mcp_config.json, este archivo puede estar ignorado — verifica antes de editar.",
            shortPurpose: "Legacy MCP servers",
            shortPurposeES: "Servidores MCP (legado)"
        )),
        (".cursor/mcp.json", .init(
            title: "Cursor / Grok Build MCP servers",
            body: "MCP servers (mcpServers) for the Agents Window (formerly Cursor); Grok Build Terminal UI also reads this file for compatibility alongside [mcp_servers] in config.toml. The user file applies to every workspace; a project's .cursor/mcp.json applies to that project. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.grok.com/build/agents-window/mcp"),
            titleES: "Servidores MCP de Cursor / Grok Build",
            bodyES: "Servidores MCP (mcpServers) para Agents Window (antes Cursor); Grok Build Terminal UI también lee este archivo por compatibilidad junto con [mcp_servers] en config.toml. El archivo de usuario aplica a todos los workspaces; .cursor/mcp.json en un proyecto aplica solo a ese proyecto. Aquí se inventaría en solo lectura.",
            shortPurpose: "MCP servers",
            shortPurposeES: "Servidores MCP"
        )),
        (".cursor/cli-config.json", .init(
            title: "Legacy Cursor CLI configuration",
            body: "Global JSON settings for older Cursor CLI versions (permissions, editor mode, model). Grok Build Terminal UI replaced this file with ~/.grok/config.toml (TOML). Inventoried read-only here.",
            docsURL: URL(string: "https://docs.grok.com/build/settings/reference"),
            titleES: "Configuración de Cursor CLI (legado)",
            bodyES: "Ajustes globales en JSON de versiones anteriores de Cursor CLI (permisos, modo de editor, modelo). Grok Build Terminal UI sustituyó este archivo por ~/.grok/config.toml (TOML). Aquí se inventaría en solo lectura.",
            shortPurpose: "Legacy CLI settings",
            shortPurposeES: "Ajustes CLI (legado)"
        )),
        (".cursor/hooks.json", .init(
            title: "Cursor / Grok Build Agents Window hooks",
            body: "Lifecycle hooks (version: 1, camelCase events) for the Agents Window; Grok Build Terminal UI also reads this file for compatibility alongside .grok/hooks/*.json (PascalCase events). Hook scripts are inspected, never executed. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.grok.com/build/agents-window/hooks"),
            titleES: "Hooks de Cursor / Grok Build (Agents Window)",
            bodyES: "Hooks de ciclo de vida (version: 1, eventos camelCase) para Agents Window; Grok Build Terminal UI también lee este archivo por compatibilidad junto con .grok/hooks/*.json (eventos PascalCase). Los scripts se inspeccionan, nunca se ejecutan. Aquí se inventaría en solo lectura.",
            shortPurpose: "Lifecycle event hooks",
            shortPurposeES: "Hooks de ciclo de vida"
        )),
        (".grok/config.toml", .init(
            title: "Grok Build Terminal UI configuration",
            body: "TOML configuration for Grok Build Terminal UI (successor to Cursor CLI). ~/.grok/config.toml holds user defaults, models, permissions and [mcp_servers]; project .grok/config.toml is scoped to MCP servers, plugins and permission rules. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.grok.com/build/settings/reference"),
            titleES: "Configuración de Grok Build Terminal UI",
            bodyES: "Configuración TOML de Grok Build Terminal UI (sucesor de Cursor CLI). ~/.grok/config.toml guarda preferencias de usuario, modelos, permisos y [mcp_servers]; .grok/config.toml en proyecto se limita a servidores MCP, plugins y reglas de permisos. Aquí se inventaría en solo lectura.",
            shortPurpose: "Models, permissions & MCP",
            shortPurposeES: "Modelos, permisos y MCP"
        )),
        (".copilot/settings.json", .init(
            title: "Copilot CLI settings",
            body: "GitHub Copilot CLI user settings (JSONC): model, theme, trusted folders and other preferences. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-config-dir-reference"),
            titleES: "Ajustes de Copilot CLI",
            bodyES: "Ajustes de usuario de GitHub Copilot CLI (JSONC): modelo, tema, carpetas de confianza y otras preferencias. Aquí se inventaría en solo lectura.",
            shortPurpose: "Model, theme & folders",
            shortPurposeES: "Modelo, tema y carpetas"
        )),
        (".copilot/config.json", .init(
            title: "Copilot CLI state",
            body: "State maintained by Copilot CLI, which may include authentication data. Watched live, without history. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-config-dir-reference"),
            titleES: "Estado de Copilot CLI",
            bodyES: "Estado mantenido por Copilot CLI, que puede incluir datos de autenticación. Se vigila en vivo, sin historial. Aquí se inventaría en solo lectura.",
            shortPurpose: "Runtime state & auth",
            shortPurposeES: "Estado y autenticación"
        )),
        (".copilot/mcp-config.json", .init(
            title: "Copilot CLI MCP servers",
            body: "User-level MCP servers for GitHub Copilot CLI. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-config-dir-reference"),
            titleES: "Servidores MCP de Copilot CLI",
            bodyES: "Servidores MCP a nivel usuario de GitHub Copilot CLI. Aquí se inventaría en solo lectura.",
            shortPurpose: "User MCP servers",
            shortPurposeES: "Servidores MCP"
        )),
        (".copilot/permissions-config.json", .init(
            title: "Copilot CLI permissions",
            body: "Tool and path permissions remembered by Copilot CLI. Runtime permission decisions are not inferred. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-config-dir-reference"),
            titleES: "Permisos de Copilot CLI",
            bodyES: "Permisos de herramientas y rutas que recuerda Copilot CLI. Las decisiones de permisos en tiempo de ejecución no se infieren. Aquí se inventaría en solo lectura.",
            shortPurpose: "Remembered permissions",
            shortPurposeES: "Permisos guardados"
        )),
        (".copilot/providers.json", .init(
            title: "Copilot CLI model providers",
            body: "Custom model providers for Copilot CLI. May hold credentials: excluded from history. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-config-dir-reference"),
            titleES: "Proveedores de modelos de Copilot CLI",
            bodyES: "Proveedores de modelos personalizados de Copilot CLI. Puede contener credenciales: excluido del historial. Aquí se inventaría en solo lectura.",
            shortPurpose: "Custom model providers",
            shortPurposeES: "Proveedores de modelos"
        )),
        (".copilot/copilot-instructions.md", .init(
            title: "Copilot CLI global instructions",
            body: "User-level instructions Copilot CLI adds in every repository. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-config-dir-reference"),
            titleES: "Instrucciones globales de Copilot CLI",
            bodyES: "Instrucciones de usuario que Copilot CLI añade en todos los repositorios. Aquí se inventaría en solo lectura.",
            shortPurpose: "Global instructions",
            shortPurposeES: "Instrucciones globales"
        )),
        (".github/copilot-instructions.md", .init(
            title: "Copilot repository instructions",
            body: "Repository-wide custom instructions for GitHub Copilot. Path-specific files live in .github/instructions/*.instructions.md. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.github.com/en/copilot/how-tos/configure-custom-instructions/add-repository-instructions"),
            titleES: "Instrucciones de repositorio de Copilot",
            bodyES: "Instrucciones personalizadas de GitHub Copilot para todo el repositorio. Las específicas por ruta viven en .github/instructions/*.instructions.md. Aquí se inventaría en solo lectura.",
            shortPurpose: "Repository instructions",
            shortPurposeES: "Instrucciones del repo"
        )),
        (".github/mcp.json", .init(
            title: "Copilot repository MCP servers",
            body: "MCP servers declared for GitHub Copilot in this repository. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-config-dir-reference"),
            titleES: "Servidores MCP de Copilot del repositorio",
            bodyES: "Servidores MCP declarados para GitHub Copilot en este repositorio. Aquí se inventaría en solo lectura.",
            shortPurpose: "Repository MCP servers",
            shortPurposeES: "Servidores MCP del repo"
        )),
        (".codeium/windsurf/memories/global_rules.md", .init(
            title: "Windsurf / Devin Desktop global rules",
            body: "Single always-on rules file applied to every workspace (6,000-character limit). Inventoried read-only here.",
            docsURL: URL(string: "https://docs.devin.ai/desktop/cascade/memories"),
            titleES: "Reglas globales de Windsurf / Devin Desktop",
            bodyES: "Archivo único de reglas siempre activo en todos los workspaces (límite de 6000 caracteres). Aquí se inventaría en solo lectura.",
            shortPurpose: "Always-on global rules",
            shortPurposeES: "Reglas globales activas"
        )),
        (".config/devin/mcp_config.json", .init(
            title: "Devin Desktop MCP servers",
            body: "User MCP configuration for Devin Local. Project files can define their own servers. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.devin.ai/desktop/devin-local/customizations#mcp-servers"),
            titleES: "Servidores MCP de Devin Desktop",
            bodyES: "Configuración MCP de usuario de Devin Local. Los archivos de proyecto pueden definir sus propios servidores. Se inspecciona en modo de solo lectura.",
            shortPurpose: "User MCP servers",
            shortPurposeES: "Servidores MCP de usuario"
        )),
        (".devin/mcp_config.json", .init(
            title: "Devin Local project MCP servers",
            body: "MCP servers shared with the project. Each developer can override them in .devin/mcp_config.local.json.",
            docsURL: URL(string: "https://docs.devin.ai/desktop/devin-local/customizations#mcp-servers"),
            titleES: "Servidores MCP de proyecto de Devin Local",
            bodyES: "Servidores MCP que se comparten con el proyecto. Cada desarrollador puede sobrescribirlos en .devin/mcp_config.local.json.",
            shortPurpose: "Project MCP servers",
            shortPurposeES: "Servidores MCP del proyecto"
        )),
        (".devin/mcp_config.local.json", .init(
            title: "Devin Local personal MCP overrides",
            body: "Personal MCP overrides for this project. This file is excluded from history.",
            docsURL: URL(string: "https://docs.devin.ai/desktop/devin-local/customizations#mcp-servers"),
            titleES: "Anulaciones MCP personales de Devin Local",
            bodyES: "Cambios MCP personales para este proyecto. Este archivo se excluye del historial.",
            shortPurpose: "Personal MCP overrides",
            shortPurposeES: "MCP personales locales"
        )),
        (".config/devin/config.json", devinLocalConfig),
        (".devin/config.json", devinLocalConfig),
        (".devin/config.local.json", devinLocalConfig),
        (".devin/hooks.v1.json", .init(
            title: "Devin Local project hooks",
            body: "Commands or prompts configured for Devin Local lifecycle events. Event names are top-level keys.",
            docsURL: URL(string: "https://docs.devin.ai/cli/extensibility/hooks/overview"),
            titleES: "Hooks de proyecto de Devin Local",
            bodyES: "Comandos o prompts configurados para los eventos del ciclo de vida de Devin Local. Los nombres de eventos son claves de primer nivel.",
            shortPurpose: "Lifecycle event hooks",
            shortPurposeES: "Hooks de ciclo de vida"
        )),
        (".codeium/mcp_config.json", .init(
            title: "Devin Desktop MCP servers (FAQ location)",
            body: "MCP config location listed in the Devin Desktop FAQ. The MCP page documents ~/.config/devin/mcp_config.json instead; which one a session loads is not verified. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.devin.ai/desktop/devin-desktop-faq"),
            titleES: "Servidores MCP de Devin Desktop (ubicación del FAQ)",
            bodyES: "Ubicación de la config MCP que cita el FAQ de Devin Desktop. La página de MCP documenta ~/.config/devin/mcp_config.json; no se verifica cuál carga una sesión. Aquí se inventaría en solo lectura.",
            shortPurpose: "MCP servers (FAQ path)",
            shortPurposeES: "Servidores MCP (FAQ)"
        )),
        (".codeium/windsurf/mcp_config.json", .init(
            title: "Windsurf MCP servers (legacy)",
            body: "MCP config location used by Windsurf before the Devin Desktop rename. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.devin.ai/desktop/devin-desktop-faq"),
            titleES: "Servidores MCP de Windsurf (legacy)",
            bodyES: "Ubicación de la config MCP que usaba Windsurf antes de renombrarse Devin Desktop. Aquí se inventaría en solo lectura.",
            shortPurpose: "Legacy MCP servers",
            shortPurposeES: "Servidores MCP (legado)"
        )),
        (".codeium/windsurf/hooks.json", .init(
            title: "Windsurf / Devin Desktop user hooks",
            body: "Commands Cascade runs on agent events, for every workspace. System and workspace hooks.json files are combined with it. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.devin.ai/desktop/cascade/hooks"),
            titleES: "Hooks de usuario de Windsurf / Devin Desktop",
            bodyES: "Comandos que Cascade ejecuta en eventos del agente, en todos los workspaces. Se combinan con los hooks.json de sistema y de workspace. Aquí se inventaría en solo lectura.",
            shortPurpose: "Lifecycle event hooks",
            shortPurposeES: "Hooks de ciclo de vida"
        )),
        (".devin/hooks.json", .init(
            title: "Devin Desktop workspace hooks",
            body: "Workspace hooks for Cascade. Takes precedence over the legacy .windsurf/hooks.json. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.devin.ai/desktop/cascade/hooks"),
            titleES: "Hooks de workspace de Devin Desktop",
            bodyES: "Hooks de workspace de Cascade. Tiene prioridad sobre el .windsurf/hooks.json legacy. Aquí se inventaría en solo lectura.",
            shortPurpose: "Workspace lifecycle hooks",
            shortPurposeES: "Hooks del workspace"
        )),
        (".windsurf/hooks.json", .init(
            title: "Windsurf workspace hooks (legacy)",
            body: "Used only when .devin/hooks.json is absent or defines no hooks. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.devin.ai/desktop/cascade/hooks"),
            titleES: "Hooks de workspace de Windsurf (legacy)",
            bodyES: "Solo se usa si .devin/hooks.json no existe o no define hooks. Aquí se inventaría en solo lectura.",
            shortPurpose: "Legacy workspace hooks",
            shortPurposeES: "Hooks (legado)"
        )),
        (".windsurfrules", .init(
            title: "Windsurf rules (legacy single file)",
            body: "Legacy workspace rules file, still read. New rules belong in .devin/rules/*.md (preferred) or .windsurf/rules/*.md. Inventoried read-only here.",
            docsURL: URL(string: "https://docs.devin.ai/desktop/devin-desktop-faq"),
            titleES: "Reglas de Windsurf (archivo único legacy)",
            bodyES: "Archivo de reglas de workspace legacy, todavía se lee. Las reglas nuevas van en .devin/rules/*.md (preferido) o .windsurf/rules/*.md. Aquí se inventaría en solo lectura.",
            shortPurpose: "Legacy workspace rules",
            shortPurposeES: "Reglas del workspace (legado)"
        )),
        ("Library/Application Support/Claude/claude_desktop_config.json", .init(
            title: "Claude Desktop configuration",
            body: "Local MCP servers Claude Desktop launches at startup (mcpServers: command, args, env). Restart the app after changes. Remote connectors and extensions are managed in the app. Excluded from history: env values often hold secrets. Inventoried read-only here.",
            docsURL: URL(string: "https://modelcontextprotocol.io/docs/develop/connect-local-servers"),
            titleES: "Configuración de Claude Desktop",
            bodyES: "Servidores MCP locales que Claude Desktop lanza al arrancar (mcpServers: command, args, env). Reinicia la app tras cambiarlo. Los conectores remotos y las extensiones se gestionan en la app. Excluido del historial: los valores de env suelen contener secretos. Aquí se inventaría en solo lectura.",
            shortPurpose: "Local MCP servers",
            shortPurposeES: "Servidores MCP locales"
        )),
        ("opencode.json", .init(
            title: "OpenCode configuration",
            body: "Providers (API keys/endpoints), default model, custom agents, MCP servers and keybindings.\n\nIt declares $schema: the file is validatable against the official schema. A project-level copy merges with, and takes precedence over, the user one.",
            docsURL: nil,
            titleES: "Configuración de OpenCode",
            bodyES: "Providers (API keys/endpoints), modelo por defecto, agentes personalizados, MCP servers y atajos de teclado.\n\nDeclara $schema: el archivo es validable contra el esquema oficial. Una copia de proyecto se combina con la de usuario y tiene prioridad sobre ella.",
            shortPurpose: "Providers, models & MCP",
            shortPurposeES: "Proveedores, modelos y MCP"
        )),
        ("opencode.jsonc", .init(
            title: "OpenCode configuration (JSONC)",
            body: "Same as opencode.json, with comments allowed.",
            docsURL: nil,
            titleES: "Configuración de OpenCode (JSONC)",
            bodyES: "Igual que opencode.json, mismo esquema pero con comentarios permitidos.",
            shortPurpose: "Providers, models & MCP",
            shortPurposeES: "Proveedores, modelos y MCP"
        )),
        ("tui.json", .init(
            title: "OpenCode TUI settings",
            body: "Terminal UI appearance, theme and keybinding preferences for OpenCode.",
            docsURL: nil,
            titleES: "Ajustes de la TUI de OpenCode",
            bodyES: "Preferencias de apariencia, tema y atajos de la interfaz de terminal de OpenCode.",
            shortPurpose: "Terminal UI preferences",
            shortPurposeES: "Preferencias de la TUI"
        )),
    ]

    // MARK: - AttributedSummary & KeyDoc caches

    @MainActor private static var attributedSummaryCache: [String: AttributedString] = [:]

    @MainActor static func cachedAttributedSummary(_ text: String) -> AttributedString {
        if let hit = attributedSummaryCache[text] { return hit }
        // Fast path: plain text without inline Markdown tokens skips the Markdown parser.
        let hasMarkup = text.utf8.contains { $0 == 0x60 || $0 == 0x2A || $0 == 0x5F || $0 == 0x5B || $0 == 0x7E || $0 == 0x5C }
        let rendered: AttributedString
        if hasMarkup {
            rendered = (try? AttributedString(markdown: text,
                                              options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                ?? AttributedString(text)
        } else {
            rendered = AttributedString(text)
        }
        if attributedSummaryCache.count > 2_000 { attributedSummaryCache.removeAll(keepingCapacity: true) }
        attributedSummaryCache[text] = rendered
        return rendered
    }

    /// Pre-resolved lookup bound to a single file path so rendering hundreds of
    /// rows does not repeat Orca/suffix resolution on every row.
    struct KeyLookup: Sendable {
        let sourceIndex: Int?
        func doc(for keyPath: [String]) -> KeyDoc? {
            guard let sourceIndex else { return nil }
            return DocsCatalog.keyDoc(sourceIndex: sourceIndex, keyPath: keyPath)
        }
        func isInternalState(for keyPath: [String]) -> Bool {
            guard let sourceIndex, !keyPath.isEmpty else { return false }
            return DocsCatalog.isInternalStateKey(sourceIndex: sourceIndex, keyPath: keyPath)
        }
    }

    static func keyLookup(for filePath: String) -> KeyLookup {
        KeyLookup(sourceIndex: keySourceIndex(for: filePath))
    }

    /// True when `keyPath` represents internal runtime state (caches,
    /// counters, timestamps, migrations) that users rarely edit manually.
    static func isInternalStateKey(filePath: String, keyPath: [String]) -> Bool {
        guard let sourceIndex = keySourceIndex(for: filePath), !keyPath.isEmpty else { return false }
        return isInternalStateKey(sourceIndex: sourceIndex, keyPath: keyPath)
    }

    fileprivate static func isInternalStateKey(sourceIndex: Int, keyPath: [String]) -> Bool {
        if let doc = keyDoc(sourceIndex: sourceIndex, keyPath: keyPath) {
            return doc.isInternalState
        }
        guard keySources[sourceIndex].isStateFile else { return false }
        if keyPath.count == 1 { return true }
        if keyPath.count == 3 && keyPath[0] == "projects" { return true }
        return false
    }

    private static func keySourceIndex(for filePath: String) -> Int? {
        if let equivalent = OrcaIntegration.equivalentPath(for: filePath) {
            return keySourceIndex(for: equivalent)
        }
        return keySources.firstIndex(where: { ConfigFileContext.matches(filePath, suffix: $0.suffix) })
    }

    private struct KeyDocCacheKey: Hashable {
        let sourceIndex: Int
        let keyPath: [String]
    }
    private static let keyDocLock = NSLock()
    nonisolated(unsafe) private static var keyDocCache: [KeyDocCacheKey: KeyDoc?] = [:]

    // MARK: - Key docs

    /// Resolution order: the official reference entry for the exact key
    /// (keeping curated value lists and defaults), the curated entry for the
    /// exact key, a reference `<id>` placeholder pattern, and finally the
    /// curated entry for the last segment. Every result links to the docs.
    static func keyDoc(filePath: String, keyPath: [String]) -> KeyDoc? {
        guard let sourceIndex = keySourceIndex(for: filePath) else { return nil }
        return keyDoc(sourceIndex: sourceIndex, keyPath: keyPath)
    }

    fileprivate static func keyDoc(sourceIndex: Int, keyPath: [String]) -> KeyDoc? {
        let cacheKey = KeyDocCacheKey(sourceIndex: sourceIndex, keyPath: keyPath)
        keyDocLock.lock()
        if let hit = keyDocCache[cacheKey] {
            keyDocLock.unlock()
            return hit
        }
        keyDocLock.unlock()

        let source = keySources[sourceIndex]
        let dotted = keyPath.joined(separator: ".")
        let curated = source.curated[dotted]
            ?? source.curatedPatternIndex.match(keyPath).flatMap { source.curated[$0.key] }
        let resolved: KeyDoc?
        if let ref = source.reference(keyPath, dotted), ref.exact || curated == nil {
            var doc = ref.doc
            if let curated {
                doc.values = curated.values
                doc.valuesES = curated.valuesES
                doc.defaultValue = curated.defaultValue
            }
            resolved = doc
        } else if var doc = curated ?? keyPath.last.flatMap({ source.curated[$0] }) ?? source.fallback(keyPath) {
            if doc.docsURL == nil { doc.docsURL = source.url(keyPath) }
            resolved = doc
        } else {
            resolved = nil
        }

        keyDocLock.lock()
        if keyDocCache.count > 4_000 { keyDocCache.removeAll(keepingCapacity: true) }
        keyDocCache[cacheKey] = resolved
        keyDocLock.unlock()
        return resolved
    }

    /// O(1) exact-key + segment-count-indexed wildcard matcher for reference
    /// and curated key tables.
    private struct PatternIndex: Sendable {
        let exact: [String: String]
        let wildcardsByCount: [Int: [(key: String, segs: [String])]]

        init(keys: [String]) {
            var exact: [String: String] = [:]
            var wildcards: [Int: [(key: String, segs: [String])]] = [:]
            for key in keys where !key.contains(" ") {
                let cleaned = key.contains("[]") ? key.replacingOccurrences(of: "[]", with: "") : key
                let segs = cleaned.split(separator: ".").map(String.init)
                let hasWildcard = segs.contains { $0.hasPrefix("<") && $0.hasSuffix(">") }
                if !hasWildcard {
                    if let existing = exact[cleaned] {
                        if key < existing { exact[cleaned] = key }
                    } else {
                        exact[cleaned] = key
                    }
                } else {
                    wildcards[segs.count, default: []].append((key, segs))
                }
            }
            self.exact = exact
            self.wildcardsByCount = wildcards
        }

        func match(_ keyPath: [String], dotted: String? = nil) -> (key: String, wildcards: Int)? {
            let joined = dotted ?? keyPath.joined(separator: ".")
            if let exactKey = exact[joined] { return (exactKey, 0) }
            guard let candidates = wildcardsByCount[keyPath.count] else { return nil }
            return DocsCatalog.matchReferenceKey(keyPath, in: candidates)
        }
    }

    private struct KeySource: Sendable {
        let suffix: String
        let curated: [String: KeyDoc]
        /// Pre-indexed curated keys with `<name>` placeholders (computed once).
        let curatedPatternIndex: PatternIndex
        /// Entry from the generated official reference, already linked.
        let reference: @Sendable ([String], String) -> (doc: KeyDoc, exact: Bool)?
        /// Optional classifier for dynamic internal state keys (e.g. `.claude.json`).
        let fallback: @Sendable ([String]) -> KeyDoc?
        /// True for volatile runtime state files (`.claude.json`) where
        /// unrecognized root/project keys are internal client state.
        let isStateFile: Bool
        /// Best official link for a curated key.
        let url: @Sendable ([String]) -> URL?

        init(suffix: String, curated: [String: KeyDoc],
             reference: @escaping @Sendable ([String], String) -> (doc: KeyDoc, exact: Bool)? = { _, _ in nil },
             fallback: @escaping @Sendable ([String]) -> KeyDoc? = { _ in nil },
             isStateFile: Bool = false,
             url: @escaping @Sendable ([String]) -> URL?) {
            self.suffix = suffix
            self.curated = curated
            self.curatedPatternIndex = PatternIndex(keys: curated.keys.filter { $0.contains("<") })
            self.reference = reference
            self.fallback = fallback
            self.isStateFile = isStateFile
            self.url = url
        }
    }

    private static let claudeSource = KeySource(
        suffix: ".claude/settings.json", curated: claudeKeys,
        reference: { claudeReferenceDoc($0, dotted: $1) },
        url: { claudeReferenceURL($0) ?? URL(string: "https://code.claude.com/docs/en/settings") })
    private static let codexSource = KeySource(
        suffix: ".codex/config.toml", curated: codexKeys,
        reference: { codexReferenceDoc($0, dotted: $1) },
        url: { _ in codexReferenceURL })
    private static let claudeSettingsURL = URL(string: "https://code.claude.com/docs/en/settings")
    private static let claudeMcpURL = URL(string: "https://code.claude.com/docs/en/mcp")
    private static let antigravitySettingsURL = URL(string: "https://antigravity.google/docs/settings/#antigravity-cli")
    private static let antigravityMcpURL = URL(string: "https://antigravity.google/docs/mcp/")
    private static let mcpSpecURL = URL(string: "https://modelcontextprotocol.io/docs/develop/connect-local-servers")
    private static let cursorMcpURL = URL(string: "https://docs.grok.com/build/agents-window/mcp")
    private static let grokSettingsURL = URL(string: "https://docs.grok.com/build/settings/reference")
    private static let opencodeURL = URL(string: "https://opencode.ai/docs/config/")
    private static let geminiURL = URL(string: "https://geminicli.com/docs/reference/configuration/")

    private static let claudeStateSource = KeySource(
        suffix: ".claude.json", curated: claudeStateKeys,
        reference: { claudeReferenceDoc($0, dotted: $1) },
        fallback: { claudeStateFallbackDoc($0) },
        isStateFile: true,
        url: { claudeReferenceURL($0) ?? ($0.first == "mcpServers" ? claudeMcpURL : claudeSettingsURL) })

    /// (relative suffix, key table) pairs — same suffix-matching rationale
    /// as `pathSuffixDocs`, so per-key docs apply to project-local files too.
    private static let keySources: [KeySource] = [
        claudeSource,
        KeySource(suffix: ".claude/settings.local.json", curated: claudeKeys,
                  reference: claudeSource.reference, url: claudeSource.url),
        claudeStateSource,
        codexSource,
        KeySource(suffix: ".codex/hooks.json", curated: codexHooksKeys,
                  url: { _ in codexReferenceURL }),
        KeySource(suffix: "opencode.json", curated: opencodeKeys,
                  reference: { patternReferenceDoc($0, dotted: $1, table: opencodeReference, index: opencodePatternIndex, url: opencodeURL) },
                  url: { _ in opencodeURL }),
        KeySource(suffix: "opencode.jsonc", curated: opencodeKeys,
                  reference: { patternReferenceDoc($0, dotted: $1, table: opencodeReference, index: opencodePatternIndex, url: opencodeURL) },
                  url: { _ in opencodeURL }),
        KeySource(suffix: ".gemini/settings.json", curated: geminiKeys,
                  reference: { patternReferenceDoc($0, dotted: $1, table: geminiReference, index: geminiPatternIndex, url: geminiURL) },
                  url: { _ in geminiURL }),
        KeySource(suffix: ".gemini/antigravity-cli/settings.json", curated: geminiKeys,
                  url: { _ in antigravitySettingsURL }),
        KeySource(suffix: ".mcp.json", curated: mcpFileKeys, url: { _ in claudeMcpURL }),
        KeySource(suffix: ".claude/mcp.json", curated: mcpFileKeys, url: { _ in claudeMcpURL }),
        KeySource(suffix: ".gemini/config/mcp_config.json", curated: mcpFileKeys, url: { _ in antigravityMcpURL }),
        KeySource(suffix: ".agents/mcp_config.json", curated: mcpFileKeys, url: { _ in antigravityMcpURL }),
        KeySource(suffix: ".cursor/mcp.json", curated: mcpFileKeys, url: { _ in cursorMcpURL }),
        KeySource(suffix: ".grok/config.toml", curated: mcpFileKeys, url: { _ in grokSettingsURL }),
        KeySource(suffix: "claude_desktop_config.json", curated: mcpFileKeys, url: { _ in mcpSpecURL }),
    ]

    // MARK: Official references (generated tables in DocsCatalogReference.swift)

    static let codexReferenceURL = URL(string: "https://learn.chatgpt.com/docs/config-file/config-reference")

    /// `settings-reference` anchors are the dotted key, lowercased, with
    /// dots turned into dashes (e.g. `permissions.allow` → `#permissions-allow`).
    /// Sub-fields documented inside their parent's section link to the
    /// nearest documented ancestor (`statusLine.command` → `#statusline`).
    static func claudeReferenceURL(_ keyPath: [String]) -> URL? {
        for length in stride(from: keyPath.count, to: 0, by: -1) {
            let dotted = keyPath.prefix(length).joined(separator: ".")
            guard claudeReference[dotted] != nil else { continue }
            let anchor = dotted.lowercased().replacingOccurrences(of: ".", with: "-")
            return URL(string: "https://code.claude.com/docs/en/settings-reference#" + anchor)
        }
        return nil
    }

    private static func claudeReferenceDoc(_ keyPath: [String], dotted: String) -> (doc: KeyDoc, exact: Bool)? {
        guard let entry = claudeReference[dotted] else { return nil }
        var doc = KeyDoc(entry.en, es: entry.es, docsURL: claudeReferenceURL(keyPath))
        doc.spec = entry.spec
        return (doc, true)
    }

    private static func codexReferenceDoc(_ keyPath: [String], dotted: String) -> (doc: KeyDoc, exact: Bool)? {
        patternReferenceDoc(keyPath, dotted: dotted, table: codexReference, index: codexPatternIndex, url: codexReferenceURL)
    }

    private static func patternReferenceDoc(_ keyPath: [String], dotted: String, table: [String: ReferenceEntry],
                                            index: PatternIndex,
                                            url: URL?) -> (doc: KeyDoc, exact: Bool)? {
        guard let match = index.match(keyPath, dotted: dotted),
              let entry = table[match.key] else { return nil }
        var doc = KeyDoc(entry.en, es: entry.es, docsURL: url)
        doc.spec = entry.spec
        return (doc, match.wildcards == 0)
    }

    static func referencePatterns(_ table: [String: ReferenceEntry]) -> [(key: String, segs: [String])] {
        table.keys.filter { !$0.contains(" ") }.map { key in
            (key, key.replacingOccurrences(of: "[]", with: "").split(separator: ".").map(String.init))
        }
    }
    private static let geminiPatternIndex = PatternIndex(keys: Array(geminiReference.keys))
    private static let opencodePatternIndex = PatternIndex(keys: Array(opencodeReference.keys))
    private static let codexPatternIndex = PatternIndex(keys: Array(codexReference.keys))

    /// Curated table for a settings file (used to add documented sub-fields).
    static func curatedKeys(filePath: String) -> [String: KeyDoc] {
        if let equivalent = OrcaIntegration.equivalentPath(for: filePath) { return curatedKeys(filePath: equivalent) }
        return keySources.first { ConfigFileContext.matches(filePath, suffix: $0.suffix) }?.curated ?? [:]
    }

    /// Spec for a curated sub-field: scopes and topic come from the parent
    /// key's reference entry, so it is offered exactly where the parent is.
    private static func claudeSub(_ parent: String, _ kind: SettingSpec.Kind, options: [String] = [],
                                  def: String? = nil, min: Double? = nil, max: Double? = nil) -> SettingSpec? {
        guard let base = claudeReference[parent]?.spec else { return nil }
        return SettingSpec(kind: kind, options: options, allowsCustom: options.isEmpty, defaultJSON: def,
                           scopes: base.scopes, topic: base.topic, deprecated: false, min: min, max: max)
    }

    /// Picks the pattern matching `keyPath` with the fewest placeholders, so
    /// `apps._default.enabled` wins over `apps.<id>.enabled`.
    static func matchReferenceKey(_ keyPath: [String], in patterns: [(key: String, segs: [String])]) -> (key: String, wildcards: Int)? {
        var best: (key: String, wildcards: Int)?
        for p in patterns where p.segs.count == keyPath.count {
            var wildcards = 0
            var ok = true
            for (seg, key) in zip(p.segs, keyPath) {
                if seg.hasPrefix("<") && seg.hasSuffix(">") { wildcards += 1 }
                else if seg != key { ok = false; break }
            }
            if ok, best == nil || wildcards < best!.wildcards || (wildcards == best!.wildcards && p.key < best!.key) {
                best = (p.key, wildcards)
            }
        }
        return best
    }

    private static let claudeKeys: [String: KeyDoc] = [
        "model": .init("Claude Code's default model.",
                       es: "Modelo por defecto de Claude Code.",
                       values: ["default": "Your account's default model", "best": "Fable where available, otherwise Opus",
                                "fable": "Fable, for the hardest and longest tasks", "opus": "Latest Opus, complex reasoning",
                                "sonnet": "Latest Sonnet, daily coding", "haiku": "Haiku, fast and simple tasks",
                                "opusplan": "Opus in plan mode, Sonnet to execute"],
                       valuesES: ["default": "Modelo por defecto de tu cuenta", "best": "Fable si está disponible; si no, Opus",
                                  "fable": "Fable, para las tareas más difíciles y largas", "opus": "Último Opus, razonamiento complejo",
                                  "sonnet": "Último Sonnet, programación diaria", "haiku": "Haiku, tareas rápidas y simples",
                                  "opusplan": "Opus en modo plan, Sonnet al ejecutar"]),
        "effortLevel": .init("Model reasoning effort level.",
                             es: "Nivel de esfuerzo de razonamiento del modelo.",
                             values: ["low": "Least reasoning, latency-sensitive tasks", "medium": "Saves tokens, trades some intelligence",
                                      "high": "Balances tokens and intelligence", "xhigh": "Deeper reasoning, more tokens"],
                             valuesES: ["low": "Mínimo razonamiento, tareas sensibles a la latencia", "medium": "Ahorra tokens a cambio de algo de inteligencia",
                                        "high": "Equilibra tokens e inteligencia", "xhigh": "Razonamiento más profundo, más tokens"]),
        "permissions": .init("What Claude can do without asking you: allowed, denied or ask-first tools and commands.",
                             es: "Qué puede hacer Claude sin pedirte aprobación: herramientas y comandos permitidos, denegados o que preguntan."),
        "permissions.allow": .init("Rules allowed without confirmation. E.g. \"Bash(git status)\" allows that exact command; \"Bash(npm run *)\" allows the pattern.",
                                   es: "Reglas permitidas sin confirmación. Ej: \"Bash(git status)\" permite ese comando exacto; \"Bash(npm run *)\" permite el patrón."),
        "permissions.deny": .init("Always-denied rules — the agent can't run them even if it asks.",
                                  es: "Reglas siempre denegadas — el agente no puede ejecutarlas aunque las pida."),
        "permissions.ask": .init("Rules that always ask for confirmation, even if allowed elsewhere.",
                                 es: "Reglas que siempre piden confirmación, aunque estén permitidas en otra capa."),
        "permissions.defaultMode": .init("Default behavior for unlisted tools.",
                                         es: "Comportamiento por defecto ante herramientas no listadas.",
                                         values: ["default": "Asks depending on the tool",
                                                  "acceptEdits": "Auto-accepts file edits",
                                                  "bypassPermissions": "Never asks (dangerous)",
                                                  "plan": "Plans only, doesn't execute"],
                                         valuesES: ["default": "Pregunta según la herramienta",
                                                    "acceptEdits": "Auto-acepta ediciones de archivos",
                                                    "bypassPermissions": "Nunca pregunta (peligroso)",
                                                    "plan": "Solo planea, no ejecuta"]),
        "permissions.additionalDirectories": .init("Extra directories the agent can access outside the project.",
                                                   es: "Directorios extra a los que el agente puede acceder fuera del proyecto."),
        "env": .init("Environment variables injected into every Claude Code session (timeouts, feature flags, endpoints).",
                     es: "Variables de entorno inyectadas a cada sesión de Claude Code (timeouts, feature flags, endpoints)."),
        "hooks": .init("Scripts run on events: PreToolUse, PostToolUse, SessionStart, UserPromptSubmit… Each hook receives JSON context via stdin.",
                       es: "Scripts ejecutados en eventos: PreToolUse, PostToolUse, SessionStart, UserPromptSubmit… Cada hook recibe contexto JSON por stdin."),
        "statusLine": .init("Command whose output shows in the bottom status bar.",
                            es: "Comando cuya salida se muestra en la barra de estado inferior."),
        "enabledPlugins": .init("Enabled plugins, per marketplace (e.g. \"name@marketplace\": true).",
                                es: "Plugins activados, por marketplace (ej. \"nombre@marketplace\": true)."),
        "extraKnownMarketplaces": .init("Additional plugin marketplaces the agent knows about.",
                                        es: "Marketplaces de plugins adicionales que el agente conoce."),
        "mcpServers": .init("User-level MCP servers (can also live in ~/.claude/mcp.json).",
                            es: "Servidores MCP a nivel usuario (también pueden vivir en ~/.claude/mcp.json)."),
        "apiKeyHelper": .init("Script that generates the API key dynamically (for rotating auth).",
                              es: "Script que genera la API key dinámicamente (para auth rotativa)."),
        "cleanupPeriodDays": .init("Days after which old chat histories are deleted.", es: "Días tras los cuales se borran historiales de chat viejos.", def: "30"),
        "includeCoAuthoredBy": .init("Adds \"Co-Authored-By: Claude\" to commits the agent makes.", es: "Añade \"Co-Authored-By: Claude\" a los commits que haga el agente.", def: "true"),
        "autoUpdates": .init("Automatic Claude Code updates.", es: "Actualizaciones automáticas de Claude Code.", def: "true"),
        "language": .init("Language of the agent's answers.", es: "Idioma de las respuestas del agente."),
        "alwaysThinkingEnabled": .init("Keeps extended-reasoning mode always on.", es: "Mantiene el modo de razonamiento extendido siempre activo."),
        "autoMode": .init("Autonomy mode: how much the agent decides without asking.", es: "Modo de autonomía: cuánto decide el agente sin consultar."),
        "voiceEnabled": .init("Voice input in the CLI.", es: "Entrada por voz en el CLI."),
        "verbose": .init("Verbose logging of agent operations.", es: "Log detallado de las operaciones del agente."),
        "theme": .init("CLI interface theme.", es: "Tema de la interfaz del CLI."),
        "$schema": .init("JSON Schema URL editors use to validate and autocomplete this file. Claude Code ignores it at runtime.",
                         es: "URL del JSON Schema que usan los editores para validar y autocompletar este archivo. Claude Code la ignora al ejecutarse."),
        "statusLine.type": .init("Kind of status line; \"command\" runs your own script.", es: "Tipo de status line; \"command\" ejecuta tu propio script.",
                    spec: claudeSub("statusLine", .string, options: ["command"])),
        "statusLine.command": .init("Command whose stdout becomes the status line. It receives session context as JSON on stdin.",
                                    es: "Comando cuya salida estándar se convierte en la status line. Recibe el contexto de la sesión como JSON por stdin.",
                    spec: claudeSub("statusLine", .string)),
        "statusLine.padding": .init("Horizontal spacing, in characters, around the status line.", es: "Espaciado horizontal, en caracteres, alrededor de la status line.",
                    spec: claudeSub("statusLine", .integer, min: 0)),
        "statusLine.refreshInterval": .init("Seconds between periodic re-runs of the command (minimum 1).", es: "Segundos entre re-ejecuciones periódicas del comando (mínimo 1).",
                    spec: claudeSub("statusLine", .integer, min: 1)),
        "statusLine.hideVimModeIndicator": .init("Hides the built-in vim mode indicator when your script renders it itself.",
                                                 es: "Oculta el indicador de modo vim integrado cuando tu script lo muestra por su cuenta.",
                    spec: claudeSub("statusLine", .bool)),
        "subagentStatusLine": .init("Claude Code 2.1.323 removed support for custom subagent rows configured with this key.",
                                  es: "Claude Code 2.1.323 retiró las filas personalizadas de subagentes configuradas con esta clave.",
                                  docsURL: URL(string: "https://github.com/anthropics/claude-code/blob/main/CHANGELOG.md#21323")),
        "voice.enabled": .init("Turns voice dictation on or off.", es: "Activa o desactiva el dictado por voz.",
                    spec: claudeSub("voice", .bool)),
        "voice.mode": .init("How the dictation key behaves.", es: "Cómo se comporta la tecla de dictado.",
                            values: ["hold": "Hold while speaking, release to stop", "tap": "Tap to start, tap again to send"],
                            valuesES: ["hold": "Mantén pulsada mientras hablas y suelta para parar", "tap": "Pulsa para empezar y otra vez para enviar"],
                            def: "hold",
                    spec: claudeSub("voice", .string, options: ["hold", "tap"], def: "\"hold\"")),
        "voice.autoSubmit": .init("In hold mode, sends the prompt when you release the key.", es: "En modo hold, envía el prompt al soltar la tecla.",
                    spec: claudeSub("voice", .bool)),
        "autoMode.environment": .init("Prose rules describing your trusted environment (repos, buckets, domains) for the auto mode classifier. Include \"$defaults\" to keep the built-in rules.",
                                      es: "Reglas en prosa que describen tu entorno de confianza (repos, buckets, dominios) para el clasificador del modo auto. Incluye \"$defaults\" para conservar las reglas integradas.",
                    spec: claudeSub("autoMode", .array)),
        "autoMode.allow": .init("Prose rules for actions the auto mode classifier should allow. Include \"$defaults\" to keep the built-in rules.",
                                es: "Reglas en prosa de acciones que el clasificador del modo auto debe permitir. Incluye \"$defaults\" para conservar las reglas integradas.",
                    spec: claudeSub("autoMode", .array)),
        "autoMode.soft_deny": .init("Prose rules for actions the auto mode classifier blocks unless you approve them. Include \"$defaults\" to keep the built-in rules.",
                                    es: "Reglas en prosa de acciones que el clasificador del modo auto bloquea salvo que las apruebes. Incluye \"$defaults\" para conservar las reglas integradas.",
                    spec: claudeSub("autoMode", .array)),
        "autoMode.hard_deny": .init("Prose rules for actions the auto mode classifier always blocks. Include \"$defaults\" to keep the built-in rules.",
                                    es: "Reglas en prosa de acciones que el clasificador del modo auto siempre bloquea. Incluye \"$defaults\" para conservar las reglas integradas.",
                    spec: claudeSub("autoMode", .array)),
        "modelSettings.<model>": .init("Saved settings for this model (canonical name such as claude-opus-5-5): effortLevel, maxEffortLevel and autoCompactWindow.",
                                       es: "Ajustes guardados para este modelo (nombre canónico como claude-opus-5-5): effortLevel, maxEffortLevel y autoCompactWindow.",
                    spec: claudeSub("modelSettings", .object)),
        "modelSettings.<model>.effortLevel": .init("Effort level saved for this model (low, medium, high or xhigh); overrides the top-level effortLevel in the same file.",
                                                   es: "Nivel de esfuerzo guardado para este modelo (low, medium, high o xhigh); tiene prioridad sobre el effortLevel general del mismo archivo.",
                    spec: claudeSub("modelSettings", .string, options: ["low", "medium", "high", "xhigh"])),
        "modelSettings.<model>.maxEffortLevel": .init("Highest effort level this model may run at.", es: "Nivel de esfuerzo máximo con el que puede ejecutarse este modelo.",
                    spec: claudeSub("modelSettings", .string, options: ["low", "medium", "high", "xhigh", "max"])),
        "modelSettings.<model>.autoCompactWindow": .init("Tokens (100000–1000000) or \"auto\" for this model's auto-compact window; overrides the top-level autoCompactWindow.",
                                                         es: "Tokens (100000–1000000) o \"auto\" para la ventana de auto-compactación de este modelo; tiene prioridad sobre el autoCompactWindow general."),
        "remote": .init("Settings for Claude Code on the web and remote sessions.", es: "Ajustes de Claude Code en la web y de las sesiones remotas."),
        "skillOverrides": .init("Per-skill overrides: enable/disable specific skills without deleting them.", es: "Overrides por skill: permite activar/desactivar skills concretas sin borrarlas."),
    ]

    private static let codexKeys: [String: KeyDoc] = [
        "model": .init("Model used by Codex (e.g. gpt-5).", es: "Modelo usado por Codex (ej. gpt-5, gpt-6-astra)."),
        "model_reasoning_effort": .init("How much the model reasons before answering.",
                                        es: "Cuánto razona el modelo antes de responder.",
                                        values: ["minimal": "Minimum — fastest", "low": "Low", "medium": "Balanced",
                                                 "high": "High — better for complex tasks", "xhigh": "Extra high, slower"],
                                        valuesES: ["minimal": "Mínimo — más rápido", "low": "Bajo", "medium": "Equilibrado",
                                                   "high": "Alto — mejor en tareas complejas", "xhigh": "Extra alto, más lento"]),
        "model_context_window": .init("Context window size in tokens. Lower it if your plan limits context.",
                                      es: "Tamaño de la ventana de contexto en tokens. Bájalo si tu plan limita el contexto."),
        "model_auto_compact_token_limit": .init("Token threshold where Codex auto-compacts the session history.",
                                                es: "Umbral de tokens donde Codex compacta automáticamente el historial de la sesión."),
        "model_reasoning_summary": .init("How much of the model's reasoning is summarized and shown.",
                                         es: "Cuánto del razonamiento del modelo se resume y se muestra.",
                                         values: ["auto": "Codex decides", "concise": "Short summary",
                                                  "detailed": "Full summary", "none": "Hidden"],
                                         valuesES: ["auto": "Codex decide", "concise": "Resumen breve",
                                                    "detailed": "Resumen completo", "none": "Oculto"]),
        "approval_policy": .init("When Codex asks for approval before acting. Can also be a table for granular control (per sandbox/rule/MCP elicitation).",
                                 es: "Cuándo Codex pide aprobación antes de actuar. También puede ser una tabla con control granular (por sandbox/regla/elicitación MCP).",
                                 values: ["on-request": "The model decides when to ask", "never": "Never asks — use with a strict sandbox"],
                                 valuesES: ["on-request": "El modelo decide cuándo pedir", "never": "Nunca pide — usa con sandbox estricto"]),
        "sandbox_mode": .init("Isolation level when running commands.",
                              es: "Nivel de aislamiento al ejecutar comandos.",
                              values: ["read-only": "Only reads your filesystem",
                                       "workspace-write": "Can write inside the project",
                                       "danger-full-access": "Full access — no sandbox"],
                              valuesES: ["read-only": "Solo lee tu sistema de archivos",
                                         "workspace-write": "Puede escribir en el proyecto",
                                         "danger-full-access": "Acceso total — sin sandbox"]),
        "approvals_reviewer": .init("Who reviews approval requests.",
                                    es: "Quién revisa las solicitudes de aprobación.",
                                    values: ["user": "You review each request", "auto_review": "Codex reviews them automatically"],
                                    valuesES: ["user": "Tú revisas cada solicitud", "auto_review": "Codex las revisa automáticamente"]),
        "notify": .init("Command Codex sends event notifications to (e.g. a sound script or a toast).",
                        es: "Comando al que Codex envía notificaciones de eventos (ej. un script de sonido o un toast)."),
        "projects": .init("Directories marked as trusted. Codex treats trusted vs new projects differently.",
                          es: "Directorios marcados como de confianza. Codex trata diferente los proyectos trusted vs nuevos."),
        "mcp_servers": .init("MCP servers available to Codex: [mcp_servers.name] with command/args/env or a remote url. Per-server options include timeouts and an approval mode for its tools.",
                             es: "Servidores MCP disponibles para Codex: [mcp_servers.nombre] con command/args/env o url remota. Por servidor se pueden definir timeouts y un modo de aprobación para sus herramientas."),
        "startup_timeout_sec": .init("Seconds Codex waits for an MCP server to start before giving up.",
                                     es: "Segundos que Codex espera a que un servidor MCP arranque antes de desistir."),
        "tool_timeout_sec": .init("Seconds Codex waits for an MCP tool call to finish.",
                                  es: "Segundos que Codex espera a que termine una llamada a herramienta MCP."),
        "default_tools_approval_mode": .init("Default approval requirement for this MCP server's tools.",
                                             es: "Requisito de aprobación por defecto para las herramientas de este servidor MCP.",
                                             values: ["auto": "No approval needed", "prompt": "Always asks",
                                                      "writes": "Only asks for write-like actions", "approve": "Requires explicit approval"],
                                             valuesES: ["auto": "No requiere aprobación", "prompt": "Siempre pregunta",
                                                        "writes": "Solo pregunta en acciones de escritura", "approve": "Requiere aprobación explícita"]),
        "features": .init("Experimental or beta feature flags Codex recognizes (e.g. hooks, apps, multi_agent, network_proxy, memories, shell_tool) — most default to off.",
                          es: "Feature flags experimentales o beta que Codex reconoce (p. ej. hooks, apps, multi_agent, network_proxy, memories, shell_tool) — la mayoría vienen desactivados por defecto."),
        "plugins": .init("Installed plugins and their state (enabled, and which of their MCP servers are on).",
                         es: "Plugins instalados y su estado (enabled, y cuáles de sus servidores MCP están activos)."),
        "marketplaces": .init("Configured plugin marketplaces: where to fetch them from (git repo or local path) and which ref/subpaths to use.",
                              es: "Marketplaces de plugins configurados: de dónde se obtienen (repo git o ruta local) y qué ref/subrutas usar."),
        "desktop": .init("Codex desktop app settings, including custom file handlers (which app opens which file type).",
                         es: "Ajustes de la app de escritorio de Codex, incluidos manejadores de archivo personalizados (qué app abre qué tipo de archivo)."),
        "shell_environment_policy": .init("Which environment variables commands run by Codex inherit: inherit mode (all/core/none), include/exclude filters and extra variables to set.",
                                          es: "Qué variables de entorno heredan los comandos que ejecuta Codex: modo de herencia (all/core/none), filtros de inclusión/exclusión y variables extra a definir."),
        "tui": .init("Terminal UI settings: notifications, keymaps, theme, vim mode, raw output mode, animations.",
                     es: "Ajustes de la interfaz de terminal: notificaciones, atajos de teclado, tema, modo vim, modo de salida cruda, animaciones."),
        "hooks": .init("Lifecycle hook scripts, grouped by event (PreToolUse, PostToolUse, SessionStart, SessionEnd, SubagentStart, SubagentStop, UserPromptSubmit, Stop, Interrupt). Gated behind features.hooks (off by default); [hooks.state] holds internal hashes Codex uses to detect changes.",
                       es: "Scripts de hooks agrupados por evento (PreToolUse, PostToolUse, SessionStart, SessionEnd, SubagentStart, SubagentStop, UserPromptSubmit, Stop, Interrupt). Depende de features.hooks (desactivado por defecto); [hooks.state] guarda hashes internos que Codex usa para detectar cambios."),
        "hooks.PreToolUse": .init("Runs before Codex executes a tool call.", es: "Se ejecuta antes de que Codex corra una llamada a herramienta."),
        "hooks.PostToolUse": .init("Runs after a tool call finishes.", es: "Se ejecuta después de que termina una llamada a herramienta."),
        "hooks.SessionStart": .init("Runs when a new Codex session starts.", es: "Se ejecuta al iniciar una nueva sesión de Codex."),
        "hooks.SessionEnd": .init("Runs when a Codex session ends.", es: "Se ejecuta al terminar una sesión de Codex."),
        "hooks.SubagentStart": .init("Runs when Codex spawns a subagent.", es: "Se ejecuta cuando Codex crea un subagente."),
        "hooks.SubagentStop": .init("Runs when a subagent finishes.", es: "Se ejecuta cuando un subagente termina."),
        "hooks.UserPromptSubmit": .init("Runs when the user submits a prompt.", es: "Se ejecuta cuando el usuario envía un prompt."),
        "hooks.Stop": .init("Runs when the main agent stops responding.", es: "Se ejecuta cuando el agente principal deja de responder."),
        "hooks.Interrupt": .init("Runs when a running agent is interrupted.", es: "Se ejecuta cuando se interrumpe un agente en curso."),
        "permissions": .init("Named permission profiles ([permissions.<name>]): filesystem, workspace roots and network rules. Select one with default_permissions.",
                             es: "Perfiles de permisos con nombre ([permissions.<name>]): sistema de archivos, raíces del workspace y reglas de red. Se elige uno con default_permissions."),
        "permissions.<name>": .init("A named permission profile; select it with default_permissions.",
                                    es: "Un perfil de permisos con nombre; se elige con default_permissions."),
        "permissions.<name>.network": .init("Network access rules for this permission profile (enabled, mode, domains, proxy, unix sockets).",
                                            es: "Reglas de acceso a red de este perfil de permisos (enabled, mode, domains, proxy, unix sockets)."),
        "skills": .init("Skill settings: bundled skills, per-skill entries in skills.config, and context budget.",
                        es: "Ajustes de skills: skills incluidas, entradas por skill en skills.config y presupuesto de contexto."),
        "features.js_repl": .init("Retired feature switch: the official reference lists js_repl = true as rejected.",
                                  es: "Interruptor retirado: la referencia oficial indica que js_repl = true se rechaza."),
        "profiles": .init("Legacy inline profiles. Codex 0.134.0 and later selects separate <name>.config.toml files with --profile; it no longer reads this table.",
                          es: "Perfiles inline antiguos. Codex 0.134.0 y posteriores seleccionan archivos <nombre>.config.toml mediante --profile; ya no leen esta tabla."),
        "personality": .init("Tone/style of the agent's answers.",
                             es: "Tono/estilo de las respuestas del agente.",
                             values: ["friendly": "Warm", "pragmatic": "Direct", "none": "Neutral"],
                             valuesES: ["friendly": "Cercano", "pragmatic": "Directo", "none": "Neutral"]),
        "review_model": .init("Separate model for code review (/review), if you want it different from the main one.",
                              es: "Modelo distinto usado para code review (/review), si quieres separarlo del principal."),
        "hide_agent_reasoning": .init("Hides agent reasoning in the TUI and codex exec (cleaner answers). See also show_raw_agent_reasoning.",
                                      es: "Oculta el razonamiento del agente en el TUI y en codex exec (respuestas más limpias). Ver también show_raw_agent_reasoning."),
        "show_raw_agent_reasoning": .init("Shows the model's raw, unsummarized reasoning instead of the default summary.",
                                          es: "Muestra el razonamiento crudo del modelo, sin resumir, en vez del resumen por defecto."),
        "agents": .init("Multi-agent / subagent settings: default model and reasoning effort for spawned subagents, and how many can run concurrently.",
                        es: "Ajustes de multi-agente/subagentes: modelo y esfuerzo de razonamiento por defecto para los subagentes que se crean, y cuántos pueden correr a la vez."),
        "agents.enabled": .init("Enables multi-agent tools (spawning subagents).", es: "Activa las herramientas de multi-agente (creación de subagentes).", def: "true"),
        "agents.default_subagent_model": .init("Default model used for subagents Codex spawns.",
                                                es: "Modelo por defecto usado para los subagentes que crea Codex."),
        "agents.default_subagent_reasoning_effort": .init("Default reasoning effort for those subagents.",
                                                           es: "Esfuerzo de razonamiento por defecto de esos subagentes."),
        "agents.max_concurrent_threads_per_session": .init("Maximum number of subagent threads running at once, per session.",
                                                            es: "Máximo de hilos de subagentes corriendo a la vez, por sesión."),
        "agents.interrupt_message": .init("Shows the model a visible message when a subagent gets interrupted.",
                                          es: "Muestra al modelo un mensaje visible cuando se interrumpe un subagente.", def: "true"),
    ]

    private static let opencodeKeys: [String: KeyDoc] = [
        "provider": .init("Model providers (OpenAI, Anthropic, compatible endpoints). API keys, baseURL and per-provider options go here.",
                          es: "Providers de modelos (OpenAI, Anthropic, endpoints compatibles). Aquí van API keys, baseURL y opciones por provider."),
        "mcp": .init("MCP servers: \"local\" uses command (array) + environment; \"remote\" uses url. \"enabled\" toggles.",
                     es: "Servidores MCP: \"local\" usa command (array) + environment; \"remote\" usa url. \"enabled\" activa/desactiva."),
        "agent": .init("Custom agents: prompt, model and tools per agent (primary, build, plan…).",
                       es: "Agentes personalizados: prompt, modelo y herramientas por agente (primary, build, plan…)."),
        "model": .init("Default model in \"provider/model\" format.",
                       es: "Modelo por defecto en formato \"provider/modelo\"."),
        "small_model": .init("Lightweight model for small tasks (titles, summaries) — saves cost.",
                             es: "Modelo ligero para tareas pequeñas (títulos, resúmenes) — ahorra coste."),
        "theme": .init("OpenCode TUI theme.", es: "Tema del TUI de OpenCode."),
        "keybinds": .init("Keyboard shortcut remapping.", es: "Reasignación de atajos de teclado de la interfaz."),
        "autoshare": .init("Automatically shares sessions (opencode.ai).",
                          es: "Comparte sesiones automáticamente (opencode.ai).",
                          values: ["auto": "Always share", "disabled": "Never"],
                          valuesES: ["auto": "Comparte siempre", "disabled": "Nunca"]),
        "autoupdate": .init("Automatic CLI updates.", es: "Actualizaciones automáticas del CLI."),
        "disabled_providers": .init("Installed but disabled providers — not offered as an option.",
                                    es: "Providers instalados pero desactivados — no se ofrecen como opción."),
        "permission": .init("Per-tool permissions (edit, bash, webfetch…): allow/ask/deny.",
                            es: "Permisos por herramienta (edit, bash, webfetch…): allow/ask/deny."),
        "instructions": .init("Extra instruction files the agent loads besides AGENTS.md.",
                              es: "Archivos extra de instrucciones que el agente carga además de AGENTS.md."),
        "formatter": .init("Per-language code formatters (command + extensions).",
                           es: "Formateadores de código por lenguaje (comando + extensiones)."),
        "lsp": .init("LSP servers OpenCode starts to understand your code.",
                     es: "Servidores LSP que OpenCode arranca para entender tu código."),
        "watcher": .init("Configures the agent's file watcher (ignored patterns).",
                         es: "Configura el file-watcher del agente (patrones ignorados)."),
        "compaction": .init("Context compaction: when and how history is summarized.",
                            es: "Compactación del contexto: cuándo y cómo se resume el historial."),
    ]

    private static let geminiKeys: [String: KeyDoc] = [
        "general": .init("General Gemini CLI preferences, including editor and session behavior.", es: "Preferencias generales de Gemini CLI, incluido el editor y el comportamiento de sesión."),
        "ui": .init("Terminal interface preferences such as theme and visibility.", es: "Preferencias de interfaz de terminal, como tema y visibilidad."),
        "context": .init("Instruction discovery and file filtering settings.", es: "Ajustes de descubrimiento de instrucciones y filtrado de archivos."),
        "context.fileName": .init("Instruction filename or list of filenames used for context discovery.", es: "Nombre o lista de nombres de archivos usados para descubrir instrucciones."),
        "tools": .init("Tool behavior and execution settings.", es: "Ajustes de comportamiento y ejecución de herramientas."),
        "hooks": .init("Lifecycle hooks configured for this scope. Finding a hook does not confirm it runs in a session.", es: "Hooks del ciclo de vida configurados para este alcance. Encontrarlos no confirma su ejecución en una sesión."),
        "model.name": .init("Model selected in the model settings object.", es: "Modelo seleccionado dentro del objeto de ajustes de modelo."),
        "selectedAuthType": .init("How you authenticate with Gemini.",
                                  es: "Cómo te autenticas con Gemini.",
                                  values: ["oauth-personal": "Personal Google account", "gemini-api-key": "API key", "vertex-ai": "Vertex AI (GCP)"],
                                  valuesES: ["oauth-personal": "Cuenta Google personal", "gemini-api-key": "API key", "vertex-ai": "Vertex AI (GCP)"]),
        "theme": .init("CLI interface theme.", es: "Tema de la interfaz del CLI."),
        "ide": .init("IDE integration: shares context (open file, selection) with the editor.",
                     es: "Integración con IDE: comparte contexto (archivo abierto, selección) con el editor."),
        "security": .init("Security options: auth type, tool restrictions.",
                          es: "Opciones de seguridad: auth type, restricciones de herramientas."),
        "mcpServers": .init("MCP servers available to Gemini CLI.",
                            es: "Servidores MCP disponibles para Gemini CLI."),
        "contextFileName": .init("Name of the context file Gemini reads by default (usually GEMINI.md).",
                                 es: "Nombre del archivo de contexto que Gemini lee por defecto (normalmente GEMINI.md)."),
        "checkpointing": .init("Project checkpoints: lets you revert agent-made changes.",
                               es: "Checkpoints del proyecto: permite revertir cambios hechos por el agente."),
        "telemetry": .init("Telemetry/OTel: destination of agent metrics and logs.",
                           es: "Telemetría/OTel: destino de métricas y logs del agente."),
        "usageStatisticsEnabled": .init("Sends usage statistics to Google.",
                                        es: "Envío de estadísticas de uso a Google."),
        "maxSessionTurns": .init("Maximum turns per session before stopping (-1 = unlimited).",
                                 es: "Máximo de turnos por sesión antes de parar (-1 = sin límite)."),
        "preferredEditor": .init("Preferred editor for opening diffs/files from the CLI.",
                                 es: "Editor preferido para abrir diffs/archivos desde el CLI."),
        "autoAccept": .init("Auto-accepts actions without asking.",
                            es: "Acepta acciones automáticamente sin preguntar."),
        "hideTips": .init("Hides UI tips.", es: "Oculta los tips de la interfaz."),
    ]

    // MARK: - Claude Code global state (.claude.json)

    private static let claudeStateKeys: [String: KeyDoc] = [
        // User-facing preferences & core sections
        "mcpServers": .init("User-level MCP servers available across every Claude Code project.",
                            es: "Servidores MCP a nivel usuario disponibles en todos los proyectos de Claude Code.",
                            docsURL: claudeMcpURL),
        "projects": .init("Per-project state remembered by Claude Code: trust approvals, allowed tools, project MCP overrides and last session stats.",
                          es: "Estado por proyecto recordado por Claude Code: aprobaciones de confianza, herramientas permitidas, overrides MCP del proyecto y estadísticas de la última sesión."),
        "projects.<path>": .init("Saved state and overrides for this project directory.",
                                 es: "Estado guardado y overrides para esta carpeta de proyecto."),
        "projects.<path>.allowedTools": .init("Tools permanently approved for this project without asking again.",
                                              es: "Herramientas aprobadas permanentemente en este proyecto sin volver a preguntar."),
        "projects.<path>.mcpServers": .init("Local MCP servers configured specifically for this project in user state.",
                                            es: "Servidores MCP locales configurados específicamente para este proyecto en el estado de usuario.",
                                            docsURL: claudeMcpURL),
        "projects.<path>.disabledMcpServers": .init("MCP servers explicitly disabled for this project.",
                                                    es: "Servidores MCP desactivados explícitamente para este proyecto.",
                                                    docsURL: claudeMcpURL),
        "projects.<path>.disabledMcpjsonServers": .init("Servers from the project's `.mcp.json` that you chose to disable.",
                                                        es: "Servidores del `.mcp.json` del proyecto que decidiste desactivar.",
                                                        docsURL: claudeMcpURL),
        "projects.<path>.enabledMcpjsonServers": .init("Servers from the project's `.mcp.json` that you approved to run.",
                                                       es: "Servidores del `.mcp.json` del proyecto que aprobaste ejecutar.",
                                                       docsURL: claudeMcpURL),
        "projects.<path>.hasTrustDialogAccepted": .init("Whether you accepted the workspace trust prompt for this folder.",
                                                        es: "Indica si aceptaste el diálogo de confianza del espacio de trabajo para esta carpeta."),
        "projects.<path>.hasTrustDialogBashAccepted": .init("Whether you approved running shell commands in this project's trust dialog.",
                                                            es: "Indica si aprobaste ejecutar comandos de shell en el diálogo de confianza de este proyecto."),
        "projects.<path>.hasClaudeMdExternalIncludesApproved": .init("Whether external `@import` files referenced from this project's `CLAUDE.md` were approved.",
                                                                     es: "Indica si se aprobaron los archivos externos importados con `@import` desde el `CLAUDE.md` de este proyecto."),
        "projects.<path>.hasClaudeMdExternalIncludesWarningShown": .init("Tracks whether the warning for external `CLAUDE.md` imports was already shown.",
                                                                         es: "Registra si ya se mostró el aviso sobre imports externos en `CLAUDE.md`.",
                                                                         internalState: true),
        "projects.<path>.ignorePatterns": .init("Glob patterns ignored by Claude Code in this project.",
                                                es: "Patrones glob que Claude Code ignora en este proyecto."),
        "projects.<path>.mcpContextUris": .init("MCP resource URIs pinned as context for this project.",
                                                es: "URIs de recursos MCP fijados como contexto para este proyecto.",
                                                docsURL: claudeMcpURL),
        "projects.<path>.lastCost": .init("Estimated USD cost of the last Claude Code session in this project (read-only stats).",
                                          es: "Costo estimado en USD de la última sesión de Claude Code en este proyecto (estadística de solo lectura).",
                                          internalState: true),
        "projects.<path>.lastDuration": .init("Wall-clock duration (ms) of the last session in this project.",
                                              es: "Duración total (ms) de la última sesión en este proyecto.",
                                              internalState: true),
        "projects.<path>.lastAPIDuration": .init("Time spent waiting on API responses (ms) in the last session.",
                                                 es: "Tiempo esperando respuestas de la API (ms) en la última sesión.",
                                                 internalState: true),
        "projects.<path>.lastToolDuration": .init("Time spent executing tools (ms) in the last session.",
                                                  es: "Tiempo ejecutando herramientas (ms) en la última sesión.",
                                                  internalState: true),
        "projects.<path>.lastSessionId": .init("Identifier of the most recent session opened in this project.",
                                               es: "Identificador de la sesión más reciente abierta en este proyecto.",
                                               internalState: true),
        "projects.<path>.lastModelUsage": .init("Token and cost breakdown by model for the last session in this project.",
                                                es: "Desglose de tokens y costo por modelo de la última sesión en este proyecto.",
                                                internalState: true),
        "oauthAccount": .init("Signed-in Claude account profile (email, organization, subscription tier). Managed automatically by login.",
                              es: "Perfil de la cuenta de Claude con sesión iniciada (correo, organización, plan). Lo gestiona automáticamente el inicio de sesión."),
        "oauthAccount.emailAddress": .init("Email address of the signed-in Claude account.",
                                           es: "Correo electrónico de la cuenta de Claude con sesión iniciada."),
        "oauthAccount.displayName": .init("Display name of the signed-in Claude account.",
                                          es: "Nombre visible de la cuenta de Claude con sesión iniciada."),
        "oauthAccount.organizationName": .init("Organization name linked to this Claude account.",
                                               es: "Nombre de la organización asociada a esta cuenta de Claude."),
        "oauthAccount.organizationRole": .init("Your role inside the linked Claude organization.",
                                               es: "Tu rol dentro de la organización de Claude asociada."),
        "oauthAccount.billingType": .init("Billing plan type associated with this account.",
                                          es: "Tipo de facturación o plan asociado a esta cuenta."),
        "autoUpdates": .init("Controls whether Claude Code automatically downloads and installs updates.",
                             es: "Controla si Claude Code descarga e instala actualizaciones automáticamente."),
        "autoUpdatesProtectedForNative": .init("Protects the native binary installation from legacy npm auto-update changes.",
                                               es: "Protege la instalación nativa frente a cambios del auto-actualizador legado de npm."),
        "installMethod": .init("How Claude Code was installed (e.g. `native`, `global`, `local`), used to pick the update mechanism.",
                               es: "Cómo se instaló Claude Code (p. ej. `native`, `global`, `local`); se usa para elegir el mecanismo de actualización."),
        "theme": .init("Terminal UI color theme used by Claude Code.",
                       es: "Tema de colores de la interfaz de terminal usado por Claude Code.",
                       values: ["dark": "Dark theme", "light": "Light theme", "dark-daltonized": "Dark (colorblind-friendly)", "light-daltonized": "Light (colorblind-friendly)"],
                       valuesES: ["dark": "Tema oscuro", "light": "Tema claro", "dark-daltonized": "Oscuro (accesible para daltonismo)", "light-daltonized": "Claro (accesible para daltonismo)"]),
        "verbose": .init("Enables detailed tool output and extra diagnostics in the CLI.",
                         es: "Activa salida detallada de herramientas y diagnósticos extra en el CLI."),
        "preferredNotifChannel": .init("Notification channel Claude Code uses when a task finishes or needs input.",
                                       es: "Canal de notificaciones que usa Claude Code cuando una tarea termina o requiere atención."),
        "shiftEnterKeyBindingInstalled": .init("Whether the Shift+Enter multiline keybinding has been installed in your terminal.",
                                               es: "Indica si ya se instaló el atajo Shift+Enter para saltos de línea en tu terminal.",
                                               internalState: true),
        "showSpinnerTree": .init("Shows the hierarchical tool/subagent tree inside the terminal spinner.",
                                 es: "Muestra el árbol jerárquico de herramientas y subagentes en el indicador de progreso."),
        "diffSidebarOpen": .init("Remembers whether the diff sidebar panel was left open.",
                                 es: "Recuerda si el panel lateral de diffs quedó abierto."),
        "deepLinkTerminal": .init("Terminal app preferred when opening `claude://` deep links.",
                                  es: "Aplicación de terminal preferida al abrir enlaces profundos `claude://`."),
        "fallbackAvailableWarningThreshold": .init("Remaining quota fraction at which Claude Code warns about model fallback.",
                                                   es: "Fracción de cuota restante a partir de la cual Claude Code avisa del cambio al modelo de respaldo."),
        "chromeExtension": .init("Saved state for the Claude in Chrome browser extension integration.",
                                 es: "Estado guardado de la integración con la extensión de navegador Claude in Chrome.",
                                 internalState: true),
        "companion": .init("Local preferences and state for the Claude companion feature.",
                           es: "Preferencias y estado local de la función companion de Claude.",
                           internalState: true),
        "autoModeEnvSetup": .init("Tracks environment preparation done for Auto Mode.",
                                  es: "Registra la preparación del entorno realizada para el modo automático (Auto Mode).",
                                  internalState: true),
        "claudeCodeHints": .init("Preferences and dismissal state for inline Claude Code hints.",
                                 es: "Preferencias y estado de los avisos y sugerencias de Claude Code.",
                                 internalState: true),
        "githubRepoPaths": .init("Local paths mapped to GitHub repositories Claude Code has seen.",
                                 es: "Rutas locales asociadas a repositorios de GitHub que Claude Code ha detectado.",
                                 internalState: true),
        "claudeAiMcpEverConnected": .init("Claude.ai MCP connectors that have connected at least once.",
                                          es: "Conectores MCP de Claude.ai que se han conectado al menos una vez.",
                                          docsURL: claudeMcpURL, internalState: true),
        "mcpNeedsAuthNoticed": .init("MCP servers for which Claude Code has already alerted that authentication is required.",
                                     es: "Servidores MCP sobre los que Claude Code ya avisó que requieren autenticación.",
                                     docsURL: claudeMcpURL, internalState: true),
        "knownAccounts": .init("Accounts previously recognized by this Claude Code installation.",
                               es: "Cuentas reconocidas previamente por esta instalación de Claude Code.",
                               internalState: true),
        // Account / telemetry / internal runtime state
        "userID": .init("Anonymous local user identifier generated by Claude Code.",
                        es: "Identificador local anónimo generado por Claude Code.",
                        internalState: true),
        "machineID": .init("Anonymous machine identifier used by Claude Code local state.",
                           es: "Identificador anónimo de equipo usado por el estado local de Claude Code.",
                           internalState: true),
        "remoteControlMachineId": .init("Machine identifier used when pairing with Claude Remote Control.",
                                        es: "Identificador de equipo usado al emparejar con Claude Remote Control.",
                                        internalState: true),
        "firstStartTime": .init("Timestamp of the first time Claude Code ran in this home.",
                                es: "Fecha y hora de la primera vez que se ejecutó Claude Code en este home.",
                                internalState: true),
        "numStartups": .init("Total number of times Claude Code has been started.",
                             es: "Número total de veces que se ha iniciado Claude Code.",
                             internalState: true),
        "migrationVersion": .init("Internal schema version of `.claude.json` used for automatic migrations.",
                                  es: "Versión interna del esquema de `.claude.json` usada para migraciones automáticas.",
                                  internalState: true),
        "versionBeforeUpdate": .init("Previous Claude Code version recorded right before the last update.",
                                     es: "Versión anterior de Claude Code registrada justo antes de la última actualización.",
                                     internalState: true),
        "claudeCodeFirstTokenDate": .init("Date when this profile first received a response token from Claude.",
                                          es: "Fecha en la que este perfil recibió su primer token de respuesta de Claude.",
                                          internalState: true),
        "iterm2BackupPath": .init("Backup path of your iTerm2 profile created before configuring Shift+Enter.",
                                  es: "Ruta de respaldo de tu perfil de iTerm2 creada antes de configurar Shift+Enter.",
                                  internalState: true),
        "iterm2It2SetupComplete": .init("Whether iTerm2 keybinding setup has finished.",
                                        es: "Indica si ya terminó la configuración de atajos de iTerm2.",
                                        internalState: true),
        "iterm2SetupInProgress": .init("Temporary flag indicating an iTerm2 keybinding setup is in progress.",
                                       es: "Indicador temporal de que la configuración de atajos de iTerm2 está en curso.",
                                       internalState: true),
        "agentLastUsed": .init("Internal timestamp tracking when each subagent was last used.",
                               es: "Marca temporal interna que registra cuándo se usó por última vez cada subagente.",
                               internalState: true),
        "pluginUsage": .init("Internal usage counters per installed plugin.",
                             es: "Contadores internos de uso por cada plugin instalado.",
                             internalState: true),
        "skillUsage": .init("Internal usage counters per skill.",
                            es: "Contadores internos de uso por cada skill.",
                            internalState: true),
        "toolUsage": .init("Internal usage counters per tool.",
                           es: "Contadores internos de uso por cada herramienta.",
                           internalState: true),
        "tipsHistory": .init("Internal log of CLI tips already shown so they aren't repeated.",
                             es: "Registro interno de consejos del CLI ya mostrados para no repetirlos.",
                             internalState: true),
        "tipsHistoryByCommand": .init("Internal log of command-specific tips already shown.",
                                      es: "Registro interno de consejos por comando ya mostrados.",
                                      internalState: true),
        "tipLifetimeShownCounts": .init("Internal count of how many times each tip has been displayed.",
                                        es: "Conteo interno de cuántas veces se mostró cada consejo.",
                                        internalState: true),
        "announcementImpressions": .init("Internal counter of in-app announcements already displayed.",
                                         es: "Contador interno de anuncios dentro de la app que ya se mostraron.",
                                         internalState: true),
        "seenNotifications": .init("Internal record of notifications you have already seen or dismissed.",
                                   es: "Registro interno de notificaciones que ya viste o descartaste.",
                                   internalState: true),
        "feedbackSurveyState": .init("Internal state tracking when the Claude Code feedback prompt was last shown.",
                                     es: "Estado interno que controla cuándo se mostró por última vez la encuesta de feedback.",
                                     internalState: true),
        "cachedFeatureFlags": .init("Internal cache of remote feature flags fetched by Claude Code. Managed automatically.",
                                    es: "Caché interna de feature flags remotos descargados por Claude Code. Se gestiona automáticamente.",
                                    internalState: true),
        "cachedGrowthBookFeatures": .init("Internal cache of GrowthBook experiment flags fetched by Claude Code. Managed automatically.",
                                          es: "Caché interna de flags de experimentos GrowthBook descargados por Claude Code. Se gestiona automáticamente.",
                                          internalState: true),
        "cachedStatsigGates": .init("Internal cache of Statsig feature gates fetched by Claude Code. Managed automatically.",
                                    es: "Caché interna de compuertas Statsig descargadas por Claude Code. Se gestiona automáticamente.",
                                    internalState: true),
        "cachedDynamicConfigs": .init("Internal cache of remote dynamic configurations. Managed automatically.",
                                      es: "Caché interna de configuraciones dinámicas remotas. Se gestiona automáticamente.",
                                      internalState: true),
        "cachedExperimentData": .init("Internal cache of active client experiments. Managed automatically.",
                                      es: "Caché interna de experimentos activos del cliente. Se gestiona automáticamente.",
                                      internalState: true),
        "cachedExperimentFeatures": .init("Internal list of cached experiment feature names. Managed automatically.",
                                          es: "Lista interna de nombres de funciones experimentales en caché. Se gestiona automáticamente.",
                                          internalState: true),
        "officialMarketplaceAutoInstalled": .init("Indicates whether Claude Code already auto-installed the official plugin marketplace.",
                                                  es: "Indica si Claude Code ya instaló automáticamente el marketplace oficial de plugins.",
                                                  internalState: true),
        "officialMarketplaceAutoInstallAttempted": .init("Indicates whether Claude Code already attempted to auto-install the official plugin marketplace.",
                                                           es: "Indica si Claude Code ya intentó instalar automáticamente el marketplace oficial de plugins.",
                                                           internalState: true),
        "hasCompletedOnboarding": .init("Indicates whether initial Claude Code onboarding has been completed.",
                                        es: "Indica si ya se completó la configuración inicial (onboarding) de Claude Code.",
                                        internalState: true),
        "hasAvailableSubscription": .init("Cached flag indicating whether the signed-in account has an active Claude subscription.",
                                          es: "Indicador en caché de si la cuenta con sesión iniciada tiene una suscripción activa de Claude.",
                                          internalState: true),
        "isQualifiedForDataSharing": .init("Cached eligibility flag for Claude data-sharing settings.",
                                           es: "Indicador en caché de elegibilidad para las opciones de compartir datos de Claude.",
                                           internalState: true),
        "hasOpusPlanDefault": .init("Tracks whether the Opus plan default was enabled for this profile.",
                                    es: "Registra si se activó el plan Opus por defecto para este perfil.",
                                    internalState: true),
        "hasRemoteEnvironment": .init("Tracks whether a Claude remote environment has been detected for this profile.",
                                      es: "Registra si se ha detectado un entorno remoto de Claude para este perfil.",
                                      internalState: true),
        "penguinModeOrgEnabled": .init("Cached organization capability flag managed automatically by Claude Code.",
                                       es: "Indicador en caché de una capacidad de la organización gestionado automáticamente por Claude Code.",
                                       internalState: true),
    ]

    /// Classifies dynamic internal state keys in `.claude.json` so caches,
    /// timestamps, migrations and UI counters are explained honestly instead
    /// of appearing blank.
    private static func claudeStateFallbackDoc(_ keyPath: [String]) -> KeyDoc? {
        guard let key = keyPath.last, !key.isEmpty else { return nil }
        let lower = key.lowercased()
        if lower.hasPrefix("cached") || lower.hasSuffix("cache") || lower.contains("cacheslots") {
            return .init("Internal cache maintained automatically by Claude Code. Normally no need to edit manually.",
                         es: "Caché interna mantenida automáticamente por Claude Code. Normalmente no hace falta editarla a mano.",
                         docsURL: claudeSettingsURL, internalState: true)
        }
        if lower.contains("migration") || lower.hasSuffix("movedone") || lower.hasPrefix("unpin") {
            return .init("Internal one-time migration marker recorded by Claude Code when upgrading settings.",
                         es: "Marcador interno de migración única registrado por Claude Code al actualizar ajustes.",
                         docsURL: claudeSettingsURL, internalState: true)
        }
        if lower.hasSuffix("count") || lower.hasSuffix("counts") || lower.hasSuffix("impressions")
            || lower.hasSuffix("streak") || lower.hasSuffix("declines") || lower.hasSuffix("noted") {
            return .init("Internal usage or UI counter tracked automatically by Claude Code.",
                         es: "Contador interno de uso o interfaz registrado automáticamente por Claude Code.",
                         docsURL: claudeSettingsURL, internalState: true)
        }
        if lower.hasSuffix("at") || lower.hasSuffix("timestamp") || lower.hasSuffix("lastchecked")
            || lower.hasSuffix("lastfetched") || lower.hasSuffix("lastseen") || lower.hasPrefix("last") {
            return .init("Internal timestamp or last-seen state maintained automatically by Claude Code.",
                         es: "Marca temporal o último estado visto mantenido automáticamente por Claude Code.",
                         docsURL: claudeSettingsURL, internalState: true)
        }
        if lower.hasPrefix("has") || lower.hasSuffix("dismissed") || lower.hasSuffix("seen")
            || lower.hasSuffix("seenkey") || lower.hasSuffix("pushkey") {
            return .init("Internal onboarding, hint or dialog state remembered automatically by Claude Code.",
                         es: "Estado interno de onboarding, sugerencia o diálogo recordado automáticamente por Claude Code.",
                         docsURL: claudeSettingsURL, internalState: true)
        }
        return nil
    }

    // MARK: - Standalone MCP & Codex hooks files

    private static let mcpFileKeys: [String: KeyDoc] = [
        "mcpServers": .init("Map of MCP servers exposed to the agent (`name` → launch command or remote URL).",
                            es: "Mapa de servidores MCP expuestos al agente (`nombre` → comando de arranque o URL remota)."),
        "mcpServers.<name>": .init("Configuration for this MCP server.",
                                   es: "Configuración para este servidor MCP."),
        "command": .init("Executable launched to run a local stdio MCP server (e.g. `npx`, `uvx`, `node`).",
                         es: "Ejecutable lanzado para correr un servidor MCP local por stdio (p. ej. `npx`, `uvx`, `node`)."),
        "args": .init("Command-line arguments passed to the MCP server executable.",
                      es: "Argumentos de línea de comandos pasados al ejecutable del servidor MCP."),
        "env": .init("Environment variables injected into the MCP server process (avoid hardcoding secrets; prefer `${VAR}`).",
                     es: "Variables de entorno inyectadas al proceso del servidor MCP (evita secretos literales; usa `${VAR}`)."),
        "url": .init("Remote HTTP or SSE endpoint URL for a networked MCP server.",
                     es: "URL del endpoint remoto HTTP o SSE para un servidor MCP en red."),
        "serverUrl": .init("Remote endpoint URL for this MCP server.",
                           es: "URL del endpoint remoto para este servidor MCP."),
        "type": .init("Transport protocol used to talk to the MCP server (`stdio`, `http`, `sse`).",
                      es: "Protocolo de transporte usado para comunicarse con el servidor MCP (`stdio`, `http`, `sse`)."),
        "headers": .init("HTTP headers sent when connecting to a remote MCP server.",
                         es: "Cabeceras HTTP enviadas al conectarse a un servidor MCP remoto."),
        "cwd": .init("Working directory used when launching this local MCP server.",
                     es: "Directorio de trabajo usado al lanzar este servidor MCP local."),
        "disabled": .init("When `true`, skips starting this MCP server without removing its definition.",
                          es: "Cuando es `true`, omite iniciar este servidor MCP sin borrar su definición."),
        "enabled": .init("Controls whether this MCP server is active.",
                         es: "Controla si este servidor MCP está activo."),
    ]

    private static let codexHooksKeys: [String: KeyDoc] = [
        "hooks": .init("Lifecycle hooks executed by Codex around tool calls, prompts and session boundaries.",
                       es: "Hooks del ciclo de vida ejecutados por Codex alrededor de llamadas a herramientas, prompts y límites de sesión."),
        "hooks.PreToolUse": .init("Runs before a tool executes; can inspect or block the call.",
                                  es: "Se ejecuta antes de una herramienta; puede inspeccionar o bloquear la llamada."),
        "hooks.PostToolUse": .init("Runs right after a tool finishes.",
                                   es: "Se ejecuta justo después de que termine una herramienta."),
        "hooks.SessionStart": .init("Runs when a Codex session starts.",
                                    es: "Se ejecuta cuando inicia una sesión de Codex."),
        "hooks.SessionEnd": .init("Runs when a Codex session ends.",
                                  es: "Se ejecuta cuando termina una sesión de Codex."),
        "hooks.UserPromptSubmit": .init("Runs when the user submits a prompt.",
                                        es: "Se ejecuta cuando el usuario envía un prompt."),
        "hooks.Stop": .init("Runs when the agent finishes its turn.",
                            es: "Se ejecuta cuando el agente termina su turno."),
        "matcher": .init("Pattern restricting which tool or event triggers this hook.",
                         es: "Patrón que restringe qué herramienta o evento dispara este hook."),
        "command": .init("Shell command executed when the hook triggers.",
                         es: "Comando de shell ejecutado cuando se dispara el hook."),
        "type": .init("Hook execution type (typically `command`).",
                      es: "Tipo de ejecución del hook (normalmente `command`)."),
        "timeout": .init("Maximum time allowed before the hook command is aborted.",
                         es: "Tiempo máximo permitido antes de abortar el comando del hook."),
    ]
}
