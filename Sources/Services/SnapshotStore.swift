import Foundation
import CryptoKit

/// Per-file snapshot history under
/// `~/Library/Application Support/AgentsConfig/History` (or the
/// `AGENTSCONFIG_HOME` equivalent in test/demo runs).
///
/// Layout (index format 2):
///   History/<sha256(canonical tracked path)>/   0700
///     index.json      {"format":2,"path":…,"entries":[…]}   0600
///     .index.lock     flock for cross-instance index ops
///     objects/<sha256(content)>                 0600, deduplicated blobs
///
/// Identity: every version has a UUID `id`, independent of timestamp and
/// content — A→B→A inside one second stays three distinct, recoverable
/// versions. Content is content-addressed and shared between entries; the
/// GC only deletes a blob when no surviving entry references it.
///
/// Path identity: the *tracked* path spelling, standardized — symlinks are
/// never resolved, so history survives delete/recreate cycles (writes go
/// through to the real target anyway, see AtomicWriter). Two different
/// spellings of the same file get separate histories.
///
/// Legacy dirs (path with "/"→"__") are migrated lazily and never
/// destructively: they are renamed `*.migrated` only after the new index
/// verifies. A legacy dir shared by two colliding spellings is ambiguous —
/// it is kept untouched and surfaced as an error instead of being guessed.
struct SnapshotStore {

    enum HistoryError: LocalizedError {
        case corruptIndex(String)
        case ambiguousLegacy(legacy: String, alternate: String)
        case cannotLock(String)
        case changedDuringReview
        case incompleteRemoval(String)
        case incompletePurge([String])
        case unsafeHistoryRoot(String)

        var errorDescription: String? {
            switch self {
            case .corruptIndex(let p):
                return "History index is corrupt: \(p)"
            case .ambiguousLegacy(let l, let alt):
                return "Ambiguous legacy history \(l) — also maps to \(alt)"
            case .cannotLock(let p):
                return "Cannot lock history index: \(p)"
            case .changedDuringReview:
                return "History changed during review. Review the removal again."
            case .incompleteRemoval(let error):
                return "History entries were updated, but content cleanup failed: \(error)"
            case .incompletePurge(let paths):
                return "\(paths.count) history item(s) could not be deleted."
            case .unsafeHistoryRoot(let p):
                return "The history folder is not a regular folder; nothing was deleted: \(p)"
            }
        }
    }

    struct IndexEntry: Codable {
        var id: String
        var ts: TimeInterval
        var hash: String
        var file: String          // content blob name (= hash, format 2)
        var origin: String
        var changeCount: Int
        var summary: String

        init(id: String = UUID().uuidString, ts: TimeInterval, hash: String,
             file: String, origin: String, changeCount: Int, summary: String) {
            self.id = id; self.ts = ts; self.hash = hash; self.file = file
            self.origin = origin; self.changeCount = changeCount
            self.summary = summary
        }

