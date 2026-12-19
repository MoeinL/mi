import Foundation

/// Text that may arrive either as a plain JSON string (`"映匣"`) or as a
/// localized dictionary (`{ "zh-Hans": "映匣", "en": "Yingxia" }`).
struct LocalizedText: Codable, Hashable {
    var values: [String: String]
    var fallback: String

    init(_ string: String) {
        self.fallback = string
        self.values = [:]
    }

    init(values: [String: String], fallback: String = "") {
        self.values = values
        self.fallback = fallback
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) {
            self.fallback = text
            self.values = [:]
            return
        }
        if let map = try? container.decode([String: String].self) {
            self.values = map
            self.fallback = ""
            return
        }
        if let number = try? container.decode(Double.self) {
            self.fallback = String(number)
            self.values = [:]
            return
        }
        self.fallback = ""
        self.values = [:]
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if values.isEmpty {
            try container.encode(fallback)
        } else {
            try container.encode(values)
        }
    }

    var isEmpty: Bool {
        resolved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Picks Simplified Chinese first, then English, then any available value.
    var resolved: String {
        for key in ["zh-Hans", "zh_CN", "zh", "zh-Hant", "en", "en-US"] {
            if let value = values[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        if let first = values.sorted(by: { $0.key < $1.key }).first(where: {
            !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return first.value
        }
        return fallback
    }

    func text(for language: String) -> String {
        if let exact = values[language], !exact.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return exact
        }
        return resolved
    }
}

/// One entry inside a store `index.json`.
struct PluginCatalogItem: Identifiable, Codable, Hashable {
    var id: String
    var name: LocalizedText
    var version: String
    var description: LocalizedText
    var author: String
    var url: String
    var sha256: String?
    var channel: String?
    var tag: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, version, description, author, url, sha256, channel, tag
    }

    init(
        id: String,
        name: LocalizedText,
        version: String,
        description: LocalizedText,
        author: String,
        url: String,
        sha256: String? = nil,
        channel: String? = nil,
        tag: String? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.author = author
        self.url = url
        self.sha256 = sha256
        self.channel = channel
        self.tag = tag
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decode(String.self, forKey: .id)) ?? ""
        if let decodedName = try? container.decode(LocalizedText.self, forKey: .name) {
            name = decodedName
        } else {
            name = LocalizedText(id)
        }
        version = (try? container.decode(String.self, forKey: .version)) ?? "0.0.0"
        description = (try? container.decode(LocalizedText.self, forKey: .description)) ?? LocalizedText("")
        if let plainAuthor = try? container.decode(String.self, forKey: .author) {
            author = plainAuthor
        } else if let localizedAuthor = try? container.decode(LocalizedText.self, forKey: .author) {
            author = localizedAuthor.resolved
        } else {
            author = "未知作者"
        }
        url = (try? container.decode(String.self, forKey: .url)) ?? ""
        sha256 = try? container.decodeIfPresent(String.self, forKey: .sha256)
        channel = try? container.decodeIfPresent(String.self, forKey: .channel)
        tag = try? container.decodeIfPresent(String.self, forKey: .tag)
    }
}

/// Top-level `index.json` document published by a plugin store.
struct PluginStoreIndex: Codable, Hashable {
    var name: LocalizedText
    var plugins: [PluginCatalogItem]

    private enum CodingKeys: String, CodingKey {
        case name, plugins
    }

    init(name: LocalizedText, plugins: [PluginCatalogItem]) {
        self.name = name
        self.plugins = plugins
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let decodedName = try? container.decode(LocalizedText.self, forKey: .name) {
            name = decodedName
        } else {
            name = LocalizedText("")
        }
        plugins = (try? container.decode([PluginCatalogItem].self, forKey: .plugins)) ?? []
    }
}

/// A subscribed plugin store, persisted locally.
struct PluginRepository: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var url: String
    var addedAt: Date
    var lastUpdated: Date?
    var plugins: [PluginCatalogItem]

    init(
        id: UUID = UUID(),
        name: String,
        url: String,
        addedAt: Date = Date(),
        lastUpdated: Date? = nil,
        plugins: [PluginCatalogItem] = []
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.addedAt = addedAt
        self.lastUpdated = lastUpdated
        self.plugins = plugins
    }
}

/// Parsed `plugin.json` manifest inside a `.codaplugin` package.
struct PluginManifest: Codable, Hashable {
    var id: String
    var name: LocalizedText
    var version: String
    var author: String
    var description: LocalizedText
    var main: String
    var host: String?
    var permissions: [String]

    private enum CodingKeys: String, CodingKey {
        case id, name, version, author, description, main, host, permissions
    }

