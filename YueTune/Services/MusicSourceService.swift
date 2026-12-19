import Foundation

/// User-selectable music source mode. Out of the box the app is a pure
/// plugin shell: search goes through installed plugins or a user-added custom
/// JSON endpoint. The optional built-in Audius source is off by default and
/// only participates when the user explicitly enables it.
enum MusicSourceOption: String, Codable, CaseIterable, Identifiable {
    case plugin
    case custom
    case audius

    var id: String { rawValue }

    /// Legacy raw values saved by older versions are migrated to `.plugin` so
    /// existing libraries never lose data and can never fall back to a removed
    /// built-in source.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw.lowercased() {
        case "custom":
            self = .custom
        case "audius":
            self = .audius
        default:
            self = .plugin
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var title: String {
        switch self {
        case .plugin: return "插件源"
        case .custom: return "自定义 JSON 接口"
        case .audius: return "Audius 免费曲源"
        }
    }

    var subtitle: String {
        switch self {
        case .plugin: return "使用已安装插件搜索与听歌"
        case .custom: return "使用已选中的自定义 JSON 接口"
        case .audius: return "内置免费完整曲库（自动过滤杂音混音与过短片段）"
        }
    }

    var symbolName: String {
        switch self {
        case .plugin: return "puzzlepiece.extension"
        case .custom: return "curlybraces"
        case .audius: return "waveform"
        }
    }
}

/// Errors raised when no usable music source is available.
enum MusicSourceError: LocalizedError {
    case badURL
    case server(Int)
    case noPluginSource
    case missingCustomSource
    case audiusDisabled

    var errorDescription: String? {
        switch self {
        case .badURL:
            return "音乐源地址无效"
        case .server(let code):
            return "音乐源返回错误（\(code)）"
        case .noPluginSource:
            return "尚未添加可搜索的音乐插件，请先到「设置 → 插件源与插件」添加插件源并安装插件"
        case .missingCustomSource:
            return "尚未填写自定义 JSON 接口地址"
        case .audiusDisabled:
            return "内置 Audius 曲源已关闭，可在设置中开启"
        }
    }
}

/// Routes searches to installed plugins, a user-added custom JSON endpoint, or
/// the optional Audius source when the user has turned it on. There is no
/// preview-clip fallback source.
enum MusicSourceService {
    static func search(
        term: String,
        limit: Int,
        option: MusicSourceOption,
        customSource: CustomMusicSource?,
        pluginID: String? = nil
    ) async throws -> [Track] {
        if option == .audius {
            return try await audiusSearch(term: term, limit: limit)
        }
        var resolvedPluginID = pluginID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedPluginID?.isEmpty == true {
            resolvedPluginID = nil
        }
        if option == .plugin, resolvedPluginID == nil {
            resolvedPluginID = await PluginService.shared.firstSearchablePluginID()
        }
        if let resolvedPluginID, !resolvedPluginID.isEmpty {
            return try await PluginService.shared.search(pluginID: resolvedPluginID, query: term, limit: limit).deduplicated()
        }
        switch option {
        case .custom:
            let url = customSource?.trimmedURL ?? ""
            guard !url.isEmpty else { throw MusicSourceError.missingCustomSource }
            return try await CustomSourceService.shared.search(term: term, apiURL: url, limit: limit).deduplicated()
        case .plugin:
            throw MusicSourceError.noPluginSource
        case .audius:
            return try await audiusSearch(term: term, limit: limit)
        }
    }

    /// Optional built-in Audius source: noisy / amateur uploads and clips
    /// shorter than 60 seconds are filtered out inside `AudiusService`.
    static func audiusSearch(term: String, limit: Int) async throws -> [Track] {
        try await AudiusService.shared.search(term: term, limit: limit).deduplicated()
    }

    /// Optional Audius shelf for Discover, only called when the user enabled
    /// the built-in Audius source in Settings.
    static func audiusDiscover(term: String, limit: Int) async throws -> [Track] {
        try await audiusSearch(term: term, limit: limit)
    }
}
