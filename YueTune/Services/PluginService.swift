import Foundation
import JavaScriptCore
import CryptoKit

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

/// Downloads, verifies, extracts and persists plugin store repositories and
/// installed plugin packages.
final class PluginService {
    static let shared = PluginService()

    static let repositoriesDefaultsKey = "yuetune.plugins.repositories"
    static let installedDefaultsKey = "yuetune.plugins.installed"
    static let pluginsFolderName = "plugins"
    static let userAgent = "YueTune/1.3.0"

    private let defaults = UserDefaults.standard
    private let runtimeLock = NSLock()
    private var runtimes: [String: PluginRuntime] = [:]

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
        return await runtime.verify()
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
}

// MARK: - Clean-room JavaScriptCore plugin host

/// Owns one plugin's JavaScriptCore runtime on a private serial queue.
/// Exposes `fetch`, `console`, `module` / `exports`, `setTimeout`,
/// `btoa` / `atob`, a CommonJS-style `require` and compatibility shims for
/// plugin-style (`module.exports.activate(coda)`) and LX-style (`lx.on`) scripts.
final class PluginRuntime {
    static let maxLogs = 200
    static let maxMessageLength = 2000
    static let missingFileSentinel = "\u{0}__YT_MISSING__"

    let plugin: InstalledPlugin
    let directory: URL
    private let queue: DispatchQueue
    private var context: JSContext?
    private var logs: [String] = []
    private var timers: [Int: DispatchWorkItem] = [:]
    private var fetchTasks: [Int: URLSessionDataTask] = [:]
    private var session: URLSession
    private var invalidated = false
    private var exportKeys: [String] = []
    private var registeredSources: [String] = []
    private var hostStorage: [String: String] = [:]
    private var loggedHostPaths: Set<String> = []

