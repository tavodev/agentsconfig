import Foundation

/// Where Orca keeps its data and which account it has selected, resolved the
/// way Orca 1.4.246 does (`getOrcaUserDataPath` in `codex-home-paths.ts`,
/// `resolveLaunchUserDataPath` in `launch-user-data-path.ts`,
/// `ClaudeProfileRouter.pointerPath` in `claude-profile-router.ts`).
///
/// Never reads Orca's settings store (`orca-data.json` / SQLite, which also
/// holds sealed secrets) nor exposes any credentials. For Codex account homes,
/// only the non-secret `email` claim of `tokens.id_token` in `auth.json` is
/// decoded in memory for display; `auth.json` is never listed, cached, or
/// snapshotted. Two things stay unknown:
/// - whether a `claude-profiles/<id>` folder still belongs to a registered
///   account (the registry is `claudeManagedAccounts` in that store; Orca
///   itself keeps retired Codex homes on disk), so no profile is marked
///   orphaned;
/// - which Codex account is selected (`activeCodexManagedAccountId`, same
///   store; the runtime home only carries a copy of that account's
///   credentials), so no Codex home is marked selected.
extension OrcaIntegration {
    /// UserDefaults key of the folder chosen in Settings (nil: default).
    static let dataPathKey = "orcaDataPath"
    static let dataPathEnvironmentKey = "ORCA_USER_DATA_PATH"

    /// Read once, like `AppPaths.environmentHome`: `root` is consulted per key row.
    private static let processDataPath = ProcessInfo.processInfo.environment[dataPathEnvironmentKey]

    /// Folder chosen in Settings → Configuration folders, if any.
    static var customDataPath: String? {
        guard let path = AppSettings.defaults.string(forKey: dataPathKey), !path.isEmpty else { return nil }
        return path
    }

    /// Where `root` comes from, for Settings.
    enum DataRootOrigin: Equatable { case chosen, environment, standard }

    /// Orca's data folder: the folder chosen in Settings, else
    /// `ORCA_USER_DATA_PATH` from the app's environment (only outside
    /// isolated runs), else `~/Library/Application Support/orca`.
    static func dataRoot(custom: String?, environment: String?, isolated: Bool, home: String) -> (path: String, origin: DataRootOrigin) {
        if let custom, !custom.isEmpty {
            return (standardized(custom, home: home), .chosen)
        }
        // Orca tests `if (process.env.ORCA_USER_DATA_PATH)`: an empty value is unset.
        if !isolated, let environment, !environment.isEmpty {
            return (standardized(environment, home: home), .environment)
        }
        return (home + "/Library/Application Support/orca", .standard)
    }

    /// Resolution actually in use. An isolated run (`AppPaths.overrideHome`,
    /// `AGENTSCONFIG_HOME`) never reads the app environment: it always uses
    /// the folder under the isolated home unless Settings chose another.
    static var dataRootResolution: (path: String, origin: DataRootOrigin) {
        let isolated = AppPaths.overrideHome != nil || AppPaths.environmentHome != nil || AppSettings.isIsolatedRun
        return dataRoot(custom: customDataPath, environment: processDataPath, isolated: isolated, home: AppPaths.home)
    }

    /// Node's `path.resolve` makes a relative value absolute against the
    /// working directory, which for a GUI app is meaningless; a relative
    /// value is resolved against the home instead. `~` is expanded.
    private static func standardized(_ path: String, home: String) -> String {
        var path = path
        if path == "~" { path = home } else if path.hasPrefix("~/") { path = home + path.dropFirst(1) }
        if !path.hasPrefix("/") { path = home + "/" + path }
        // `URL.standardized` folds `.`/`..` without NSString's `/private` stripping,
        // which would break path identity with tracked files.
        var result = URL(fileURLWithPath: path).standardized.path
        while result.count > 1, result.hasSuffix("/") { result.removeLast() }
        return result
    }

    // MARK: - Selected account

    /// Home in `claude-profiles/selected-host`, the pointer Orca writes for
    /// terminals. Empty or absent: "System default" (`~/.claude`) is in use,
    /// or no managed account exists. Holds a path only, never a secret.
    static func selectedClaudeHome(root: String) -> String? {
        let file = root + "/claude-profiles/selected-host"
        guard let text = try? Parsers.readText(at: file, limit: 64 * 1024) else { return nil }
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }

    /// True when `home` is the Claude profile Orca has selected.
    static func isSelectedClaudeHome(_ home: String, root: String) -> Bool {
        guard let selected = selectedClaudeHome(root: root) else { return false }
        if selected == home { return true }
        let a = AppPaths.canonicalPath(selected) ?? (selected as NSString).standardizingPath
        let b = AppPaths.canonicalPath(home) ?? (home as NSString).standardizingPath
        return a == b
    }

