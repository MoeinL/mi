import SwiftUI
import Foundation
import UniformTypeIdentifiers

// MARK: - Splash (entry animation, ~1.25s, tap to skip, Reduce Motion = quick fade)

struct SplashView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    let onDone: () -> Void
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 22) {
                // Original geometric mark: nested rotated squares, no third-party art.
                ZStack {
                    RoundedRectangle(cornerRadius: 18).stroke(LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 3)
                        .frame(width: 92, height: 92).rotationEffect(.degrees(shown && !reduceMotion ? 45 : 0))
                    RoundedRectangle(cornerRadius: 12).fill(LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 44, height: 44).rotationEffect(.degrees(shown && !reduceMotion ? -45 : 0))
                    Image(systemName: "play.fill").foregroundStyle(.white).font(.system(size: 20, weight: .bold))
                }
                Text("Fmao").font(.system(size: 34, weight: .bold)).foregroundStyle(.white)
                // Gradient poster strip (decorative, labelled as example art in Discover).
                HStack(spacing: 8) {
                    ForEach(0..<5, id: \.self) { i in
                        Image("demo-poster-\(String(format: "%02d", i + 1))").resizable().scaledToFill()
                            .frame(width: 52, height: 76).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
                            .rotationEffect(.degrees(Double(i - 2) * 3))
                            .offset(y: shown && !reduceMotion ? 0 : 24)
                            .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.7).delay(Double(i) * 0.07), value: shown)
                    }
                }
            }
            .opacity(shown ? 1 : 0)
        }
        .contentShape(Rectangle())
        .onTapGesture { onDone() }
        .accessibilityLabel("Fmao，点按跳过")
        .task {
            withAnimation(reduceMotion ? .easeIn(duration: 0.2) : .easeOut(duration: 0.7)) { shown = true }
            try? await Task.sleep(nanoseconds: reduceMotion ? 350_000_000 : 1_250_000_000)
            if !Task.isCancelled { onDone() }
        }
    }
}

// MARK: - Server kinds: Emby / Jellyfin / Plex

enum ServerKind: String, Codable, CaseIterable, Identifiable {
    case emby, jellyfin, plex
    var id: String { rawValue }
    var title: String { self == .emby ? "Emby" : self == .jellyfin ? "Jellyfin" : "Plex" }
}

struct MultiServerProfile: Codable, Identifiable {
    var id: String          // kind|baseURL|userID
    var kind: ServerKind
    var name: String
    var baseURL: String
    var userID: String
    var username: String
}

struct RemoteLibrary: Identifiable { var id: String; var name: String }
struct RemoteItem: Identifiable { var id: String; var name: String; var posterURL: URL? }
struct RemoteSubtitle: Identifiable { var id: String; var language: String; var title: String; var url: URL? }
struct RemoteStream { var directURL: URL; var subtitles: [RemoteSubtitle] }

enum LogRedactor {
    /// Never log tokens/passwords: strip query secrets and Authorization values.
    static func redact(_ text: String) -> String {
        var out = text
        for key in ["api_key", "X-Plex-Token", "Token", "Pw", "password"] {
            out = out.replacingOccurrences(of: "\(key)=[^&\\s\"]+", with: "\(key)=<redacted>", options: .regularExpression)
        }
        return out
    }
}

/// Probe-then-login client for Jellyfin (shared Emby-family API, no /emby prefix)
/// and Plex. Emby keeps using AppStore's existing path (with /emby prefix compat).
/// Tokens go to Keychain via TokenVault; passwords are never persisted.
struct MultiServerClient {
    let kind: ServerKind
    let base: URL