    init(
        id: String,
        name: LocalizedText,
        version: String,
        author: String,
        description: LocalizedText,
        main: String = "index.js",
        host: String? = nil,
        permissions: [String] = []
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.author = author
        self.description = description
        self.main = main
        self.host = host
        self.permissions = permissions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decode(String.self, forKey: .id)) ?? ""
        if let decodedName = try? container.decode(LocalizedText.self, forKey: .name) {
            name = decodedName
        } else {
            name = LocalizedText(id)
        }
        version = (try? container.decode(String.self, forKey: .version)) ?? "0.0.0"
        if let plainAuthor = try? container.decode(String.self, forKey: .author) {
            author = plainAuthor
        } else if let localizedAuthor = try? container.decode(LocalizedText.self, forKey: .author) {
            author = localizedAuthor.resolved
        } else {
            author = ""
        }
        description = (try? container.decode(LocalizedText.self, forKey: .description)) ?? LocalizedText("")
        let rawMain = (try? container.decode(String.self, forKey: .main)) ?? "index.js"
        let trimmedMain = rawMain.trimmingCharacters(in: .whitespacesAndNewlines)
        main = trimmedMain.isEmpty ? "index.js" : trimmedMain
        host = try? container.decodeIfPresent(String.self, forKey: .host)
        permissions = (try? container.decode([String].self, forKey: .permissions)) ?? []
    }

    static func parse(data: Data) throws -> PluginManifest {
        do {
            return try JSONDecoder().decode(PluginManifest.self, from: data)
        } catch {
            throw PluginError.invalidManifest(error.localizedDescription)
        }
    }
}

/// Metadata for a plugin extracted under `Documents/plugins/{id}/`.
struct InstalledPlugin: Identifiable, Codable, Hashable {
    var id: String
    var name: LocalizedText
    var version: String
    var author: String
    var description: LocalizedText
    var mainFile: String
    var sourceURL: String?
    var repositoryURL: String?
    var sha256: String?
    var isEnabled: Bool
    var installedAt: Date
    var entryPaths: [String]
    var hostRequirement: String?
    var permissions: [String]

    init(
        id: String,
        name: LocalizedText,
        version: String,
        author: String,
        description: LocalizedText,
        mainFile: String,
        sourceURL: String? = nil,
        repositoryURL: String? = nil,
        sha256: String? = nil,
        isEnabled: Bool = true,
        installedAt: Date = Date(),
        entryPaths: [String] = [],
        hostRequirement: String? = nil,
        permissions: [String] = []
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.author = author
        self.description = description
        self.mainFile = mainFile
        self.sourceURL = sourceURL
        self.repositoryURL = repositoryURL
        self.sha256 = sha256
        self.isEnabled = isEnabled
        self.installedAt = installedAt
        self.entryPaths = entryPaths
        self.hostRequirement = hostRequirement
        self.permissions = permissions
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, version, author, description, mainFile, sourceURL, repositoryURL
        case sha256, isEnabled, installedAt, entryPaths, hostRequirement, permissions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = (try? container.decode(LocalizedText.self, forKey: .name)) ?? LocalizedText(id)
        version = (try? container.decode(String.self, forKey: .version)) ?? "0.0.0"
        author = (try? container.decode(String.self, forKey: .author)) ?? ""
        description = (try? container.decode(LocalizedText.self, forKey: .description)) ?? LocalizedText("")
        mainFile = (try? container.decode(String.self, forKey: .mainFile)) ?? "index.js"
        sourceURL = try? container.decodeIfPresent(String.self, forKey: .sourceURL)
        repositoryURL = try? container.decodeIfPresent(String.self, forKey: .repositoryURL)
        sha256 = try? container.decodeIfPresent(String.self, forKey: .sha256)
        isEnabled = (try? container.decode(Bool.self, forKey: .isEnabled)) ?? true
        installedAt = (try? container.decode(Date.self, forKey: .installedAt)) ?? Date()
        entryPaths = (try? container.decode([String].self, forKey: .entryPaths)) ?? []
        hostRequirement = try? container.decodeIfPresent(String.self, forKey: .hostRequirement)
        permissions = (try? container.decode([String].self, forKey: .permissions)) ?? []
    }
}

/// Live validation state for one installed plugin.
enum PluginStatus: Equatable {
    case notChecked
    case verifying
    case ready(exportKeys: [String], sources: [String])
    case failed(String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .notChecked:
            return "未验证"
        case .verifying:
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

/// Result returned by `PluginService.verifyPlugin(_:)`.
struct PluginVerifyResult: Equatable {
    let succeeded: Bool
    let exportKeys: [String]
    let sources: [String]
    let logs: [String]
    let errorMessage: String?
}
