import Foundation
import CoreFoundation
import CryptoKit
import CommonCrypto
import Security

// MARK: - JSON helpers

/// Small helpers for moving `Any` values between JavaScriptCore and Swift.
enum PluginJSON {
    static func parse(_ text: String) -> Any? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.allowFragments])
    }

    static func parseDictionary(_ text: String) -> [String: Any]? {
        parse(text) as? [String: Any]
    }

    static func parseArray(_ text: String) -> [Any]? {
        parse(text) as? [Any]
    }

    static func encode(_ value: Any) -> String {
        if let string = value as? String { return encodeString(string) }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        }
        if value is NSNull { return "null" }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: []),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "null"
    }

    static func encodeString(_ string: String) -> String {
        var out = "\""
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x00...0x1F:
                out += String(format: "\\u%04x", scalar.value)
            case 0x2028: out += "\\u2028"
            case 0x2029: out += "\\u2029"
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }

    /// A JavaScript string literal for injecting values into `evaluateScript`.
    static func jsStringLiteral(_ string: String) -> String {
        encodeString(string)
    }

    static func string(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? 1 : 0 }
            return number.intValue
        }
        if let string = value as? String { return Int(string.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? 1 : 0 }
            return number.doubleValue
        }
        if let string = value as? String { return Double(string.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    static func bool(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
            return number.intValue != 0
        }
        if let string = value as? String {
            let lower = string.lowercased()
            if lower == "true" || lower == "1" { return true }
            if lower == "false" || lower == "0" { return false }
        }
        return nil
    }

    static func dictionary(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }
}

// MARK: - Per-plugin persistent key-value storage

/// JSON file backed storage under `Documents/plugins/{id}/.storage.json`.
final class PluginKeyValueStore {
    private let fileURL: URL
    private var values: [String: Any] = [:]

    init(directory: URL) {
        self.fileURL = directory.appendingPathComponent(".storage.json")
        if let data = try? Data(contentsOf: fileURL),
           let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
           let dict = parsed as? [String: Any] {
            values = dict
        }
    }

    func get(_ key: String) -> Any? {
        guard let value = values[key] else { return nil }
        if value is NSNull { return nil }
        return value
    }

    func set(_ key: String, value: Any) {
        values[key] = PluginKeyValueStore.normalize(value)
        persist()
    }

    func remove(_ key: String) {
        values.removeValue(forKey: key)
        persist()
    }

    func keys() -> [String] {
        Array(values.keys).sorted()
    }

    private func persist() {
        guard JSONSerialization.isValidJSONObject(values),
              let data = try? JSONSerialization.data(withJSONObject: values, options: []) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func normalize(_ value: Any) -> Any {
        if value is NSNull { return NSNull() }
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number }
        if let array = value as? [Any] { return array.map { normalize($0) } }
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (key, item) in dict { out[key] = normalize(item) }
            return out
        }
        return String(describing: value)
    }
}

// MARK: - Keychain backed per-plugin secrets

/// Secrets stored as generic password items keyed by plugin id, cleared on uninstall.
enum PluginSecretStore {
    private static let serviceName = "com.yuetune.plugin.secrets"

    private static func account(pluginID: String, key: String) -> String {
        "\(pluginID)|\(key)"
    }

    static func get(pluginID: String, key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account(pluginID: pluginID, key: key),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func set(pluginID: String, key: String, value: String) -> Bool {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account(pluginID: pluginID, key: key)
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        var addQuery = query
        addQuery[kSecValueData as String] = data
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        return addStatus == errSecSuccess
    }

    static func remove(pluginID: String, key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account(pluginID: pluginID, key: key)
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func deleteAll(pluginID: String) {
        let prefix = "\(pluginID)|"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { return }
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String, account.hasPrefix(prefix) else { continue }
            let deleteQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: account
            ]
            SecItemDelete(deleteQuery as CFDictionary)
        }
    }
}

// MARK: - Crypto helpers

