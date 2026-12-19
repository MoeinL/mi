import Foundation
import JavaScriptCore
import CryptoKit
import UIKit

/// Errors surfaced by the plugin store, installer and runtime.
enum PluginError: LocalizedError {
    case invalidURL(String)
    case network(String)
    case fileRead(String)
    case httpStatus(Int)
    case invalidIndex(String)
    case invalidManifest(String)
    case missingManifest
    case missingMainFile(String)
    case invalidPluginID(String)
    case invalidMainPath(String)
    case unsupportedPackage
    case pluginDirectoryMissing

    var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "地址无效：\(raw)"
        case .network(let reason):
            return "网络错误：\(reason)"
        case .fileRead(let reason):
            return "无法读取文件：\(reason)"
        case .httpStatus(let code):
            return "服务器返回 HTTP \(code)"
        case .invalidIndex(let reason):
            return "index.json 解析失败：\(reason)"
        case .invalidManifest(let reason):
            return "plugin.json 无效：\(reason)"
        case .missingManifest:
            return "插件包缺少 plugin.json"
        case .missingMainFile(let name):
            return "插件包缺少入口文件：\(name)"
        case .invalidPluginID(let raw):
            return "插件标识无效：\(raw)"
        case .invalidMainPath(let raw):
            return "入口文件路径不安全：\(raw)"
        case .unsupportedPackage:
            return "不支持的插件包格式（需要 .codaplugin、.zip 或 .js）"
        case .pluginDirectoryMissing:
            return "插件文件不存在，请重新安装"
        }
    }
}

/// Downloads, verifies, extracts and persists plugin store repositories,
/// installed plugin packages and their runtime host API.
final class PluginService {
    static let shared = PluginService()

    static let repositoriesDefaultsKey = "yuetune.plugins.repositories"
    static let installedDefaultsKey = "yuetune.plugins.installed"
    static let accountStateDefaultsKey = "yuetune.plugins.accountState"
    static let pluginsFolderName = "plugins"
    static let userAgent = "YueTune/1.5.0"

    private let defaults = UserDefaults.standard
    private let runtimeLock = NSLock()
    private var runtimes: [String: PluginRuntime] = [:]
    private let sessionLock = NSLock()
    private var restoredPlugins: Set<String> = []
    private let accountLock = NSLock()

    private init() {}

    // MARK: - Locations

    var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// Plugins live under `Documents/plugins/{id}/`.
    var pluginsDirectory: URL {
        documentsDirectory.appendingPathComponent(PluginService.pluginsFolderName, isDirectory: true)
    }

    func pluginDirectory(for id: String) -> URL {
        pluginsDirectory.appendingPathComponent(id, isDirectory: true)
    }

    // MARK: - Persistence

    func loadRepositories() -> [PluginRepository] {
        guard let data = defaults.data(forKey: PluginService.repositoriesDefaultsKey),
              let decoded = try? JSONDecoder().decode([PluginRepository].self, from: data) else {
            return []
        }
        return decoded
    }

    func saveRepositories(_ repositories: [PluginRepository]) {
        if let data = try? JSONEncoder().encode(repositories) {
            defaults.set(data, forKey: PluginService.repositoriesDefaultsKey)
        }
    }

    func loadInstalledPlugins() -> [InstalledPlugin] {
        guard let data = defaults.data(forKey: PluginService.installedDefaultsKey),
              let decoded = try? JSONDecoder().decode([InstalledPlugin].self, from: data) else {
            return []
        }
        return decoded
    }

    func saveInstalledPlugins(_ plugins: [InstalledPlugin]) {
        if let data = try? JSONEncoder().encode(plugins) {
            defaults.set(data, forKey: PluginService.installedDefaultsKey)
        }
        notifyStoreChanged()
    }

    private func notifyStoreChanged() {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: .pluginStoreDidChange, object: nil)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .pluginStoreDidChange, object: nil)
            }
        }
    }

    private func notifyAccountChanged() {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: .pluginAccountDidChange, object: nil)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .pluginAccountDidChange, object: nil)
            }
        }
    }

    private func upsertInstalledPlugin(_ plugin: InstalledPlugin) {
        var plugins = loadInstalledPlugins()
        if let index = plugins.firstIndex(where: { $0.id == plugin.id }) {
            plugins[index] = plugin
        } else {
            plugins.append(plugin)
        }
        saveInstalledPlugins(plugins)
    }

    // MARK: - Repository index

    /// Validates the URL, downloads `index.json` and decodes the plugin list.
    func fetchRepository(from urlString: String) async throws -> PluginRepository {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            throw PluginError.invalidURL(trimmed)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(PluginService.userAgent, forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            let result = try await URLSession.shared.data(for: request)
            data = result.0
            response = result.1
        } catch {
            throw PluginError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw PluginError.network("无效的响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw PluginError.httpStatus(http.statusCode)
        }
        return try PluginService.decodeRepository(data: data, url: trimmed, baseURL: url)
    }

    /// Decodes `index.json` and resolves relative plugin URLs against the index URL.
    static func decodeRepository(data: Data, url: String, baseURL: URL?) throws -> PluginRepository {
        let index: PluginStoreIndex
        do {
            index = try JSONDecoder().decode(PluginStoreIndex.self, from: data)
        } catch {
            throw PluginError.invalidIndex(PluginService.describeDecodingError(error))
        }
        let items = index.plugins.map { item -> PluginCatalogItem in
            var copy = item
            let trimmedURL = copy.url.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedURL.isEmpty,
               !trimmedURL.contains("://"),
               let baseURL,
               let resolved = URL(string: trimmedURL, relativeTo: baseURL)?.absoluteString {
                copy.url = resolved
            }
            return copy
        }
        let indexName = index.name.resolved.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = baseURL?.host ?? "插件源"
        return PluginRepository(
            id: UUID(),
            name: indexName.isEmpty ? fallbackName : indexName,
            url: url,
            addedAt: Date(),
            lastUpdated: Date(),
            plugins: items
        )
    }

    /// Re-fetches a subscribed repository while keeping its identity.
    func refreshRepository(_ repository: PluginRepository) async throws -> PluginRepository {
        let fresh = try await fetchRepository(from: repository.url)
        var updated = repository
        updated.name = fresh.name
        updated.lastUpdated = fresh.lastUpdated ?? Date()
        updated.plugins = fresh.plugins
        return updated
    }

    private static func describeDecodingError(_ error: Error) -> String {
        if let decoding = error as? DecodingError {
            switch decoding {
            case .keyNotFound(let key, _):
                return "缺少字段 \(key.stringValue)"
            case .typeMismatch(_, let context):
                return "字段类型不匹配（\(context.codingPath.map { $0.stringValue }.joined(separator: "."))）"
            case .dataCorrupted(let context):
                return context.debugDescription
            default:
                return "JSON 格式不正确"
            }
        }
        return error.localizedDescription
    }

    // MARK: - Downloading packages

    private func downloadPackage(from urlString: String) async throws -> Data {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            throw PluginError.invalidURL(trimmed)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 45
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(PluginService.userAgent, forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            let result = try await URLSession.shared.data(for: request)
            data = result.0
            response = result.1
        } catch {
            throw PluginError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw PluginError.network("无效的响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw PluginError.httpStatus(http.statusCode)
        }
        guard !data.isEmpty else {
            throw PluginError.unsupportedPackage
        }
        return data
    }

    // MARK: - Installation

    /// Downloads a catalog plugin (`.codaplugin` ZIP or a direct `.js` file),
    /// optionally verifies its SHA256, extracts it into `Documents/plugins/{id}/`
    /// and records the installed metadata.
    @discardableResult
    func installPlugin(_ item: PluginCatalogItem, repositoryURL: String? = nil) async throws -> InstalledPlugin {
        let packageURL = item.url.trimmingCharacters(in: .whitespacesAndNewlines)
        let data = try await downloadPackage(from: packageURL)
        if let expected = item.sha256?.trimmingCharacters(in: .whitespacesAndNewlines), !expected.isEmpty {
            try ZipExtractor.verifySHA256(data: data, expected: expected)
        }
        let packageRef = URL(string: packageURL)
        let fallbackID = PluginService.sanitizedPluginID(item.id)
        guard PluginService.isSafePluginID(fallbackID) else {
            throw PluginError.invalidPluginID(item.id)
        }
        return try await PluginService.runOffMain { [self] in
            try self.installPackageSync(
                data: data,
                sourceURL: packageURL,
                sourceURLForExtension: packageRef,
                repositoryURL: repositoryURL,
                fallbackItem: item,
                fallbackID: fallbackID
            )
        }
    }

    /// Imports a local `.codaplugin` / `.zip` / `.js` file chosen with `.fileImporter`.
    @discardableResult
    func importPlugin(from fileURL: URL, repositoryURL: String? = nil) async throws -> InstalledPlugin {
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer {
            if scoped { fileURL.stopAccessingSecurityScopedResource() }
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw PluginError.fileRead(error.localizedDescription)
        }
        guard !data.isEmpty else {
            throw PluginError.unsupportedPackage
        }
        let fileName = fileURL.deletingPathExtension().lastPathComponent
        let fallbackID = PluginService.sanitizedPluginID(fileName)
        let fallbackItem = PluginCatalogItem(
            id: fallbackID,
            name: LocalizedText(fileName.isEmpty ? fallbackID : fileName),
            version: "1.0.0",
            description: LocalizedText(""),
            author: "",
            url: fileURL.absoluteString,
            sha256: nil,
            channel: nil,
            tag: nil
        )
        return try await PluginService.runOffMain { [self] in
            try self.installPackageSync(
                data: data,
                sourceURL: fileURL.absoluteString,
                sourceURLForExtension: fileURL,
                repositoryURL: repositoryURL,
                fallbackItem: fallbackItem,
                fallbackID: fallbackID
            )
        }
    }

    /// Synchronous install core running on a background queue.
    private func installPackageSync(
        data: Data,
        sourceURL: String,
        sourceURLForExtension: URL?,
        repositoryURL: String?,
        fallbackItem: PluginCatalogItem,
        fallbackID: String
    ) throws -> InstalledPlugin {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: pluginsDirectory, withIntermediateDirectories: true)
        let actualSHA256 = ZipExtractor.sha256Hex(data)
        let isZip = PluginService.isZipData(data)
        if isZip {
            return try installZipPackageSync(
                data: data,
                actualSHA256: actualSHA256,
                sourceURL: sourceURL,
                repositoryURL: repositoryURL,
                fallbackItem: fallbackItem,
                fallbackID: fallbackID
            )
        }
        // Direct JavaScript plugin: accept `.js` URLs or UTF-8 text payloads.
        let isJS = sourceURLForExtension?.pathExtension.lowercased() == "js"
        if isJS || PluginService.looksLikeUTF8Text(data) {
            return try installDirectScriptSync(
                data: data,
                actualSHA256: actualSHA256,
                sourceURL: sourceURL,
                repositoryURL: repositoryURL,
                fallbackItem: fallbackItem,
                fallbackID: fallbackID
            )
        }
        throw PluginError.unsupportedPackage
    }

    private func installZipPackageSync(
        data: Data,
        actualSHA256: String,
        sourceURL: String,
        repositoryURL: String?,
        fallbackItem: PluginCatalogItem,
        fallbackID: String
    ) throws -> InstalledPlugin {
        let fileManager = FileManager.default
        let tempDirectory = pluginsDirectory.appendingPathComponent(".tmp-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        var cleanupTemp = true
        defer {
            if cleanupTemp { try? fileManager.removeItem(at: tempDirectory) }
        }

        try ZipExtractor.extract(from: data, to: tempDirectory)

        guard let manifestURL = PluginService.locateManifest(in: tempDirectory) else {
            throw PluginError.missingManifest
        }
        let contentRoot = manifestURL.deletingLastPathComponent()
        let manifestData: Data
        do {
            manifestData = try Data(contentsOf: manifestURL)
        } catch {
            throw PluginError.missingManifest
        }
        let manifest = try PluginManifest.parse(data: manifestData)

        let mainPath = manifest.main.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ZipExtractor.isValidRelativePath(mainPath) else {
            throw PluginError.invalidMainPath(manifest.main)
        }
        let mainURL = contentRoot.appendingPathComponent(mainPath)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: mainURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw PluginError.missingMainFile(mainPath)
        }

        let manifestID = manifest.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalID = PluginService.isSafePluginID(manifestID) ? manifestID : fallbackID
        guard PluginService.isSafePluginID(finalID) else {
            throw PluginError.invalidPluginID(finalID)
        }
        let destination = pluginDirectory(for: finalID)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: contentRoot, to: destination)
        if contentRoot != tempDirectory {
            try? fileManager.removeItem(at: tempDirectory)
            cleanupTemp = false
        } else {
            cleanupTemp = false
        }

        let entryPaths = PluginService.relativeFilePaths(in: destination)
        let existing = loadInstalledPlugins().first(where: { $0.id == finalID })
        let name = manifest.name.isEmpty ? fallbackItem.name : manifest.name
        let version = manifest.version.isEmpty ? fallbackItem.version : manifest.version
        let author = manifest.author.isEmpty ? fallbackItem.author : manifest.author
        let description = manifest.description.isEmpty ? fallbackItem.description : manifest.description
        let plugin = InstalledPlugin(
            id: finalID,
            name: name,
            version: version,
            author: author,
            description: description,
            mainFile: mainPath,
            sourceURL: sourceURL,
            repositoryURL: repositoryURL,
            sha256: actualSHA256,
            isEnabled: existing?.isEnabled ?? true,
            installedAt: existing?.installedAt ?? Date(),
            entryPaths: entryPaths,
            hostRequirement: manifest.host,
            permissions: manifest.permissions
        )
        upsertInstalledPlugin(plugin)
        invalidateRuntime(for: finalID)
        resetRestoredMarker(for: finalID)
        return plugin
    }

    private func installDirectScriptSync(
        data: Data,
        actualSHA256: String,
        sourceURL: String,
        repositoryURL: String?,
        fallbackItem: PluginCatalogItem,
        fallbackID: String
    ) throws -> InstalledPlugin {
        guard let code = String(data: data, encoding: .utf8),
              !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PluginError.unsupportedPackage
        }
        let fileManager = FileManager.default
        let finalID = fallbackID
        guard PluginService.isSafePluginID(finalID) else {
            throw PluginError.invalidPluginID(finalID)
        }
        let destination = pluginDirectory(for: finalID)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        let mainFile = "index.js"
        try data.write(to: destination.appendingPathComponent(mainFile), options: .atomic)

        let existing = loadInstalledPlugins().first(where: { $0.id == finalID })
        let plugin = InstalledPlugin(
            id: finalID,
            name: fallbackItem.name.isEmpty ? LocalizedText(finalID) : fallbackItem.name,
            version: fallbackItem.version.isEmpty ? "1.0.0" : fallbackItem.version,
            author: fallbackItem.author.isEmpty ? "未知作者" : fallbackItem.author,
            description: fallbackItem.description,
            mainFile: mainFile,
            sourceURL: sourceURL,
            repositoryURL: repositoryURL,
            sha256: actualSHA256,
            isEnabled: existing?.isEnabled ?? true,
            installedAt: existing?.installedAt ?? Date(),
            entryPaths: [mainFile],
            hostRequirement: nil,
            permissions: []
        )
        upsertInstalledPlugin(plugin)
        invalidateRuntime(for: finalID)
        resetRestoredMarker(for: finalID)
        return plugin
    }

    // MARK: - Enable / uninstall

    @discardableResult
    func setEnabled(_ plugin: InstalledPlugin, enabled: Bool) -> InstalledPlugin? {
        var plugins = loadInstalledPlugins()
        guard let index = plugins.firstIndex(where: { $0.id == plugin.id }) else { return nil }
        plugins[index].isEnabled = enabled
        saveInstalledPlugins(plugins)
        if !enabled {
            invalidateRuntime(for: plugin.id)
            resetRestoredMarker(for: plugin.id)
        }
        return plugins[index]
    }

    func uninstallPlugin(_ plugin: InstalledPlugin) {
        let directory = pluginDirectory(for: plugin.id)
        if FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.removeItem(at: directory)
        }
        var plugins = loadInstalledPlugins()
        plugins.removeAll { $0.id == plugin.id }
        saveInstalledPlugins(plugins)
        invalidateRuntime(for: plugin.id)
        resetRestoredMarker(for: plugin.id)
        PluginSecretStore.deleteAll(pluginID: plugin.id)
        clearAccountState(for: plugin.id)
    }

    // MARK: - Verification & runtime

    /// Validating load: evaluates the plugin's main JS file in a fresh
    /// JavaScriptCore context, calls `module.exports.activate(coda)` when
    /// present, and captures exported keys, registered sources and logs.
    func verifyPlugin(_ plugin: InstalledPlugin) async -> PluginVerifyResult {
        let directory = pluginDirectory(for: plugin.id)
        guard FileManager.default.fileExists(atPath: directory.path) else {
            return PluginVerifyResult(
                succeeded: false,
                exportKeys: [],
                sources: [],
                logs: [],
                errorMessage: PluginError.pluginDirectoryMissing.localizedDescription
            )
        }
        let runtime = runtimeFor(plugin)
        let result = await runtime.verify()
        resetRestoredMarker(for: plugin.id)
        return result
    }

    /// Returns the bounded runtime log buffer for an installed plugin.
    func pluginLogs(for id: String) -> [String] {
        runtimeLock.lock()
        let runtime = runtimes[id]
        runtimeLock.unlock()
        return runtime?.logsSnapshot() ?? []
    }

    func invalidateRuntime(for id: String) {
        runtimeLock.lock()
        let runtime = runtimes.removeValue(forKey: id)
        runtimeLock.unlock()
        runtime?.invalidate()
    }

    private func runtimeFor(_ plugin: InstalledPlugin) -> PluginRuntime {
        runtimeLock.lock()
        defer { runtimeLock.unlock() }
        if let existing = runtimes[plugin.id] {
            return existing
        }
        let created = PluginRuntime(plugin: plugin, directory: pluginDirectory(for: plugin.id))
        runtimes[plugin.id] = created
        return created
    }

    private func resetRestoredMarker(for id: String) {
        sessionLock.lock()
        restoredPlugins.remove(id)
        sessionLock.unlock()
    }

    // MARK: - Helpers

    static func isZipData(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        return data[data.startIndex] == 0x50
            && data[data.startIndex + 1] == 0x4B
            && (data[data.startIndex + 2] == 0x03 || data[data.startIndex + 2] == 0x05 || data[data.startIndex + 2] == 0x07)
    }

    private static func looksLikeUTF8Text(_ data: Data) -> Bool {
        guard data.count < ZipExtractor.maxEntrySize else { return false }
        guard let text = String(data: data, encoding: .utf8) else { return false }
        return !text.contains("\u{0}") && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func isSafePluginID(_ raw: String) -> Bool {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.count <= 120 else { return false }
        guard id != ".", id != "..", !id.hasPrefix(".") else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return id.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func sanitizedPluginID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var output = ""
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        for scalar in trimmed.unicodeScalars {
            if allowed.contains(scalar) {
                output.unicodeScalars.append(scalar)
            } else {
                output.append("-")
            }
        }
        while output.contains("--") {
            output = output.replacingOccurrences(of: "--", with: "-")
        }
        output = output.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        if output.isEmpty { return "plugin" }
        return output
    }

    private static func locateManifest(in directory: URL) -> URL? {
        let fileManager = FileManager.default
        let direct = directory.appendingPathComponent("plugin.json")
        if fileManager.fileExists(atPath: direct.path) {
            return direct
        }
        guard let children = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        var candidates: [URL] = []
        for child in children {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: child.path, isDirectory: &isDirectory), isDirectory.boolValue {
                let nested = child.appendingPathComponent("plugin.json")
                if fileManager.fileExists(atPath: nested.path) {
                    candidates.append(nested)
                }
            }
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    private static func relativeFilePaths(in directory: URL) -> [String] {
        let fileManager = FileManager.default
        let root = directory.standardizedFileURL
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var paths: [String] = []
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            let standardized = fileURL.standardizedFileURL.path
            guard standardized.hasPrefix(rootPrefix) else { continue }
            paths.append(String(standardized.dropFirst(rootPrefix.count)))
        }
        return paths.sorted()
    }

    /// Runs synchronous file work off the main thread.
    private static func runOffMain<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Account state persistence

    func accountState(for pluginID: String) -> PluginAccountState? {
        accountLock.lock()
        defer { accountLock.unlock() }
        return loadAccountStatesLocked()[pluginID]
    }

    private func saveAccountState(_ state: PluginAccountState?, for pluginID: String) {
        accountLock.lock()
        var states = loadAccountStatesLocked()
        if let state {
            states[pluginID] = state
        } else {
            states.removeValue(forKey: pluginID)
        }
        if let data = try? JSONEncoder().encode(states) {
            defaults.set(data, forKey: PluginService.accountStateDefaultsKey)
        }
        accountLock.unlock()
    }

    private func clearAccountState(for pluginID: String) {
        saveAccountState(nil, for: pluginID)
    }

    private func loadAccountStatesLocked() -> [String: PluginAccountState] {
        guard let data = defaults.data(forKey: PluginService.accountStateDefaultsKey),
              let decoded = try? JSONDecoder().decode([String: PluginAccountState].self, from: data) else {
            return [:]
        }
        return decoded
    }
}

