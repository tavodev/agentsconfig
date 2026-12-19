import Foundation
import Yams

struct FlexibleStrings: Decodable {
    var values: [String]
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) { values = [string] }
        else { values = try container.decode([String].self) }
    }
}
struct KnowledgeHeader: Decodable {
    var name: String?
    var description: String?
    var license: String?
    var compatibility: String?
    var allowedTools: FlexibleStrings?
    var paths: FlexibleStrings?
    var globs: FlexibleStrings?
    var applyTo: FlexibleStrings?
    var alwaysApply: Bool?
    var disableModelInvocation: Bool?
    var userInvocable: Bool?
    enum CodingKeys: String, CodingKey {
        case name, description, license, compatibility, paths, globs, applyTo, alwaysApply
        case allowedTools = "allowed-tools", disableModelInvocation = "disable-model-invocation", userInvocable = "user-invocable"
    }
}
enum Frontmatter {
    struct Parsed { var header: KnowledgeHeader?; var body: String; var issue: String? }
    static func parse(_ text: String) -> Parsed {
        // Fast path: most files without leading `---` return immediately
        // without allocating normalized strings or line arrays.
        var copy = text
        enum ScanResult {
            case noFrontmatter
            case unclosed
            case closed(yaml: String, body: String)
        }
        let scanned: ScanResult = copy.withUTF8 { buf in
            let count = buf.count
            guard count >= 3, buf[0] == 0x2D, buf[1] == 0x2D, buf[2] == 0x2D else { return .noFrontmatter }
            var cursor = 3
            if cursor < count && buf[cursor] == 0x0D && cursor + 1 < count && buf[cursor + 1] == 0x0A {
                cursor += 2
            } else if cursor < count && buf[cursor] == 0x0A {
                cursor += 1
            } else if cursor == count {
                return .unclosed
            } else {
                return .noFrontmatter
            }
            let yamlStart = cursor
            while cursor < count {
                let lineStart = cursor
                while cursor < count && buf[cursor] != 0x0A { cursor += 1 }
                var lineEnd = cursor
                if lineEnd > lineStart && buf[lineEnd - 1] == 0x0D { lineEnd -= 1 }
                let lineLen = lineEnd - lineStart
                if lineLen == 3 &&
                    ((buf[lineStart] == 0x2D && buf[lineStart + 1] == 0x2D && buf[lineStart + 2] == 0x2D) ||
                     (buf[lineStart] == 0x2E && buf[lineStart + 1] == 0x2E && buf[lineStart + 2] == 0x2E)) {
                    let yamlEnd = lineStart > yamlStart ? (buf[lineStart - 1] == 0x0A
                        ? (lineStart - 2 >= yamlStart && buf[lineStart - 2] == 0x0D ? lineStart - 2 : lineStart - 1)
                        : lineStart) : yamlStart
                    let yaml = String(decoding: buf[yamlStart..<yamlEnd], as: UTF8.self)
                        .replacingOccurrences(of: "\r\n", with: "\n")
                    let bodyStart = cursor < count ? cursor + 1 : count
                    let body = String(decoding: buf[bodyStart..<count], as: UTF8.self)
                        .replacingOccurrences(of: "\r\n", with: "\n")
                    return .closed(yaml: yaml, body: body)
                }
                if cursor < count { cursor += 1 }
            }
            return .unclosed
        }
        switch scanned {
        case .noFrontmatter:
            return .init(body: text)
        case .unclosed:
            return .init(body: text, issue: "Frontmatter closing delimiter is missing.")
        case .closed(let yaml, let body):
            guard yaml.utf8.count <= 65_536 else { return .init(body: text, issue: "Frontmatter exceeds 64 KiB.") }
            do {
                let header = try YAMLDecoder().decode(KnowledgeHeader.self, from: yaml)
                return .init(header: header, body: body)
            } catch { return .init(body: text, issue: "Invalid YAML frontmatter or unsupported metadata type.") }
        }
    }
}

/// Common path globs; unsupported patterns stay conditional instead of claiming
/// a match or exclusion. Inputs are bounded before compiling a regular expression.
enum KnowledgeGlob {
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var compiledCache: [String: NSRegularExpression] = [:]

    static func matches(_ path: String, pattern: String) -> Bool? {
        guard pattern.count <= 1_024, !pattern.contains("["), !pattern.contains("{"), !pattern.hasPrefix("!") else { return nil }
        cacheLock.lock()
        let cached = compiledCache[pattern]
        cacheLock.unlock()
        let regex: NSRegularExpression
        if let cached {
            regex = cached
        } else {
            var expr = "^"
            let chars = Array(pattern)
            var i = 0
            while i < chars.count {
                if chars[i] == "*", i + 1 < chars.count, chars[i + 1] == "*" {
                    i += 2
                    if i < chars.count, chars[i] == "/" { expr += "(?:.*/)?"; i += 1 }
                    else { expr += ".*" }
                } else if chars[i] == "*" { expr += "[^/]*"; i += 1 }
                else if chars[i] == "?" { expr += "[^/]"; i += 1 }
                else { expr += NSRegularExpression.escapedPattern(for: String(chars[i])); i += 1 }
            }
            guard let compiled = try? NSRegularExpression(pattern: expr + "$") else { return nil }
            cacheLock.lock()
            if compiledCache.count > 512 { compiledCache.removeAll(keepingCapacity: true) }
            compiledCache[pattern] = compiled
            cacheLock.unlock()
            regex = compiled
        }
        return regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
    }
}
