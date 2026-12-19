import Foundation
import JavaScriptCore
import CryptoKit
import Compression

/// Errors surfaced by the JavaScript custom source engine.
enum JSSourceError: LocalizedError {
    case emptyScript
    case loadFailed(String)
    case initFailed(String)
    case noRequestHandler
    case unsupportedSource(String)
    case requestTimeout
    case scriptError(String)
    case emptyResult
    case invalidURL(String)

    var errorDescription: String? {
        switch self {
        case .emptyScript:
            return "脚本内容为空"
        case .loadFailed(let reason):
            return "脚本加载失败：\(reason)"
        case .initFailed(let reason):
            return "初始化失败：\(reason)"
        case .noRequestHandler:
            return "脚本未注册 request 处理器"
        case .unsupportedSource(let source):
            return "脚本不支持音源：\(source)"
        case .requestTimeout:
            return "脚本解析超时（15 秒）"
        case .scriptError(let reason):
            return "脚本执行出错：\(reason)"
        case .emptyResult:
            return "脚本没有返回播放地址"
        case .invalidURL(let raw):
            return "脚本返回的地址无效：\(raw)"
        }
    }
}

/// Result of a successful script initialization (`send(EVENT_NAMES.inited, ...)`).
struct JSSourceInitResult: Equatable {
    let sources: [String]
    let message: String?
}

private enum JSRuntimeInitState {
    case pending
    case ready(JSSourceInitResult)
    case failed(String)
}

private enum JSSourceInitOutcome {
    case success(JSSourceInitResult)
    case failure(String)
}

/// Owns all JavaScriptCore runtimes for imported custom source scripts.
///
/// Every script runs inside its own `JSContext` on a dedicated serial queue, so
/// slow script evaluation never blocks the UI. The runtime exposes the public
/// LX-style `globalThis.lx` API (`on`, `send`, `request`, `utils`, timers,
/// `console` and metadata from the script header comments).
final class JSSourceEngine {
    static let shared = JSSourceEngine()

    /// Guard applied to script initialization and `musicUrl` resolution.
    static let requestTimeout: TimeInterval = 15

    private let queue = DispatchQueue(label: "com.yuetune.js-source.engine", qos: .userInitiated)
    private var runtimes: [UUID: JSSourceRuntime] = [:]
    private var activeScript: JSSourceScript?

    private init() {}

    // MARK: - Active script

    /// Keeps the engine's active script in sync with `LibraryStore`.
    func setActiveScript(_ script: JSSourceScript?) {
        queue.async { [weak self] in
            guard let self else { return }
            self.activeScript = script
            guard let script else { return }
            if let existing = self.runtimes[script.id], existing.script.code != script.code {
                existing.invalidate()
                self.runtimes[script.id] = nil
            }
        }
    }

    func activeScriptSnapshot() -> JSSourceScript? {
        queue.sync { activeScript }
    }

    var hasActiveScript: Bool {
        activeScriptSnapshot() != nil
    }

    // MARK: - Initialization & verification

    /// Re-runs a script from scratch and returns its live initialization status.
    func verify(_ script: JSSourceScript) async -> JSSourceStatus {
        let runtime: JSSourceRuntime = await withCheckedContinuation { continuation in
            queue.async {
                self.runtimes[script.id]?.invalidate()
                self.runtimes[script.id] = nil
                let created = JSSourceRuntime(script: script)
                self.runtimes[script.id] = created
                continuation.resume(returning: created)
            }
        }
        let outcome = await runtime.initialize(script: script)
        switch outcome {
        case .success(let result):
            return .ready(result.sources)
        case .failure(let message):
            return .failed(message)
        }
    }

    /// Returns the bounded runtime log buffer for a script.
    func logs(for scriptID: UUID) -> [String] {
        guard let runtime = runtimesSnapshot(scriptID) else { return [] }
        return runtime.logsSnapshot()
    }

    private func runtimesSnapshot(_ id: UUID) -> JSSourceRuntime? {
        queue.sync { runtimes[id] }
    }

    func invalidate(scriptID: UUID) {
        queue.async {
            self.runtimes[scriptID]?.invalidate()
            self.runtimes[scriptID] = nil
            if self.activeScript?.id == scriptID {
                self.activeScript = nil
            }
        }
    }

    // MARK: - Stream URL resolution

    /// Resolves a playable URL with the active JS script, or throws when no
    /// script is active, the script fails, or it returns an invalid URL.
    func resolveStreamURL(
        source: String,
        action: String,
        musicInfo: [String: Any],
        quality: String
    ) async throws -> URL {
        guard let script = activeScriptSnapshot() else {
            throw JSSourceError.initFailed("没有启用的 JS 音源")
        }
        return try await resolveStreamURL(
            script: script,
            source: source,
            action: action,
            musicInfo: musicInfo,
            quality: quality
        )
    }