// MARK: - Runtime-facing plugin APIs

extension PluginService {
    /// Enabled installed plugins.
    func activePlugins() -> [InstalledPlugin] {
        loadInstalledPlugins().filter { $0.isEnabled }
    }

    /// Id of the first enabled installed plugin that supports `search@1.searchSongs`.
    /// Used as the default search source for the pure plugin shell.
    func firstSearchablePluginID() async -> String? {
        let sources = await searchSources()
        return sources.first(where: { $0.canSearch })?.id
    }

    /// Active plugins that can search or resolve playback for the search view.
    func searchSources() async -> [PluginSearchSource] {
        var result: [PluginSearchSource] = []
        for plugin in activePlugins() {
            let runtime = runtimeFor(plugin)
            guard (try? await runtime.activateIfNeeded()) != nil else { continue }
            let summaries = runtime.sourceSummariesSnapshot()
            let canSearch = summaries.contains { $0.has("search@1", "searchSongs") }
            let canResolve = summaries.contains { $0.has("playback.audio@1", "getAudioSource") }
            if canSearch || canResolve {
                result.append(PluginSearchSource(id: plugin.id, name: plugin.name.resolved, canSearch: canSearch, canResolve: canResolve))
            }
        }
        return result
    }

    /// Capability summary of a plugin after activation.
    func capabilitySummaries(for pluginID: String) async -> [PluginSourceSummary] {
        guard let plugin = loadInstalledPlugins().first(where: { $0.id == pluginID }) else { return [] }
        let runtime = runtimeFor(plugin)
        guard (try? await runtime.activateIfNeeded()) != nil else { return [] }
        return runtime.sourceSummariesSnapshot()
    }

    /// Methods exported by the plugin's `auth@1` capability.
    func authMethods(for pluginID: String) async -> [String] {
        let summaries = await capabilitySummaries(for: pluginID)
        guard let info = summaries.compactMap({ $0.capabilities["auth@1"] }).first else { return [] }
        return info.methods
    }

    private func preparedSource(
        pluginID: String,
        capability: String,
        method: String
    ) async throws -> (plugin: InstalledPlugin, runtime: PluginRuntime, source: PluginSourceSummary) {
        guard let plugin = activePlugins().first(where: { $0.id == pluginID }) else {
            throw PluginHostError(code: "not-found", message: "插件未安装或已停用")
        }
        let runtime = runtimeFor(plugin)
        try await runtime.activateIfNeeded()
        await ensureSessionRestored(plugin: plugin, runtime: runtime)
        let summaries = runtime.sourceSummariesSnapshot()
        guard let source = summaries.first(where: { $0.has(capability, method) }) else {
            if capability == "search@1" {
                throw PluginHostError(code: "unsupported", message: "该插件不支持搜索")
            }
            if capability == "playback.audio@1" {
                throw PluginHostError(code: "unsupported", message: "该插件不支持播放解析")
            }
            throw PluginHostError(code: "unsupported", message: "该插件未提供 \(capability).\(method)")
        }
        return (plugin, runtime, source)
    }

    private func ensureSessionRestored(plugin: InstalledPlugin, runtime: PluginRuntime) async {
        sessionLock.lock()
        if restoredPlugins.contains(plugin.id) {
            sessionLock.unlock()
            return
        }
        restoredPlugins.insert(plugin.id)
        sessionLock.unlock()
        let summaries = runtime.sourceSummariesSnapshot()
        guard let source = summaries.first(where: { $0.has("auth@1", "restoreSession") }) else { return }
        guard let credentialsJSON = PluginSecretStore.get(pluginID: plugin.id, key: "host.credentials"),
              let credentials = PluginJSON.parse(credentialsJSON) else { return }
        do {
            _ = try await runtime.callCapability(
                sourceID: source.sourceID,
                capability: "auth@1",
                method: "restoreSession",
                args: [credentials],
                timeout: 30
            )
            var state = accountState(for: plugin.id) ?? PluginAccountState(loggedIn: true)
            if source.has("auth@1", "getProfile"),
               let profileJSON = try? await runtime.callCapability(
                    sourceID: source.sourceID,
                    capability: "auth@1",
                    method: "getProfile",
                    args: [credentials],
                    timeout: 25
               ),
               let profile = PluginJSON.parseDictionary(profileJSON) {
                state.userId = PluginJSON.string(profile["userId"]) ?? state.userId
                state.nickname = PluginJSON.string(profile["nickname"]) ?? state.nickname
                state.avatarUrl = PluginJSON.string(profile["avatarUrl"]) ?? state.avatarUrl
            }
            state.loggedIn = true
            saveAccountState(state, for: plugin.id)
        } catch let error as PluginHostError where error.isAuthRequired {
            PluginSecretStore.remove(pluginID: plugin.id, key: "host.credentials")
            saveAccountState(PluginAccountState(loggedIn: false), for: plugin.id)
        } catch {
            // Keep the saved credentials for a later retry when the failure is a network error.
        }
    }

    // MARK: Search

    /// Calls a plugin's `search@1.searchSongs` and maps returned songs to `Track`s.
    func search(pluginID: String, query: String, limit: Int = 25) async throws -> [Track] {
        let prepared = try await preparedSource(pluginID: pluginID, capability: "search@1", method: "searchSongs")
        let json = try await prepared.runtime.callCapability(
            sourceID: prepared.source.sourceID,
            capability: "search@1",
            method: "searchSongs",
            args: [query, limit, 0],
            timeout: 45
        )
        return PluginTrackMapper.tracks(fromSearchResultJSON: json, plugin: prepared.plugin).deduplicated()
    }

    // MARK: Playback resolution

    /// Resolves a playable URL for a plugin track (or through a resolver plugin).
    func resolveStreamURL(pluginID: String, track: Track) async throws -> URL? {
        let source = try await resolveAudioSource(pluginID: pluginID, track: track, preferredQuality: nil)
        return source.url
    }