    // MARK: - Orca-managed hook commands

    private static let encodedCommandRegex = try! NSRegularExpression(pattern: #"\s-EncodedCommand\s+(\S+)"#, options: .caseInsensitive)

    /// Orca's `createManagedCommandMatcher("codex-hook.sh")`, the Codex
    /// counterpart of `isManagedHookCommand` (Claude).
    static func isManagedCodexHookCommand(_ command: String?) -> Bool {
        guard let command, !command.isEmpty else { return false }
        var search = command
        if command.utf8.contains(UInt8(ascii: "-")),
           let match = encodedCommandRegex.firstMatch(in: command, range: NSRange(command.startIndex..., in: command)),
           let range = Range(match.range(at: 1), in: command),
           let data = Data(base64Encoded: String(command[range])),
           let decoded = String(data: data, encoding: .utf16LittleEndian) {
            search += "\n" + decoded
        }
        let normalized = search.replacingOccurrences(of: "\\", with: "/")
        if ["sh", "cmd", "ps1"].contains(where: { normalized.contains("agent-hooks/codex-hook." + $0) }) { return true }
        return normalized.split(separator: "\n", omittingEmptySubsequences: false)
            .contains { ($0 + " ").contains("agent-hooks/orca-agent-hook.exe codex ") }
    }

    /// Status hook Orca installs for this agent family (`claude-code…` or
    /// `codex…`), wherever it appears — Orca also installs them in the
    /// regular homes used by "System default".
    static func isManagedHook(_ command: String, agentID: String) -> Bool {
        if agentID.hasPrefix("claude-code") { return isManagedHookCommand(command) }
        if agentID.hasPrefix("codex") { return isManagedCodexHookCommand(command) }
        return false
    }

    /// Short, stable label of a home: account folder (first 8 characters,
    /// as in the agent name) or "runtime".
    static func accountLabel(_ home: Home) -> String {
        home.account.map { String($0.prefix(8)) } ?? "runtime"
    }

    // MARK: - Account email (display only)

    /// Account email associated with an Orca home, for display only:
    /// - Claude Code: `oauthAccount.emailAddress` from `<home>/.claude.json`.
    /// - Codex account home: `email` claim from the `tokens.id_token` JWT in
    ///   `<home>/auth.json` (the file is never listed, stored, or exposed).
    /// Returns `nil` for the shared Codex runtime home or when unavailable.
    static func accountEmail(kind: Kind, homePath: String, account: String?) -> String? {
        guard account != nil else { return nil }
        switch kind {
        case .claude:
            guard let text = try? Parsers.readText(at: homePath + "/.claude.json",
                                                   limit: Parsers.maximumBackgroundBytes),
                  text.contains("oauthAccount") else { return nil }
            return claudeAccountEmail(fromJSONData: Data(text.utf8))
        case .codex:
            guard let text = try? Parsers.readText(at: homePath + "/auth.json",
                                                   limit: 256 * 1024),
                  text.contains("id_token") else { return nil }
            return codexAccountEmail(fromAuthJSONData: Data(text.utf8))
        }
    }

    static func accountEmail(forAgentID agentID: String, homePath: String) -> String? {
        guard let range = agentID.range(of: idPrefix) else { return nil }
        let suffix = String(agentID[range.upperBound...])
        guard !suffix.isEmpty, suffix != "runtime" else { return nil }
        let kind: Kind
        if agentID.hasPrefix("claude-code") { kind = .claude }
        else if agentID.hasPrefix("codex") { kind = .codex }
        else { return nil }
        return accountEmail(kind: kind, homePath: homePath, account: suffix)
    }

    static func claudeAccountEmail(fromJSONData data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = root["oauthAccount"] as? [String: Any],
              let email = account["emailAddress"] as? String else { return nil }
        return sanitizeEmail(email)
    }

    /// Reads only the `email` claim from `tokens.id_token` inside a Codex
    /// `auth.json` payload; ignores every other key and never retains tokens.
    static func codexAccountEmail(fromAuthJSONData data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = root["tokens"] as? [String: Any],
              let idToken = tokens["id_token"] as? String else { return nil }
        return jwtEmailClaim(from: idToken)
    }

    /// Extracts the `email` claim from the payload segment of a JWT without
    /// inspecting the header or signature.
    static func jwtEmailClaim(from token: String) -> String? {
        let segments = token.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3, !segments[1].isEmpty else { return nil }
        var base64 = segments[1]
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        guard let payloadData = Data(base64Encoded: base64),
              let payload = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let email = payload["email"] as? String else { return nil }
        return sanitizeEmail(email)
    }

    private static func sanitizeEmail(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 254 else { return nil }
        guard !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || $0 == " " }) else {
            return nil
        }
        let parts = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return trimmed
    }
}