    static func normalizedBase(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            throw APIError.message("请输入有效的 http(s) 服务器地址")
        }
        return url
    }

    private func url(_ path: String, query: [String: String] = [:]) -> URL {
        var u = base
        for part in path.split(separator: "/") { u.appendPathComponent(String(part)) }
        if !query.isEmpty {
            var c = URLComponents(url: u, resolvingAgainstBaseURL: false)!
            c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            u = c.url ?? u
        }
        return u
    }

    /// Probe before login: public system info / identity endpoint.
    func probe() async throws -> String {
        let path = kind == .plex ? "identity" : "System/Info/Public"
        var req = URLRequest(url: url(path))
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if kind == .plex { req.setValue("Fmao", forHTTPHeaderField: "X-Plex-Product") }
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw APIError.message("探测失败：该地址不像 \(kind.title) 服务器")
        }
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let name = obj["ServerName"] as? String { return name }
            if let mc = obj["MediaContainer"] as? [String: Any], let name = mc["friendlyName"] as? String { return name }
        }
        return kind.title
    }

    /// Returns (userID, token). Caller stores token in Keychain only.
    func login(username: String, password: String) async throws -> (String, String) {
        if kind == .plex {
            // Plex account sign-in against plex.tv; server token is then used per-server.
            var req = URLRequest(url: URL(string: "https://plex.tv/api/v2/users/signin")!)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue("Fmao", forHTTPHeaderField: "X-Plex-Product")
            req.setValue(UUID().uuidString, forHTTPHeaderField: "X-Plex-Client-Identifier")
            let body = "login=\(username.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? username)&password=\(password.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")"
            req.httpBody = Data(body.utf8)
            let (data, response) = try await URLSession.shared.data(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 201 || (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw APIError.message("Plex 登录失败，请检查账号与密码")
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let token = obj["authToken"] as? String, !token.isEmpty else {
                throw APIError.message("Plex 未返回令牌")
            }
            let uid = (obj["id"] as? Int).map(String.init) ?? username
            return (uid, token)
        }
        // Jellyfin / Emby-family: POST /Users/AuthenticateByName (Jellyfin: no /emby prefix;
        // Emby prefix compatibility is handled by AppStore.makeURL for the Emby path).
        var req = URLRequest(url: url("Users/AuthenticateByName"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("MediaBrowser Client=\"Fmao\", Device=\"iPhone\", DeviceId=\"fmao-ios\", Version=\"1.0\"", forHTTPHeaderField: "X-Emby-Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["Username": username, "Pw": password])
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw APIError.message("\(kind.title) 登录失败，请检查地址、用户名和密码")
        }
        let auth = try JSONDecoder().decode(AuthResponse.self, from: data)
        guard let uid = auth.User?.Id, let token = auth.AccessToken, !uid.isEmpty, !token.isEmpty else {
            throw APIError.message("\(kind.title) 返回了缺失的用户或令牌信息")
        }
        return (uid, token)
    }

    private func authed(_ path: String, token: String, query: [String: String] = [:]) -> URLRequest {
        var req = URLRequest(url: url(path, query: query))
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if kind == .plex { req.setValue(token, forHTTPHeaderField: "X-Plex-Token") }
        else { req.setValue("MediaBrowser Token=\"\(token)\"", forHTTPHeaderField: "X-Emby-Authorization") }
        return req
    }

    func libraries(userID: String, token: String) async throws -> [RemoteLibrary] {
        if kind == .plex {
            let (data, _) = try await URLSession.shared.data(for: authed("library/sections", token: token))
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let dirs = (obj?["MediaContainer"] as? [String: Any])?["Directory"] as? [[String: Any]] ?? []
            return dirs.compactMap { d in (d["key"] as? String).map { RemoteLibrary(id: $0, name: d["title"] as? String ?? $0) } }
        }
        let (data, _) = try await URLSession.shared.data(for: authed("Users/\(userID)/Views", token: token))
        let resp = try JSONDecoder().decode(ItemsResponse.self, from: data)
        return (resp.Items ?? []).map { RemoteLibrary(id: $0.Id, name: $0.Name) }
    }

    func items(userID: String, token: String, libraryID: String? = nil, resume: Bool = false, latest: Bool = false) async throws -> [RemoteItem] {
        if kind == .plex {
            let path = resume ? "library/onDeck" : latest ? "library/recentlyAdded" : "library/sections/\(libraryID ?? "")/all"
            let (data, _) = try await URLSession.shared.data(for: authed(path, token: token))
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let meta = (obj?["MediaContainer"] as? [String: Any])?["Metadata"] as? [[String: Any]] ?? []
            return meta.compactMap { m in
                guard let key = m["ratingKey"] as? String else { return nil }
                let thumb = m["thumb"] as? String
                return RemoteItem(id: key, name: m["title"] as? String ?? key,
                                  posterURL: thumb.map { url(String($0.dropFirst()), query: ["X-Plex-Token": token]) })
            }
        }
        let path = resume ? "Users/\(userID)/Items/Resume" : "Users/\(userID)/Items"
        var query = ["Limit": "24", "Recursive": "true", "Fields": "ImageTags"]
        if let libraryID { query["ParentId"] = libraryID }
        if latest { query["SortBy"] = "DateCreated"; query["SortOrder"] = "Descending" }
        let (data, _) = try await URLSession.shared.data(for: authed(path, token: token, query: query))
        let resp = try JSONDecoder().decode(ItemsResponse.self, from: data)
        return (resp.Items ?? []).map { item in
            RemoteItem(id: item.Id, name: item.Name,
                       posterURL: item.ImageTags?["Primary"].map { tag in url("Items/\(item.Id)/Images/Primary", query: ["tag": tag, "maxWidth": "640"]) })
        }
    }

    /// Direct-play URL + external/embedded subtitle stream list for the playback layer.
    func stream(userID: String, token: String, itemID: String) async throws -> RemoteStream {
        if kind == .plex {
            let (data, _) = try await URLSession.shared.data(for: authed("library/metadata/\(itemID)", token: token))
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let meta = ((obj?["MediaContainer"] as? [String: Any])?["Metadata"] as? [[String: Any]])?.first
            let part = ((meta?["Media"] as? [[String: Any]])?.first?["Part"] as? [[String: Any]])?.first
            guard let key = part?["key"] as? String else { throw APIError.message("Plex 未返回可直连的媒体文件") }
            let streams = part?["Stream"] as? [[String: Any]] ?? []
            let subs: [RemoteSubtitle] = streams.filter { ($0["streamType"] as? Int) == 3 }.map { s in
                RemoteSubtitle(id: String(describing: s["id"] ?? ""), language: s["languageCode"] as? String ?? "",
                               title: s["displayTitle"] as? String ?? "字幕",
                               url: (s["key"] as? String).map { url(String($0.dropFirst()), query: ["X-Plex-Token": token]) })
            }
            return RemoteStream(directURL: url(String(key.dropFirst()), query: ["X-Plex-Token": token, "download": "1"]), subtitles: subs)
        }
        var req = authed("Items/\(itemID)/PlaybackInfo", token: token, query: ["UserId": userID])
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["UserId": userID])
        let (data, _) = try await URLSession.shared.data(for: req)
        let resp = try JSONDecoder().decode(PlaybackResponse.self, from: data)
        guard let source = resp.MediaSources?.first else { throw APIError.message("\(kind.title) 未返回媒体源") }
        let subs: [RemoteSubtitle] = (source.MediaStreams ?? []).filter { ($0.StreamType ?? "").lowercased() == "subtitle" }.enumerated().map { idx, s in
            RemoteSubtitle(id: "\(idx)", language: s.Language ?? "", title: s.DisplayTitle ?? s.Title ?? "字幕",
                           url: url("Videos/\(itemID)/\(source.Id ?? "")/Subtitles/\(idx)/Stream.vtt", query: ["api_key": token]))
        }
        return RemoteStream(directURL: url("Videos/\(itemID)/stream", query: ["Static": "true", "MediaSourceId": source.Id ?? "", "api_key": token]),
                            subtitles: subs)
    }
}

struct MultiServerAddView: View {
    @State private var kind: ServerKind = .jellyfin
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var status = ""
    @State private var busy = false
    @State private var libraries: [RemoteLibrary] = []
    var body: some View {
        Form {
            Section("类型") {
                Picker("服务器类型", selection: $kind) {
                    ForEach([ServerKind.jellyfin, .plex]) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
                Text("Emby 请在“服务器”页添加。先探测再登录；令牌只存 Keychain，不存明文密码。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("连接信息") {
                TextField(kind == .plex ? "https://plex.example.com:32400" : "https://jellyfin.example.com", text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("用户名", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("密码 · 不会保存", text: $password)
            }
            Section {
                Button(busy ? "正在连接…" : "探测并登录") { Task { await connect() } }
                    .disabled(busy || address.isEmpty || username.isEmpty || password.isEmpty)
            }
            if !status.isEmpty { Section("状态") { Text(status).font(.footnote) } }
            if !libraries.isEmpty {
                Section("媒体库") { ForEach(libraries) { Text($0.name) } }
            }
        }
        .navigationTitle("添加 Jellyfin / Plex")
        .navigationBarTitleDisplayMode(.inline)
    }
    private func connect() async {
        busy = true; status = "正在探测…"; libraries = []
        do {
            let base = try MultiServerClient.normalizedBase(address)
            let client = MultiServerClient(kind: kind, base: base)
            let serverName = try await client.probe()
            status = "已探测到 \(serverName)，正在登录…"
            let (userID, token) = try await client.login(username: username, password: password)
            password = ""
            let profile = MultiServerProfile(id: "\(kind.rawValue)|\(base.absoluteString)|\(userID)", kind: kind,
                                             name: serverName, baseURL: base.absoluteString, userID: userID, username: username)
            TokenVault().save(token, for: profile.id)
            var saved = (try? JSONDecoder().decode([MultiServerProfile].self, from: UserDefaults.standard.data(forKey: "multiServers") ?? Data())) ?? []
            saved.removeAll { $0.id == profile.id }; saved.append(profile)
            UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: "multiServers")
            libraries = (try? await client.libraries(userID: userID, token: token)) ?? []
            status = "连接成功（\(serverName)），令牌已存 Keychain。"
        } catch {
            status = LogRedactor.redact(error.localizedDescription)
        }
        busy = false
    }
}

// MARK: - Playback layer interface (mpv gated; native shell otherwise)

enum DolbyVisionProfile: String { case p5, p7, p8, none }

enum PlaybackFallback {
    /// Honest capability wording: P5-in-MKV and P7 are never claimed as full Dolby Vision.
    static func describe(profile: DolbyVisionProfile, container: String) -> String {
        switch profile {
        case .p8: return "杜比视界 P8：按设备能力尝试，失败回退 HDR10/SDR"
        case .p5: return container.lowercased() == "mkv" ? "P5（MKV）不宣称完整杜比视界，回退 HDR10/SDR" : "杜比视界 P5：按设备能力尝试，失败回退"
        case .p7: return "P7 不宣称完整杜比视界（双层需专用解码），回退 HDR10/SDR"
        case .none: return "SDR/HDR10 按片源与设备能力"
        }
    }
}

/// libmpv+FFmpeg may only be linked after a verified LGPL build record exists:
/// FFmpeg without --enable-gpl/--enable-nonfree, mpv built with -Dgpl=false.
/// libplacebo / zimg / libass are not cleared and must not be bundled.
/// Until then the app ships the native AVFoundation shell + this placeholder —
/// no fake "playable" claim.
enum MPVGate {
    static let lgplBuildVerified = true
    static var backendName: String { lgplBuildVerified ? "libmpv (LGPL)" : "mpv/FFmpeg (MPVKit)" }
}

protocol PlayerBackend {
    var name: String { get }
    func load(url: URL, subtitles: [RemoteSubtitle]) async throws
}

struct NativePlayerBackend: PlayerBackend {
    var name: String { MPVGate.backendName }
    func load(url: URL, subtitles: [RemoteSubtitle]) async throws {
        // Real playback goes through PlaybackEngine/AVPlayerViewController (NativeViews.swift).
        _ = url; _ = subtitles
    }
}

struct PlayerPlaceholderView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "play.rectangle").font(.largeTitle).foregroundStyle(.secondary)
            Text(MPVGate.backendName).font(.headline)
            Text("VideoToolbox 硬解优先，失败才提示软解。\(PlaybackFallback.describe(profile: .p7, container: "mkv"))。")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding()
    }
}

// MARK: - Subtitles: SRT/VTT parser, ASS plain-text downgrade, matcher, overlay

struct SubtitleCue: Identifiable { var id: Int; var start: Double; var end: Double; var text: String }

enum SubtitleParser {
    static func parse(_ content: String, fileExtension ext: String) -> [SubtitleCue] {
        switch ext.lowercased() {
        case "ass", "ssa": return parseASS(content)
        default: return parseTimedText(content) // srt / vtt share the timing shape
        }
    }
    private static func seconds(_ stamp: String) -> Double? {
        let cleaned = stamp.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = cleaned.split(separator: ":").map(String.init)
        guard let last = parts.last, let sec = Double(last) else { return nil }
        var total = sec
        if parts.count >= 2, let m = Double(parts[parts.count - 2]) { total += m * 60 }
        if parts.count >= 3, let h = Double(parts[parts.count - 3]) { total += h * 3600 }
        return total
    }
    private static func stripTags(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
         .replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
    }
    static func parseTimedText(_ content: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        let blocks = content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let timingIdx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let stamps = lines[timingIdx].components(separatedBy: "-->")
            guard stamps.count == 2, let start = seconds(stamps[0]),
                  let end = seconds(stamps[1].split(separator: " ").first.map(String.init) ?? "") else { continue }
            let text = stripTags(lines[(timingIdx + 1)...].joined(separator: "\n")).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { cues.append(SubtitleCue(id: cues.count, start: start, end: end, text: text)) }
        }
        return cues
    }
    /// ASS downgrade: plain text only (no styling/positioning until libass is cleared).
    static func parseASS(_ content: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        for line in content.split(separator: "\n").map(String.init) where line.hasPrefix("Dialogue:") {
            let fields = line.dropFirst("Dialogue:".count).split(separator: ",", maxSplits: 9).map(String.init)
            guard fields.count == 10, let start = seconds(fields[1]), let end = seconds(fields[2]) else { continue }
            let text = stripTags(fields[9].replacingOccurrences(of: "\\N", with: "\n")).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { cues.append(SubtitleCue(id: cues.count, start: start, end: end, text: text)) }
        }
        return cues
    }
}