    /// Resolves an audio source with quality selection and fallback across tiers.
    func resolveAudioSource(
        pluginID: String,
        track: Track,
        preferredQuality: String?
    ) async throws -> PluginAudioSource {
        let prepared = try await preparedSource(pluginID: pluginID, capability: "playback.audio@1", method: "getAudioSource")
        let item = PluginTrackMapper.itemDictionary(for: track, plugin: prepared.plugin)
        let info = prepared.source.capabilities["playback.audio@1"]
        let savedQuality = UserDefaults.standard.string(forKey: "yuetune.plugins.quality.\(pluginID)")
        let preferred = preferredQuality ?? savedQuality
        var discovered: [String] = []
        if prepared.source.has("playback.audio@1", "qualityOptions"),
           let optionsJSON = try? await prepared.runtime.callCapability(
                sourceID: prepared.source.sourceID,
                capability: "playback.audio@1",
                method: "qualityOptions",
                args: [item],
                timeout: 25
           ),
           let options = PluginJSON.parseArray(optionsJSON) {
            for option in options.compactMap({ $0 as? [String: Any] }) {
                guard let quality = PluginJSON.string(option["quality"]) else { continue }
                if option["restriction"] != nil { continue }
                if !discovered.contains(quality) { discovered.append(quality) }
            }
        }
        if discovered.isEmpty {
            discovered = info?.qualities ?? []
        }
        discovered.sort { PluginTrackMapper.qualityRank($0) > PluginTrackMapper.qualityRank($1) }
        var candidates: [String] = []
        func appendCandidate(_ quality: String) {
            guard !quality.isEmpty, !candidates.contains(quality) else { return }
            candidates.append(quality)
        }
        if let preferred, !preferred.isEmpty { appendCandidate(preferred) }
        discovered.forEach { appendCandidate($0) }
        ["exhigh", "higher", "standard"].forEach { appendCandidate($0) }

        var lastError: PluginHostError?
        var encryptedNote: String?
        for quality in candidates {
            do {
                let resultJSON = try await prepared.runtime.callCapability(
                    sourceID: prepared.source.sourceID,
                    capability: "playback.audio@1",
                    method: "getAudioSource",
                    args: [item, quality],
                    timeout: 40
                )
                guard let dict = PluginJSON.parseDictionary(resultJSON),
                      let urlString = PluginJSON.string(dict["url"]), !urlString.isEmpty,
                      let url = URL(string: urlString) else {
                    lastError = PluginHostError(code: "no-stream", message: "插件没有返回可播放地址")
                    continue
                }
                if let encryption = PluginJSON.dictionary(dict["encryption"]),
                   let scheme = PluginJSON.string(encryption["scheme"]), !scheme.isEmpty {
                    encryptedNote = "该音质为加密音频流（\(scheme)），暂不支持直接播放"
                    continue
                }
                return PluginAudioSource(
                    url: url,
                    quality: PluginJSON.string(dict["quality"]) ?? quality,
                    format: PluginJSON.string(dict["format"]),
                    title: PluginJSON.string(dict["title"]),
                    bitrate: PluginJSON.int(dict["bitrate"]),
                    size: PluginJSON.int(dict["size"]),
                    durationMs: PluginJSON.int(dict["durationMs"]),
                    encryptionScheme: nil,
                    encryptionKey: nil
                )
            } catch let error as PluginHostError {
                lastError = error
                if error.isAuthRequired { throw error }
                continue
            } catch {
                lastError = PluginHostError(code: "error", message: error.localizedDescription)
                continue
            }
        }
        if let lastError { throw lastError }
        if let encryptedNote { throw PluginHostError(code: "no-stream", message: encryptedNote) }
        throw PluginHostError(code: "no-stream", message: "该歌曲没有可播放的音源")
    }

    /// Tries resolver-only plugins (e.g. a playback-only channel plugin) for a track
    /// whose own source failed, using the track's platform + id metadata.
    func resolveWithResolverPlugins(track: Track) async -> URL? {
        guard let platform = track.sourcePlatform?.lowercased(),
              ["netease", "qq", "kuwo", "migu"].contains(platform) else { return nil }
        for plugin in activePlugins() where plugin.id != track.sourcePluginID {
            let runtime = runtimeFor(plugin)
            guard (try? await runtime.activateIfNeeded()) != nil else { continue }
            let summaries = runtime.sourceSummariesSnapshot()
            guard let source = summaries.first(where: {
                $0.has("playback.audio@1", "getAudioSource") && !$0.has("search@1", "searchSongs")
            }) else { continue }
            let item = PluginTrackMapper.itemDictionary(for: track, plugin: plugin)
            let candidates = ["standard", "higher", "exhigh"]
            for quality in candidates {
                if let resultJSON = try? await runtime.callCapability(
                    sourceID: source.sourceID,
                    capability: "playback.audio@1",
                    method: "getAudioSource",
                    args: [item, quality],
                    timeout: 35
                ),
                   let dict = PluginJSON.parseDictionary(resultJSON),
                   let urlString = PluginJSON.string(dict["url"]),
                   let url = URL(string: urlString) {
                    return url
                }
            }
        }
        return nil
    }

    // MARK: Lyrics

    /// Calls a plugin's `lyrics@1.getLyrics` and flattens LRC / word-timed lyrics.
    func fetchLyrics(pluginID: String, track: Track) async -> String? {
        guard let plugin = activePlugins().first(where: { $0.id == pluginID }) else { return nil }
        let runtime = runtimeFor(plugin)
        guard (try? await runtime.activateIfNeeded()) != nil else { return nil }
        let summaries = runtime.sourceSummariesSnapshot()
        guard let source = summaries.first(where: { $0.has("lyrics@1", "getLyrics") }) else { return nil }
        let item = PluginTrackMapper.itemDictionary(for: track, plugin: plugin)
        guard let json = try? await runtime.callCapability(
            sourceID: source.sourceID,
            capability: "lyrics@1",
            method: "getLyrics",
            args: [item],
            timeout: 25
        ) else { return nil }
        return PluginTrackMapper.lyricsText(fromJSON: json)
    }

    // MARK: Home / charts shelves for Discover

    /// Loads song shelves from every active plugin that exports `coda.home@1`
    /// or `coda.charts@1`. Failures are skipped silently so Discover still loads.
    func discoverShelves() async -> [PluginDiscoverShelf] {
        var shelves: [PluginDiscoverShelf] = []
        for plugin in activePlugins() {
            let runtime = runtimeFor(plugin)
            guard (try? await runtime.activateIfNeeded()) != nil else { continue }
            let summaries = runtime.sourceSummariesSnapshot()
            guard let source = summaries.first(where: {
                $0.has("coda.home@1", "getHomeFeed") || $0.has("coda.charts@1", "getToplists")
            }) else { continue }
            var pluginShelves: [PluginDiscoverShelf] = []
            if source.has("coda.home@1", "getHomeFeed"),
               let feedJSON = try? await runtime.callCapability(
                    sourceID: source.sourceID,
                    capability: "coda.home@1",
                    method: "getHomeFeed",
                    args: [],
                    timeout: 25
               ),
               let feed = PluginJSON.parseDictionary(feedJSON) {
                pluginShelves = await PluginTrackMapper.shelves(
                    fromHomeFeed: feed,
                    source: source,
                    plugin: plugin,
                    runtime: runtime
                )
            }
            if pluginShelves.isEmpty, source.has("coda.charts@1", "getToplists"),
               let listJSON = try? await runtime.callCapability(
                    sourceID: source.sourceID,
                    capability: "coda.charts@1",
                    method: "getToplists",
                    args: [],
                    timeout: 25
               ),
               let list = PluginJSON.parseArray(listJSON) {
                for chart in list.compactMap({ $0 as? [String: Any] }).prefix(2) {
                    guard let previewJSON = try? await runtime.callCapability(
                        sourceID: source.sourceID,
                        capability: "coda.charts@1",
                        method: "getToplistPreview",
                        args: [chart],
                        timeout: 25
                    ), let preview = PluginJSON.parseArray(previewJSON) else { continue }
                    let tracks = PluginTrackMapper.tracks(fromList: preview, plugin: plugin)
                    guard !tracks.isEmpty else { continue }
                    let chartTitle = PluginJSON.string(chart["title"]) ?? "榜单"
                    pluginShelves.append(PluginDiscoverShelf(
                        pluginID: plugin.id,
                        title: "\(plugin.name.resolved) · \(chartTitle)",
                        subtitle: "榜单预览",
                        tracks: Array(tracks.prefix(12))
                    ))
                    if pluginShelves.count >= 2 { break }
                }
            }
            shelves.append(contentsOf: pluginShelves)
        }
        return shelves
    }

    // MARK: Account & sign-in

    private func completeLogin(pluginID: String, credentialsJSON: String?, nickname: String?) async -> PluginLoginResult {
        guard let credentialsJSON,
              let credentials = PluginJSON.parse(credentialsJSON) else {
            return PluginLoginResult(credentialsJSON: credentialsJSON, nickname: nickname)
        }
        PluginSecretStore.set(pluginID: pluginID, key: "host.credentials", value: credentialsJSON)
        var state = accountState(for: pluginID) ?? PluginAccountState(loggedIn: true)
        state.loggedIn = true
        if let nickname, !nickname.isEmpty { state.nickname = nickname }
        if let plugin = activePlugins().first(where: { $0.id == pluginID }) {
            let runtime = runtimeFor(plugin)
            if (try? await runtime.activateIfNeeded()) != nil {
                let summaries = runtime.sourceSummariesSnapshot()
                if let source = summaries.first(where: { $0.has("auth@1", "restoreSession") }) {
                    _ = try? await runtime.callCapability(
                        sourceID: source.sourceID,
                        capability: "auth@1",
                        method: "restoreSession",
                        args: [credentials],
                        timeout: 30
                    )
                }
                if let source = summaries.first(where: { $0.has("auth@1", "getProfile") }),
                   let profileJSON = try? await runtime.callCapability(
                        sourceID: source.sourceID,
                        capability: "auth@1",
                        method: "getProfile",
                        args: [credentials],
                        timeout: 25
                   ),
                   let profile = PluginJSON.parseDictionary(profileJSON) {
                    state.userId = PluginJSON.string(profile["userId"]) ?? state.userId
                    state.nickname = PluginJSON.string(profile["nickname"]) ?? state.nickname
                    state.avatarUrl = PluginJSON.string(profile["avatarUrl"]) ?? state.avatarUrl
                }
            }
            sessionLock.lock()
            restoredPlugins.insert(pluginID)
            sessionLock.unlock()
        }
        saveAccountState(state, for: pluginID)
        notifyAccountChanged()
        return PluginLoginResult(credentialsJSON: credentialsJSON, nickname: state.nickname ?? nickname)
    }

    func createQr(pluginID: String) async throws -> PluginQrChallenge {
        let prepared = try await preparedSource(pluginID: pluginID, capability: "auth@1", method: "createQr")
        let json = try await prepared.runtime.callCapability(
            sourceID: prepared.source.sourceID,
            capability: "auth@1",
            method: "createQr",
            args: [],
            timeout: 30
        )
        guard let dict = PluginJSON.parseDictionary(json),
              let key = PluginJSON.string(dict["key"]) ?? PluginJSON.string(dict["token"]),
              let url = PluginJSON.string(dict["url"]) else {
            throw PluginHostError(code: "invalid-response", message: "插件没有返回二维码")
        }
        return PluginQrChallenge(key: key, url: url, prompt: PluginJSON.string(dict["prompt"]))
    }

    func checkLogin(pluginID: String, key: String) async throws -> PluginLoginCheck {
        let prepared = try await preparedSource(pluginID: pluginID, capability: "auth@1", method: "checkLogin")
        let json = try await prepared.runtime.callCapability(
            sourceID: prepared.source.sourceID,
            capability: "auth@1",
            method: "checkLogin",
            args: [key],
            timeout: 30
        )
        guard let dict = PluginJSON.parseDictionary(json) else {
            throw PluginHostError(code: "invalid-response", message: "插件返回了无法识别的登录状态")
        }
        let status = PluginJSON.string(dict["status"]) ?? "waiting"
        var credentialsJSON: String?
        if let credentials = dict["credentials"], !(credentials is NSNull) {
            credentialsJSON = PluginJSON.encode(credentials)
        }
        let nickname = PluginJSON.string(dict["nickname"])
        if status == "confirmed", let credentialsJSON {
            let result = await completeLogin(pluginID: pluginID, credentialsJSON: credentialsJSON, nickname: nickname)
            return PluginLoginCheck(status: status, credentialsJSON: result.credentialsJSON, nickname: result.nickname, message: nil)
        }
        return PluginLoginCheck(status: status, credentialsJSON: credentialsJSON, nickname: nickname, message: PluginJSON.string(dict["message"]))
    }

    func cancelQr(pluginID: String, key: String) async {
        guard let plugin = activePlugins().first(where: { $0.id == pluginID }) else { return }
        let runtime = runtimeFor(plugin)
        guard (try? await runtime.activateIfNeeded()) != nil else { return }
        let summaries = runtime.sourceSummariesSnapshot()
        guard let source = summaries.first(where: { $0.has("auth@1", "cancelQr") }) else { return }
        _ = try? await runtime.callCapability(
            sourceID: source.sourceID,
            capability: "auth@1",
            method: "cancelQr",
            args: [key],
            timeout: 15
        )
    }

    func sendSmsCode(pluginID: String, phone: String, countryCode: String) async throws -> Int {
        let prepared = try await preparedSource(pluginID: pluginID, capability: "auth@1", method: "sendSmsCode")
        let request: [String: Any] = ["phone": phone, "countryCode": countryCode]
        let json = try await prepared.runtime.callCapability(
            sourceID: prepared.source.sourceID,
            capability: "auth@1",
            method: "sendSmsCode",
            args: [request],
            timeout: 30
        )
        if let dict = PluginJSON.parseDictionary(json), let seconds = PluginJSON.int(dict["resendSeconds"]), seconds > 0 {
            return seconds
        }
        return 60
    }

    func smsLogin(pluginID: String, phone: String, countryCode: String, code: String) async throws -> PluginLoginResult {
        let prepared = try await preparedSource(pluginID: pluginID, capability: "auth@1", method: "smsLogin")
        let request: [String: Any] = ["phone": phone, "countryCode": countryCode, "code": code]
        let json = try await prepared.runtime.callCapability(
            sourceID: prepared.source.sourceID,
            capability: "auth@1",
            method: "smsLogin",
            args: [request],
            timeout: 40
        )
        guard let dict = PluginJSON.parseDictionary(json) else {
            throw PluginHostError(code: "invalid-response", message: "登录没有返回账号信息")
        }
        var credentialsJSON: String?
        if let credentials = dict["credentials"], !(credentials is NSNull) {
            credentialsJSON = PluginJSON.encode(credentials)
        }
        return await completeLogin(pluginID: pluginID, credentialsJSON: credentialsJSON, nickname: PluginJSON.string(dict["nickname"]))
    }

    func webLogin(pluginID: String) async throws -> PluginLoginResult {
        let prepared = try await preparedSource(pluginID: pluginID, capability: "auth@1", method: "webLogin")
        let json = try await prepared.runtime.callCapability(
            sourceID: prepared.source.sourceID,
            capability: "auth@1",
            method: "webLogin",
            args: [],
            timeout: 300
        )
        guard let dict = PluginJSON.parseDictionary(json) else {
            throw PluginHostError(code: "invalid-response", message: "登录没有返回账号信息")
        }
        var credentialsJSON: String?
        if let credentials = dict["credentials"], !(credentials is NSNull) {
            credentialsJSON = PluginJSON.encode(credentials)
        }
        return await completeLogin(pluginID: pluginID, credentialsJSON: credentialsJSON, nickname: PluginJSON.string(dict["nickname"]))
    }