        // Tolerant decode: format-1 entries carry no `id`.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
            ts = try c.decode(TimeInterval.self, forKey: .ts)
            hash = try c.decode(String.self, forKey: .hash)
            file = try c.decode(String.self, forKey: .file)
            origin = try c.decode(String.self, forKey: .origin)
            changeCount = (try? c.decode(Int.self, forKey: .changeCount)) ?? 0
            summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        }
    }

    private struct IndexFile: Codable {
        var format: Int           // 2
        var path: String          // canonical path this index belongs to
        var entries: [IndexEntry]
    }

    private let root: URL
    private let permissionBoundary: URL
    private let keyProvider: any HistoryKeyProvider
    var now: () -> Date
    var historyLimit: () -> Int
    var writeIndexFile: (Data, URL) throws -> Void = { try AtomicWriter.write($0, to: $1) }
    var removeContentFile: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    /// Failure-injection seam for resumable full-tree encryption migration.
    var writeEncryptionFile: (Data, URL) throws -> Void = { try AtomicWriter.write($0, to: $1) }
    var onEncryptionScan: () -> Void = {}
    private var encryption: HistoryEncryption { .init(root: root, keyProvider: keyProvider, writeMigrationFile: writeEncryptionFile, onRepresentationScan: onEncryptionScan) }
    /// Whether a path is a known config file — used to detect legacy
    /// dir-name ambiguity during migration. Defaults to on-disk existence.
    var isPathTracked: (String) -> Bool

    init(root: URL? = nil,
         permissionBoundary: URL? = nil,
         now: @escaping () -> Date = Date.init,
         historyLimit: @escaping () -> Int = { AppSettings.historyLimit },
         keyProvider: (any HistoryKeyProvider)? = nil,
         isPathTracked: ((String) -> Bool)? = nil) {
        self.root = root ?? AppPaths.applicationSupport
            .appendingPathComponent("AgentsConfig/History", isDirectory: true)
        self.permissionBoundary = permissionBoundary ?? AppPaths.applicationSupport
        self.now = now
        self.historyLimit = historyLimit
        self.keyProvider = keyProvider ?? HistoryKeychain()
        self.isPathTracked = isPathTracked
            ?? { FileManager.default.fileExists(atPath: $0) }
    }

    struct EncryptionWorkerInput: Sendable {
        let root: URL
        let keyProvider: any HistoryKeyProvider
        func setEncryption(enabled: Bool) throws -> HistoryEncryption.Status {
            let encryption = HistoryEncryption(root: root, keyProvider: keyProvider)
            try encryption.setEnabled(enabled)
            return try encryption.status()
        }
        func resumeEncryption() throws -> HistoryEncryption.Status {
            let encryption = HistoryEncryption(root: root, keyProvider: keyProvider)
            try encryption.resume()
            return try encryption.status()
        }
    }
    func encryptionWorkerInput() -> EncryptionWorkerInput { .init(root: root, keyProvider: keyProvider) }
    func encryptionStatus() throws -> HistoryEncryption.Status { try encryption.status() }
    func setEncryption(enabled: Bool) throws { try encryption.setEnabled(enabled) }
    func resumeEncryption() throws { try encryption.resume() }
    @discardableResult
    func secureExistingPermissions() -> [String] {
        do { return try encryption.withRootLock(create: false) { secureExistingPermissionsUnlocked() } }
        catch is HistoryEncryption.RootAbsent { return [] }
        catch { return [root.path] }
    }

    func loadHistory(for path: String) throws -> [FileVersion] {
        do {
            return try encryption.withRootLock(create: false) {
                try encryption.requireReadable()
                return try loadHistoryUnlocked(for: path)
            }
        } catch is HistoryEncryption.RootAbsent { return [] }
    }
    /// `loadHistory(for:)` for many paths under one root-lock hold (a scan
    /// preloads every tracked file). Same per-path results and errors.
    func loadHistories(for paths: [String]) -> [String: Result<[FileVersion], Error>] {
        func all(_ result: Result<[FileVersion], Error>) -> [String: Result<[FileVersion], Error>] {
            Dictionary(paths.map { ($0, result) }, uniquingKeysWith: { first, _ in first })
        }
        guard !paths.isEmpty else { return [:] }
        do {
            return try encryption.withRootLock(create: false) {
                do { try encryption.requireReadable() } catch { return all(.failure(error)) }
                var out: [String: Result<[FileVersion], Error>] = [:]
                for path in paths where out[path] == nil {
                    out[path] = Result { try loadHistoryUnlocked(for: path) }
                }
                return out
            }
        } catch is HistoryEncryption.RootAbsent {
            return all(.success([]))
        } catch {
            return all(.failure(error))
        }
    }
    /// Baseline snapshots for files without history, recorded in chunks
    /// under the root lock (a first launch records hundreds). A path whose
    /// index gained entries meanwhile (e.g. a save) is left alone. Returns
    /// each path's history afterwards, or the error a single `record` would.
    func recordBaselines(_ items: [(path: String, content: String)],
                         chunk: Int = 32) -> [String: Result<[FileVersion], Error>] {
        var out: [String: Result<[FileVersion], Error>] = [:]
        var start = 0
        while start < items.count {
            let batch = items[start..<min(items.count, start + chunk)]
            start += chunk
            do {
                try encryption.withRootLock(create: true) {
                    do { try encryption.requireWritable() } catch {
                        for item in batch { out[item.path] = .failure(error) }
                        return
                    }
                    var wrote = false
                    for item in batch {
                        out[item.path] = Result {
                            let existing = try loadHistoryUnlocked(for: item.path)
                            if !existing.isEmpty { return existing }
                            if let recorded = try recordUnlocked(path: item.path, content: item.content,
                                                                 origin: .baseline, changes: []) {
                                wrote = true
                                return [recorded]
                            }
                            return try loadHistoryUnlocked(for: item.path)
                        }
                    }
                    if wrote { encryption.didWrite() }
                }
            } catch {
                for item in batch { out[item.path] = .failure(error) }
            }
        }
        return out
    }
    func content(for path: String, version: FileVersion) -> String? {
        try? encryption.withRootLock(create: false) {
            try encryption.requireReadable()
            return contentUnlocked(for: path, version: version)
        }
    }
    func removeVersions(for path: String, ids: Set<String>, expectedIDs: Set<String>) throws {
        try encryption.withRootLock(create: true) {
            try encryption.requireWritable()
            try removeVersionsUnlocked(for: path, ids: ids, expectedIDs: expectedIDs)
            encryption.didWrite()
        }
    }
    func cleanupOrphans(for path: String) throws {
        try encryption.withRootLock(create: true) {
            try encryption.requireWritable()
            try cleanupOrphansUnlocked(for: path)
            encryption.didWrite()
        }
    }
    func purgeSummary() -> PurgeSummary {
        (try? encryption.withRootLock(create: false) { purgeSummaryUnlocked() }) ?? PurgeSummary()
    }
    func purgeAll() throws {
        do {
            try encryption.withRootLock(create: false) {
                try purgeAllUnlocked()
                encryption.didWrite()
            }
        } catch is HistoryEncryption.RootAbsent { return }
    }
    @discardableResult
    func record(path: String, content: String, origin: FileVersion.Origin, changes: [SemanticChange]) throws -> FileVersion? {
        try encryption.withRootLock(create: true) {
            try encryption.requireWritable()
            let result = try recordUnlocked(path: path, content: content, origin: origin, changes: changes)
            encryption.didWrite()
            return result
        }
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    /// Lowercase hex digest. Formats through a byte table and hashes UTF-8
    /// directly without copying the string into a temporary `Data`.
    static func sha256(_ s: String) -> String {
        var copy = s
        let digest: SHA256.Digest = copy.withUTF8 { buf in
            SHA256.hash(data: buf)
        }
        var out = [UInt8](); out.reserveCapacity(64)
        for byte in digest {
            out.append(hexDigits[Int(byte >> 4)]); out.append(hexDigits[Int(byte & 0x0f)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Canonical document identity: the tracked spelling with `.`/`..`
    /// collapsed. Symlinks are intentionally *not* resolved — identity must
    /// be stable across existence flips (delete → recreate).
    static func canonicalPath(_ path: String) -> String {
        var copy = path
        let isClean = copy.withUTF8 { buf -> Bool in
            guard buf.count > 0, buf[0] == 0x2F else { return false }
            if buf.count > 1 && buf[buf.count - 1] == 0x2F { return false }
            guard let base = buf.baseAddress else { return false }
            if memmem(base, buf.count, "//", 2) != nil { return false }
            if memmem(base, buf.count, "/.", 2) != nil { return false }
            return true
        }
        if isClean { return path }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// Unique, collision-free per-document history directory name.
    static func historyDirName(for path: String) -> String {
        sha256(canonicalPath(path))
    }

    private func dir(for path: String) -> URL {
        root.appendingPathComponent(Self.historyDirName(for: path), isDirectory: true)
    }
    private func objectsDir(_ dir: URL) -> URL {
        dir.appendingPathComponent("objects", isDirectory: true)
    }
    private func indexURL(_ dir: URL) -> URL {
        dir.appendingPathComponent("index.json")
    }

    /// History dirs/files are ours: create 0700 and tighten the chain up to
    /// (but not including) "Application Support", which other apps share.
    private func ensurePrivateTree(_ dir: URL) throws {
        let fm = FileManager.default
        let stopPath = permissionBoundary.path
        var inspect = dir
        while inspect.path.hasPrefix(stopPath + "/") {
            if let type = Self.fileType(inspect), type != S_IFDIR { throw HistoryError.unsafeHistoryRoot(inspect.path) }
            inspect = inspect.deletingLastPathComponent()
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        var u = dir
        while u.path.hasPrefix(stopPath + "/") {
            var info = stat()
            guard lstat(u.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw HistoryError.unsafeHistoryRoot(u.path) }
            // Avoid changing ctime on every snapshot: the root-mode cache depends on it.
            if info.st_mode & 0o7777 != 0o700 { try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: u.path) }
            u = u.deletingLastPathComponent()
        }
    }

    /// One-time audit for history written before private modes were enforced.
    /// Only touches paths under this store's root; deletes nothing.
    /// Returns the paths it could not secure.
    @discardableResult
    private func secureExistingPermissionsUnlocked() -> [String] {
        // readdir + one lstat per entry: the FileManager enumerator with URL
        // resource values held the root lock ~10× longer on large histories.
        var failed: [String] = []
        var info = stat()
        guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return failed }
        func secure(_ path: String, mode: mode_t, isDir: Bool) {
            // Already private: skip the metadata write (this runs every launch).
            let wanted: mode_t = isDir ? 0o700 : 0o600
            guard mode & 0o777 != wanted else { return }
            // Permission hardening must not chmod a symlink's outside target.
            if fchmodat(AT_FDCWD, path, wanted, AT_SYMLINK_NOFOLLOW) != 0 { failed.append(path) }
        }
        secure(root.path, mode: info.st_mode, isDir: true)
        var pending = [root.path]
        while let directory = pending.popLast() {
            guard let handle = opendir(directory) else { continue }
            defer { closedir(handle) }
            while let entry = readdir(handle) {
                let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                    String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
                }
                guard name != ".", name != ".." else { continue }
                let path = directory + "/" + name
                guard lstat(path, &info) == 0 else { continue }
                let type = info.st_mode & S_IFMT
                if type == S_IFLNK { continue }
                secure(path, mode: info.st_mode, isDir: type == S_IFDIR)
                if type == S_IFDIR { pending.append(path) }
            }
        }
        return failed
    }

    // MARK: - reads

    /// Newest first. Throws on a corrupt or foreign index — a corrupt index
    /// must never be treated as an empty history that may be overwritten.
    private func loadHistoryUnlocked(for path: String) throws -> [FileVersion] {
        let dir = dir(for: path)
        // Reads never create or chmod anything unless a legacy migration is
        // pending: a path without history stays without a history dir.
        if !FileManager.default.fileExists(atPath: dir.path) {
            guard hasLegacyDir(for: path) else { return [] }
            try encryption.requireWritable()
            try ensurePrivateTree(dir)
        }
        let entries: [IndexEntry]
        do {
            entries = try withIndexLock(dir, recreate: false) {
                try migrateIfNeeded(for: path) ?? loadIndex(for: path)
            }
        } catch is DirectoryVanished { return [] }
        let sorted = entries.enumerated().sorted { lhs, rhs in
            lhs.element.ts == rhs.element.ts
                ? lhs.offset > rhs.offset
                : lhs.element.ts > rhs.element.ts
        }
        return sorted.map { pair in
            let e = pair.element
            return FileVersion(id: e.id,
                               date: Date(timeIntervalSince1970: e.ts),
                               hash: e.hash, file: e.file,
                               origin: FileVersion.Origin(rawValue: e.origin) ?? .external,
                               changeCount: e.changeCount, summary: e.summary)
        }
    }

    private func contentUnlocked(for path: String, version: FileVersion) -> String? {
        // path-escape protection: only content-addressed blob names are read
        guard isValidBlobName(version.file), version.file == version.hash
        else { return nil }
        let url = objectsDir(dir(for: path)).appendingPathComponent(version.file)
        guard let text = readRegularContent(url), Self.sha256(text) == version.hash else { return nil }
        return text
    }

    private func readRegularContent(_ url: URL) -> String? {
        guard let data = try? encryption.read(url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Latest snapshot for restore-UI affordances.
    func latestContent(for path: String) -> (content: String, version: FileVersion)? {
        guard let v = try? loadHistory(for: path).first,
              let c = content(for: path, version: v) else { return nil }
        return (c, v)
    }

    // MARK: - record

    /// Publish the reduced index before removing unreferenced objects. The
    /// reviewed ID set must still match; newly recorded versions are never
    /// removed under an earlier purge confirmation. Legacy backups stay intact.
    private func removeVersionsUnlocked(for path: String, ids: Set<String>, expectedIDs: Set<String>) throws {
        let directory = dir(for: path)
        try ensurePrivateTree(directory)
        try withIndexLock(directory) {
            let entries = try migrateIfNeeded(for: path) ?? loadIndex(for: path)
            guard Set(entries.map(\.id)) == expectedIDs, ids.isSubset(of: expectedIDs) else {
                throw HistoryError.changedDuringReview
            }
            let remaining = entries.filter { !ids.contains($0.id) }
            try saveIndex(remaining, for: path)
            try cleanupObjects(in: directory, retained: Set(remaining.map(\.file)))
        }
    }

    /// Retry physical cleanup against the current locked index. New references
    /// remain protected even if more versions were recorded after an error.
    private func cleanupOrphansUnlocked(for path: String) throws {
        let directory = dir(for: path)
        try ensurePrivateTree(directory)
        try withIndexLock(directory) {
            let entries = try migrateIfNeeded(for: path) ?? loadIndex(for: path)
            try cleanupObjects(in: directory, retained: Set(entries.map(\.file)))
        }
    }

    private func cleanupObjects(in directory: URL, retained: Set<String>) throws {
        let objects = objectsDir(directory)
        guard FileManager.default.fileExists(atPath: objects.path) else { return }
        var failure: Error?
        for name in try FileManager.default.contentsOfDirectory(atPath: objects.path)
            where isValidBlobName(name) && !retained.contains(name) {
            let url = objects.appendingPathComponent(name)
            do {
                let type = try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
                guard type == .typeRegular || type == .typeSymbolicLink else { continue }
                try removeContentFile(url)
            } catch { failure = error }
        }
        if let failure { throw HistoryError.incompleteRemoval(failure.localizedDescription) }
    }

    // MARK: - global purge

    /// What a global purge would delete, measured with `lstat` only:
    /// symlinks are counted as entries, never followed or sized.
    struct PurgeSummary: Equatable, Sendable {
        /// Per-file history directories: format 2 plus unmigrated legacy.
        var histories = 0
        /// Legacy `*.migrated` backups kept after a migration.
        var legacyBackups = 0
        /// Index entries that could be read (corrupt indexes count 0).
        var versions = 0
        /// Total size of regular files.
        var bytes: Int64 = 0
        /// Anything else at the root (stray files, links).
        var otherItems = 0
        var isEmpty: Bool { histories == 0 && legacyBackups == 0 && otherItems == 0 }
    }

    private static func fileType(_ url: URL) -> mode_t? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }

    private func purgeSummaryUnlocked() -> PurgeSummary {
        var summary = PurgeSummary()
        guard Self.fileType(root) == S_IFDIR,
              let names = try? FileManager.default.contentsOfDirectory(atPath: root.path)
        else { return summary }
        for name in names where name != HistoryEncryption.markerName {
            let url = root.appendingPathComponent(name)
            guard Self.fileType(url) == S_IFDIR else {
                summary.otherItems += 1
                summary.bytes += Self.regularBytes(url)
                continue
            }
            summary.bytes += Self.regularBytes(url)
            if name.hasSuffix(".migrated") {
                summary.legacyBackups += 1
            } else if isValidBlobName(name) {
                summary.histories += 1
                if let text = readRegularContent(indexURL(url)),
                   let idx = try? JSONDecoder().decode(IndexFile.self, from: Data(text.utf8)) {
                    summary.versions += idx.entries.count
                }
            } else {
                summary.histories += 1
                if let text = readRegularContent(url.appendingPathComponent("index.json")),
                   let entries = try? JSONDecoder().decode([IndexEntry].self, from: Data(text.utf8)) {
                    summary.versions += entries.count
                }
            }
        }
        return summary
    }

    /// Sum of regular-file sizes under `url`, without following symlinks.
    private static func regularBytes(_ url: URL) -> Int64 {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return 0 }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return Int64(info.st_size)
        case S_IFDIR:
            let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            return names.reduce(0) { $0 + regularBytes(url.appendingPathComponent($1)) }
        default: return 0
        }
    }

    /// Deletes everything under the history root, keeping the root itself.
    /// Symlinks are unlinked, never followed, so their targets survive.
    /// Format-2 directories are emptied under their `.index.lock` (like
    /// `removeVersions`); the lock file and directory go last, still locked,
    /// and `withIndexLock` waiters notice the unlinked inode. Legacy and
    /// `.migrated` directories go first so a migration racing the purge
    /// cannot repopulate an already purged format-2 directory. Every
    /// failure is collected and reported; retrying removes what remains.
    private func purgeAllUnlocked() throws {
        switch Self.fileType(root) {
        case nil: return
        case S_IFDIR: break
        default: throw HistoryError.unsafeHistoryRoot(root.path)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        let hashed = Set(names.filter { isValidBlobName($0) && Self.fileType(root.appendingPathComponent($0)) == S_IFDIR })
        var failures: [String] = []
        for name in names where !hashed.contains(name) && name != HistoryEncryption.markerName {
            removeTree(root.appendingPathComponent(name), failures: &failures)
        }
        for name in hashed.sorted() {
            purgeHistoryDir(root.appendingPathComponent(name, isDirectory: true), failures: &failures)
        }
        if !failures.isEmpty { throw HistoryError.incompletePurge(failures) }
        try encryption.didPurge()
    }

    private func purgeHistoryDir(_ dir: URL, failures: inout [String]) {
        let lock = dir.appendingPathComponent(".index.lock")
        do {
            try withIndexLock(dir, recreate: false) {
                var local: [String] = []
                for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) where name != ".index.lock" {
                    removeTree(dir.appendingPathComponent(name), failures: &local)
                }
                // Keep the lock (and so the directory) if anything survived:
                // a retry must still serialize against other writers.
                if local.isEmpty {
                    removeTree(lock, failures: &local)
                    removeTree(dir, failures: &local)
                }
                failures += local
            }
        } catch is DirectoryVanished {
            return
        } catch {
            // A lock that is not a regular file cannot serialize anyone
            // (`withIndexLock` refuses it too): the directory is unusable.
            if let type = Self.fileType(lock), type != S_IFREG {
                removeTree(dir, failures: &failures)
            } else {
                failures.append(dir.path)
            }
        }
    }

    /// Depth-first removal that never descends through a symlink.
    private func removeTree(_ url: URL, failures: inout [String]) {
        guard let type = Self.fileType(url) else {
            if errno != ENOENT { failures.append(url.path) }
            return
        }
        if type == S_IFDIR, let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) {
            let before = failures.count
            for name in names { removeTree(url.appendingPathComponent(name), failures: &failures) }
            guard failures.count == before else { return }
        }
        do { try removeContentFile(url) } catch { failures.append(url.path) }
    }

    /// Records a snapshot. Throws on any storage failure — a missing backup
    /// must be able to abort the caller's write (F2). Returns nil only when
    /// the content is identical to the newest snapshot.
    @discardableResult
    private func recordUnlocked(path: String, content: String, origin: FileVersion.Origin,
                changes: [SemanticChange]) throws -> FileVersion? {
        let dir = dir(for: path)
        try ensurePrivateTree(dir)
        return try withIndexLock(dir) {
            var entries = try migrateIfNeeded(for: path) ?? loadIndex(for: path)
            let hash = Self.sha256(content)

            // write the content blob first — an index entry must never
            // reference content that doesn't exist on disk
            let objects = objectsDir(dir)
            try ensurePrivateTree(objects)
            let blob = objects.appendingPathComponent(hash)
            if !FileManager.default.fileExists(atPath: blob.path) {
                try AtomicWriter.write(encryption.encoded(Data(content.utf8), for: blob), to: blob)
            }
            guard readRegularContent(blob) == content else {
                throw HistoryError.corruptIndex(indexURL(dir).path)
            }
            if entries.last?.hash == hash { return nil }

            let ts = now().timeIntervalSince1970
            let entry = IndexEntry(ts: ts, hash: hash, file: hash,
                                   origin: origin.rawValue,
                                   changeCount: changes.count,
                                   summary: DiffEngine.storageSummary(changes))
            entries.append(entry)
            var dropped = Set<String>()
            let limit = max(1, historyLimit())
            while entries.count > limit {   // ring buffer
                dropped.insert(entries.removeFirst().file)
            }
            try saveIndex(entries, for: path)
            let retained = Set(entries.map(\.file))
            for file in dropped.subtracting(retained) where isValidBlobName(file) {
                try? removeContentFile(objects.appendingPathComponent(file))
            }
            return FileVersion(id: entry.id,
                               date: Date(timeIntervalSince1970: ts),
                               hash: hash, file: hash, origin: origin,
                               changeCount: changes.count, summary: entry.summary)
        }
    }

    /// The history directory disappeared (global purge) while a reader
    /// waited for its lock: there is nothing left to read.
    private struct DirectoryVanished: Error {}

    /// Serialize index read-modify-write across processes via flock.
    /// The lock file is never followed through a symlink. A global purge
    /// unlinks the lock while holding it, so after acquiring, the held inode
    /// must still be the one at the path; otherwise a waiter would hold a
    /// stale lock next to a fresh one. Writers recreate the directory and
    /// retry; readers (`recreate: false`) report it vanished.
    private func withIndexLock<T>(_ dir: URL, recreate: Bool = true, _ body: () throws -> T) throws -> T {
        let lock = dir.appendingPathComponent(".index.lock")
        for attempt in 0..<8 {
            if attempt > 0, recreate { try ensurePrivateTree(dir) }
            let fd = open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else {
                if errno == ENOENT, !recreate { throw DirectoryVanished() }
                if errno == ENOENT, attempt == 0 { continue }
                throw HistoryError.cannotLock(lock.path)
            }
            defer { close(fd) }
            guard flock(fd, LOCK_EX) == 0 else { throw HistoryError.cannotLock(lock.path) }
            defer { flock(fd, LOCK_UN) }
            var held = stat(), current = stat()
            guard fstat(fd, &held) == 0, lstat(lock.path, &current) == 0,
                  held.st_dev == current.st_dev, held.st_ino == current.st_ino else { continue }
            return try body()
        }
        throw HistoryError.cannotLock(lock.path)
    }

    private func loadIndex(for path: String) throws -> [IndexEntry] {
        let url = indexURL(dir(for: path))
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try encryption.read(url)
        guard
              let idx = try? JSONDecoder().decode(IndexFile.self, from: data),
              idx.format == 2,
              idx.path == Self.canonicalPath(path)
        else { throw HistoryError.corruptIndex(url.path) }
        return idx.entries
    }

    private func saveIndex(_ entries: [IndexEntry], for path: String) throws {
        let idx = IndexFile(format: 2, path: Self.canonicalPath(path),
                            entries: entries)
        let url = indexURL(dir(for: path))
        try writeIndexFile(encryption.encoded(JSONEncoder().encode(idx), for: url), url)
    }

    private func isValidBlobName(_ name: String) -> Bool {
        name.count == 64 && name.allSatisfy(\.isHexDigit)
    }

    private func isValidLegacyContentName(_ name: String) -> Bool {
        name.hasSuffix(".txt") && !name.contains("/") && !name.contains("..")
    }

    // MARK: - legacy migration (format 1 → 2)

    private func legacyLocation(for path: String) -> (name: String, url: URL) {
        let name = path.replacingOccurrences(of: "/", with: "__")
        return (name, root.appendingPathComponent(name, isDirectory: true))
    }

    private func hasLegacyDir(for path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: legacyLocation(for: path).url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// Migrates a legacy `__`-sanitized dir into the hashed layout if one
    /// exists and no format-2 dir is present yet. Returns the index entries
    /// when a format-2 index already existed (validated once, not twice).
    private func migrateIfNeeded(for path: String) throws -> [IndexEntry]? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let newDir = dir(for: path)
        if fm.fileExists(atPath: indexURL(newDir).path) {
            return try loadIndex(for: path)
        }

        let (legacyName, legacyDir) = legacyLocation(for: path)
        guard fm.fileExists(atPath: legacyDir.path, isDirectory: &isDir),
              isDir.boolValue else { return nil }
        try encryption.requireWritable()

        // Ambiguity: another existing/tracked spelling may share this dir.
        guard legacyName.components(separatedBy: "__").count <= 13 else {
            throw HistoryError.ambiguousLegacy(legacy: legacyName, alternate: "too many possible paths")
        }
        for alt in legacyAlternates(legacyName) {
            let altPath = Self.canonicalPath(alt)
            if altPath != Self.canonicalPath(path), isPathTracked(altPath) {
                throw HistoryError.ambiguousLegacy(legacy: legacyName,
                                                   alternate: altPath)
            }
        }

        let data = try encryption.read(legacyDir.appendingPathComponent("index.json"))
        guard
              let legacy = try? JSONDecoder().decode([IndexEntry].self, from: data)
        else {
            throw HistoryError.corruptIndex(
                legacyDir.appendingPathComponent("index.json").path)
        }

        try ensurePrivateTree(newDir)
        let objects = objectsDir(newDir)
        try ensurePrivateTree(objects)

        var entries: [IndexEntry] = []
        for e in legacy {
            guard isValidLegacyContentName(e.file),
                  let text = readRegularContent(legacyDir.appendingPathComponent(e.file)) else {
                throw HistoryError.corruptIndex(legacyDir.appendingPathComponent("index.json").path)
            }
            let hash = Self.sha256(text)
            let blob = objects.appendingPathComponent(hash)
            if !fm.fileExists(atPath: blob.path) {
                try AtomicWriter.write(encryption.encoded(Data(text.utf8), for: blob), to: blob)
            }
            guard readRegularContent(blob) == text else {
                throw HistoryError.corruptIndex(indexURL(newDir).path)
            }
            entries.append(IndexEntry(ts: e.ts, hash: hash, file: hash,
                                      origin: e.origin,
                                      changeCount: e.changeCount,
                                      summary: e.summary))
        }
        try saveIndex(entries, for: path)

        // verify the migrated index before touching the legacy tree
        let verified = try loadIndex(for: path)
        try? fm.moveItem(
            at: legacyDir,
            to: root.appendingPathComponent(legacyName + ".migrated",
                                            isDirectory: true))
        return verified
    }

    /// All path spellings that sanitize to the same legacy dir name: each
    /// "__" separator may be a literal "__" or a "/" join.
    private func legacyAlternates(_ legacyName: String) -> [String] {
        let parts = legacyName.components(separatedBy: "__")
        guard parts.count > 1, parts.count <= 13 else { return [] }
        var out: [String] = []
        for mask in 0..<(1 << (parts.count - 1)) {
            var s = parts[0]
            for i in 1..<parts.count {
                s += ((mask >> (i - 1)) & 1) == 1 ? "/" : "__"
                s += parts[i]
            }
            out.append(s)
        }
        return out
    }
}