    /// Resolves a playable URL using a specific script.
    func resolveStreamURL(
        script: JSSourceScript,
        source: String,
        action: String,
        musicInfo: [String: Any],
        quality: String
    ) async throws -> URL {
        guard !script.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw JSSourceError.emptyScript
        }
        let runtime = await runtimeFor(script)
        let raw = try await runtime.resolve(
            source: source,
            action: action,
            musicInfo: musicInfo,
            quality: quality
        )
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            return url
        }
        throw JSSourceError.invalidURL(trimmed)
    }

    /// Convenience hook used by the player: tries the active JS script with a
    /// platform/id from the track, falling back to a title + artist query.
    /// Returns nil when no JS script is active.
    func resolveStreamURL(for track: Track, preferredQuality: String = "320k") async -> Result<URL, Error>? {
        guard let script = activeScriptSnapshot(), script.isEnabled else { return nil }
        let platforms = script.platformTags
        let platform: String
        if let explicit = track.sourcePlatform?.lowercased(), platforms.contains(explicit) {
            platform = explicit
        } else if let first = platforms.first {
            platform = first
        } else {
            platform = track.sourcePlatform ?? "wy"
        }
        let info = JSSourceEngine.musicInfo(for: track, platform: platform)
        do {
            let url = try await resolveStreamURL(
                script: script,
                source: platform,
                action: "musicUrl",
                musicInfo: info,
                quality: preferredQuality
            )
            return .success(url)
        } catch {
            return .failure(error)
        }
    }

    /// Builds the `musicInfo` payload passed to `musicUrl` handlers. It carries
    /// both LX platform fields (`songmid`, `hash`, `name`, `singer`) and a
    /// title + artist fallback query so scripts without a platform id can still
    /// resolve by search.
    static func musicInfo(for track: Track, platform: String?) -> [String: Any] {
        let keyword = "\(track.title) \(track.artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        let rawID = track.sourceID ?? track.id
        var info: [String: Any] = [
            "name": track.title,
            "title": track.title,
            "songName": track.title,
            "songname": track.title,
            "singer": track.artist,
            "artist": track.artist,
            "artistName": track.artist,
            "albumName": track.album,
            "album": track.album,
            "albumname": track.album,
            "keyword": keyword,
            "query": keyword,
            "songmid": rawID,
            "songMid": rawID,
            "id": rawID,
            "mid": rawID,
            "hash": rawID,
            "strMediaMid": rawID,
            "copyrightId": rawID
        ]
        if let platform {
            info["source"] = platform
        }
        return info
    }

    private func runtimeFor(_ script: JSSourceScript) async -> JSSourceRuntime {
        await withCheckedContinuation { continuation in
            queue.async {
                let runtime = self.runtimeLocked(for: script)
                continuation.resume(returning: runtime)
            }
        }
    }

    private func runtimeLocked(for script: JSSourceScript) -> JSSourceRuntime {
        if let existing = runtimes[script.id], existing.script.code == script.code {
            return existing
        }
        runtimes[script.id]?.invalidate()
        let created = JSSourceRuntime(script: script)
        runtimes[script.id] = created
        return created
    }

    // MARK: - Remote script download

    /// Downloads a raw `.js` script body from a URL for the Settings importer.
    static func downloadScript(from urlString: String) async throws -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw JSSourceError.invalidURL(trimmed)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("YueTune/1.5.0", forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            let result = try await URLSession.shared.data(for: request)
            data = result.0
            response = result.1
        } catch {
            throw JSSourceError.loadFailed("网络错误：\(error.localizedDescription)")
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw JSSourceError.loadFailed("HTTP \(http.statusCode)")
        }
        guard let text = String(data: data, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw JSSourceError.loadFailed("下载内容为空或不是 UTF-8 文本")
        }
        return text
    }

    // MARK: - Header metadata helper

    /// Mirrors `JSScriptMetadata.parse(from:)` for callers that only have a code string.
    static func parseMetadata(from code: String) -> JSScriptMetadata {
        JSScriptMetadata.parse(from: code)
    }
}

// MARK: - Runtime

private final class JSResolveGate {
    let continuation: CheckedContinuation<String, Error>
    var finished = false
    var timeoutWorkItem: DispatchWorkItem?

    init(continuation: CheckedContinuation<String, Error>) {
        self.continuation = continuation
    }
}

private final class JSSourceRuntime {
    struct SourceConfig {
        var name: String
        var actions: [String]
        var qualities: [String]
    }

    let script: JSSourceScript
    private let queue: DispatchQueue
    private var context: JSContext?
    private var logs: [String] = []
    private let maxLogs = 200
    private var initState: JSRuntimeInitState = .pending
    private var initWaiters: [CheckedContinuation<JSSourceInitOutcome, Never>] = []
    private var initTimeoutWorkItem: DispatchWorkItem?
    private var started = false
    private var invalidated = false
    private var evaluated = false
    private var hasRequestHandler = false
    private var sourceConfigs: [String: SourceConfig] = [:]
    private var sourceOrder: [String] = []
    private var timers: [Int: DispatchWorkItem] = [:]
    private var httpTasks: [Int: URLSessionDataTask] = [:]
    private var pendingRequests = 0
    private let session: URLSession