enum PluginCrypto {
    static func md5Hex(_ text: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha1Hex(_ text: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func hmacSha1Hex(key: String, message: String) -> String {
        let symmetricKey = SymmetricKey(data: Data(key.utf8))
        let code = HMAC<Insecure.SHA1>.authenticationCode(for: Data(message.utf8), using: symmetricKey)
        return code.map { String(format: "%02x", $0) }.joined()
    }

    static func hmacSha256Hex(key: String, message: String) -> String {
        let symmetricKey = SymmetricKey(data: Data(key.utf8))
        let code = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: symmetricKey)
        return code.map { String(format: "%02x", $0) }.joined()
    }

    static func randomBytes(_ count: Int) -> Data {
        let safeCount = max(0, min(count, 1024 * 1024))
        var data = Data(count: safeCount)
        if safeCount > 0 {
            _ = data.withUnsafeMutableBytes { buffer in
                SecRandomCopyBytes(kSecRandomDefault, safeCount, buffer.baseAddress!)
            }
        }
        return data
    }

    static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func data(from value: Any?) -> Data? {
        if let string = value as? String { return Data(string.utf8) }
        if let dict = value as? [String: Any], let base64 = dict["__ytBytes"] as? String {
            return Data(base64Encoded: base64, options: [.ignoreUnknownCharacters])
        }
        if let dict = value as? [String: Any], let hex = dict["__ytHex"] as? String {
            return hexData(hex)
        }
        return nil
    }

    static func hexData(_ text: String) -> Data {
        let cleaned = Array(text.filter { $0.isHexDigit })
        var data = Data(capacity: cleaned.count / 2)
        var index = 0
        while index + 1 < cleaned.count {
            let pair = String(cleaned[index...index + 1])
            if let byte = UInt8(pair, radix: 16) { data.append(byte) }
            index += 2
        }
        return data
    }

    /// AES with PKCS7 padding; supports CBC and ECB and base64/hex output.
    static func aesProcess(input value: Any?, key valueKey: Any?, options: [String: Any], encrypt: Bool) -> String? {
        guard let input = data(from: value), let key = data(from: valueKey) else { return nil }
        let mode = ((options["mode"] as? String) ?? "cbc").lowercased()
        let output = ((options["output"] as? String) ?? "base64").lowercased()
        let inputEncoding = ((options["input"] as? String) ?? (output == "hex" ? "base64" : "base64")).lowercased()
        let ivData: Data
        if mode == "ecb" {
            ivData = Data()
        } else {
            ivData = data(from: options["iv"]) ?? Data(count: kCCBlockSizeAES128)
        }
        var rawInput = input
        if !encrypt {
            let encoding = ((options["encoding"] as? String) ?? inputEncoding).lowercased()
            if encoding == "hex", let text = value as? String {
                rawInput = hexData(text)
            } else if encoding == "base64", let text = value as? String {
                rawInput = Data(base64Encoded: text, options: [.ignoreUnknownCharacters]) ?? input
            }
        }
        guard [16, 24, 32].contains(key.count) else { return nil }
        let algorithm: CCAlgorithm = CCAlgorithm(kCCAlgorithmAES)
        var cryptOptions: CCOptions = CCOptions(kCCOptionPKCS7Padding)
        if mode == "ecb" { cryptOptions |= CCOptions(kCCOptionECBMode) }
        let outputCapacity = rawInput.count + kCCBlockSizeAES128
        var outputData = Data(count: outputCapacity)
        var outputLength = 0
        let status: CCCryptorStatus = outputData.withUnsafeMutableBytes { outBuffer in
            rawInput.withUnsafeBytes { inBuffer in
                key.withUnsafeBytes { keyBuffer in
                    ivData.withUnsafeBytes { ivBuffer in
                        CCCrypt(
                            CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
                            algorithm,
                            cryptOptions,
                            keyBuffer.baseAddress,
                            key.count,
                            mode == "ecb" ? nil : ivBuffer.baseAddress,
                            inBuffer.baseAddress,
                            rawInput.count,
                            outBuffer.baseAddress,
                            outputCapacity,
                            &outputLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        let result = outputData.prefix(outputLength)
        if encrypt {
            if output == "hex" { return hexString(Data(result)) }
            return Data(result).base64EncodedString()
        }
        return String(data: Data(result), encoding: .utf8) ?? Data(result).base64EncodedString()
    }
}

// MARK: - Per-plugin persistent cookie jar

/// Tiny cookie dictionary persisted in `Documents/plugins/{id}/.cookies.json`.
final class PluginCookieJar {
    private let fileURL: URL
    private var values: [String: String] = [:]

    init(directory: URL) {
        self.fileURL = directory.appendingPathComponent(".cookies.json")
        if let data = try? Data(contentsOf: fileURL),
           let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
           let dict = parsed as? [String: String] {
            values = dict
        }
    }

    func cookieHeader() -> String {
        values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }

    func absorb(setCookieLines: [String]) {
        guard !setCookieLines.isEmpty else { return }
        var changed = false
        for line in setCookieLines {
            let first = line.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
            guard let eq = first.firstIndex(of: "=") else { continue }
            let name = String(first[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(first[first.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !value.isEmpty else { continue }
            if values[name] != value {
                values[name] = value
                changed = true
            }
        }
        if changed { persist() }
    }

    func clear() {
        values = [:]
        persist()
    }

    private func persist() {
        if let data = try? JSONSerialization.data(withJSONObject: values, options: []) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

// MARK: - Picked file handles for cloud uploads

/// Stores audio files picked for plugin cloud uploads and describes them to
/// `coda.files.describe` / `coda.net.upload`.
final class PluginFileHandleStore {
    static let shared = PluginFileHandleStore()

    private let directory: URL
    private let indexURL: URL
    private var index: [String: [String: Any]] = [:]
    private let lock = NSLock()

    private init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        directory = documents.appendingPathComponent("plugin-uploads", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        indexURL = directory.appendingPathComponent("index.json")
        if let data = try? Data(contentsOf: indexURL),
           let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
           let dict = parsed as? [String: [String: Any]] {
            index = dict
        }
    }

    private static let audioExtensions: Set<String> = [
        "mp3", "m4a", "flac", "wav", "aac", "ogg", "opus", "wma", "ape", "alac", "aiff", "aif", "m4b", "mp4"
    ]

    func register(url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        let handle = "ytfile-" + UUID().uuidString.lowercased() + (ext.isEmpty ? "" : "." + ext)
        let destination = directory.appendingPathComponent(handle)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: url, to: destination)
        let data = (try? Data(contentsOf: destination)) ?? Data()
        let digest = Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let name = url.lastPathComponent
        let stem = url.deletingPathExtension().lastPathComponent
        let info: [String: Any] = [
            "name": name,
            "size": data.count,
            "extension": ext,
            "isAudio": PluginFileHandleStore.audioExtensions.contains(ext),
            "md5": digest,
            "title": stem.isEmpty ? name : stem
        ]
        lock.lock()
        index[handle] = info
        persistLocked()
        lock.unlock()
        return handle
    }

    func describe(_ handle: String) -> [String: Any]? {
        guard let fileURL = fileURL(for: handle) else { return nil }
        lock.lock()
        var info = index[handle] ?? [:]
        lock.unlock()
        if let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let size = attributes[.size] as? NSNumber {
            info["size"] = size.intValue
        }
        if info["name"] == nil { info["name"] = fileURL.lastPathComponent }
        let ext = fileURL.pathExtension.lowercased()
        if info["extension"] == nil { info["extension"] = ext }
        if info["isAudio"] == nil { info["isAudio"] = PluginFileHandleStore.audioExtensions.contains(ext) }
        return info
    }

    func fileURL(for handle: String) -> URL? {
        let cleaned = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              !cleaned.contains("/"), !cleaned.contains("\\"), !cleaned.contains("..") else { return nil }
        let url = directory.appendingPathComponent(cleaned)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    func data(for handle: String) -> Data? {
        guard let url = fileURL(for: handle) else { return nil }
        return try? Data(contentsOf: url)
    }

    private func persistLocked() {
        if let data = try? JSONSerialization.data(withJSONObject: index, options: []) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }
}

// MARK: - HTTP delegate (manual redirect handling)

final class PluginHTTPDelegate: NSObject, URLSessionTaskDelegate {
    private let lock = NSLock()
    private var manualRedirectTasks: Set<Int> = []

    func markManualRedirect(taskIdentifier: Int) {
        lock.lock()
        manualRedirectTasks.insert(taskIdentifier)
        lock.unlock()
    }

    func clear(taskIdentifier: Int) {
        lock.lock()
        manualRedirectTasks.remove(taskIdentifier)
        lock.unlock()
    }

    private func isManual(_ taskIdentifier: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return manualRedirectTasks.contains(taskIdentifier)
    }

    func isManualRedirect(taskIdentifier: Int) -> Bool {
        isManual(taskIdentifier)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        let manual = manualRedirectTasks.contains(task.taskIdentifier)
        if manual { manualRedirectTasks.remove(task.taskIdentifier) }
        lock.unlock()
        completionHandler(manual ? nil : request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        clear(taskIdentifier: task.taskIdentifier)
    }
}

// MARK: - HTTP response serialization

enum PluginHTTPResponseBuilder {
    /// Splits a comma-joined Set-Cookie header into individual cookie lines.
    static func splitSetCookieHeader(_ raw: String) -> [String] {
        var result: [String] = []
        var current = ""
        let characters = Array(raw)
        var index = 0
        while index < characters.count {
            let ch = characters[index]
            if ch == "," {
                var probe = index + 1
                while probe < characters.count && characters[probe] == " " { probe += 1 }
                var cursor = probe
                var hasEquals = false
                while cursor < characters.count {
                    let c = characters[cursor]
                    if c == "=" { hasEquals = true; break }
                    if c == ";" || c == "," || c == " " { break }
                    cursor += 1
                }
                if hasEquals {
                    let piece = current.trimmingCharacters(in: .whitespaces)
                    if !piece.isEmpty { result.append(piece) }
                    current = ""
                    index += 1
                    continue
                }
            }
            current.append(ch)
            index += 1
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { result.append(tail) }
        return result
    }

    static func parts(http: HTTPURLResponse) -> (headers: [String: String], setCookies: [String]) {
        var headerMap: [String: String] = [:]
        var setCookies: [String] = []
        for (rawKey, rawValue) in http.allHeaderFields {
            let name = String(describing: rawKey)
            let value = String(describing: rawValue)
            if name.lowercased() == "set-cookie" {
                setCookies.append(contentsOf: splitSetCookieHeader(value))
            } else {
                headerMap[name.lowercased()] = value
            }
        }
        return (headerMap, setCookies)
    }

    static func jsonString(http: HTTPURLResponse, data: Data?, finalURL: String?) -> String {
        let parts = parts(http: http)
        let payload: [String: Any] = [
            "status": http.statusCode,
            "statusText": HTTPURLResponse.localizedString(forStatusCode: http.statusCode),
            "url": finalURL ?? http.url?.absoluteString ?? "",
            "headers": parts.headers,
            "setCookies": parts.setCookies,
            "body": (data ?? Data()).base64EncodedString()
        ]
        return PluginJSON.encode(payload)
    }
}
