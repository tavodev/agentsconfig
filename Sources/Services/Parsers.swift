import Foundation
import TOMLKit

/// Parses file text into a Foundation tree ([String: Any] / [Any] / scalars)
/// that DiffEngine and the structured views can walk.
@MainActor enum Parsers {
    nonisolated static let maximumFileBytes = 2_000_000
    nonisolated static let maximumBackgroundBytes = 16_000_000

    enum InputError: Error, LocalizedError {
        case tooLarge, backgroundTooLarge, unreadable
        var errorDescription: String? {
            switch self {
            case .tooLarge: "File exceeds the 2 MB inspection limit. Use an external editor."
            case .backgroundTooLarge: "File exceeds the 16 MB background limit. Use an external editor."
            case .unreadable: "Could not read the current file"
            }
        }
    }

    /// Bound actual reads too, including a file that grows after stat.
    nonisolated static func readText(at path: String, limit: Int = maximumFileBytes) throws -> String {
        let limitError: InputError = limit > maximumFileBytes ? .backgroundTooLarge : .tooLarge
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { close(fd) }
        // fstat on the open descriptor: the size of what is actually read
        // (a symlink's target, not the link), without an xattr lookup.
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        if (info.st_mode & S_IFMT) == S_IFDIR { throw InputError.unreadable }
        let isRegular = (info.st_mode & S_IFMT) == S_IFREG
        if isRegular {
            if info.st_size > Int64(limit) { throw limitError }
            if info.st_size == 0 { return "" }
        }
        let maxRead = limit + 1
        var bytes: [UInt8] = []
        let initialCap = isRegular ? min(Int(info.st_size), limit) + 1 : 4096
        bytes.reserveCapacity(initialCap)
        var chunk = [UInt8](repeating: 0, count: min(max(initialCap, 4096), 65_536))
        while bytes.count < maxRead {
            let remaining = maxRead - bytes.count
            let toRead = min(chunk.count, remaining)
            let n = chunk.withUnsafeMutableBytes { buf in
                Darwin.read(fd, buf.baseAddress!, toRead)
            }
            if n < 0 {
                if errno == EINTR { continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            if n == 0 { break }
            bytes.append(contentsOf: chunk[0..<n])
        }
        guard bytes.count <= limit else { throw limitError }
        guard let text = String(validating: bytes, as: UTF8.self) else { throw InputError.unreadable }
        return text
    }

    static func parse(_ text: String, format: ConfigFormat) -> (tree: Any?, error: String?) {
        guard text.utf8.count <= maximumFileBytes else { return (nil, L(InputError.tooLarge.localizedDescription)) }
        let result = parseInBackground(text, format: format)
        return (result.tree, localizedError(result.error))
    }

    nonisolated static func localizedError(_ error: String?) -> String? {
        guard let error else { return nil }
        for prefix in ["Invalid JSON: ", "Invalid TOML: "] where error.hasPrefix(prefix) {
            return L(prefix + "%@", String(error.dropFirst(prefix.count)))
        }
        return L(error)
    }

    /// Pure parser entry used inside the background worker. No preferences,
    /// localization singleton or mutable Foundation tree crosses actor boundaries.
    nonisolated static func parseInBackground(_ text: String, format: ConfigFormat) -> (tree: Any?, error: String?) {
        guard text.utf8.count <= maximumBackgroundBytes else { return (nil, "File exceeds the 16 MB limit.") }
        switch format {
        case .json:
            return parseJSON(text)
        case .jsonc:
            return parseJSON(stripJSONTrailingCommas(stripJSONComments(text)))
        case .toml:
            return parseTOML(text)
        case .markdown, .shell, .dsl, .plist, .text, .binary:
            return (nil, nil)
        }
    }

    private nonisolated static func parseJSON(_ text: String) -> (Any?, String?) {
        var copy = text
        return copy.withUTF8 { buffer -> (Any?, String?) in
            let data: Data
            if let base = buffer.baseAddress, buffer.count > 0 {
                data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: buffer.count, deallocator: .none)
            } else {
                data = Data()
            }
            do {
                let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
                return (obj, nil)
            } catch {
                return (nil, friendlyJSONError(error, in: text))
            }
        }
    }

    private nonisolated static func parseTOML(_ text: String) -> (Any?, String?) {
        do {
            let table = try TOMLTable(string: text)
            let json = table.convert(to: .json)
            guard let data = json.data(using: .utf8) else { return (nil, "TOML→JSON empty") }
            let obj = try JSONSerialization.jsonObject(with: data)
            return (obj, nil)
        } catch {
            return (nil, String(format: "Invalid TOML: %@", error.localizedDescription))
        }
    }

    private nonisolated static let jsonErrorCharRegex = try! NSRegularExpression(pattern: "around character (\\d+)")

    /// Extract the byte offset from JSONSerialization errors for friendlier messages.
    private nonisolated static func friendlyJSONError(_ error: Error, in text: String) -> String {
        let msg = error.localizedDescription
        // "The data couldn't be read... around line X" isn't provided; derive via debugDescription char index.
        let dbg = (error as NSError).debugDescription
        let ns = dbg as NSString
        if let match = jsonErrorCharRegex.firstMatch(in: dbg, range: NSRange(location: 0, length: ns.length)),
           let idx = Int(ns.substring(with: match.range(at: 1))) {
            let line = text.utf8.prefix(idx).reduce(1) { $0 + ($1 == 0x0A ? 1 : 0) }
            return String(format: "Invalid JSON — error near line %d: %@", line, msg)
        }
        return String(format: "Invalid JSON: %@", msg)
    }

    /// Remove // and /* */ comments without touching string literals.
    nonisolated static func stripJSONComments(_ text: String) -> String {
        var copy = text
        let hasSlash = copy.withUTF8 { buf in
            buf.baseAddress.map { memchr($0, Int32(UInt8(ascii: "/")), buf.count) != nil } ?? false
        }
        guard hasSlash else { return text }
        return copy.withUTF8 { bytes in
            var out: [UInt8] = []
            out.reserveCapacity(bytes.count)
            var i = 0
            let count = bytes.count
            var inString = false
            var inLine = false
            var inBlock = false
            while i < count {
                let c = bytes[i]
                let next: UInt8 = i + 1 < count ? bytes[i + 1] : 0
                if inLine {
                    if c == 0x0A { inLine = false; out.append(c) }
                } else if inBlock {
                    if c == 0x2A && next == 0x2F { inBlock = false; i += 1 }
                } else if inString {
                    out.append(c)
                    if c == 0x5C && i + 1 < count {
                        i += 1
                        out.append(bytes[i])
                    } else if c == 0x22 {
                        inString = false
                    }
                } else {
                    if c == 0x22 { inString = true; out.append(c) }
                    else if c == 0x2F && next == 0x2F { inLine = true }
                    else if c == 0x2F && next == 0x2A { inBlock = true; i += 1 }
                    else { out.append(c) }
                }
                i += 1
            }
            return String(decoding: out, as: UTF8.self)
        }
    }

    /// Remove trailing commas before `}` or `]` outside string literals.
    private nonisolated static func stripJSONTrailingCommas(_ text: String) -> String {
        var copy = text
        let hasComma = copy.withUTF8 { buf in
            buf.baseAddress.map { memchr($0, Int32(UInt8(ascii: ",")), buf.count) != nil } ?? false
        }
        guard hasComma else { return text }
        return copy.withUTF8 { bytes in
            var out: [UInt8] = []
            out.reserveCapacity(bytes.count)
            var quoted = false
            var escaped = false
            var i = 0
            let count = bytes.count
            while i < count {
                let c = bytes[i]
                if quoted {
                    out.append(c)
                    if escaped { escaped = false }
                    else if c == 0x5C { escaped = true }
                    else if c == 0x22 { quoted = false }
                } else if c == 0x22 {
                    quoted = true; out.append(c)
                } else if c == 0x2C {
                    var next = i + 1
                    while next < count {
                        let b = bytes[next]
                        if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D { next += 1 } else { break }
                    }
                    if next == count || (bytes[next] != 0x7D && bytes[next] != 0x5D) { out.append(c) }
                } else {
                    out.append(c)
                }
                i += 1
            }
            return String(decoding: out, as: UTF8.self)
        }
    }

    static func serializeJSON(_ obj: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(
                withJSONObject: obj,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ) else { return nil }
        var s = String(data: data, encoding: .utf8) ?? ""
        if !s.hasSuffix("\n") { s += "\n" }
        return s
    }

    /// Serialize a Foundation tree back to TOML text via TOMLKit.
    /// Note: normalizes formatting and drops comments — Codex rewrites this
    /// file itself, so that's acceptable.
    static func serializeTOML(_ obj: Any) -> String? {
        guard let dict = obj as? [String: Any] else { return nil }
        let table = TOMLTable()
        for (k, v) in dict { table[k] = toTOMLValue(v) }
        var s = table.convert(to: .toml)
        if !s.hasSuffix("\n") { s += "\n" }
        return s
    }

    /// Edits only the selected MCP table in TOML's native typed tree. Dates,
    /// large integers and unrelated tables never round-trip through JSON.
    static func updatingTOMLMcp(_ text: String, container: String, name: String,
                                spec: [String: Any]) throws -> String {
        let table = try TOMLTable(string: text)
        if let value = table[container], value.table == nil {
            throw McpAdapter.Failure(message: L("The MCP container must be an object."))
        }
        let servers = table[container]?.table ?? TOMLTable()
        servers[name] = try checkedTOMLValue(spec)
        table[container] = servers
        return table.convert(to: .toml) + "\n"
    }

    private static func checkedTOMLValue(_ value: Any) throws -> TOMLValueConvertible {
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
            if !["f", "d"].contains(String(cString: n.objCType)), let integer = Int(n.stringValue) { return integer }
            if n.doubleValue.isFinite { return n.doubleValue }
        } else if let string = value as? String { return string }
        else if let dict = value as? [String: Any] {
            let table = TOMLTable()
            for (key, child) in dict { table[key] = try checkedTOMLValue(child) }
            return table
        } else if let array = value as? [Any] {
            let result = TOMLArray()
            for child in array { result.append(try checkedTOMLValue(child)) }
            return result
        }
        throw McpAdapter.Failure(message: L("This MCP value cannot be represented safely in TOML."))
    }

    static func toTOMLValue(_ v: Any) -> TOMLValueConvertible? {
        switch v {
        case is NSNull:
            return nil
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
            if n.doubleValue == n.doubleValue.rounded() && abs(n.doubleValue) < 9e15 {
                return n.intValue
            }
            return n.doubleValue
        case let s as String:
            return s
        case let d as [String: Any]:
            let t = TOMLTable()
            for (k, val) in d { t[k] = toTOMLValue(val) }
            return t
        case let a as [Any]:
            let arr = TOMLArray()
            for e in a { if let tv = toTOMLValue(e) { arr.append(tv) } }
            return arr
        default:
            return String(describing: v)
        }
    }
}