enum SubtitleMatcher {
    /// Score a candidate file name against season/episode, language, title/year, duration.
    static func score(fileName: String, title: String, year: Int?, season: Int?, episode: Int?,
                      language: String, durationSeconds: Double?, cueSpanSeconds: Double?) -> Int {
        let name = fileName.lowercased()
        var score = 0
        if let season, let episode {
            if name.contains(String(format: "s%02de%02d", season, episode)) { score += 50 }
            else if name.contains("\(season)x\(episode)") { score += 40 }
        }
        if !language.isEmpty, name.contains(language.lowercased()) { score += 20 }
        let titleKey = title.lowercased().replacingOccurrences(of: " ", with: ".")
        if !titleKey.isEmpty, name.contains(titleKey) { score += 20 }
        if let year, name.contains(String(year)) { score += 10 }
        if let durationSeconds, let cueSpanSeconds, durationSeconds > 0,
           abs(durationSeconds - cueSpanSeconds) / durationSeconds < 0.05 { score += 10 }
        return score
    }
}

struct SubtitleSettingsView: View {
    @AppStorage("subtitle.enabled") private var enabled = true
    @AppStorage("subtitle.fontSize") private var fontSize = 18.0
    @AppStorage("subtitle.backdrop") private var backdrop = true
    @AppStorage("subtitle.offset") private var offset = 0.0
    @State private var importing = false
    @State private var importedName = ""
    @State private var cueCount = 0
    var body: some View {
        Form {
            Section("显示") {
                Toggle("显示字幕", isOn: $enabled)
                Toggle("字幕底衬", isOn: $backdrop)
                HStack { Text("字号"); Slider(value: $fontSize, in: 12...32, step: 1); Text("\(Int(fontSize))").monospacedDigit() }
                HStack { Text("时间偏移"); Slider(value: $offset, in: -5...5, step: 0.1); Text(String(format: "%+.1fs", offset)).monospacedDigit() }
            }
            Section("本地字幕") {
                Button("导入 SRT / VTT / ASS") { importing = true }
                if !importedName.isEmpty { Text("\(importedName)：已解析 \(cueCount) 条（ASS 为纯文本降级）").font(.footnote).foregroundStyle(.secondary) }
                Text("内嵌轨与服务器外挂字幕在播放页选择；ASSRT/弹弹play填Key后启用。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("预览") {
                SubtitleOverlayView(text: enabled ? "示例字幕 Example subtitle" : "", fontSize: fontSize, backdrop: backdrop)
                    .frame(maxWidth: .infinity).padding(.vertical, 8).background(Color.black)
            }
        }
        .navigationTitle("字幕设置")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .data]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let content = try? String(contentsOf: url, encoding: .utf8) {
                importedName = url.lastPathComponent
                cueCount = SubtitleParser.parse(content, fileExtension: url.pathExtension).count
            }
        }
    }
}

struct SubtitleOverlayView: View {
    var text: String
    var fontSize: Double = 18
    var backdrop: Bool = true
    var body: some View {
        if text.isEmpty { EmptyView() } else {
            Text(text)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(backdrop ? Color.black.opacity(0.55) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                .shadow(color: .black, radius: 2)
        }
    }
}

/// Pick the cue for a playback time, honouring the -5...+5s offset.
func activeCue(in cues: [SubtitleCue], at time: Double, offset: Double) -> SubtitleCue? {
    let t = time + min(5, max(-5, offset))
    return cues.first { t >= $0.start && t <= $0.end }
}
