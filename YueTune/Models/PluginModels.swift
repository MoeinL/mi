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

// MARK: - Runtime capability summaries

/// One capability block (`search@1`, `auth@1`, `playback.audio@1`, ...) exported
/// by a source registered with `coda.sources.register`.
struct PluginCapabilityInfo {
    let methods: [String]
    let data: [String: Any]

    func has(_ method: String) -> Bool {
        methods.contains(method)
    }

    var qualities: [String] {
        (data["qualities"] as? [Any])?.compactMap { $0 as? String } ?? []
    }

    var modules: [String] {
        (data["modules"] as? [Any])?.compactMap { $0 as? String } ?? []
    }

    var blocks: [[String: Any]] {
        (data["blocks"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }

    var shelves: [[String: Any]] {
        (data["shelves"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }

    var needsLogin: Bool {
        (data["needsLogin"] as? Bool) ?? false
    }

    var namesOwnTiers: Bool {
        (data["namesOwnTiers"] as? Bool) ?? false
    }
}

/// Summary of one source registered by an activated plugin.
struct PluginSourceSummary {
    let sourceID: String
    let capabilities: [String: PluginCapabilityInfo]

    func has(_ capability: String, _ method: String) -> Bool {
        capabilities[capability]?.has(method) ?? false
    }

    func hasCapability(_ capability: String) -> Bool {
        capabilities[capability] != nil
    }

    static func parseList(_ raw: String) -> [PluginSourceSummary] {
        guard let data = raw.data(using: .utf8),
              let array = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [Any] else {
            return []
        }
        return array.compactMap { element -> PluginSourceSummary? in
            guard let dict = element as? [String: Any],
                  let sourceID = dict["sourceID"] as? String else { return nil }
            let capabilityDict = (dict["capabilities"] as? [String: Any]) ?? [:]
            var capabilities: [String: PluginCapabilityInfo] = [:]
            for (key, value) in capabilityDict {
                let info = value as? [String: Any] ?? [:]
                let methods = (info["methods"] as? [Any])?.compactMap { $0 as? String } ?? []
                let payload = (info["data"] as? [String: Any]) ?? [:]
                capabilities[key] = PluginCapabilityInfo(methods: methods, data: payload)
            }
            return PluginSourceSummary(sourceID: sourceID, capabilities: capabilities)
        }
    }
}

// MARK: - Host call payloads

/// Error raised by a plugin capability; `message` is the plugin's readable text.
struct PluginHostError: LocalizedError {
    let code: String
    let message: String
    let detailsJSON: String?

    var errorDescription: String? { message }
    var isAuthRequired: Bool { code == "auth-required" }
    var isCancelled: Bool { code == "cancelled" }

    init(code: String, message: String, detailsJSON: String? = nil) {
        self.code = code
        self.message = message
        self.detailsJSON = detailsJSON
    }

    static func from(payload: [String: Any]) -> PluginHostError {
        let code = (payload["code"] as? String)
            ?? (payload["code"] != nil ? "\(payload["code"]!)" : "error")
        let message = (payload["message"] as? String) ?? code
        var detailsJSON: String?
        if let details = payload["details"], !(details is NSNull) {
            if JSONSerialization.isValidJSONObject([details]),
               let data = try? JSONSerialization.data(withJSONObject: [details], options: []),
               let text = String(data: data, encoding: .utf8), text.count >= 2 {
                detailsJSON = String(text.dropFirst().dropLast())
            } else if JSONSerialization.isValidJSONObject(details),
                      let data = try? JSONSerialization.data(withJSONObject: details, options: []),
                      let text = String(data: data, encoding: .utf8) {
                detailsJSON = text
            }
        }
        return PluginHostError(code: code, message: message, detailsJSON: detailsJSON)
    }
}

/// Audio source returned by `playback.audio@1.getAudioSource`.
struct PluginAudioSource {
    let url: URL
    let quality: String?
    let format: String?
    let title: String?
    let bitrate: Int?
    let size: Int?
    let durationMs: Int?
    let encryptionScheme: String?
    let encryptionKey: String?
}

/// QR code challenge returned by `auth@1.createQr`.
struct PluginQrChallenge: Equatable {
    let key: String
    let url: String
    let prompt: String?
}

/// One poll answer from `auth@1.checkLogin`.
struct PluginLoginCheck {
    let status: String
    let credentialsJSON: String?
    let nickname: String?
    let message: String?
}

/// Final result of a sign-in flow.
struct PluginLoginResult {
    let credentialsJSON: String?
    let nickname: String?
}

/// Cached signed-in profile for one plugin.
struct PluginAccountState: Codable, Equatable {
    var loggedIn: Bool
    var userId: String?
    var nickname: String?
    var avatarUrl: String?
    var membership: String?
}

/// One shelf produced from a plugin's `coda.home@1` / `coda.charts@1` data.
struct PluginDiscoverShelf: Identifiable {
    let id = UUID()
    let pluginID: String
    let title: String
    let subtitle: String
    let tracks: [Track]
}

/// Active plugin that can search, or only resolve playback.
struct PluginSearchSource: Identifiable {
    let id: String
    let name: String
    let canSearch: Bool
    let canResolve: Bool
}

extension Notification.Name {
    /// Posted when plugins are installed, removed or toggled so search and
    /// discover views refresh their plugin source lists.
    static let pluginStoreDidChange = Notification.Name("yuetune.plugins.changed")
    /// Posted when a plugin account signs in or out.
    static let pluginAccountDidChange = Notification.Name("yuetune.plugins.accountChanged")
}