    func logout(pluginID: String) async {
        guard let plugin = activePlugins().first(where: { $0.id == pluginID }) else { return }
        let runtime = runtimeFor(plugin)
        if (try? await runtime.activateIfNeeded()) != nil {
            let summaries = runtime.sourceSummariesSnapshot()
            if let credentialsJSON = PluginSecretStore.get(pluginID: pluginID, key: "host.credentials"),
               let credentials = PluginJSON.parse(credentialsJSON),
               let source = summaries.first(where: { $0.has("auth@1", "revoke") }) {
                _ = try? await runtime.callCapability(
                    sourceID: source.sourceID,
                    capability: "auth@1",
                    method: "revoke",
                    args: [credentials],
                    timeout: 15
                )
            }
            if let source = summaries.first(where: { $0.has("auth@1", "logout") }) {
                _ = try? await runtime.callCapability(
                    sourceID: source.sourceID,
                    capability: "auth@1",
                    method: "logout",
                    args: [],
                    timeout: 15
                )
            }
        }
        PluginSecretStore.remove(pluginID: pluginID, key: "host.credentials")
        saveAccountState(PluginAccountState(loggedIn: false), for: pluginID)
        notifyAccountChanged()
    }

    /// Picks a local audio file for `coda.cloud@1.uploadCloudFile`.
    func uploadCloudFile(pluginID: String, fileURL: URL) async throws {
        let handle = try PluginFileHandleStore.shared.register(url: fileURL)
        let prepared = try await preparedSource(pluginID: pluginID, capability: "coda.cloud@1", method: "uploadCloudFile")
        _ = try await prepared.runtime.callCapability(
            sourceID: prepared.source.sourceID,
            capability: "coda.cloud@1",
            method: "uploadCloudFile",
            args: [handle],
            timeout: 600
        )
    }

    /// Fetches home shelves for one plugin (used for manual refresh).
    func homeShelves(for pluginID: String) async -> [PluginDiscoverShelf] {
        guard let plugin = activePlugins().first(where: { $0.id == pluginID }) else { return [] }
        let runtime = runtimeFor(plugin)
        guard (try? await runtime.activateIfNeeded()) != nil else { return [] }
        let summaries = runtime.sourceSummariesSnapshot()
        guard let source = summaries.first(where: { $0.has("coda.home@1", "getHomeFeed") }),
              let feedJSON = try? await runtime.callCapability(
                sourceID: source.sourceID,
                capability: "coda.home@1",
                method: "getHomeFeed",
                args: [],
                timeout: 25
              ),
              let feed = PluginJSON.parseDictionary(feedJSON) else { return [] }
        return await PluginTrackMapper.shelves(fromHomeFeed: feed, source: source, plugin: plugin, runtime: runtime)
    }
}

// MARK: - Clean-room JS plugin host runtime

/// One plugin's JavaScriptCore runtime on a private serial queue.
/// Implements the full `coda` host API used by installed `.codaplugin`
/// packages: codec, crypto, storage, secrets, net (fetch/upload with cookie
/// jar and manual redirects), files, ui (page + web sign-in session), i18n,
/// log, sources registry and capability invocation.
final class PluginRuntime {
    struct PendingCapability {
        let continuation: CheckedContinuation<String, Error>
        let timeout: DispatchWorkItem
        let timeoutSeconds: TimeInterval
    }

    static let maxLogs = 200
    static let maxMessageLength = 2000
    static let missingFileSentinel = "\u{0}__YT_MISSING__"

    let plugin: InstalledPlugin
    let directory: URL
    private let queue: DispatchQueue
    private let httpDelegate: PluginHTTPDelegate
    private let session: URLSession
    private let storage: PluginKeyValueStore
    private let cookieJar: PluginCookieJar
    private let stateLock = NSLock()
    private var context: JSContext?
    private var activated = false
    private var invalidated = false
    private var logs: [String] = []
    private var timers: [Int: DispatchWorkItem] = [:]
    private var fetchTasks: [Int: URLSessionDataTask] = [:]
    private var sourceSummaries: [PluginSourceSummary] = []
    private var loggedHostPaths: Set<String> = []
    private var lastEvalError: String?
    private var callIDSequence = 0
    private var pendingCaps: [Int: PendingCapability] = [:]

