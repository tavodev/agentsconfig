# MCP adapter contract

The app edits configuration only; it never starts an MCP process or authenticates
against an endpoint. The mappings below describe the supported adapter contract;
their official sources were checked on 2026-09-10.

| Agent | User destination | Container | Local transport | Remote transport |
| --- | --- | --- | --- | --- |
| Claude Code | `~/.claude.json` | `mcpServers` | `command` string, `args`, `env`, optional `type: stdio` | `type: http` or `sse`, `url`, `headers` |
| Codex | `~/.codex/config.toml` | `mcp_servers` | `command` string, `args`, `env`, `cwd` | Streamable HTTP `url`, `http_headers` |
| Gemini CLI | `~/.gemini/settings.json` | `mcpServers` | `command` string, `args`, `env`, `cwd` | `httpUrl` for Streamable HTTP; `url` for SSE; `headers` |
| OpenCode | `~/.config/opencode/opencode.json` (or existing `.jsonc`) | `mcp` | `type: local`, `command` array, `environment`, `cwd` | `type: remote`, `url`, `headers` |

Sources: [Claude scopes and transports](https://code.claude.com/docs/en/mcp), [Codex MCP](https://learn.chatgpt.com/docs/extend/mcp?surface=cli), [Gemini CLI MCP](https://geminicli.com/docs/tools/mcp-server/), [OpenCode MCP](https://opencode.ai/docs/mcp-servers/), [OpenCode configuration](https://opencode.ai/docs/config/).

Codex/OpenCode support an `enabled` boolean. A disabled server cannot be copied into an adapter without equivalent per-server enablement. Claude/Gemini exclusion or trust policies are not inferred from a server object. Cross-agent copies do not transfer authentication sessions, global policies or approvals; the review warns about this scope.

Timeouts are not interchangeable: Gemini documents request milliseconds, OpenCode tool discovery milliseconds, Codex separate startup/tool seconds. Cross-agent conversion rejects these and all other fields without an established mapping instead of dropping them or claiming raw-key compatibility. It also rejects environment interpolation whose syntax/semantics could change across clients. Same-dialect copies preserve extra fields.

Automatic MCP edits target **Gemini CLI**. Antigravity's user
`~/.gemini/config/mcp_config.json`, workspace `.agents/mcp_config.json` and
legacy IDE files are separate sources. The workspace file is read-only in
AgentsConfig. Unsupported source dialects require manual Source editing. Local
project MCP sources appear in the comparator but are not copy/add destinations.
See [Antigravity MCP](https://antigravity.google/docs/mcp/).

Read-only inventory clients are never add/copy destinations; their servers
appear in the comparator only (decision recorded on 2026-10-16, issue #23):

| Client | Inspected MCP files | Why not a destination |
| --- | --- | --- |
| Cursor / Grok Build | `~/.cursor/mcp.json`, `.cursor/mcp.json`, `~/.grok/config.toml`, `.grok/config.toml` (`[mcp_servers]`) | Inventory only; Agents Window uses `.cursor/mcp.json`, Grok Build Terminal UI uses `.grok/config.toml` and reads `.cursor/mcp.json` for compatibility. Remote transport and interpolation rules are not modelled. |
| Copilot CLI | `~/.copilot/mcp-config.json`, `.mcp.json`, `.github/mcp.json`, plugin `mcp.json` | Inventory only; IDE/cloud policies are not observed. |
| Windsurf / Devin Desktop | `~/.config/devin/mcp_config.json`, `.devin/mcp_config.json`, `.devin/mcp_config.local.json`, and historical `~/.codeium/` locations | Inventory for Devin Local and older installs. Interpolation, team allowlists and effective session precedence have no mapping. |
| Claude Desktop | `~/Library/Application Support/Claude/claude_desktop_config.json` | Remote connectors and extensions live in the app; the file needs an app restart and holds secrets in `env`. |

Sources: [Grok Build Agents Window MCP](https://docs.grok.com/build/agents-window/mcp), [Grok Build settings reference](https://docs.grok.com/build/settings/reference), [Copilot CLI configuration directory](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-config-dir-reference), [Devin Local MCP](https://docs.devin.ai/desktop/devin-local/customizations#mcp-servers), [Devin Desktop FAQ](https://docs.devin.ai/desktop/devin-desktop-faq), [Claude Desktop local servers](https://modelcontextprotocol.io/docs/develop/connect-local-servers).

## Static checks

`McpStaticCheck` inspects each indexed server without launching it, connecting
or authenticating: command resolution (absolute/`~`/`cwd`-relative path that
exists and is executable, or a bare name found on the inspected PATH), variable
references (`${VAR}`, `${env:VAR}`; `${VAR:-default}` and client-provided names
such as `CLAUDE_PROJECT_DIR` or `workspaceFolder` are not reported), Codex
`env_vars`/`bearer_token_env_var`, empty env values, `cwd`, absolute path
arguments, `${file:…}` targets and remote URL syntax (http, https, ws, wss).

PATH limitation: a GUI app inherits launchd's PATH, not the login shell's. The
default environment appends common install folders (Homebrew, `~/.local/bin`,
`~/.cargo/bin`, `~/.bun/bin`, `~/.deno/bin`, `~/.volta/bin`). The opt-in login
shell read runs `$SHELL -l -i` once with a 5 s limit and keeps only PATH and
variable names. Neither source sees variables a client receives from another
terminal, launch agent or its own settings, so findings are hints, not proof
that a session fails.

Every add/copy/replacement is staged for diff review before changing a buffer.
Review records the original buffer and disk state; changes to either invalidate
approval. JSONC/TOML normalization warnings are displayed. TOML edits preserve
unrelated typed values; comments/formatting may normalize. Arguments remain an
ordered list, never a string split on spaces.