    private static let logClock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    init(script: JSSourceScript) {
        self.script = script
        self.queue = DispatchQueue(
            label: "com.yuetune.js-source.runtime.\(script.id.uuidString)",
            qos: .userInitiated
        )
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: configuration)
    }

    func logsSnapshot() -> [String] {
        queue.sync { logs }
    }

    func invalidate() {
        queue.async {
            self.invalidated = true
            self.initTimeoutWorkItem?.cancel()
            self.initTimeoutWorkItem = nil
            for (_, task) in self.httpTasks {
                task.cancel()
            }
            self.httpTasks.removeAll()
            for (_, work) in self.timers {
                work.cancel()
            }
            self.timers.removeAll()
            self.context = nil
            if case .pending = self.initState {
                self.finishInit(.failure("脚本已被移除"))
            }
        }
    }

    // MARK: Initialization

    func initialize(script: JSSourceScript) async -> JSSourceInitOutcome {
        await withCheckedContinuation { continuation in
            queue.async {
                if self.invalidated {
                    continuation.resume(returning: .failure("脚本已被移除"))
                    return
                }
                switch self.initState {
                case .ready(let result):
                    continuation.resume(returning: .success(result))
                case .failed(let message):
                    continuation.resume(returning: .failure(message))
                case .pending:
                    self.initWaiters.append(continuation)
                    if !self.started {
                        self.started = true
                        self.start(script: script)
                    }
                }
            }
        }
    }

    private func start(script: JSSourceScript) {
        guard !invalidated else {
            finishInit(.failure("脚本已被移除"))
            return
        }
        let trimmedCode = script.code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCode.isEmpty else {
            finishInit(.failure("脚本内容为空"))
            return
        }
        guard let context = JSContext() else {
            finishInit(.failure("无法创建 JavaScript 运行环境"))
            return
        }
        self.context = context

        let timeout = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if case .pending = self.initState {
                self.appendLog(level: "error", message: "初始化超时")
                self.finishInit(.failure("初始化超时（\(Int(JSSourceEngine.requestTimeout)) 秒）"))
            }
        }
        initTimeoutWorkItem = timeout
        queue.asyncAfter(deadline: .now() + JSSourceEngine.requestTimeout, execute: timeout)

        var evalError: String?
        context.exceptionHandler = { [weak self] _, exception in
            let message = exception?.toString() ?? "未知脚本错误"
            evalError = message
            self?.appendLog(level: "error", message: "JS 异常：\(message)")
        }

        installNativeBridges(context: context)
        _ = context.evaluateScript(
            JSSourceRuntime.preludeScript,
            withSourceURL: URL(string: "yuetune://js-source/prelude.js")
        )
        if let evalError {
            finishInit(.failure("运行环境初始化失败：\(evalError)"))
            return
        }
        evalError = nil
        _ = context.globalObject.invokeMethod(
            "__ytSetScriptInfo",
            withArguments: [JSSourceRuntime.scriptInfoJSON(script: script)]
        )

        _ = context.evaluateScript(
            script.code,
            withSourceURL: URL(string: "yuetune://js-source/\(script.id.uuidString).js")
        )
        if let evalError {
            finishInit(.failure("脚本加载失败：\(evalError)"))
            return
        }
        evaluated = true
        maybeFinishPendingInit()
    }

    private func maybeFinishPendingInit() {
        guard case .pending = initState else { return }
        if hasRequestHandler {
            let fallback = sourceOrder.isEmpty
                ? (sourceConfigs.isEmpty ? script.supportedSources : sourceOrder)
                : sourceOrder
            finishInit(.success(JSSourceInitResult(sources: fallback, message: nil)))
            return
        }
        if timers.isEmpty && pendingRequests == 0 {
            finishInit(.failure("脚本未调用 send(inited) 注册音源，也未注册 request 处理器"))
        }
    }

    private func finishInit(_ outcome: JSSourceInitOutcome) {
        switch outcome {
        case .success(let result):
            if case .failed = initState { return }
            initState = .ready(result)
            initTimeoutWorkItem?.cancel()
            initTimeoutWorkItem = nil
            let waiters = initWaiters
            initWaiters.removeAll()
            for waiter in waiters {
                waiter.resume(returning: .success(result))
            }
        case .failure(let message):
            if case .failed = initState { return }
            initState = .failed(message)
            initTimeoutWorkItem?.cancel()
            initTimeoutWorkItem = nil
            let waiters = initWaiters
            initWaiters.removeAll()
            for waiter in waiters {
                waiter.resume(returning: .failure(message))
            }
        }
    }

    // MARK: Native bridges

    private func installNativeBridges(context: JSContext) {
        let logBlock: @convention(block) (String, String) -> Void = { [weak self] level, message in
            self?.appendLog(level: level, message: message)
        }
        context.setObject(unsafeBitCast(logBlock, to: AnyObject.self), forKeyedSubscript: "__ytLog" as NSString)

        let sendBlock: @convention(block) (String, String) -> Void = { [weak self] eventName, dataJSON in
            self?.handleSend(eventName: eventName, dataJSON: dataJSON)
        }
        context.setObject(unsafeBitCast(sendBlock, to: AnyObject.self), forKeyedSubscript: "__ytSend" as NSString)

        let onBlock: @convention(block) (String) -> Void = { [weak self] eventName in
            guard let self else { return }
            if eventName == "request" {
                self.hasRequestHandler = true
                if self.evaluated {
                    self.maybeFinishPendingInit()
                }
            }
        }
        context.setObject(unsafeBitCast(onBlock, to: AnyObject.self), forKeyedSubscript: "__ytOnHandler" as NSString)

        let md5Block: @convention(block) (String) -> String = { input in
            JSSourceRuntime.md5Hex(input)
        }
        context.setObject(unsafeBitCast(md5Block, to: AnyObject.self), forKeyedSubscript: "__ytMd5" as NSString)

        let btoaBlock: @convention(block) (String) -> String = { input in
            JSSourceRuntime.base64Encode(binaryString: input)
        }
        context.setObject(unsafeBitCast(btoaBlock, to: AnyObject.self), forKeyedSubscript: "__ytBtoa" as NSString)

        let atobBlock: @convention(block) (String) -> String = { input in
            JSSourceRuntime.base64DecodeToBinaryString(input)
        }
        context.setObject(unsafeBitCast(atobBlock, to: AnyObject.self), forKeyedSubscript: "__ytAtob" as NSString)

        let timerSetBlock: @convention(block) (Double, Double) -> Void = { [weak self] rawID, delayMs in
            self?.scheduleTimer(id: Int(rawID), delayMs: delayMs)
        }
        context.setObject(unsafeBitCast(timerSetBlock, to: AnyObject.self), forKeyedSubscript: "__ytSetTimer" as NSString)

        let timerClearBlock: @convention(block) (Double) -> Void = { [weak self] rawID in
            let id = Int(rawID)
            self?.timers[id]?.cancel()
            self?.timers.removeValue(forKey: id)
        }
        context.setObject(unsafeBitCast(timerClearBlock, to: AnyObject.self), forKeyedSubscript: "__ytClearTimer" as NSString)

        let httpBlock: @convention(block) (Double, String, String) -> Void = { [weak self] rawID, url, optionsJSON in
            self?.startHTTPRequest(id: Int(rawID), url: url, optionsJSON: optionsJSON)
        }
        context.setObject(unsafeBitCast(httpBlock, to: AnyObject.self), forKeyedSubscript: "__ytHttpRequest" as NSString)

        let httpCancelBlock: @convention(block) (Double) -> Void = { [weak self] rawID in
            let id = Int(rawID)
            self?.httpTasks[id]?.cancel()
            self?.httpTasks.removeValue(forKey: id)
        }
        context.setObject(unsafeBitCast(httpCancelBlock, to: AnyObject.self), forKeyedSubscript: "__ytHttpCancel" as NSString)

        let inflateBlock: @convention(block) (String) -> String = { base64 in
            guard let data = Data(base64Encoded: base64),
                  let output = JSSourceRuntime.zlibInflateData(data) else { return "" }
            return output.base64EncodedString()
        }
        context.setObject(unsafeBitCast(inflateBlock, to: AnyObject.self), forKeyedSubscript: "__ytZlibInflate" as NSString)

        let deflateBlock: @convention(block) (String) -> String = { base64 in
            guard let data = Data(base64Encoded: base64),
                  let output = JSSourceRuntime.zlibDeflateData(data) else { return "" }
            return output.base64EncodedString()
        }
        context.setObject(unsafeBitCast(deflateBlock, to: AnyObject.self), forKeyedSubscript: "__ytZlibDeflate" as NSString)
    }

    // MARK: LX events

    private func handleSend(eventName: String, dataJSON: String) {
        if eventName == "updateAlert" {
            appendLog(level: "warn", message: "脚本提示：\(dataJSON)")
            return
        }
        guard eventName == "inited" else {
            appendLog(level: "debug", message: "send(\(eventName))")
            return
        }
        guard let data = dataJSON.data(using: .utf8),
              let dict = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] else {
            appendLog(level: "warn", message: "inited 事件数据无法解析")
            return
        }
        let status = (dict["status"] as? Bool) ?? true
        if !status {
            let message = (dict["message"] as? String).flatMap { $0.nilIfBlank } ?? "脚本返回 status: false"
            finishInit(.failure(message))
            return
        }
        var configs: [String: SourceConfig] = [:]
        var foundKeys: [String] = []
        if let sources = dict["sources"] as? [String: Any] {
            for key in sources.keys {
                guard let raw = sources[key] as? [String: Any] else { continue }
                let name = (raw["name"] as? String) ?? key
                let actions = (raw["actions"] as? [Any])?.compactMap { $0 as? String } ?? ["musicUrl"]
                let qualitiesRaw = (raw["qualitys"] as? [Any]) ?? (raw["qualities"] as? [Any]) ?? []
                let qualities = qualitiesRaw.compactMap { $0 as? String }
                configs[key] = SourceConfig(name: name, actions: actions, qualities: qualities)
                foundKeys.append(key)
            }
        }
        let known = JSSourceScript.knownPlatforms.filter { foundKeys.contains($0) }
        let extras = foundKeys.filter { !known.contains($0) }.sorted()
        sourceOrder = known + extras
        sourceConfigs = configs
        appendLog(
            level: "info",
            message: "inited：\(sourceOrder.isEmpty ? "未声明音源" : sourceOrder.joined(separator: ", "))"
        )
        finishInit(.success(JSSourceInitResult(sources: sourceOrder, message: nil)))
    }

    private func appendLog(level: String, message: String) {
        let trimmed = message.count > 2000 ? String(message.prefix(2000)) + "…" : message
        let stamp = JSSourceRuntime.logClock.string(from: Date())
        logs.append("[\(stamp)] [\(level)] \(trimmed)")
        if logs.count > maxLogs {
            logs.removeFirst(logs.count - maxLogs)
        }
    }

    // MARK: Timers

    private func scheduleTimer(id: Int, delayMs: Double) {
        timers[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.timers.removeValue(forKey: id)
            _ = self.context?.globalObject.invokeMethod("__ytFireTimer", withArguments: [id])
        }
        timers[id] = work
        let delay = max(0, delayMs) / 1000.0
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: HTTP bridge

    private func startHTTPRequest(id: Int, url: String, optionsJSON: String) {
        pendingRequests += 1
        guard let target = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = target.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            pendingRequests = max(0, pendingRequests - 1)
            completeHTTPRequest(id: id, error: "无效的请求地址：\(url)", response: nil, body: nil)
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
            request.timeoutInterval = max(1, min(number.doubleValue / 1000.0, 30))
        } else {
            request.timeoutInterval = 15
        }
        var hasContentType = false
        if let headers = options["headers"] as? [String: Any] {
            for (key, value) in headers {
                if key.lowercased() == "content-type" {
                    hasContentType = true
                }
                request.setValue("\(value)", forHTTPHeaderField: key)
            }
        }
        if let body = options["body"] as? String {
            request.httpBody = body.data(using: .utf8)
        } else if let body = options["body"], !(body is NSNull) {
            if let data = try? JSONSerialization.data(withJSONObject: body, options: []) {
                request.httpBody = data
                if !hasContentType {
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                }
            }
        }
        if let form = options["form"] as? [String: Any] {
            let encoded = form.map { entry -> String in
                let key = JSSourceRuntime.formEncode(entry.key)
                let value = JSSourceRuntime.formEncode("\(entry.value)")
                return "\(key)=\(value)"
            }.joined(separator: "&")
            request.httpBody = encoded.data(using: .utf8)
            if !hasContentType {
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            }
        }
        let task = session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            self.queue.async {
                self.pendingRequests = max(0, self.pendingRequests - 1)
                self.httpTasks.removeValue(forKey: id)
                if let error {
                    self.completeHTTPRequest(id: id, error: error.localizedDescription, response: nil, body: nil)
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    self.completeHTTPRequest(id: id, error: "无效的响应", response: nil, body: nil)
                    return
                }
                var headers: [String: String] = [:]
                for (key, value) in http.allHeaderFields {
                    headers[String(describing: key)] = String(describing: value)
                }
                let body = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let responseObject: [String: Any] = [
                    "statusCode": http.statusCode,
                    "statusMessage": HTTPURLResponse.localizedString(forStatusCode: http.statusCode),
                    "headers": headers,
                    "body": body
                ]
                self.completeHTTPRequest(id: id, error: nil, response: responseObject, body: body)
            }
        }
        httpTasks[id] = task
        task.resume()
    }

    private func completeHTTPRequest(id: Int, error: String?, response: [String: Any]?, body: String?) {
        guard let context = context else { return }
        var responseJSON: String?
        if let response,
           let data = try? JSONSerialization.data(withJSONObject: response, options: []),
           let text = String(data: data, encoding: .utf8) {
            responseJSON = text
        }
        var errorArg: Any = NSNull()
        if let error { errorArg = error }
        var responseArg: Any = NSNull()
        if let responseJSON { responseArg = responseJSON }
        var bodyArg: Any = NSNull()
        if let body { bodyArg = body }
        _ = context.globalObject.invokeMethod(
            "__ytCompleteHttp",
            withArguments: [id, errorArg, responseArg, bodyArg]
        )
    }

    // MARK: Request resolution

    private func preferredQualityLocked(for source: String, requested: String) -> String {
        guard let config = sourceConfigs[source], !config.qualities.isEmpty else {
            return requested
        }
        if config.qualities.contains(requested) {
            return requested
        }
        let preference = ["320k", "128k", "flac", "192k", "256k", "hires", "64k"]
        for quality in preference where config.qualities.contains(quality) {
            return quality
        }
        return config.qualities[0]
    }

    func resolve(
        source: String,
        action: String,
        musicInfo: [String: Any],
        quality: String
    ) async throws -> String {
        let outcome = await initialize(script: script)
        if case .failure(let message) = outcome {
            throw JSSourceError.initFailed(message)
        }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if self.invalidated || self.context == nil {
                    continuation.resume(throwing: JSSourceError.loadFailed("脚本运行环境不可用"))
                    return
                }
                guard self.hasRequestHandler, let context = self.context else {
                    continuation.resume(throwing: JSSourceError.noRequestHandler)
                    return
                }
                if !self.sourceConfigs.isEmpty && self.sourceConfigs[source] == nil {
                    continuation.resume(throwing: JSSourceError.unsupportedSource(source))
                    return
                }
                let chosenQuality = self.preferredQualityLocked(for: source, requested: quality)
                let payload: [String: Any] = [
                    "source": source,
                    "action": action,
                    "info": [
                        "type": chosenQuality,
                        "musicInfo": musicInfo
                    ]
                ]
                guard let payloadData = try? JSONSerialization.data(withJSONObject: payload, options: []),
                      let payloadJSON = String(data: payloadData, encoding: .utf8) else {
                    continuation.resume(throwing: JSSourceError.scriptError("请求参数无法序列化"))
                    return
                }
                let gate = JSResolveGate(continuation: continuation)
                let result = context.globalObject.invokeMethod(
                    "__ytInvokeRequest",
                    withArguments: [payloadJSON]
                )
                self.observeResolveResult(result, gate: gate)
            }
        }
    }

    private func observeResolveResult(_ result: JSValue?, gate: JSResolveGate) {
        guard let result, !result.isUndefined, !result.isNull else {
            finishGate(gate, .failure(JSSourceError.emptyResult))
            return
        }
        let thenValue = result.objectForKeyedSubscript("then")
        if let thenValue, !thenValue.isUndefined, !thenValue.isNull {
            let onFulfilled: @convention(block) (JSValue?) -> Void = { [weak self] value in
                guard let self else { return }
                self.queue.async {
                    self.finishGateWithValue(gate, value: value)
                }
            }
            let onRejected: @convention(block) (JSValue?) -> Void = { [weak self] reason in
                guard let self else { return }
                self.queue.async {
                    self.finishGateWithRejection(gate, reason: reason)
                }
            }
            let timeout = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if !gate.finished {
                    self.appendLog(level: "error", message: "解析超时")
                    self.finishGate(gate, .failure(JSSourceError.requestTimeout))
                }
            }
            gate.timeoutWorkItem = timeout
            queue.asyncAfter(deadline: .now() + JSSourceEngine.requestTimeout, execute: timeout)
            let args: [Any] = [
                unsafeBitCast(onFulfilled, to: AnyObject.self),
                unsafeBitCast(onRejected, to: AnyObject.self)
            ]
            _ = result.invokeMethod("then", withArguments: args)
            return
        }
        finishGateWithValue(gate, value: result)
    }

    private func finishGateWithValue(_ gate: JSResolveGate, value: JSValue?) {
        guard !gate.finished else { return }
        guard let urlString = extractURLString(from: value) else {
            let reason = describeValue(value)
            appendLog(level: "error", message: "脚本返回无效结果：\(reason)")
            finishGate(gate, .failure(JSSourceError.invalidURL(reason)))
            return
        }
        finishGate(gate, .success(urlString))
    }

    private func finishGateWithRejection(_ gate: JSResolveGate, reason: JSValue?) {
        guard !gate.finished else { return }
        // Some LX-style scripts reject with the resolved URL string directly.
        if let urlString = extractURLString(from: reason) {
            finishGate(gate, .success(urlString))
            return
        }
        let message = describeValue(reason)
        appendLog(level: "error", message: "脚本返回错误：\(message)")
        finishGate(gate, .failure(JSSourceError.scriptError(message)))
    }

    private func finishGate(_ gate: JSResolveGate, _ result: Result<String, Error>) {
        guard !gate.finished else { return }
        gate.finished = true
        gate.timeoutWorkItem?.cancel()
        gate.timeoutWorkItem = nil
        switch result {
        case .success(let value):
            gate.continuation.resume(returning: value)
        case .failure(let error):
            gate.continuation.resume(throwing: error)
        }
    }

    private func extractURLString(from value: JSValue?) -> String? {
        guard let value, !value.isUndefined, !value.isNull else { return nil }
        if value.isString {
            let trimmed = (value.toString() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return isPlayableURL(trimmed) ? trimmed : nil
        }
        if value.isObject {
            for key in ["url", "musicUrl", "src"] {
                if let nested = value.objectForKeyedSubscript(key),
                   !nested.isUndefined,
                   !nested.isNull,
                   let text = nested.toString() {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if isPlayableURL(trimmed) { return trimmed }
                }
            }
            if let nestedData = value.objectForKeyedSubscript("data"),
               !nestedData.isUndefined,
               !nestedData.isNull,
               nestedData.isObject {
                for key in ["url", "musicUrl"] {
                    if let nested = nestedData.objectForKeyedSubscript(key),
                       !nested.isUndefined,
                       !nested.isNull,
                       let text = nested.toString() {
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if isPlayableURL(trimmed) { return trimmed }
                    }
                }
            }
        }
        return nil
    }

    private func isPlayableURL(_ text: String) -> Bool {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    private func describeValue(_ value: JSValue?) -> String {
        guard let value else { return "未知错误" }
        if value.isUndefined { return "undefined" }
        if value.isNull { return "null" }
        if value.isString { return value.toString() ?? "" }
        if value.isObject {
            if let message = value.objectForKeyedSubscript("message"),
               !message.isUndefined,
               !message.isNull,
               let text = message.toString() {
                return text
            }
        }
        return value.toString() ?? "未知错误"
    }

    // MARK: Static helpers

    private static func scriptInfoJSON(script: JSSourceScript) -> String {
        let meta = JSScriptMetadata.parse(from: script.code)
        let info: [String: Any] = [
            "name": script.name,
            "description": meta.description,
            "version": script.version,
            "author": script.author,
            "homepage": meta.homepage,
            "rawScript": script.code
        ]
        if let data = try? JSONSerialization.data(withJSONObject: info, options: []),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "{}"
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func md5Hex(_ input: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", Int($0)) }.joined()
    }

    private static func base64Encode(binaryString: String) -> String {
        let data = binaryString.data(using: .isoLatin1) ?? Data(binaryString.utf8)
        return data.base64EncodedString()
    }

    private static func base64DecodeToBinaryString(_ input: String) -> String {
        let cleaned = input
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        guard let data = Data(base64Encoded: cleaned, options: [.ignoreUnknownCharacters]) else {
            return ""
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func zlibDeflateData(_ data: Data) -> Data? {
        let source = [UInt8](data)
        let capacity = max(source.count + 64, 128)
        var destination = [UInt8](repeating: 0, count: capacity)
        let scratchSize = max(compression_encode_scratch_buffer_size(COMPRESSION_ZLIB), 1)
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: scratchSize, alignment: 1)
        defer { scratch.deallocate() }
        let written = source.withUnsafeBufferPointer { srcPtr -> Int in
            destination.withUnsafeMutableBufferPointer { dstPtr -> Int in
                guard let src = srcPtr.baseAddress, let dst = dstPtr.baseAddress else { return 0 }
                return compression_encode_buffer(dst, capacity, src, source.count, scratch, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return Data(destination.prefix(written))
    }

    private static func zlibInflateData(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        var candidates: [Data] = [data]
        if data.count > 6, (data[data.startIndex] & 0x0f) == 8 {
            let start = data.startIndex + 2
            let end = data.endIndex - 4
            if start < end {
                candidates.insert(data.subdata(in: start..<end), at: 0)
            }
        }
        for candidate in candidates {
            if let output = inflateRaw(candidate) {
                return output
            }
        }
        return nil
    }

    private static func inflateRaw(_ data: Data) -> Data? {
        let source = [UInt8](data)
        var capacity = max(source.count * 4, 1024)
        let limit = 4 * 1024 * 1024
        let scratchSize = max(compression_decode_scratch_buffer_size(COMPRESSION_ZLIB), 1)
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: scratchSize, alignment: 1)
        defer { scratch.deallocate() }
        while capacity <= limit {
            var destination = [UInt8](repeating: 0, count: capacity)
            let written = source.withUnsafeBufferPointer { srcPtr -> Int in
                destination.withUnsafeMutableBufferPointer { dstPtr -> Int in
                    guard let src = srcPtr.baseAddress, let dst = dstPtr.baseAddress else { return 0 }
                    return compression_decode_buffer(dst, capacity, src, source.count, scratch, COMPRESSION_ZLIB)
                }
            }
            if written > 0 {
                return Data(destination.prefix(written))
            }
            capacity *= 2
        }
        return nil
    }

    // MARK: JS prelude

    private static let preludeScript = #"""
    (function () {
      'use strict';

      var handlers = {};
      var pendingHttp = {};
      var requestSeq = 0;
      var timerSeq = 0;
      var timerCallbacks = {};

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
          if (typeof __ytLog === 'function') __ytLog(String(level), String(message));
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

      function binaryToBytes(binary) {
        var bytes = new Array(binary.length);
        for (var i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i) & 0xff;
        return bytes;
      }

      function bytesToBinary(bytes) {
        var out = '';
        for (var i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i] & 0xff);
        return out;
      }

      function utf8Encode(str) {
        var s = String(str);
        var bytes = [];
        for (var i = 0; i < s.length; i++) {
          var code = s.charCodeAt(i);
          if (code < 0x80) bytes.push(code);
          else if (code < 0x800) {
            bytes.push(0xc0 | (code >> 6), 0x80 | (code & 0x3f));
          } else if (code >= 0xd800 && code <= 0xdbff && i + 1 < s.length) {
            var next = s.charCodeAt(i + 1);
            if (next >= 0xdc00 && next <= 0xdfff) {
              var cp = 0x10000 + ((code - 0xd800) << 10) + (next - 0xdc00);
              bytes.push(0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3f), 0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f));
              i++;
              continue;
            }
            bytes.push(0xe0 | (code >> 12), 0x80 | ((code >> 6) & 0x3f), 0x80 | (code & 0x3f));
          } else {
            bytes.push(0xe0 | (code >> 12), 0x80 | ((code >> 6) & 0x3f), 0x80 | (code & 0x3f));
          }
        }
        return bytes;
      }

      function utf8Decode(bytes) {
        var out = '';
        var i = 0;
        while (i < bytes.length) {
          var b = bytes[i++];
          if (b < 0x80) out += String.fromCharCode(b);
          else if (b >= 0xc0 && b < 0xe0 && i < bytes.length) {
            out += String.fromCharCode(((b & 0x1f) << 6) | (bytes[i++] & 0x3f));
          } else if (b >= 0xe0 && b < 0xf0 && i + 1 < bytes.length) {
            out += String.fromCharCode(((b & 0x0f) << 12) | ((bytes[i++] & 0x3f) << 6) | (bytes[i++] & 0x3f));
          } else if (b >= 0xf0 && i + 2 < bytes.length) {
            var cp = ((b & 0x07) << 18) | ((bytes[i++] & 0x3f) << 12) | ((bytes[i++] & 0x3f) << 6) | (bytes[i++] & 0x3f);
            cp -= 0x10000;
            out += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 0x3ff));
          } else {
            out += '\ufffd';
          }
        }
        return out;
      }

      function bytesToBase64(bytes) {
        try { return __ytBtoa(bytesToBinary(bytes)); } catch (_) { return ''; }
      }

      function base64ToBytes(text) {
        var binary = '';
        try { binary = __ytAtob(String(text).replace(/\s+/g, '')); } catch (_) { binary = ''; }
        return binaryToBytes(binary);
      }

      function bytesToHex(bytes) {
        var out = '';
        for (var i = 0; i < bytes.length; i++) {
          var h = (bytes[i] & 0xff).toString(16);
          out += h.length === 1 ? '0' + h : h;
        }
        return out;
      }

      function hexToBytes(text) {
        var s = String(text).replace(/\s+/g, '');
        var bytes = [];
        for (var i = 0; i + 1 < s.length; i += 2) bytes.push(parseInt(s.substr(i, 2), 16) & 0xff);
        return bytes;
      }

      function normalizeBytes(input, encoding) {
        if (input === null || input === undefined) return [];
        if (typeof input === 'string') {
          var enc = (encoding || 'utf8').toLowerCase();
          if (enc === 'base64') return base64ToBytes(input);
          if (enc === 'hex') return hexToBytes(input);
          if (enc === 'binary' || enc === 'latin1') return binaryToBytes(input);
          return utf8Encode(input);
        }
        if (input && typeof input.length === 'number') {
          var out = [];
          for (var i = 0; i < input.length; i++) out.push(Number(input[i]) & 0xff);
          return out;
        }
        return utf8Encode(String(input));
      }

      function YTBuffer(bytes) {
        this.bytes = bytes;
        this.length = bytes.length;
        for (var i = 0; i < bytes.length; i++) this[i] = bytes[i] & 0xff;
        this._isYTBuffer = true;
      }
      YTBuffer.from = function (value, encoding) {
        if (value && value._isYTBuffer) return new YTBuffer(value.bytes.slice());
        return new YTBuffer(normalizeBytes(value, encoding));
      };
      YTBuffer.alloc = function (size) {
        var arr = [];
        for (var i = 0; i < size; i++) arr.push(0);
        return new YTBuffer(arr);
      };
      YTBuffer.isBuffer = function (value) { return !!(value && value._isYTBuffer); };
      YTBuffer.byteLength = function (value, encoding) {
        if (value && value._isYTBuffer) return value.length;
        return normalizeBytes(value, encoding).length;
      };
      YTBuffer.prototype.toString = function (encoding) {
        var enc = (encoding || 'utf8').toLowerCase();
        if (enc === 'base64') return bytesToBase64(this.bytes);
        if (enc === 'hex') return bytesToHex(this.bytes);
        if (enc === 'binary' || enc === 'latin1') return bytesToBinary(this.bytes);
        return utf8Decode(this.bytes);
      };
      YTBuffer.prototype.toJSON = function () {
        return { type: 'Buffer', data: this.bytes.slice() };
      };
      YTBuffer.prototype.slice = function (start, end) {
        return new YTBuffer(this.bytes.slice(start, end));
      };
      YTBuffer.prototype.toBytes = function () { return this.bytes.slice(); };

      var bufferApi = YTBuffer;

      var cryptoApi = {
        md5: function (input) {
          var text = input === undefined || input === null ? '' : String(input);
          try { return __ytMd5(text); } catch (_) { return ''; }
        },
        randomBytes: function (size) {
          var n = Math.max(0, Number(size) || 0);
          var bytes = [];
          for (var i = 0; i < n; i++) bytes.push(Math.floor(Math.random() * 256));
          return new YTBuffer(bytes);
        }
      };

      var zlibApi = {
        inflate: function (input) {
          try {
            var bytes = normalizeBytes(input, typeof input === 'string' ? 'base64' : undefined);
            var result = __ytZlibInflate(bytesToBase64(bytes));
            if (!result) return null;
            return new YTBuffer(base64ToBytes(result));
          } catch (_) { return null; }
        },
        deflate: function (input) {
          try {
            var bytes = normalizeBytes(input, typeof input === 'string' ? 'utf8' : undefined);
            var result = __ytZlibDeflate(bytesToBase64(bytes));
            if (!result) return null;
            return new YTBuffer(base64ToBytes(result));
          } catch (_) { return null; }
        }
      };

      globalThis.btoa = function (input) {
        try { return __ytBtoa(String(input)); } catch (_) { return ''; }
      };
      globalThis.atob = function (input) {
        try { return __ytAtob(String(input)); } catch (_) { return ''; }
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
          if (typeof __ytSetTimer === 'function') __ytSetTimer(id, Math.max(0, Number(delay) || 0));
        } catch (_) {}
        return id;
      };
      globalThis.clearTimeout = function (id) {
        delete timerCallbacks[id];
        try {
          if (typeof __ytClearTimer === 'function') __ytClearTimer(id);
        } catch (_) {}
      };

      var lx = {
        EVENT_NAMES: {
          request: 'request',
          inited: 'inited',
          updateAlert: 'updateAlert'
        },
        version: '2.6.0',
        env: 'mobile',
        currentScriptInfo: {
          name: '',
          description: '',
          version: '',
          author: '',
          homepage: '',
          rawScript: ''
        },
        on: function (eventName, handler) {
          if (typeof handler !== 'function') return;
          var name = String(eventName);
          if (!handlers[name]) handlers[name] = [];
          handlers[name].push(handler);
          if (name === 'request') {
            try {
              if (typeof __ytOnHandler === 'function') __ytOnHandler('request');
            } catch (_) {}
          }
        },
        send: function (eventName, data) {
          var name = String(eventName);
          try {
            if (typeof __ytSend === 'function') __ytSend(name, safeStringify(data));
          } catch (e) {
            nativeLog('error', 'send 出错：' + errText(e));
          }
        },
        request: function (url, options, callback) {
          if (typeof options === 'function') {
            callback = options;
            options = {};
          }
          options = options || {};
          var id = ++requestSeq;
          var opts = {
            method: String(options.method || 'GET').toUpperCase(),
            headers: options.headers || {}
          };
          if (typeof options.timeout === 'number') opts.timeout = options.timeout;
          if (options.body !== undefined && options.body !== null) {
            opts.body = typeof options.body === 'string' ? options.body : safeStringify(options.body);
          }
          if (options.form && typeof options.form === 'object') {
            var form = {};
            for (var key in options.form) {
              if (Object.prototype.hasOwnProperty.call(options.form, key)) {
                var v = options.form[key];
                form[key] = (v === undefined || v === null) ? '' : String(v);
              }
            }
            opts.form = form;
          }
          var json = safeStringify(opts);
          if (typeof callback === 'function') {
            pendingHttp[id] = callback;
            try {
              __ytHttpRequest(id, String(url), json);
            } catch (e) {
              delete pendingHttp[id];
              try { callback(e, null, null); } catch (_) {}
            }
            return function cancel() {
              delete pendingHttp[id];
              try { __ytHttpCancel(id); } catch (_) {}
            };
          }
          return new Promise(function (resolve, reject) {
            pendingHttp[id] = function (err, resp, body) {
              if (err) reject(err instanceof Error ? err : new Error(errText(err)));
              else resolve(resp);
            };
            try {
              __ytHttpRequest(id, String(url), json);
            } catch (e) {
              delete pendingHttp[id];
              reject(e);
            }
          });
        },
        utils: {
          crypto: cryptoApi,
          buffer: bufferApi,
          zlib: zlibApi,
          md5: cryptoApi.md5,
          btoa: globalThis.btoa,
          atob: globalThis.atob
        },
        crypto: cryptoApi,
        buffer: bufferApi,
        zlib: zlibApi
      };
      globalThis.lx = lx;

      globalThis.__ytSetScriptInfo = function (json) {
        try {
          var info = JSON.parse(json);
          lx.currentScriptInfo = info || {};
        } catch (_) {}
      };

      globalThis.__ytInvokeRequest = function (payloadJSON) {
        var list = handlers.request || [];
        if (!list.length) return undefined;
        var payload;
        try {
          payload = JSON.parse(payloadJSON);
        } catch (e) {
          return Promise.reject(new Error('请求参数无效'));
        }
        var handler = list[list.length - 1];
        try {
          return handler(payload, payload.source, payload.action);
        } catch (e) {
          return Promise.reject(e);
        }
      };

      globalThis.__ytCompleteHttp = function (id, errMsg, respJSON, body) {
        var cb = pendingHttp[id];
        if (!cb) return;
        delete pendingHttp[id];
        try {
          if (errMsg) {
            cb(new Error(String(errMsg)), null, null);
            return;
          }
          var resp = null;
          try { resp = respJSON ? JSON.parse(respJSON) : null; } catch (_) { resp = null; }
          cb(null, resp, body === undefined || body === null ? '' : String(body));
        } catch (e) {
          nativeLog('error', 'request 回调出错：' + errText(e));
        }
      };

      globalThis.__ytFireTimer = function (id) {
        var cb = timerCallbacks[id];
        if (!cb) return;
        try { cb(); } catch (e) { nativeLog('error', '定时器回调出错：' + errText(e)); }
      };
    })();
    """#
}
