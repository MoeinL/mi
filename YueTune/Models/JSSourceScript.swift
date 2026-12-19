import Foundation

/// Header metadata parsed from the `@key value` comment block at the top of an
/// LX-style JavaScript custom source file.
struct JSScriptMetadata: Codable, Equatable {
    var name: String = ""
    var description: String = ""
    var version: String = ""
    var author: String = ""
    var homepage: String = ""

    /// Parses `@name`, `@description`, `@version`, `@author` and `@homepage`
    /// from header comments such as `/*! ... */`, `/** ... */` or `// ...` lines.
    static func parse(from code: String) -> JSScriptMetadata {
        var metadata = JSScriptMetadata()
        let lines = code.components(separatedBy: .newlines)
        for rawLine in lines.prefix(120) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("/*!") {
                line.removeFirst(3)
            } else if line.hasPrefix("/**") {
                line.removeFirst(3)
            } else if line.hasPrefix("/*") {
                line.removeFirst(2)
            } else if line.hasPrefix("//") {
                line.removeFirst(2)
            } else if line.hasPrefix("*") {
                line.removeFirst()
            }
            line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasSuffix("*/") {
                line.removeLast(2)
                line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard line.hasPrefix("@") else { continue }
            let body = String(line.dropFirst())
            let parts = body.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard let keyPart = parts.first else { continue }
            let key = keyPart.lowercased()
            let value = parts.count > 1
                ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            guard !value.isEmpty else { continue }
            switch key {
            case "name":
                if metadata.name.isEmpty { metadata.name = value }
            case "description", "desc":
                if metadata.description.isEmpty { metadata.description = value }
            case "version":
                if metadata.version.isEmpty { metadata.version = value }
            case "author", "authors":
                if metadata.author.isEmpty { metadata.author = value }
            case "homepage", "repository", "repo", "url":
                if metadata.homepage.isEmpty { metadata.homepage = value }
            default:
                break
            }
        }
        return metadata
    }
}

/// Live initialization state of an imported JS source script.
enum JSSourceStatus: Equatable {
    case notChecked
    case initializing
    case ready([String])
    case failed(String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    /// Short status label shown in the script list (`就绪` / `加载失败`).
    var title: String {
        switch self {
        case .notChecked:
            return "未验证"
        case .initializing:
            return "验证中…"
        case .ready:
            return "就绪"
        case .failed:
            return "加载失败"
        }
    }

    var failureReason: String? {
        if case .failed(let reason) = self { return reason }
        return nil
    }
}

/// An imported LX-style `.js` custom audio source script.
///
/// Metadata (without the script body) is persisted in `UserDefaults` by
/// `LibraryStore`, while the full script body is stored separately in
/// `Documents/js-sources/{id}.js`.
struct JSSourceScript: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var version: String
    var author: String
    var sourceURL: String?
    var code: String
    var supportedSources: [String]
    var isEnabled: Bool
    var addedAt: Date

    /// Known LX-style music platform keys.
    static let knownPlatforms = ["wy", "tx", "kg", "kw", "mg"]

    static let platformNames: [String: String] = [
        "wy": "网易云音乐",
        "tx": "QQ 音乐",
        "kg": "酷狗音乐",
        "kw": "酷我音乐",
        "mg": "咪咕音乐"
    ]

    init(
        id: UUID = UUID(),
        name: String? = nil,
        version: String? = nil,
        author: String? = nil,
        sourceURL: String? = nil,
        code: String,
        supportedSources: [String]? = nil,
        isEnabled: Bool = false,
        addedAt: Date = Date()
    ) {
        let meta = JSScriptMetadata.parse(from: code)
        self.id = id
        self.name = (name?.nilIfBlank) ?? (meta.name.nilIfBlank) ?? "未命名 JS 音源"
        self.version = (version?.nilIfBlank) ?? (meta.version.nilIfBlank) ?? "1.0.0"
        self.author = (author?.nilIfBlank) ?? (meta.author.nilIfBlank) ?? "未知作者"
        self.sourceURL = sourceURL?.nilIfBlank
        self.code = code
        self.supportedSources = supportedSources ?? JSSourceScript.detectPlatforms(in: code)
        self.isEnabled = isEnabled
        self.addedAt = addedAt
    }

    var metadata: JSScriptMetadata {
        JSScriptMetadata.parse(from: code)
    }

    var scriptDescription: String {
        metadata.description
    }

    var homepage: String {
        metadata.homepage
    }

    /// Platform tags shown in the list; prefers the sources reported by
    /// `inited`, falling back to scanning the script text.
    var platformTags: [String] {
        if supportedSources.isEmpty {
            return JSSourceScript.detectPlatforms(in: code)
        }
        return supportedSources
    }

    var platformDisplayNames: [String] {
        platformTags.map { tag in
            JSSourceScript.platformNames[tag] ?? tag
        }
    }

    /// Lightweight scan of `sources: { wy: { ... } }` style declarations used
    /// before the script has been initialized.
    static func detectPlatforms(in code: String) -> [String] {
        let pattern = "(?m)(?:^|[,{\\s])[\"']?(wy|tx|kg|kw|mg)[\"']?\\s*:\\s*\\{"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsCode = code as NSString
        let matches = regex.matches(in: code, range: NSRange(location: 0, length: nsCode.length))
        var found = Set<String>()
        for match in matches where match.numberOfRanges > 1 {
            let tag = nsCode.substring(with: match.range(at: 1)).lowercased()
            found.insert(tag)
        }
        let ordered = knownPlatforms.filter { found.contains($0) }
        let extras = found.subtracting(ordered).sorted()
        return ordered + extras
    }
}