    private static let logClock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    init(plugin: InstalledPlugin, directory: URL) {
        self.plugin = plugin
        self.directory = directory
        self.queue = DispatchQueue(
            label: "com.yuetune.plugin.runtime.\(plugin.id)",
            qos: .userInitiated
        )
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 40
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: configuration)
    }

    func logsSnapshot() -> [String] {
        queue.sync { logs }
    }

    func invalidate() {
        queue.async {
            self.invalidated = true
            for (_, task) in self.fetchTasks {
                task.cancel()
            }
            self.fetchTasks.removeAll()
            for (_, work) in self.timers {
                work.cancel()
            }
            self.timers.removeAll()
            self.context = nil
        }
    }

    // MARK: Verification

    func verify() async -> PluginVerifyResult {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.verifyLocked())
            }
        }
    }

    private func verifyLocked() -> PluginVerifyResult {
        if invalidated {
            return failure("插件已被移除")
        }
        logs.removeAll()
        exportKeys = []
        registeredSources = []
        loggedHostPaths.removeAll()
        for (_, task) in fetchTasks { task.cancel() }
        fetchTasks.removeAll()
        for (_, work) in timers { work.cancel() }
        timers.removeAll()
        context = nil

        let displayName = plugin.name.resolved
        appendLog(level: "info", message: "开始验证 \(displayName) v\(plugin.version)")

        guard ZipExtractor.isValidRelativePath(plugin.mainFile) else {
            return failure("入口文件路径不安全：\(plugin.mainFile)")
        }
        let mainURL = directory.appendingPathComponent(plugin.mainFile)
        guard let codeData = try? Data(contentsOf: mainURL),
              let code = String(data: codeData, encoding: .utf8) else {
            return failure("主文件不存在或无法读取：\(plugin.mainFile)")
        }
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return failure("主文件内容为空")
        }
        guard let context = JSContext() else {
            return failure("无法创建 JavaScript 运行环境")
        }
        self.context = context

        var evalError: String?
        context.exceptionHandler = { [weak self] _, exception in
            let message = exception?.toString() ?? "未知脚本错误"
            evalError = message
            self?.appendLog(level: "error", message: "JS 异常：\(message)")
        }

        installNativeBridges(context: context)
        _ = context.evaluateScript(
            PluginRuntime.preludeScript,
            withSourceURL: URL(string: "yuetune://plugin/prelude.js")
        )
        if let evalError {
            return failure("运行环境初始化失败：\(evalError)")
        }
        evalError = nil

        _ = context.evaluateScript(
            code,
            withSourceURL: URL(string: "yuetune://plugin/\(plugin.id)/\(plugin.mainFile)")
        )
        if let evalError {
            return failure("脚本加载失败：\(evalError)")
        }

        var info = readPluginInfo(context: context)
        exportKeys = info.keys

        if info.hasActivate {
            let activation = context.evaluateScript(
                "globalThis.__ytRunActivate ? globalThis.__ytRunActivate() : null"
            )
            if let evalError {
                return failure("激活失败：\(evalError)")
            }
            if let activation, !activation.isNull, !activation.isUndefined,
               let message = activation.toString(), !message.isEmpty, message != "null" {
                let result = PluginVerifyResult(
                    succeeded: false,
                    exportKeys: exportKeys,
                    sources: mergedSources(info.lxSources),
                    logs: logs,
                    errorMessage: "激活失败：\(message)"
                )
                return result
            }
        }

        info = readPluginInfo(context: context)
        exportKeys = info.keys
        let sources = mergedSources(info.lxSources)
        if info.hasLxRequest {
            appendLog(level: "info", message: "已注册 LX 兼容音源处理器")
        }
        let hasSomething = !exportKeys.isEmpty || !sources.isEmpty || info.hasLxRequest || info.hasActivate
        guard hasSomething else {
            return PluginVerifyResult(
                succeeded: false,
                exportKeys: exportKeys,
                sources: sources,
                logs: logs,
                errorMessage: "脚本未导出 activate，也未注册 lx 处理器"
            )
        }
        let sourceText = sources.isEmpty ? "" : " · 音源 \(sources.joined(separator: ", "))"
        appendLog(level: "info", message: "验证通过：导出 \(exportKeys.count) 项\(sourceText)")
        return PluginVerifyResult(
            succeeded: true,
            exportKeys: exportKeys,
            sources: sources,
            logs: logs,
            errorMessage: nil
        )
    }

    private func failure(_ message: String) -> PluginVerifyResult {
        appendLog(level: "error", message: message)
        return PluginVerifyResult(
            succeeded: false,
            exportKeys: exportKeys,
            sources: mergedSources([]),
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

    private func readPluginInfo(context: JSContext) -> PluginInfo {
        let raw = context.evaluateScript("globalThis.__ytPluginInfo ? globalThis.__ytPluginInfo() : '{}'")?.toString() ?? "{}"
        guard let data = raw.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] else {
            return PluginInfo(keys: [], hasActivate: false, hasLxRequest: false, lxSources: [])
        }
        let keys = (object["keys"] as? [Any])?.compactMap { $0 as? String } ?? []
        let hasActivate = (object["hasActivate"] as? Bool) ?? false
        let hasLxRequest = (object["hasLxRequest"] as? Bool) ?? false
        let lxSources = (object["lxSources"] as? [Any])?.compactMap { $0 as? String } ?? []
        return PluginInfo(keys: keys, hasActivate: hasActivate, hasLxRequest: hasLxRequest, lxSources: lxSources)
    }

    private func mergedSources(_ lxSources: [String]) -> [String] {
        var result = registeredSources
        for source in lxSources where !result.contains(source) {
            result.append(source)
        }
        return result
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

        let btoaBlock: @convention(block) (String) -> String = { input in
            let data = input.data(using: .isoLatin1) ?? Data(input.utf8)
            return data.base64EncodedString()
        }
        context.setObject(unsafeBitCast(btoaBlock, to: AnyObject.self), forKeyedSubscript: "__ytPBtoa" as NSString)

        let atobBlock: @convention(block) (String) -> String = { input in
            let cleaned = input
                .replacingOccurrences(of: "\n", with: "")
                .replacingOccurrences(of: "\r", with: "")
            guard let data = Data(base64Encoded: cleaned, options: [.ignoreUnknownCharacters]) else {
                return ""
            }
            return String(data: data, encoding: .isoLatin1) ?? ""
        }
        context.setObject(unsafeBitCast(atobBlock, to: AnyObject.self), forKeyedSubscript: "__ytPAtob" as NSString)

        let md5Block: @convention(block) (String) -> String = { input in
            let digest = Insecure.MD5.hash(data: Data(input.utf8))
            return digest.map { String(format: "%02x", $0) }.joined()
        }
        context.setObject(unsafeBitCast(md5Block, to: AnyObject.self), forKeyedSubscript: "__ytPMd5" as NSString)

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

        let fetchStartBlock: @convention(block) (Double, String, String) -> Void = { [weak self] rawID, url, optionsJSON in
            self?.startFetch(id: Int(rawID), url: url, optionsJSON: optionsJSON)
        }
        context.setObject(unsafeBitCast(fetchStartBlock, to: AnyObject.self), forKeyedSubscript: "__ytPFetchStart" as NSString)

        let fetchCancelBlock: @convention(block) (Double) -> Void = { [weak self] rawID in
            let id = Int(rawID)
            self?.fetchTasks[id]?.cancel()
            self?.fetchTasks.removeValue(forKey: id)
        }
        context.setObject(unsafeBitCast(fetchCancelBlock, to: AnyObject.self), forKeyedSubscript: "__ytPFetchCancel" as NSString)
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

    // MARK: coda host compatibility shim

    private func handleHostCall(path: String, argsJSON: String) -> String {
        var args: [Any] = []
        if let data = argsJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data, options: []) as? [Any] {
            args = parsed
        }
        switch path {
        case "sources.register":
            var sourceID = ""
            if let first = args.first as? String {
                sourceID = first
            } else if let first = args.first as? [String: Any], let rawID = first["id"] as? String {
                sourceID = rawID
            }
            let trimmed = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if !registeredSources.contains(trimmed) {
                    registeredSources.append(trimmed)
                }
                appendLog(level: "info", message: "已注册音源：\(trimmed)")
            } else {
                appendLog(level: "warn", message: "sources.register 参数缺少 id")
            }
            return "null"
        case "i18n.language":
            return "\"zh-Hans\""
        case "log", "log.info", "log.warn", "log.error", "log.debug":
            let level: String
            if path.hasSuffix("warn") {
                level = "warn"
            } else if path.hasSuffix("error") {
                level = "error"
            } else if path.hasSuffix("debug") {
                level = "debug"
            } else {
                level = "info"
            }
            let text = args.map { PluginRuntime.hostString($0) }.joined(separator: " ")
            if !text.isEmpty {
                appendLog(level: level, message: text)
            }
            return "null"
        case "storage.get":
            if let key = args.first as? String, let value = hostStorage[key] {
                return value
            }
            return "null"
        case "storage.set":
            if args.count >= 2, let key = args[0] as? String {
                hostStorage[key] = PluginRuntime.jsonEncodedValue(args[1])
                return "true"
            }
            return "false"
        case "storage.remove", "storage.delete":
            if let key = args.first as? String {
                hostStorage.removeValue(forKey: key)
            }
            return "true"
        case "storage.keys":
            return PluginRuntime.jsonEncodedValue(Array(hostStorage.keys))
        case "secrets.get", "secrets.set", "secrets.remove", "secrets.delete":
            appendLog(level: "warn", message: "coda.\(path) 私有凭据存储尚未接入")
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

    private static func jsonEncodedValue(_ value: Any) -> String {
        if let text = value as? String {
            if let data = try? JSONSerialization.data(withJSONObject: [text], options: []),
               let encoded = String(data: data, encoding: .utf8),
               encoded.count >= 2 {
                return String(encoded.dropFirst().dropLast())
            }
            return "\"\""
        }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: []),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        if let number = value as? NSNumber { return number.stringValue }
        return "null"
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

    // MARK: fetch() bridge

    private func startFetch(id: Int, url: String, optionsJSON: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target = URL(string: trimmed),
              let scheme = target.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            completeFetch(
                id: id,
                error: "无效的请求地址：\(trimmed)",
                status: 0,
                statusText: "",
                headersJSON: "{}",
                body: "",
                finalURL: trimmed
            )
            return
        }
        var options: [String: Any] = [:]
        if let data = optionsJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
           let dict = parsed as? [String: Any] {
            options = dict
        }
        var request = URLRequest(url: target)
        request.httpMethod = (options["method"] as? String)?.uppercased() ?? "GET"
        if let number = options["timeout"] as? NSNumber, number.doubleValue > 0 {
            request.timeoutInterval = max(1, min(number.doubleValue / 1000.0, 60))
        } else {
            request.timeoutInterval = 20
        }
        if let headers = options["headers"] as? [String: Any] {
            for (key, value) in headers {
                request.setValue("\(value)", forHTTPHeaderField: key)
            }
        }
        if let body = options["body"] as? String {
            request.httpBody = body.data(using: .utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
            }
        }
        let task = session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            self.queue.async {
                self.fetchTasks.removeValue(forKey: id)
                if let error {
                    self.completeFetch(
                        id: id,
                        error: error.localizedDescription,
                        status: 0,
                        statusText: "",
                        headersJSON: "{}",
                        body: "",
                        finalURL: trimmed
                    )
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    self.completeFetch(
                        id: id,
                        error: "无效的响应",
                        status: 0,
                        statusText: "",
                        headersJSON: "{}",
                        body: "",
                        finalURL: trimmed
                    )
                    return
                }
                var headers: [String: String] = [:]
                for (key, value) in http.allHeaderFields {
                    headers[String(describing: key).lowercased()] = String(describing: value)
                }
                let headersJSON: String
                if let headerData = try? JSONSerialization.data(withJSONObject: headers, options: []),
                   let text = String(data: headerData, encoding: .utf8) {
                    headersJSON = text
                } else {
                    headersJSON = "{}"
                }
                let body: String
                if let data {
                    body = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
                } else {
                    body = ""
                }
                self.appendLog(level: "debug", message: "fetch \(request.httpMethod ?? "GET") \(http.statusCode) \(trimmed)")
                self.completeFetch(
                    id: id,
                    error: nil,
                    status: http.statusCode,
                    statusText: HTTPURLResponse.localizedString(forStatusCode: http.statusCode),
                    headersJSON: headersJSON,
                    body: body,
                    finalURL: http.url?.absoluteString ?? trimmed
                )
            }
        }
        fetchTasks[id] = task
        task.resume()
    }

    private func completeFetch(
        id: Int,
        error: String?,
        status: Int,
        statusText: String,
        headersJSON: String,
        body: String,
        finalURL: String
    ) {
        guard let context = context else { return }
        let errorArg: Any
        if let error {
            errorArg = error
        } else {
            errorArg = NSNull()
        }
        _ = context.globalObject.invokeMethod(
            "__ytPFetchComplete",
            withArguments: [id, errorArg, status, statusText, headersJSON, body, finalURL]
        )
    }

    // MARK: JS prelude

    private static let preludeScript = #"""
    (function () {
      'use strict';

      var lxHandlers = {};
      var lxSources = [];
      var timerSeq = 0;
      var timerCallbacks = {};
      var fetchSeq = 0;
      var pendingFetch = {};
      var moduleCache = {};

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

      globalThis.btoa = function (input) {
        try { return __ytPBtoa(String(input)); } catch (_) { return ''; }
      };
      globalThis.atob = function (input) {
        try { return __ytPAtob(String(input)); } catch (_) { return ''; }
      };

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
          var text = __ytPReadFile(String(rel));
          return text;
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

      var lx = {
        EVENT_NAMES: {
          request: 'request',
          inited: 'inited',
          updateAlert: 'updateAlert'
        },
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
              if (payload && payload.sources && typeof payload.sources === 'object') {
                keys = Object.keys(payload.sources);
              }
              for (var i = 0; i < keys.length; i++) {
                if (lxSources.indexOf(keys[i]) === -1) lxSources.push(keys[i]);
              }
              if (payload.status === false) {
                nativeLog('error', '脚本 inited status: false' + (payload.message ? '：' + payload.message : ''));
              } else {
                nativeLog('info', 'inited：' + (keys.length ? keys.join(', ') : '未声明音源'));
              }
            } catch (_) {}
          } else if (name === 'updateAlert') {
            nativeLog('warn', '脚本提示：' + safeStringify(data));
          } else {
            nativeLog('debug', 'lx.send(' + name + ')');
          }
        },
        request: function () {
          nativeLog('warn', 'lx.request 尚未接入网络，请使用 fetch 或插件宿主接口');
        },
        utils: {
          crypto: {
            md5: function (input) {
              try { return __ytPMd5(String(input)); } catch (_) { return ''; }
            }
          },
          btoa: globalThis.btoa,
          atob: globalThis.atob
        }
      };
      globalThis.lx = lx;

      function hostCall(path, args) {
        try {
          if (typeof __ytPHost !== 'function') return undefined;
          var raw = __ytPHost(String(path), safeStringify(args));
          if (raw === undefined || raw === null || raw === '') return undefined;
          try {
            var parsed = JSON.parse(String(raw));
            return parsed === null ? undefined : parsed;
          } catch (_) {
            return raw;
          }
        } catch (_) {
          return undefined;
        }
      }

      function makeHostProxy(path) {
        var callable = function () {
          var args = Array.prototype.slice.call(arguments);
          return hostCall(path, args);
        };
        try {
          return new Proxy(callable, {
            get: function (target, prop) {
              if (typeof prop === 'symbol') return undefined;
              if (prop === 'then') return undefined;
              if (prop === 'toString' || prop === 'valueOf') {
                return function () { return '[coda ' + path + ']'; };
              }
              return makeHostProxy(path ? path + '.' + String(prop) : String(prop));
            },
            apply: function (target, thisArg, args) {
              return hostCall(path, args);
            }
          });
        } catch (_) {
          return callable;
        }
      }

      var hostProxy = makeHostProxy('coda');
      globalThis.coda = hostProxy;
      globalThis.__ytHost = hostProxy;

      globalThis.__ytRunActivate = function () {
        try {
          var mod = globalThis.module ? globalThis.module.exports : null;
          if (!mod || typeof mod.activate !== 'function') return null;
          var result = mod.activate(globalThis.__ytHost);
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
          if (mod && (typeof mod === 'object' || typeof mod === 'function')) {
            keys = Object.keys(mod).map(String);
          }
        } catch (_) {}
        return safeStringify({
          keys: keys,
          hasActivate: !!(mod && typeof mod.activate === 'function'),
          hasLxRequest: (lxHandlers.request || []).length > 0,
          lxSources: lxSources.slice()
        });
      };

      // fetch() with a native URLSession bridge and a Response-like result.
      function PQHeaders(map) {
        this._map = map || {};
      }
      PQHeaders.prototype.get = function (name) {
        var key = String(name).toLowerCase();
        return Object.prototype.hasOwnProperty.call(this._map, key) ? this._map[key] : null;
      };
      PQHeaders.prototype.has = function (name) {
        return this.get(name) !== null;
      };

      function PQResponse(info) {
        this.ok = info.status >= 200 && info.status < 300;
        this.status = info.status;
        this.statusText = info.statusText || '';
        this.url = info.url || '';
        this.headers = new PQHeaders(info.headers || {});
        this._body = info.body || '';
        this.text = function () { return Promise.resolve(this._body); };
        this.json = function () {
          try { return Promise.resolve(JSON.parse(this._body)); }
          catch (e) { return Promise.reject(e); }
        };
        this.arrayBuffer = function () {
          var binary = '';
          try { binary = globalThis.atob(this._body); } catch (_) { binary = ''; }
          var bytes = new Uint8Array(binary.length);
          for (var i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i) & 0xff;
          return Promise.resolve(bytes.buffer);
        };
      }

      globalThis.fetch = function (input, init) {
        init = init || {};
        var url = typeof input === 'string' ? input : (input && input.url ? input.url : String(input));
        var method = String(init.method || 'GET').toUpperCase();
        var headers = init.headers || {};
        var normalizedHeaders = {};
        if (headers && typeof headers === 'object') {
          for (var key in headers) {
            if (Object.prototype.hasOwnProperty.call(headers, key)) {
              normalizedHeaders[String(key)] = String(headers[key]);
            }
          }
        }
        var body = null;
        if (init.body !== undefined && init.body !== null) {
          body = typeof init.body === 'string' ? init.body : safeStringify(init.body);
        }
        var options = { method: method, headers: normalizedHeaders, body: body };
        if (typeof init.timeout === 'number') options.timeout = init.timeout;
        var id = ++fetchSeq;
        return new Promise(function (resolve, reject) {
          pendingFetch[id] = { resolve: resolve, reject: reject };
          try {
            __ytPFetchStart(id, String(url), safeStringify(options));
          } catch (e) {
            delete pendingFetch[id];
            reject(e);
          }
        });
      };

      globalThis.__ytPFetchComplete = function (id, errMsg, status, statusText, headersJSON, body, finalURL) {
        var pending = pendingFetch[id];
        if (!pending) return;
        delete pendingFetch[id];
        if (errMsg !== null && errMsg !== undefined && errMsg !== '') {
          pending.reject(new Error(String(errMsg)));
          return;
        }
        var map = {};
        try { map = JSON.parse(headersJSON || '{}'); } catch (_) { map = {}; }
        pending.resolve(new PQResponse({
          status: Number(status) || 0,
          statusText: statusText || '',
          headers: map,
          body: body === undefined || body === null ? '' : String(body),
          url: finalURL || ''
        }));
      };
    })();
    """#
}
