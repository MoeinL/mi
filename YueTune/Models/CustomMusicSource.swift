import Foundation

/// A user-configured JSON music API saved from Settings.
///
/// Each source keeps a display name and a URL template (for example
/// `https://example.com/api/search?q={query}`). Sources are persisted by
/// `LibraryStore` and the active one is used for custom-source searches.
struct CustomMusicSource: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var urlTemplate: String

    init(id: UUID = UUID(), name: String = "", urlTemplate: String = "") {
        self.id = id
        self.name = name
        self.urlTemplate = urlTemplate
    }

    /// URL template without surrounding whitespace.
    var trimmedURL: String {
        urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Name shown in lists; falls back to trimmed name or the URL host.
    var displayName: String {
        if let trimmed = name.nilIfBlank {
            return trimmed
        }
        let trimmedURL = urlTemplate.nilIfBlank ?? ""
        let derived = CustomMusicSource.defaultName(for: trimmedURL)
        return derived.isEmpty ? "自定义音乐源" : derived
    }

    /// Derives a friendly default name (the host portion) from a URL template.
    static func defaultName(for urlTemplate: String) -> String {
        var text = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "自定义音乐源" }
        if let range = text.range(of: "://") {
            text = String(text[range.upperBound...])
        }
        let host = text
            .split(whereSeparator: { $0 == "/" || $0 == "?" || $0 == "#" })
            .first
            .map(String.init) ?? ""
        return host.isEmpty ? "自定义音乐源" : host
    }
}