    private static let logClock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    init(plugin: InstalledPlugin, directory: URL) {
        self.plugin = plugin
        self.directory = directory
        self.queue = DispatchQueue(label: "com.yuetune.plugin.runtime.\(plugin.id)", qos: .userInitiated)
        self.storage = PluginKeyValueStore(directory: directory)
        self.cookieJar = PluginCookieJar(directory: directory)
        let delegate = PluginHTTPDelegate()
        self.httpDelegate = delegate
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 600
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    func logsSnapshot() -> [String] {
        queue.sync { logs }
    }

    func sourceSummariesSnapshot() -> [PluginSourceSummary] {
        queue.sync { sourceSummaries }
    }

    func invalidate() {
        queue.async {
            self.invalidated = true
            for (_, task) in self.fetchTasks { task.cancel() }
            self.fetchTasks.removeAll()
            for (_, work) in self.timers { work.cancel() }
            self.timers.removeAll()
            self.context = nil
            self.activated = false
            self.session.invalidateAndCancel()
        }
        failAllPendingCapabilities()
    }

    private func failAllPendingCapabilities() {
        stateLock.lock()
        let pending = Array(pendingCaps.values)
        pendingCaps.removeAll()
        stateLock.unlock()
        for item in pending {
            item.timeout.cancel()
            item.continuation.resume(throwing: PluginHostError(code: "cancelled", message: "插件已被移除"))
        }
    }

    // MARK: Activation

    func activateIfNeeded() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                switch self.ensureActivatedLocked() {
                case .success:
                    continuation.resume()
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func verify() async -> PluginVerifyResult {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.verifyLocked())
            }
        }
    }

    private func resetContextLocked() {
        for (_, task) in fetchTasks { task.cancel() }
        fetchTasks.removeAll()
        for (_, work) in timers { work.cancel() }
        timers.removeAll()
        context = nil
        activated = false
        sourceSummaries = []
        lastEvalError = nil
        loggedHostPaths.removeAll()
    }

    private func verifyLocked() -> PluginVerifyResult {
        if invalidated {
            return failure("插件已被移除")
        }
        logs.removeAll()
        resetContextLocked()
        let displayName = plugin.name.resolved
        appendLog(level: "info", message: "开始验证 \(displayName) v\(plugin.version)")
        switch ensureActivatedLocked() {
        case .success:
            let exportKeys = readExportKeys()
            let sources = sourceSummaries.map { $0.sourceID }
            return PluginVerifyResult(succeeded: true, exportKeys: exportKeys, sources: sources, logs: logs, errorMessage: nil)
        case .failure(let error):
            return PluginVerifyResult(
                succeeded: false,
                exportKeys: readExportKeys(),
                sources: sourceSummaries.map { $0.sourceID },
                logs: logs,
                errorMessage: error.message
            )
        }
    }

    private func readExportKeys() -> [String] {
        guard let context else { return [] }
        let raw = context.evaluateScript("globalThis.__ytPluginInfo ? globalThis.__ytPluginInfo() : '{}'")?.toString() ?? "{}"
        guard let data = raw.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] else {
            return []
        }
        return (object["keys"] as? [Any])?.compactMap { $0 as? String } ?? []
    }

    private func ensureActivatedLocked() -> Result<Void, PluginHostError> {
        if invalidated {
            return .failure(PluginHostError(code: "cancelled", message: "插件已被移除"))
        }
        if activated, context != nil {
            return .success(())
        }
        resetContextLocked()
        guard ZipExtractor.isValidRelativePath(plugin.mainFile) else {
            return failActivation("入口文件路径不安全：\(plugin.mainFile)", code: "invalid-argument")
        }
        let mainURL = directory.appendingPathComponent(plugin.mainFile)
        guard let codeData = try? Data(contentsOf: mainURL),
              let code = String(data: codeData, encoding: .utf8) else {
            return failActivation("主文件不存在或无法读取：\(plugin.mainFile)", code: "not-found")
        }
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return failActivation("主文件内容为空", code: "invalid-argument")
        }
        guard let context = JSContext() else {
            return failActivation("无法创建 JavaScript 运行环境", code: "unsupported")
        }
        self.context = context
        context.exceptionHandler = { [weak self] _, exception in
            let message = exception?.toString() ?? "未知脚本错误"
            self?.lastEvalError = message
            self?.appendLog(level: "error", message: "JS 异常：\(message)")
        }
        installNativeBridges(context: context)
        _ = context.evaluateScript(
            PluginRuntime.preludeScript,
            withSourceURL: URL(string: "yuetune://plugin/prelude.js")
        )
        if let evalError = lastEvalError {
            return failActivation("运行环境初始化失败：\(evalError)", code: "script-error")
        }
        lastEvalError = nil
        _ = context.evaluateScript(
            code,
            withSourceURL: URL(string: "yuetune://plugin/\(plugin.id)/\(plugin.mainFile)")
        )
        if let evalError = lastEvalError {
            return failActivation("脚本加载失败：\(evalError)", code: "script-error")
        }
        let info = readPluginInfoLocked()
        if info.hasActivate {
            lastEvalError = nil
            let activation = context.evaluateScript("globalThis.__ytRunActivate ? globalThis.__ytRunActivate() : null")
            if let evalError = lastEvalError {
                return failActivation("激活失败：\(evalError)", code: "activate")
            }
            if let activation, !activation.isNull, !activation.isUndefined,
               let message = activation.toString(), !message.isEmpty, message != "null" {
                return failActivation("激活失败：\(message)", code: "activate")
            }
        }
        let summaryJSON = context.evaluateScript("globalThis.__ytDescribeSources ? globalThis.__ytDescribeSources() : '[]'")?.toString() ?? "[]"
        sourceSummaries = PluginSourceSummary.parseList(summaryJSON)
        let exportKeys = readExportKeys()
        let hasSomething = !exportKeys.isEmpty || !sourceSummaries.isEmpty || info.hasLxRequest || info.hasActivate
        guard hasSomething else {
            return failActivation("脚本未导出 activate，也未注册 lx 处理器", code: "unsupported")
        }
        activated = true
        let sourceText = sourceSummaries.isEmpty ? "" : " · 音源 \(sourceSummaries.map { $0.sourceID }.joined(separator: ", "))"
        appendLog(level: "info", message: "验证通过：导出 \(exportKeys.count) 项\(sourceText)")
        return .success(())
    }

    private func failActivation(_ message: String, code: String) -> Result<Void, PluginHostError> {
        appendLog(level: "error", message: message)
        activated = false
        return .failure(PluginHostError(code: code, message: message))
    }

    private func failure(_ message: String) -> PluginVerifyResult {
        appendLog(level: "error", message: message)
        return PluginVerifyResult(
            succeeded: false,
            exportKeys: readExportKeys(),
            sources: sourceSummaries.map { $0.sourceID },
            logs: logs,
            errorMessage: message
        )
    }

    private struct PluginInfo {
        let keys: [String]
        let hasActivate: Bool
        let hasLxRequest: Bool
        let lxSources: [String]
    }

    private func readPluginInfoLocked() -> PluginInfo {
        let raw = context?.evaluateScript("globalThis.__ytPluginInfo ? globalThis.__ytPluginInfo() : '{}'")?.toString() ?? "{}"
        guard let data = raw.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] else {
            return PluginInfo(keys: [], hasActivate: false, hasLxRequest: false, lxSources: [])
        }
        let keys = (object["keys"] as? [Any])?.compactMap { $0 as? String } ?? []
        return PluginInfo(
            keys: keys,
            hasActivate: (object["hasActivate"] as? Bool) ?? false,
            hasLxRequest: (object["hasLxRequest"] as? Bool) ?? false,
            lxSources: (object["lxSources"] as? [Any])?.compactMap { $0 as? String } ?? []
        )
    }

    // MARK: Capability invocation

    func callCapability(
        sourceID: String,
        capability: String,
        method: String,
        args: [Any],
        timeout: TimeInterval = 45
    ) async throws -> String {
        try await activateIfNeeded()
        stateLock.lock()
        callIDSequence += 1
        let callID = callIDSequence
        stateLock.unlock()
        let argsJSON = PluginJSON.encode(args)
        let script = "__ytInvokeCapability(\(callID), \(PluginJSON.jsStringLiteral(sourceID)), \(PluginJSON.jsStringLiteral(capability)), \(PluginJSON.jsStringLiteral(method)), \(PluginJSON.jsStringLiteral(argsJSON)));"
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            let work = DispatchWorkItem { [weak self] in
                self?.timeoutCapability(id: callID)
            }
            stateLock.lock()
            pendingCaps[callID] = PendingCapability(continuation: continuation, timeout: work, timeoutSeconds: timeout)
            stateLock.unlock()
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout, execute: work)
            queue.async { [weak self] in
                guard let self else { return }
                guard let context = self.context, !self.invalidated else {
                    self.finishCapability(
                        id: callID,
                        errorPayload: ["code": "cancelled", "message": "插件运行环境已释放"],
                        resultJSON: "null"
                    )
                    return
                }
                self.lastEvalError = nil
                _ = context.evaluateScript(script, withSourceURL: URL(string: "yuetune://plugin/call"))
                if let error = self.lastEvalError {
                    self.finishCapability(id: callID, errorPayload: ["code": "script-error", "message": error], resultJSON: "null")
                }
            }
        }
    }

    private func timeoutCapability(id: Int) {
        stateLock.lock()
        guard let pending = pendingCaps.removeValue(forKey: id) else {
            stateLock.unlock()
            return
        }
        stateLock.unlock()
        let seconds = Int(pending.timeoutSeconds.rounded())
        pending.continuation.resume(throwing: PluginHostError(code: "timeout", message: "插件响应超时（\(seconds) 秒）"))
    }

    private func finishCapability(id: Int, errorPayload: [String: Any]?, resultJSON: String) {
        stateLock.lock()
        guard let pending = pendingCaps.removeValue(forKey: id) else {
            stateLock.unlock()
            return
        }
        pending.timeout.cancel()
        stateLock.unlock()
        if let errorPayload {
            pending.continuation.resume(throwing: PluginHostError.from(payload: errorPayload))
        } else {
            pending.continuation.resume(returning: resultJSON)
        }
    }

    private func capDoneFromJS(id: Int, errorJSON: Any?, resultJSON: String) {
        if let text = errorJSON as? String, !text.isEmpty, text != "null" {
            let payload = PluginJSON.parseDictionary(text) ?? ["code": "error", "message": text]
            finishCapability(id: id, errorPayload: payload, resultJSON: "null")
        } else {
            finishCapability(id: id, errorPayload: nil, resultJSON: resultJSON)
        }
    }

    // MARK: Native bridges

    private func installNativeBridges(context: JSContext) {
        let logBlock: @convention(block) (String, String) -> Void = { [weak self] level, message in
            self?.appendLog(level: level, message: message)
        }
        context.setObject(unsafeBitCast(logBlock, to: AnyObject.self), forKeyedSubscript: "__ytPLog" as NSString)

        let timerSetBlock: @convention(block) (Double, Double) -> Void = { [weak self] rawID, delayMs in
            self?.scheduleTimer(id: Int(rawID), delayMs: delayMs)
        }
        context.setObject(unsafeBitCast(timerSetBlock, to: AnyObject.self), forKeyedSubscript: "__ytPSetTimer" as NSString)

        let timerClearBlock: @convention(block) (Double) -> Void = { [weak self] rawID in
            let id = Int(rawID)
            self?.timers[id]?.cancel()
            self?.timers.removeValue(forKey: id)
        }
        context.setObject(unsafeBitCast(timerClearBlock, to: AnyObject.self), forKeyedSubscript: "__ytPClearTimer" as NSString)

        let readFileBlock: @convention(block) (String) -> String = { [weak self] relativePath in
            guard let self else { return PluginRuntime.missingFileSentinel }
            return self.readPluginFile(relativePath: relativePath)
        }
        context.setObject(unsafeBitCast(readFileBlock, to: AnyObject.self), forKeyedSubscript: "__ytPReadFile" as NSString)

        let hostBlock: @convention(block) (String, String) -> String = { [weak self] path, argsJSON in
            guard let self else { return "null" }
            return self.handleHostCall(path: path, argsJSON: argsJSON)
        }
        context.setObject(unsafeBitCast(hostBlock, to: AnyObject.self), forKeyedSubscript: "__ytPHost" as NSString)

        let asyncStartBlock: @convention(block) (Double, String, String) -> Void = { [weak self] rawID, path, argsJSON in
            self?.handleAsyncHostCall(id: Int(rawID), path: path, argsJSON: argsJSON)
        }
        context.setObject(unsafeBitCast(asyncStartBlock, to: AnyObject.self), forKeyedSubscript: "__ytPAsyncStart" as NSString)

        let capDoneBlock: @convention(block) (Double, Any?, String) -> Void = { [weak self] rawID, errorJSON, resultJSON in
            self?.capDoneFromJS(id: Int(rawID), errorJSON: errorJSON, resultJSON: resultJSON)
        }
        context.setObject(unsafeBitCast(capDoneBlock, to: AnyObject.self), forKeyedSubscript: "__ytPCapDone" as NSString)
    }

    private func readPluginFile(relativePath: String) -> String {
        let cleaned = relativePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard !cleaned.isEmpty,
              !cleaned.hasPrefix("/"),
              !cleaned.split(separator: "/").contains("..") else {
            return PluginRuntime.missingFileSentinel
        }
        let base = directory.standardizedFileURL
        var candidate = base.appendingPathComponent(cleaned).standardizedFileURL
        let mainBase = base.appendingPathComponent(plugin.mainFile).deletingLastPathComponent().standardizedFileURL
        if !FileManager.default.fileExists(atPath: candidate.path), mainBase != base {
            let alt = mainBase.appendingPathComponent(cleaned).standardizedFileURL
            if alt.path.hasPrefix(mainBase.path + "/") {
                candidate = alt
            }
        }
        guard candidate.path.hasPrefix(base.path + "/") else {
            return PluginRuntime.missingFileSentinel
        }
        guard let data = try? Data(contentsOf: candidate) else {
            return PluginRuntime.missingFileSentinel
        }
        return String(data: data, encoding: .utf8) ?? PluginRuntime.missingFileSentinel
    }

    // MARK: Synchronous host calls

    private func handleHostCall(path: String, argsJSON: String) -> String {
        let args = PluginJSON.parseArray(argsJSON) ?? []
        switch path {
        case "i18n.language":
            return PluginJSON.encodeString("zh-Hans")
        case "log", "log.info", "log.warn", "log.error", "log.debug":
            let level: String
            if path.hasSuffix("warn") { level = "warn" }
            else if path.hasSuffix("error") { level = "error" }
            else if path.hasSuffix("debug") { level = "debug" }
            else { level = "info" }
            let text = args.map { PluginRuntime.hostString($0) }.joined(separator: " ")
            if !text.isEmpty { appendLog(level: level, message: text) }
            return "null"
        case "storage.get":
            guard let key = args.first as? String else { return "null" }
            if let value = storage.get(key) { return PluginJSON.encode(value) }
            return "null"
        case "storage.set":
            guard args.count >= 2, let key = args[0] as? String else { return "false" }
            storage.set(key, value: args[1])
            return "true"
        case "storage.remove", "storage.delete":
            if let key = args.first as? String { storage.remove(key) }
            return "true"
        case "storage.keys":
            return PluginJSON.encode(storage.keys())
        case "secrets.get":
            guard let key = args.first as? String else { return "null" }
            if let value = PluginSecretStore.get(pluginID: plugin.id, key: key) { return PluginJSON.encodeString(value) }
            return "null"
        case "secrets.set":
            guard args.count >= 2, let key = args[0] as? String else { return "false" }
            let value = PluginJSON.string(args[1]) ?? ""
            return PluginSecretStore.set(pluginID: plugin.id, key: key, value: value) ? "true" : "false"
        case "secrets.remove", "secrets.delete":
            if let key = args.first as? String { PluginSecretStore.remove(pluginID: plugin.id, key: key) }
            return "true"
        case "secrets.legacy":
            return "null"
        case "crypto.md5":
            return PluginJSON.encodeString(PluginCrypto.md5Hex(PluginJSON.string(args.first) ?? ""))
        case "crypto.sha1":
            return PluginJSON.encodeString(PluginCrypto.sha1Hex(PluginJSON.string(args.first) ?? ""))
        case "crypto.sha256":
            return PluginJSON.encodeString(PluginCrypto.sha256Hex(PluginJSON.string(args.first) ?? ""))
        case "crypto.hmacSha1":
            let key = PluginJSON.string(args.first) ?? ""
            let message = args.count > 1 ? (PluginJSON.string(args[1]) ?? "") : ""
            return PluginJSON.encodeString(PluginCrypto.hmacSha1Hex(key: key, message: message))
        case "crypto.hmacSha256":
            let key = PluginJSON.string(args.first) ?? ""
            let message = args.count > 1 ? (PluginJSON.string(args[1]) ?? "") : ""
            return PluginJSON.encodeString(PluginCrypto.hmacSha256Hex(key: key, message: message))
        case "crypto.randomBytes":
            let count = PluginJSON.int(args.first) ?? 0
            let data = PluginCrypto.randomBytes(count)
            return PluginJSON.encode(["__ytBytes": data.base64EncodedString()])
        case "crypto.uuid":
            return PluginJSON.encodeString(UUID().uuidString.lowercased())
        case "crypto.aesEncrypt":
            let input = args.first
            let key = args.count > 1 ? args[1] : nil
            let options = (args.count > 2 ? args[2] as? [String: Any] : nil) ?? [:]
            if let result = PluginCrypto.aesProcess(input: input, key: key, options: options, encrypt: true) {
                return PluginJSON.encodeString(result)
            }
            return "null"
        case "crypto.aesDecrypt":
            let input = args.first
            let key = args.count > 1 ? args[1] : nil
            let options = (args.count > 2 ? args[2] as? [String: Any] : nil) ?? [:]
            if let result = PluginCrypto.aesProcess(input: input, key: key, options: options, encrypt: false) {
                return PluginJSON.encodeString(result)
            }
            return "null"
        default:
            if loggedHostPaths.insert(path).inserted {
                appendLog(level: "info", message: "宿主接口未提供：coda.\(path)")
            }
            return "null"
        }
    }

    private static func hostString(_ value: Any) -> String {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: []),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "\(value)"
    }

    // MARK: Asynchronous host calls

    private func handleAsyncHostCall(id: Int, path: String, argsJSON: String) {
        let args = PluginJSON.parseArray(argsJSON) ?? []
        switch path {
        case "net.fetch":
            let url = PluginJSON.string(args.first) ?? ""
            let options = (args.count > 1 ? args[1] as? [String: Any] : nil) ?? [:]
            startNetRequest(id: id, urlString: url, options: options, upload: false)
        case "net.upload":
            let url = PluginJSON.string(args.first) ?? ""
            let options = (args.count > 1 ? args[1] as? [String: Any] : nil) ?? [:]
            startNetRequest(id: id, urlString: url, options: options, upload: true)
        case "files.describe":
            let handle = PluginJSON.string(args.first) ?? ""
            if let info = PluginFileHandleStore.shared.describe(handle) {
                completeAsyncHost(id: id, errorPayload: nil, resultJSON: PluginJSON.encode(info))
            } else {
                completeAsyncHost(id: id, errorPayload: ["code": "not-found", "message": "文件不存在"], resultJSON: "null")
            }
        case "files.pick":
            completeAsyncHost(id: id, errorPayload: ["code": "unsupported", "message": "当前宿主未提供文件选择接口"], resultJSON: "null")
        case "ui.openPage":
            let options = (args.first as? [String: Any]) ?? [:]
            let url = PluginJSON.string(options["url"]) ?? ""
            let hosts = (options["fetchHosts"] as? [Any])?.compactMap { $0 as? String } ?? []
            PluginWebViewHost.shared.openPage(
                pluginID: plugin.id,
                urlString: url,
                fetchHosts: hosts,
                pluginDirectory: directory
            ) { [weak self] result in
                guard let self else { return }
                self.queue.async {
                    switch result {
                    case .success(let pageID):
                        self.completeAsyncHost(id: id, errorPayload: nil, resultJSON: PluginJSON.encodeString(pageID))
                    case .failure(let error):
                        self.completeAsyncHost(id: id, errorPayload: self.errorPayload(error), resultJSON: "null")
                    }
                }
            }
        case "ui.openWebSession":
            let options = (args.first as? [String: Any]) ?? [:]
            PluginWebViewHost.shared.openWebSession(options: options) { [weak self] result in
                guard let self else { return }
                self.queue.async {
                    switch result {
                    case .success(let json):
                        self.completeAsyncHost(id: id, errorPayload: nil, resultJSON: json)
                    case .failure(let error):
                        self.completeAsyncHost(id: id, errorPayload: self.errorPayload(error), resultJSON: "null")
                    }
                }
            }
        case "page.evaluate", "page.runScript", "page.cookies", "page.show", "page.hide", "page.load", "page.close":
            handlePageAction(id: id, path: path, args: args)
        default:
            completeAsyncHost(id: id, errorPayload: ["code": "unsupported", "message": "宿主不支持：\(path)"], resultJSON: "null")
        }
    }

    private func handlePageAction(id: Int, path: String, args: [Any]) {
        let pageID = PluginJSON.string(args.first) ?? ""
        let deliver: (Result<String, PluginHostError>) -> Void = { [weak self] result in
            guard let self else { return }
            self.queue.async {
                switch result {
                case .success(let json):
                    self.completeAsyncHost(id: id, errorPayload: nil, resultJSON: json)
                case .failure(let error):
                    self.completeAsyncHost(id: id, errorPayload: self.errorPayload(error), resultJSON: "null")
                }
            }
        }
        switch path {
        case "page.evaluate":
            let script = args.count > 1 ? (PluginJSON.string(args[1]) ?? "") : ""
            let argument = args.count > 2 ? args[2] : nil
            PluginWebViewHost.shared.runPage(id: pageID, { page in
                page.evaluate(script: script, argument: argument, completion: deliver)
            }, completion: deliver)
        case "page.runScript":
            let relativePath = args.count > 1 ? (PluginJSON.string(args[1]) ?? "") : ""
            PluginWebViewHost.shared.runPage(id: pageID, { page in
                page.runScript(relativePath: relativePath, completion: deliver)
            }, completion: deliver)
        case "page.cookies":
            PluginWebViewHost.shared.runPage(id: pageID, { page in
                page.cookies(completion: deliver)
            }, completion: deliver)
        case "page.show":
            let options = (args.count > 1 ? args[1] as? [String: Any] : nil) ?? [:]
            let title = PluginJSON.string(options["title"]) ?? ""
            PluginWebViewHost.shared.runPage(id: pageID, { page in
                page.show(title: title, completion: deliver)
            }, completion: deliver)
        case "page.hide":
            PluginWebViewHost.shared.runPage(id: pageID, { page in
                page.hide(completion: deliver)
            }, completion: deliver)
        case "page.load":
            PluginWebViewHost.shared.runPage(id: pageID, { page in
                page.load { result in
                    switch result {
                    case .success:
                        deliver(.success("null"))
                    case .failure(let error):
                        deliver(.failure(error))
                    }
                }
            }, completion: deliver)
        case "page.close":
            PluginWebViewHost.shared.runPage(id: pageID, { page in
                page.close { result in
                    PluginWebViewHost.shared.removePage(id: pageID)
                    deliver(result)
                }
            }, completion: deliver)
        default:
            deliver(.failure(PluginHostError(code: "unsupported", message: "宿主不支持：\(path)")))
        }
    }

    private func errorPayload(_ error: PluginHostError) -> [String: Any] {
        var payload: [String: Any] = ["code": error.code, "message": error.message]
        if let detailsJSON = error.detailsJSON, let details = PluginJSON.parse(detailsJSON) {
            payload["details"] = details
        }
        return payload
    }

    private func completeAsyncHost(id: Int, errorPayload: [String: Any]?, resultJSON: String) {
        guard let context = context, !invalidated else { return }
        let errorArg: Any
        if let errorPayload {
            errorArg = PluginJSON.encode(errorPayload)
        } else {
            errorArg = NSNull()
        }
        _ = context.globalObject.invokeMethod(
            "__ytPAsyncComplete",
            withArguments: [id, errorArg, resultJSON]
        )
    }

    // MARK: Logs

    private func appendLog(level: String, message: String) {
        let trimmed = message.count > PluginRuntime.maxMessageLength
            ? String(message.prefix(PluginRuntime.maxMessageLength)) + "…"
            : message
        let stamp = PluginRuntime.logClock.string(from: Date())
        logs.append("[\(stamp)] [\(level)] \(trimmed)")
        if logs.count > PluginRuntime.maxLogs {
            logs.removeFirst(logs.count - PluginRuntime.maxLogs)
        }
    }

    // MARK: Timers

    private func scheduleTimer(id: Int, delayMs: Double) {
        timers[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.timers.removeValue(forKey: id)
            _ = self.context?.globalObject.invokeMethod("__ytPFireTimer", withArguments: [id])
        }
        timers[id] = work
        let delay = max(0, delayMs) / 1000.0
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: Network requests

    private func startNetRequest(id: Int, urlString: String, options: [String: Any], upload: Bool) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target = URL(string: trimmed),
              let scheme = target.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            completeAsyncHost(
                id: id,
                errorPayload: ["code": "invalid-argument", "message": "无效的请求地址：\(trimmed)"],
                resultJSON: "null"
            )
            return
        }
        var request = URLRequest(url: target)
        request.httpMethod = ((options["method"] as? String)?.uppercased()) ?? (upload ? "POST" : "GET")
        let timeoutMs = PluginJSON.double(options["timeout"]) ?? 20000
        request.timeoutInterval = max(1, min(timeoutMs / 1000.0, 600))
        if let headers = options["headers"] as? [String: Any] {
            for (key, value) in headers {
                if value is NSNull { continue }
                request.setValue("\(value)", forHTTPHeaderField: key)
            }
        }
        if let userAgent = options["userAgent"] as? String, !userAgent.isEmpty {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(PluginService.userAgent, forHTTPHeaderField: "User-Agent")
        }
        var useCookieJar = true
        if let cookiesOption = options["cookies"] {
            if let flag = cookiesOption as? Bool {
                useCookieJar = flag
            } else if let dict = cookiesOption as? [String: Any] {
                useCookieJar = false
                let header = dict.compactMap { key, value -> String? in
                    guard let text = PluginJSON.string(value) else { return nil }
                    return "\(key)=\(text)"
                }.joined(separator: "; ")
                if !header.isEmpty, request.value(forHTTPHeaderField: "Cookie") == nil {
                    request.setValue(header, forHTTPHeaderField: "Cookie")
                }
            }
        }
        if useCookieJar, request.value(forHTTPHeaderField: "Cookie") == nil {
            let header = cookieJar.cookieHeader()
            if !header.isEmpty {
                request.setValue(header, forHTTPHeaderField: "Cookie")
            }
        }
        if upload {
            if let handle = options["file"] as? String, let data = PluginFileHandleStore.shared.data(for: handle) {
                request.httpBody = data
            }
        } else if let bodyValue = options["body"] {
            if let text = bodyValue as? String {
                request.httpBody = Data(text.utf8)
            } else if let dict = bodyValue as? [String: Any], let base64 = dict["__ytBytes"] as? String,
                      let data = Data(base64Encoded: base64, options: [.ignoreUnknownCharacters]) {
                request.httpBody = data
            }
        }
        let manualRedirect = ((options["redirect"] as? String)?.lowercased() == "manual")
        let task = session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            self.queue.async {
                self.fetchTasks.removeValue(forKey: id)
                if let error {
                    self.completeAsyncHost(
                        id: id,
                        errorPayload: ["code": "network", "message": error.localizedDescription],
                        resultJSON: "null"
                    )
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    self.completeAsyncHost(
                        id: id,
                        errorPayload: ["code": "network", "message": "无效的响应"],
                        resultJSON: "null"
                    )
                    return
                }
                let parts = PluginHTTPResponseBuilder.parts(http: http)
                if useCookieJar {
                    self.cookieJar.absorb(setCookieLines: parts.setCookies)
                }
                self.appendLog(level: "debug", message: "fetch \(request.httpMethod ?? "GET") \(http.statusCode) \(trimmed)")
                let payload: [String: Any] = [
                    "status": http.statusCode,
                    "statusText": HTTPURLResponse.localizedString(forStatusCode: http.statusCode),
                    "url": http.url?.absoluteString ?? trimmed,
                    "headers": parts.headers,
                    "setCookies": parts.setCookies,
                    "body": (data ?? Data()).base64EncodedString()
                ]
                self.completeAsyncHost(id: id, errorPayload: nil, resultJSON: PluginJSON.encode(payload))
            }
        }
        fetchTasks[id] = task
        if manualRedirect {
            httpDelegate.markManualRedirect(taskIdentifier: task.taskIdentifier)
        }
        task.resume()
    }

    // MARK: JS prelude

    private static let preludeScript = #"""
    (function () {
      'use strict';

      var lxHandlers = {};
      var lxSources = [];
      var timerSeq = 0;
      var timerCallbacks = {};
      var asyncSeq = 0;
      var pendingAsync = {};
      var moduleCache = {};
      var sourceRegistry = {};
      var sourceOrder = [];

      function errText(e) {
        if (!e) return '未知错误';
        if (typeof e === 'string') return e;
        if (e.message) return String(e.message);
        try { return String(e); } catch (_) { return '未知错误'; }
      }

      function safeStringify(value) {
        if (value === undefined) return 'null';
        try {
          var text = JSON.stringify(value);
          return text === undefined ? 'null' : text;
        } catch (e) {
          try { return JSON.stringify(String(value)); } catch (_) { return 'null'; }
        }
      }

      function nativeLog(level, message) {
        try {
          if (typeof __ytPLog === 'function') __ytPLog(String(level), String(message));
        } catch (_) {}
      }

      function formatArgs(args) {
        var parts = [];
        for (var i = 0; i < args.length; i++) {
          var item = args[i];
          if (typeof item === 'string') parts.push(item);
          else if (item instanceof Error) parts.push(item.stack || item.message || String(item));
          else {
            try { parts.push(JSON.stringify(item)); } catch (_) { parts.push(String(item)); }
          }
        }
        return parts.join(' ');
      }

      globalThis.console = {
        log: function () { nativeLog('info', formatArgs(arguments)); },
        info: function () { nativeLog('info', formatArgs(arguments)); },
        warn: function () { nativeLog('warn', formatArgs(arguments)); },
        error: function () { nativeLog('error', formatArgs(arguments)); },
        debug: function () { nativeLog('debug', formatArgs(arguments)); }
      };

      // ---------------------------------------------------------------------------
      // Byte helpers (UTF-8, hex, base64) implemented in pure JS so Uint8Array
      // values stay real typed arrays across the host boundary.

      var B64_ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
      var B64_LOOKUP = (function () {
        var table = {};
        for (var i = 0; i < B64_ALPHABET.length; i++) table[B64_ALPHABET.charAt(i)] = i;
        return table;
      })();

      function bytesToBase64(bytes) {
        var out = '';
        var len = bytes.length;
        for (var i = 0; i < len; i += 3) {
          var a = bytes[i];
          var b = i + 1 < len ? bytes[i + 1] : 0;
          var c = i + 2 < len ? bytes[i + 2] : 0;
          out += B64_ALPHABET.charAt(a >> 2) + B64_ALPHABET.charAt(((a & 3) << 4) | (b >> 4)) +
            (i + 1 < len ? B64_ALPHABET.charAt(((b & 15) << 2) | (c >> 6)) : '=') +
            (i + 2 < len ? B64_ALPHABET.charAt(c & 63) : '=');
        }
        return out;
      }

      function base64ToBytes(text) {
        var cleaned = String(text == null ? '' : text).replace(/[^A-Za-z0-9+/=_-]/g, '');
        cleaned = cleaned.replace(/-/g, '+').replace(/_/g, '/');
        var out = [];
        var buffer = 0;
        var bits = 0;
        for (var i = 0; i < cleaned.length; i++) {
          var ch = cleaned.charAt(i);
          if (ch === '=') break;
          var value = B64_LOOKUP[ch];
          if (value === undefined) continue;
          buffer = (buffer << 6) | value;
          bits += 6;
          if (bits >= 8) {
            bits -= 8;
            out.push((buffer >> bits) & 0xff);
          }
        }
        return new Uint8Array(out);
      }

      function utf8Encode(text) {
        var value = String(text == null ? '' : text);
        var out = [];
        for (var i = 0; i < value.length; i++) {
          var code = value.charCodeAt(i);
          if (code >= 0xd800 && code <= 0xdbff && i + 1 < value.length) {
            var next = value.charCodeAt(i + 1);
            if (next >= 0xdc00 && next <= 0xdfff) {
              code = 0x10000 + ((code - 0xd800) << 10) + (next - 0xdc00);
              i++;
            }
          }
          if (code < 0x80) {
            out.push(code);
          } else if (code < 0x800) {
            out.push(0xc0 | (code >> 6), 0x80 | (code & 0x3f));
          } else if (code < 0x10000) {
            out.push(0xe0 | (code >> 12), 0x80 | ((code >> 6) & 0x3f), 0x80 | (code & 0x3f));
          } else {
            out.push(0xf0 | (code >> 18), 0x80 | ((code >> 12) & 0x3f), 0x80 | ((code >> 6) & 0x3f), 0x80 | (code & 0x3f));
          }
        }
        return new Uint8Array(out);
      }

      function utf8Decode(input) {
        var bytes = toBytes(input);
        var out = '';
        var i = 0;
        var len = bytes.length;
        while (i < len) {
          var first = bytes[i++];
          if (first < 0x80) {
            out += String.fromCharCode(first);
            continue;
          }
          var needed = 0;
          var code = 0;
          if ((first & 0xe0) === 0xc0) { needed = 1; code = first & 0x1f; }
          else if ((first & 0xf0) === 0xe0) { needed = 2; code = first & 0x0f; }
          else if ((first & 0xf8) === 0xf0) { needed = 3; code = first & 0x07; }
          else { out += '\ufffd'; continue; }
          if (i + needed > len) { out += '\ufffd'; break; }
          var valid = true;
          for (var k = 0; k < needed; k++) {
            var nextByte = bytes[i + k];
            if ((nextByte & 0xc0) !== 0x80) { valid = false; break; }
            code = (code << 6) | (nextByte & 0x3f);
          }
          if (!valid) { out += '\ufffd'; continue; }
          i += needed;
          if (code >= 0x10000) {
            code -= 0x10000;
            out += String.fromCharCode(0xd800 + (code >> 10), 0xdc00 + (code & 0x3ff));
          } else {
            out += String.fromCharCode(code);
          }
        }
        return out;
      }

      function bytesToHex(bytes) {
        var out = '';
        for (var i = 0; i < bytes.length; i++) {
          var part = bytes[i].toString(16);
          out += part.length < 2 ? '0' + part : part;
        }
        return out;
      }

      function hexToBytes(text) {
        var value = String(text == null ? '' : text).replace(/[^0-9a-fA-F]/g, '');
        if (value.length % 2 === 1) value = '0' + value;
        var out = new Uint8Array(value.length / 2);
        for (var i = 0; i < out.length; i++) {
          out[i] = parseInt(value.substr(i * 2, 2), 16) & 0xff;
        }
        return out;
      }

      function toBytes(value) {
        if (value instanceof Uint8Array) return value;
        if (value instanceof ArrayBuffer) return new Uint8Array(value);
        if (ArrayBuffer.isView(value)) return new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
        if (Array.isArray(value)) return new Uint8Array(value);
        if (typeof value === 'string') return utf8Encode(value);
        return new Uint8Array(0);
      }

      function concatBytes() {
        var total = 0;
        var parts = [];
        for (var i = 0; i < arguments.length; i++) {
          var part = toBytes(arguments[i]);
          parts.push(part);
          total += part.length;
        }
        var out = new Uint8Array(total);
        var offset = 0;
        for (var j = 0; j < parts.length; j++) {
          out.set(parts[j], offset);
          offset += parts[j].length;
        }
        return out;
      }

      globalThis.btoa = function (input) {
        try {
          var text = String(input);
          var bytes = new Uint8Array(text.length);
          for (var i = 0; i < text.length; i++) bytes[i] = text.charCodeAt(i) & 0xff;
          return bytesToBase64(bytes);
        } catch (_) { return ''; }
      };
      globalThis.atob = function (input) {
        try {
          var bytes = base64ToBytes(input);
          var out = '';
          for (var i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i]);
          return out;
        } catch (_) { return ''; }
      };

      // ---------------------------------------------------------------------------
      // Timers & module loading

      globalThis.setTimeout = function (fn, delay) {
        var args = Array.prototype.slice.call(arguments, 2);
        var id = ++timerSeq;
        timerCallbacks[id] = function () {
          delete timerCallbacks[id];
          if (typeof fn === 'function') {
            try { fn.apply(null, args); } catch (e) { nativeLog('error', '定时器回调出错：' + errText(e)); }
          } else if (typeof fn === 'string') {
            try { (0, eval)(fn); } catch (e) { nativeLog('error', '定时器回调出错：' + errText(e)); }
          }
        };
        try {
          if (typeof __ytPSetTimer === 'function') __ytPSetTimer(id, Math.max(0, Number(delay) || 0));
        } catch (_) {}
        return id;
      };
      globalThis.clearTimeout = function (id) {
        delete timerCallbacks[id];
        try {
          if (typeof __ytPClearTimer === 'function') __ytPClearTimer(id);
        } catch (_) {}
      };
      globalThis.__ytPFireTimer = function (id) {
        var cb = timerCallbacks[id];
        if (!cb) return;
        try { cb(); } catch (e) { nativeLog('error', '定时器回调出错：' + errText(e)); }
      };

      globalThis.module = { exports: {} };
      globalThis.exports = globalThis.module.exports;
      globalThis.global = globalThis;
      globalThis.window = globalThis;
      globalThis.self = globalThis;
      globalThis.__dirname = '';
      globalThis.__filename = '';

      function readPluginFile(rel) {
        try {
          if (typeof __ytPReadFile !== 'function') return '\u0000__YT_MISSING__';
          return __ytPReadFile(String(rel));
        } catch (_) {
          return '\u0000__YT_MISSING__';
        }
      }

      globalThis.require = function (rel) {
        var key = String(rel);
        if (moduleCache[key]) return moduleCache[key].exports;
        var text = readPluginFile(key);
        if (text === '\u0000__YT_MISSING__' || text === undefined || text === null) {
          throw new Error('找不到模块：' + key);
        }
        if (/\.json$/i.test(key)) {
          var parsed = JSON.parse(text);
          moduleCache[key] = { exports: parsed };
          return parsed;
        }
        var m = { exports: {} };
        moduleCache[key] = m;
        try {
          var fn = new Function('module', 'exports', 'require', '__dirname', '__filename', text);
          fn(m, m.exports, globalThis.require, '', key);
        } catch (e) {
          delete moduleCache[key];
          throw e;
        }
        return m.exports;
      };

      // ---------------------------------------------------------------------------
      // Value marshalling between typed arrays and JSON bridge payloads

      function encodeForNative(value) {
        if (value === undefined || value === null) return null;
        if (value instanceof Uint8Array) return { __ytBytes: bytesToBase64(value) };
        if (value instanceof ArrayBuffer) return { __ytBytes: bytesToBase64(new Uint8Array(value)) };
        if (ArrayBuffer.isView(value)) return { __ytBytes: bytesToBase64(new Uint8Array(value.buffer, value.byteOffset, value.byteLength)) };
        if (Array.isArray(value)) {
          var list = [];
          for (var i = 0; i < value.length; i++) list.push(encodeForNative(value[i]));
          return list;
        }
        var type = typeof value;
        if (type === 'string' || type === 'boolean') return value;
        if (type === 'number') return isFinite(value) ? value : null;
        if (type === 'object') {
          var out = {};
          for (var key in value) {
            if (Object.prototype.hasOwnProperty.call(value, key)) {
              var item = encodeForNative(value[key]);
              if (item !== undefined) out[key] = item;
            }
          }
          return out;
        }
        return String(value);
      }

      function decodeFromNative(value) {
        if (value === null || value === undefined) return value;
        if (Array.isArray(value)) {
          var list = [];
          for (var i = 0; i < value.length; i++) list.push(decodeFromNative(value[i]));
          return list;
        }
        if (typeof value === 'object') {
          if (typeof value.__ytBytes === 'string') return base64ToBytes(value.__ytBytes);
          var out = {};
          for (var key in value) {
            if (Object.prototype.hasOwnProperty.call(value, key)) out[key] = decodeFromNative(value[key]);
          }
          return out;
        }
        return value;
      }

      function pluginErrorFromPayload(payload) {
        var message = (payload && payload.message) || (payload && payload.code) || '插件错误';
        var error = new Error(String(message));
        error.name = 'PluginHostError';
        if (payload && payload.code !== undefined) error.code = String(payload.code);
        if (payload && payload.details !== undefined) error.details = decodeFromNative(payload.details);
        error.userMessage = String(message);
        return error;
      }

      function hostSync(path, args) {
        try {
          if (typeof __ytPHost !== 'function') return undefined;
          var raw = __ytPHost(String(path), JSON.stringify(encodeForNative(args || [])));
          if (raw === undefined || raw === null || raw === '') return undefined;
          var parsed = JSON.parse(String(raw));
          return decodeFromNative(parsed);
        } catch (e) {
          nativeLog('error', '宿主调用失败 ' + path + '：' + errText(e));
          return undefined;
        }
      }

      globalThis.__ytPAsyncComplete = function (id, errJSON, resultJSON) {
        var pending = pendingAsync[id];
        if (!pending) return;
        delete pendingAsync[id];
        if (errJSON !== null && errJSON !== undefined && errJSON !== '') {
          var payload = null;
          try { payload = JSON.parse(String(errJSON)); } catch (_) { payload = { message: String(errJSON) }; }
          pending.reject(pluginErrorFromPayload(payload));
          return;
        }
        try {
          var parsed = JSON.parse(String(resultJSON === undefined ? 'null' : resultJSON));
          pending.resolve(decodeFromNative(parsed));
        } catch (e) {
          pending.reject(e);
        }
      };

      function hostAsync(path, args) {
        return new Promise(function (resolve, reject) {
          var id = ++asyncSeq;
          pendingAsync[id] = { resolve: resolve, reject: reject };
          try {
            if (typeof __ytPAsyncStart !== 'function') {
              delete pendingAsync[id];
              reject(new Error('宿主异步桥不可用'));
              return;
            }
            __ytPAsyncStart(id, String(path), JSON.stringify(encodeForNative(args || [])));
          } catch (e) {
            delete pendingAsync[id];
            reject(e);
          }
        });
      }

      // ---------------------------------------------------------------------------
      // codec / crypto

      var codecApi = {
        utf8: {
          encode: function (text) { return utf8Encode(text); },
          decode: function (bytes) { return utf8Decode(bytes); }
        },
        hex: {
          encode: function (bytes) { return bytesToHex(toBytes(bytes)); },
          decode: function (text) { return hexToBytes(text); }
        },
        base64: {
          encode: function (bytes) { return bytesToBase64(toBytes(bytes)); },
          decode: function (text) { return base64ToBytes(text); }
        },
        concat: function () { return concatBytes.apply(null, arguments); },
        bytes: toBytes
      };

      var cryptoApi = {
        md5: function (input) { return hostSync('crypto.md5', [String(input)]); },
        sha1: function (input) { return hostSync('crypto.sha1', [String(input)]); },
        sha256: function (input) { return hostSync('crypto.sha256', [String(input)]); },
        hmacSha1: function (key, input) { return hostSync('crypto.hmacSha1', [String(key), String(input)]); },
        hmacSha256: function (key, input) { return hostSync('crypto.hmacSha256', [String(key), String(input)]); },
        randomBytes: function (count) { return hostSync('crypto.randomBytes', [Number(count) || 0]); },
        uuid: function () { return hostSync('crypto.uuid', []); },
        aes: {
          encrypt: function (input, key, options) { return hostSync('crypto.aesEncrypt', [input, key, options || {}]); },
          decrypt: function (input, key, options) { return hostSync('crypto.aesDecrypt', [input, key, options || {}]); }
        }
      };

      // ---------------------------------------------------------------------------
      // storage / secrets / files / log / i18n

      var storageApi = {
        get: function (key, defaultValue) {
          var value = hostSync('storage.get', [String(key)]);
          if (value === undefined || value === null) {
            return arguments.length > 1 ? defaultValue : undefined;
          }
          return value;
        },
        set: function (key, value) { return hostSync('storage.set', [String(key), value]); },
        remove: function (key) { return hostSync('storage.remove', [String(key)]); },
        delete: function (key) { return hostSync('storage.remove', [String(key)]); },
        keys: function () { return hostSync('storage.keys', []) || []; }
      };

      var secretsApi = {
        get: function (key) { var v = hostSync('secrets.get', [String(key)]); return v === null ? undefined : v; },
        set: function (key, value) { return hostSync('secrets.set', [String(key), String(value)]); },
        remove: function (key) { return hostSync('secrets.remove', [String(key)]); },
        delete: function (key) { return hostSync('secrets.remove', [String(key)]); },
        legacy: function (name) { var v = hostSync('secrets.legacy', [String(name)]); return v === null ? undefined : v; }
      };

      var filesApi = {
        describe: function (handle) { return hostAsync('files.describe', [String(handle)]); },
        pick: function (options) { return hostAsync('files.pick', [options || {}]); }
      };

      var logApi = {
        info: function () { nativeLog('info', formatArgs(arguments)); },
        warn: function () { nativeLog('warn', formatArgs(arguments)); },
        error: function () { nativeLog('error', formatArgs(arguments)); },
        debug: function () { nativeLog('debug', formatArgs(arguments)); }
      };

      var i18nApi = {
        language: function () { return 'zh-Hans'; },
        availableLanguages: function () { return ['zh-Hans', 'zh-Hant', 'en']; }
      };

      // ---------------------------------------------------------------------------
      // net

      function makeHeaders(map, setCookies) {
        var headers = {};
        if (map && typeof map === 'object') {
          for (var key in map) {
            if (Object.prototype.hasOwnProperty.call(map, key)) headers[String(key).toLowerCase()] = String(map[key]);
          }
        }
        var cookies = Array.isArray(setCookies) ? setCookies.slice() : [];
        return {
          get: function (name) {
            var k = String(name).toLowerCase();
            return Object.prototype.hasOwnProperty.call(headers, k) ? headers[k] : null;
          },
          has: function (name) { return Object.prototype.hasOwnProperty.call(headers, String(name).toLowerCase()); },
          getSetCookie: function () { return cookies.slice(); },
          entries: function () {
            var out = [];
            for (var k in headers) if (Object.prototype.hasOwnProperty.call(headers, k)) out.push([k, headers[k]]);
            return out;
          },
          forEach: function (fn) {
            for (var k in headers) if (Object.prototype.hasOwnProperty.call(headers, k)) fn(headers[k], k);
          }
        };
      }

      function makeResponse(raw) {
        raw = raw || {};
        var bytes = base64ToBytes(String(raw.body || ''));
        var status = Number(raw.status) || 0;
        var response = {
          ok: status >= 200 && status < 300,
          status: status,
          statusText: String(raw.statusText || ''),
          url: String(raw.url || ''),
          headers: makeHeaders(raw.headers, raw.setCookies),
          bytes: function () { return new Uint8Array(bytes); },
          arrayBuffer: function () { return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength); },
          text: function () { return Promise.resolve(utf8Decode(bytes)); },
          json: function () {
            try { return Promise.resolve(JSON.parse(utf8Decode(bytes))); }
            catch (e) { return Promise.reject(e); }
          }
        };
        response.body = bytes;
        return response;
      }

      var netApi = {
        fetch: function (url, init) {
          return hostAsync('net.fetch', [String(url), init || {}]).then(makeResponse);
        },
        upload: function (url, init) {
          return hostAsync('net.upload', [String(url), init || {}]).then(makeResponse);
        }
      };

      // ---------------------------------------------------------------------------
      // ui (web page bridge & web sign-in session)

      function makePage(pageID) {
        return {
          id: pageID,
          evaluate: function (script, arg) {
            return hostAsync('page.evaluate', [pageID, String(script), arg === undefined ? null : arg]);
          },
          runScript: function (relativePath) {
            return hostAsync('page.runScript', [pageID, String(relativePath)]);
          },
          cookies: function () { return hostAsync('page.cookies', [pageID]); },
          show: function (options) { return hostAsync('page.show', [pageID, options || {}]); },
          hide: function () { return hostAsync('page.hide', [pageID]); },
          load: function () { return hostAsync('page.load', [pageID]); },
          close: function () { return hostAsync('page.close', [pageID]); }
        };
      }

      var uiApi = {
        openPage: function (options) {
          return hostAsync('ui.openPage', [options || {}]).then(function (result) {
            var pageID = typeof result === 'string' ? result : (result && result.id);
            return makePage(String(pageID || ''));
          });
        },
        openWebSession: function (options) {
          return hostAsync('ui.openWebSession', [options || {}]);
        }
      };

      // ---------------------------------------------------------------------------
      // sources registry

      var sourcesApi = {
        register: function (registration) {
          if (!registration || registration.id === undefined || registration.id === null) {
            nativeLog('warn', 'sources.register 参数缺少 id');
            return null;
          }
          var id = String(registration.id);
          var capabilities = (registration.capabilities && typeof registration.capabilities === 'object') ? registration.capabilities : {};
          sourceRegistry[id] = { id: id, capabilities: capabilities, registration: registration };
          if (sourceOrder.indexOf(id) === -1) sourceOrder.push(id);
          nativeLog('info', '已注册音源：' + id + (Object.keys(capabilities).length ? ' · 能力 ' + Object.keys(capabilities).join(', ') : ''));
          return null;
        },
        error: function (code, message, details) {
          var error = new Error(String(message || code || '插件错误'));
          error.name = 'PluginSourceError';
          error.code = String(code || 'error');
          if (details !== undefined) error.details = details;
          error.userMessage = String(message || error.message);
          return error;
        }
      };

      function summarizeCapability(capability) {
        var methods = [];
        var data = {};
        if (!capability || typeof capability !== 'object') return { methods: methods, data: data };
        var keys = Object.keys(capability);
        for (var i = 0; i < keys.length; i++) {
          var key = keys[i];
          var value = capability[key];
          if (typeof value === 'function') methods.push(key);
          else if (value !== undefined && typeof value !== 'symbol') {
            try {
              var encoded = JSON.parse(safeStringify(value));
              data[key] = encoded;
            } catch (_) {}
          }
        }
        return { methods: methods, data: data };
      }

      globalThis.__ytDescribeSources = function () {
        var summaries = [];
        for (var i = 0; i < sourceOrder.length; i++) {
          var id = sourceOrder[i];
          var entry = sourceRegistry[id];
          var capabilities = {};
          var capKeys = Object.keys(entry.capabilities);
          for (var k = 0; k < capKeys.length; k++) {
            capabilities[capKeys[k]] = summarizeCapability(entry.capabilities[capKeys[k]]);
          }
          summaries.push({ sourceID: id, capabilities: capabilities });
        }
        return safeStringify(summaries);
      };

      function invokeCapability(sourceID, capabilityKey, methodName) {
        var source = sourceRegistry[sourceID];
        if (!source) throw sourcesApi.error('not-found', '未注册音源：' + sourceID);
        var capability = source.capabilities[capabilityKey];
        if (!capability) throw sourcesApi.error('unsupported', '插件未提供 ' + capabilityKey);
        var fn = capability[methodName];
        if (typeof fn !== 'function') throw sourcesApi.error('unsupported', '插件未提供 ' + capabilityKey + '.' + methodName);
        return fn;
      }

      globalThis.__ytInvokeCapability = function (callID, sourceID, capabilityKey, methodName, argsJSON) {
        var that = null;
        Promise.resolve().then(function () {
          var source = sourceRegistry[sourceID];
          var fn = invokeCapability(sourceID, capabilityKey, methodName);
          that = source ? source.capabilities[capabilityKey] : null;
          var args = [];
          try { args = decodeFromNative(JSON.parse(argsJSON || '[]')); } catch (_) { args = []; }
          if (!Array.isArray(args)) args = [args];
          return fn.apply(that, args);
        }).then(function (result) {
          try { __ytPCapDone(callID, null, safeStringify(encodeForNative(result))); }
          catch (_) { __ytPCapDone(callID, safeStringify({ code: 'serialize', message: '插件返回值无法序列化' }), 'null'); }
        }, function (error) {
          var payload = {
            code: (error && error.code) ? String(error.code) : 'error',
            message: (error && error.message) ? String(error.message) : errText(error)
          };
          if (error && error.details !== undefined) payload.details = encodeForNative(error.details);
          try { __ytPCapDone(callID, safeStringify(payload), 'null'); }
          catch (_) {}
        });
      };

      globalThis.coda = {
        version: '1.0',
        codec: codecApi,
        crypto: cryptoApi,
        storage: storageApi,
        secrets: secretsApi,
        net: netApi,
        files: filesApi,
        ui: uiApi,
        log: logApi,
        i18n: i18nApi,
        sources: sourcesApi,
        fetch: function (url, init) { return netApi.fetch(url, init); }
      };
      globalThis.__ytHost = globalThis.coda;

      // ---------------------------------------------------------------------------
      // LX compatibility (minimal)

      var lx = {
        EVENT_NAMES: { request: 'request', inited: 'inited', updateAlert: 'updateAlert' },
        version: '2.6.0',
        env: 'mobile',
        currentScriptInfo: {},
        on: function (eventName, handler) {
          if (typeof handler !== 'function') return;
          var name = String(eventName);
          if (!lxHandlers[name]) lxHandlers[name] = [];
          lxHandlers[name].push(handler);
        },
        send: function (eventName, data) {
          var name = String(eventName);
          if (name === 'inited') {
            try {
              var payload = data || {};
              var keys = [];
              if (payload && payload.sources && typeof payload.sources === 'object') keys = Object.keys(payload.sources);
              for (var i = 0; i < keys.length; i++) if (lxSources.indexOf(keys[i]) === -1) lxSources.push(keys[i]);
              nativeLog(payload.status === false ? 'error' : 'info', 'inited：' + (keys.length ? keys.join(', ') : '未声明音源'));
            } catch (_) {}
          } else {
            nativeLog('debug', 'lx.send(' + name + ')');
          }
        },
        request: function (url, options, callback) {
          var init = options || {};
          netApi.fetch(url, init).then(function (response) {
            return response.text().then(function (text) {
              if (typeof callback === 'function') callback(null, { statusCode: response.status, statusMessage: response.statusText, headers: {}, body: text }, text);
            });
          }, function (error) {
            if (typeof callback === 'function') callback(error, null, null);
          });
        },
        utils: {
          crypto: { md5: cryptoApi.md5 },
          btoa: globalThis.btoa,
          atob: globalThis.atob
        }
      };
      globalThis.lx = lx;

      globalThis.fetch = function (input, init) {
        var url = typeof input === 'string' ? input : (input && input.url ? input.url : String(input));
        return netApi.fetch(url, init);
      };

      // ---------------------------------------------------------------------------
      // Activation & introspection

      globalThis.__ytRunActivate = function () {
        try {
          var mod = globalThis.module ? globalThis.module.exports : null;
          if (!mod || typeof mod.activate !== 'function') return null;
          var result = mod.activate(globalThis.coda);
          if (result && typeof result.then === 'function') {
            result.then(function () {}, function (e) {
              nativeLog('error', 'activate 异步失败：' + errText(e));
            });
          }
          return null;
        } catch (e) {
          nativeLog('error', 'activate 出错：' + errText(e));
          return errText(e);
        }
      };

      globalThis.__ytPluginInfo = function () {
        var mod = globalThis.module ? globalThis.module.exports : {};
        var keys = [];
        try {
          if (mod && (typeof mod === 'object' || typeof mod === 'function')) keys = Object.keys(mod).map(String);
        } catch (_) {}
        return safeStringify({
          keys: keys,
          hasActivate: !!(mod && typeof mod.activate === 'function'),
          hasLxRequest: (lxHandlers.request || []).length > 0,
          lxSources: lxSources.slice()
        });
      };
    })();
    """#
}


// MARK: - Track mapping helpers

enum PluginTrackMapper {
    static func qualityRank(_ quality: String) -> Int {
        let tiers = ["standard", "higher", "exhigh", "lossless", "hires", "jyeffect", "sky", "jymaster"]
        return tiers.firstIndex(of: quality.lowercased()) ?? -1
    }

    static func platformTag(for pluginID: String) -> String? {
        switch pluginID.lowercased() {
        case "netease": return "netease"
        case "qq", "tx": return "qq"
        case "kuwo": return "kuwo"
        case "migu": return "migu"
        default: return nil
        }
    }

    static func tracks(fromSearchResultJSON json: String, plugin: InstalledPlugin) -> [Track] {
        if let dict = PluginJSON.parseDictionary(json) {
            let items = (dict["items"] as? [Any]) ?? (dict["songs"] as? [Any]) ?? []
            return tracks(fromList: items, plugin: plugin)
        }
        if let array = PluginJSON.parseArray(json) {
            return tracks(fromList: array, plugin: plugin)
        }
        return []
    }

    static func tracks(fromList list: [Any], plugin: InstalledPlugin) -> [Track] {
        var result: [Track] = []
        var index = 0
        for element in list {
            guard let dict = element as? [String: Any] else { continue }
            let songDict = (dict["song"] as? [String: Any]) ?? dict
            if let track = track(from: songDict, plugin: plugin, index: index) {
                result.append(track)
                index += 1
            }
        }
        return result
    }

    static func track(from item: [String: Any], plugin: InstalledPlugin, index: Int) -> Track? {
        guard let rawID = PluginJSON.string(item["id"]) ?? PluginJSON.string(item["songId"]) ?? PluginJSON.string(item["mid"]) else {
            return nil
        }
        let title = PluginJSON.string(item["title"]) ?? PluginJSON.string(item["name"]) ?? "未知歌曲"
        var artistNames: [String] = []
        if let artists = item["artists"] as? [Any] {
            for element in artists {
                if let name = element as? String {
                    artistNames.append(name)
                } else if let dict = element as? [String: Any], let name = PluginJSON.string(dict["name"]) {
                    artistNames.append(name)
                }
            }
        }
        if artistNames.isEmpty, let single = PluginJSON.string(item["artist"]), !single.isEmpty {
            artistNames = [single]
        }
        let artist = artistNames.isEmpty ? "未知歌手" : artistNames.joined(separator: " / ")
        var album = ""
        if let albumString = item["album"] as? String {
            album = albumString
        } else if let albumDict = item["album"] as? [String: Any] {
            album = PluginJSON.string(albumDict["name"]) ?? ""
        }
        let artwork = PluginJSON.string(item["coverUrl"])
            ?? PluginJSON.string(item["artworkUrl"])
            ?? PluginJSON.string(item["cover"])
            ?? PluginJSON.string(item["picUrl"])
        let durationMs = PluginJSON.double(item["durationMs"]) ?? PluginJSON.double(item["duration"])
        let duration: Double? = durationMs.map { $0 > 1000 ? $0 / 1000.0 : $0 }
        let itemJSON = PluginJSON.encode(item)
        return Track(
            id: "plugin-\(plugin.id)-\(rawID)-\(index)",
            title: title,
            artist: artist,
            album: album,
            artworkURL: artwork,
            streamURL: nil,
            duration: duration,
            isLocal: false,
            sourcePlatform: platformTag(for: plugin.id),
            sourceID: rawID,
            sourcePluginID: plugin.id,
            sourceItemJSON: itemJSON
        )
    }

    static func itemDictionary(for track: Track, plugin: InstalledPlugin) -> [String: Any] {
        if track.sourcePluginID == plugin.id,
           let json = track.sourceItemJSON,
           let dict = PluginJSON.parseDictionary(json) {
            return dict
        }
        let rawID = track.sourceID ?? track.id
        var item: [String: Any] = [
            "id": rawID,
            "title": track.title,
            "artists": [["name": track.artist]],
            "durationMs": (track.duration ?? 0) * 1000
        ]
        var data: [String: Any] = ["songId": rawID]
        if let platform = track.sourcePlatform, !platform.isEmpty {
            item["platform"] = platform
            data["platform"] = platform
        }
        item["data"] = data
        return item
    }

    // MARK: Lyrics flattening

    static func lyricsText(fromJSON json: String) -> String? {
        if let text = PluginJSON.parse(json) as? String {
            let cleaned = cleanLRC(text)
            return cleaned.isEmpty ? nil : cleaned
        }
        guard let dict = PluginJSON.parseDictionary(json) else { return nil }
        if PluginJSON.bool(dict["instrumental"]) == true {
            return "[00:00.00]♪ 纯音乐"
        }
        if let lrc = PluginJSON.string(dict["lrc"]) {
            let cleaned = cleanLRC(lrc)
            if !cleaned.isEmpty { return cleaned }
        }
        if let main = PluginJSON.dictionary(dict["main"]), let text = PluginJSON.string(main["text"]) {
            let converted = convertWordTimed(text)
            if !converted.isEmpty { return converted }
        }
        return nil
    }

    static func cleanLRC(_ raw: String) -> String {
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0) }
            .filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { return false }
                if trimmed.hasPrefix("{") || trimmed.hasPrefix("}") { return false }
                return true
            }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Converts YRC / KRC word-timed lines (`[start,duration](offset,dur)word`)
    /// into standard LRC lines so the existing LRC parser can highlight them.
    static func convertWordTimed(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard let lineRegex = try? NSRegularExpression(pattern: "^\\[(\\d+),(\\d+)\\](.*)$"),
              let wordRegex = try? NSRegularExpression(pattern: "[<\\(](\\d+),(\\d+)(?:,[-0-9]+)*[>\\)]([^<\\(]*)") else {
            return ""
        }
        var output: [String] = []
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("{") || line.isEmpty { continue }
            let nsLine = line as NSString
            guard let match = lineRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: nsLine.length)),
                  match.numberOfRanges >= 4 else { continue }
            let startMS = Double(nsLine.substring(with: match.range(at: 1))) ?? 0
            let content = nsLine.substring(with: match.range(at: 3))
            var words = ""
            let nsContent = content as NSString
            let matches = wordRegex.matches(in: content, options: [], range: NSRange(location: 0, length: nsContent.length))
            if matches.isEmpty {
                words = content.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                for wordMatch in matches where wordMatch.numberOfRanges >= 4 {
                    words += nsContent.substring(with: wordMatch.range(at: 3))
                }
                words = words.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if words.isEmpty { continue }
            let totalCentis = Int((startMS / 10.0).rounded())
            let minutes = totalCentis / 6000
            let seconds = (totalCentis / 100) % 60
            let centis = totalCentis % 100
            output.append(String(format: "[%02d:%02d.%02d]%@", minutes, seconds, centis, words))
        }
        return output.joined(separator: "\n")
    }

    // MARK: Home shelves

    static func shelves(
        fromHomeFeed feed: [String: Any],
        source: PluginSourceSummary,
        plugin: InstalledPlugin,
        runtime: PluginRuntime
    ) async -> [PluginDiscoverShelf] {
        var shelves: [PluginDiscoverShelf] = []
        let info = source.capabilities["coda.home@1"]
        let blocks = info?.blocks ?? []
        var handledSlots = Set<String>()
        for block in blocks {
            let slot = PluginJSON.string(block["slot"]) ?? ""
            guard !slot.isEmpty, let value = feed[slot] as? [Any], !value.isEmpty else { continue }
            handledSlots.insert(slot)
            let title = PluginJSON.string(block["title"]) ?? slot
            let layout = PluginJSON.string(block["layout"]) ?? ""
            let dicts = value.compactMap { $0 as? [String: Any] }
            let looksLikeSongs = layout == "songs" || dicts.contains { $0["artists"] != nil || $0["durationMs"] != nil }
            if looksLikeSongs {
                let tracks = tracks(fromList: value, plugin: plugin)
                if !tracks.isEmpty {
                    shelves.append(PluginDiscoverShelf(
                        pluginID: plugin.id,
                        title: "\(plugin.name.resolved) · \(title)",
                        subtitle: "来自 \(plugin.name.resolved)",
                        tracks: Array(tracks.prefix(12))
                    ))
                }
            } else if let firstItem = dicts.first {
                if let detail = await playlistTracks(item: firstItem, source: source, plugin: plugin, runtime: runtime) {
                    let playlistTitle = PluginJSON.string(firstItem["title"]) ?? title
                    shelves.append(PluginDiscoverShelf(
                        pluginID: plugin.id,
                        title: "\(plugin.name.resolved) · \(playlistTitle)",
                        subtitle: title,
                        tracks: Array(detail.prefix(12))
                    ))
                }
            }
        }
        for (key, rawValue) in feed where !handledSlots.contains(key) {
            guard let value = rawValue as? [Any], !value.isEmpty else { continue }
            let dicts = value.compactMap { $0 as? [String: Any] }
            let looksLikeSongs = dicts.contains { $0["artists"] != nil || $0["durationMs"] != nil }
            if looksLikeSongs {
                let tracks = tracks(fromList: value, plugin: plugin)
                if !tracks.isEmpty {
                    shelves.append(PluginDiscoverShelf(
                        pluginID: plugin.id,
                        title: "\(plugin.name.resolved) · \(key)",
                        subtitle: "来自 \(plugin.name.resolved)",
                        tracks: Array(tracks.prefix(12))
                    ))
                }
            } else if key == "radios", let firstItem = dicts.first {
                if let detail = await playlistTracks(item: firstItem, source: source, plugin: plugin, runtime: runtime) {
                    let playlistTitle = PluginJSON.string(firstItem["title"]) ?? "电台"
                    shelves.append(PluginDiscoverShelf(
                        pluginID: plugin.id,
                        title: "\(plugin.name.resolved) · \(playlistTitle)",
                        subtitle: "电台",
                        tracks: Array(detail.prefix(12))
                    ))
                }
            }
        }
        return shelves
    }

    private static func playlistTracks(
        item: [String: Any],
        source: PluginSourceSummary,
        plugin: InstalledPlugin,
        runtime: PluginRuntime
    ) async -> [Track]? {
        guard source.has("catalog@1", "getPlaylistDetail"),
              let detailJSON = try? await runtime.callCapability(
                sourceID: source.sourceID,
                capability: "catalog@1",
                method: "getPlaylistDetail",
                args: [item],
                timeout: 25
              ),
              let detail = PluginJSON.parseDictionary(detailJSON),
              let songs = detail["songs"] as? [Any] else { return nil }
        let tracks = tracks(fromList: songs, plugin: plugin)
        return tracks.isEmpty ? nil : tracks
    }
}
