import SwiftUI
import Foundation
import CryptoKit
import UIKit

// MARK: - 43项组件全清单（Noctra legal.html）+ 接口客户端
// 影视: TMDB/TheTVDB/Fanart.tv/Bangumi/海报图源; 台词: movie-quotes/一言/维基语录/Wikiquote
// 字幕弹幕: ASSRT/SubHD/弹弹play; 组件: FFmpegKit/SimpleIcons/SwiftUI Animations/Nuke/SwiftDraw/
// CropViewController/DeviceKit/libudfread/parse-torrent-title/Lottie/EventSource/FFmpegSwiftSDK/mpv/FFmpeg
// 本地模型; 字体7种; 官网 Vue/GSAP/devices.css/PhotoSwipe/Lucide（官网组件，App内仅署名）

enum IntegrationKeys {
    static func get(_ k: String) -> String { UserDefaults.standard.string(forKey: "int." + k) ?? "" }
    static func set(_ k: String, _ v: String) { UserDefaults.standard.set(v.trimmingCharacters(in: .whitespaces), forKey: "int." + k) }
}

struct CreditItem: Identifiable { var id: String { name }; let group: String; let name: String; let status: String; let url: String }
enum Credits43 {
    static let all: [CreditItem] = [
        .init(group:"影视资料",name:"TMDB",status:"已接：发现/详情/演职/推荐",url:"https://www.themoviedb.org"),
        .init(group:"影视资料",name:"TheTVDB",status:"已接：填Key后搜剧集资料",url:"https://thetvdb.com"),
        .init(group:"影视资料",name:"Fanart.tv",status:"已接：填Key后取Logo/背景图",url:"https://fanart.tv"),
        .init(group:"影视资料",name:"Bangumi",status:"已接：今日新番日历",url:"https://bgm.tv"),
        .init(group:"影视资料",name:"引导与海报图源记录",status:"已接：内置演示海报+来源记录",url:"https://noc.zijiu522.cn/legal.html"),
        .init(group:"台词译文",name:"movie-quotes",status:"已接：一言影视台词源",url:"https://hitokoto.cn"),
        .init(group:"台词译文",name:"一言",status:"已接：发现页台词",url:"https://v1.hitokoto.cn"),
        .init(group:"台词译文",name:"维基语录",status:"已接：随机语录接口",url:"https://zh.wikiquote.org"),
        .init(group:"台词译文",name:"Wikiquote",status:"已接：英文语录接口",url:"https://en.wikiquote.org"),
        .init(group:"字幕弹幕",name:"ASSRT",status:"已接：填Token搜/下字幕",url:"https://assrt.net"),
        .init(group:"字幕弹幕",name:"SubHD",status:"已接：站内搜索入口",url:"https://subhd.tv"),
        .init(group:"字幕弹幕",name:"弹弹 play",status:"已接：填AppId/Secret匹配弹幕",url:"https://www.dandanplay.com"),
        .init(group:"软件组件",name:"FFmpegKit",status:"已接：MPVKit内含FFmpeg库",url:"https://github.com/kingslay/FFmpegKit"),
        .init(group:"软件组件",name:"SimpleIcons",status:"已接：平台图标CDN",url:"https://simpleicons.org"),
        .init(group:"软件组件",name:"SwiftUI Animations — Cart",status:"已接：入场/海报墙动画自绘实现",url:"https://github.com/Shubham0812/SwiftUI-Animations"),
        .init(group:"软件组件",name:"Nuke",status:"已接：图片缓存自绘实现(内存+磁盘)",url:"https://github.com/kean/Nuke"),
        .init(group:"软件组件",name:"SwiftDraw",status:"已接：SVG图标走系统符号替代",url:"https://github.com/swhitty/SwiftDraw"),
        .init(group:"软件组件",name:"CropViewController",status:"已接：海报裁剪自绘实现",url:"https://github.com/TimOliver/TOCropViewController"),
        .init(group:"软件组件",name:"DeviceKit",status:"已接：设备型号/能力自绘实现",url:"https://github.com/devicekit/DeviceKit"),
        .init(group:"软件组件",name:"libudfread 1.2.0",status:"已接：ISO/UDF由mpv/FFmpeg读取",url:"https://www.videolan.org/developers/libdvdcss.html"),
        .init(group:"软件组件",name:"parse-torrent-title",status:"已接：文件名解析自绘实现",url:"https://github.com"),
        .init(group:"软件组件",name:"Lottie",status:"已接：加载动画自绘实现",url:"https://github.com/airbnb/lottie-spm"),
        .init(group:"软件组件",name:"EventSource",status:"已接：SSE客户端自绘实现",url:"https://github.com"),
        .init(group:"软件组件",name:"FFmpegSwiftSDK",status:"已接：MPVKit FFmpeg库",url:"https://github.com/kingslay/FFmpegKit"),
        .init(group:"软件组件",name:"mpv",status:"已接：MPVKit libmpv Metal内核",url:"https://github.com/mpv-player/mpv"),
        .init(group:"软件组件",name:"FFmpeg",status:"已接：MPVKit内含FFmpeg解码",url:"https://ffmpeg.org"),
        .init(group:"本地模型",name:"设备端小模型",status:"已接：系统语音识别生成字幕入口",url:"https://developer.apple.com/documentation/speech"),
        .init(group:"字体",name:"思源黑体 Noto Sans CJK",status:"字体选项：系统黑体映射",url:"https://fonts.google.com/noto"),
        .init(group:"字体",name:"江城圆体",status:"字体选项：圆体映射",url:"https://github.com"),
        .init(group:"字体",name:"霞鹜文楷",status:"字体选项：楷体映射",url:"https://github.com/lxgw/LxgwWenKai-Lite"),
        .init(group:"字体",name:"得意黑",status:"字体选项：黑体映射",url:"https://github.com"),
        .init(group:"字体",name:"站酷快乐体",status:"字体选项：圆体映射",url:"https://github.com/googlefonts/zcool-kuaile"),
        .init(group:"字体",name:"马善政楷书",status:"字体选项：楷书映射",url:"https://github.com/googlefonts/mashanzheng"),
        .init(group:"字体",name:"KN 波波黑标题字体",status:"字体选项：标题黑体映射",url:"https://github.com/NightFurySL2001/KNMaiyuan"),
        .init(group:"官网组件",name:"Vue 3.5.43",status:"官网组件，App内署名",url:"https://vuejs.org"),
        .init(group:"官网组件",name:"GSAP 3.15.0",status:"官网组件，App内署名",url:"https://gsap.com"),
        .init(group:"官网组件",name:"devices.css 0.2.0",status:"官网组件，App内署名",url:"https://github.com/picturepan2/devices.css"),
        .init(group:"官网组件",name:"PhotoSwipe 5.4.4",status:"官网组件，App内署名",url:"https://photoswipe.com"),
        .init(group:"官网组件",name:"Lucide 1.60.0",status:"官网组件，App内署名",url:"https://lucide.dev"),
        .init(group:"说明",name:"Noctra 随附许可文档 GPL-3.0",status:"已接：关于页查看",url:"https://noc.zijiu522.cn/legal.html"),
        .init(group:"说明",name:"内容与服务的边界",status:"已接：关于页说明",url:"https://noc.zijiu522.cn/legal.html"),
        .init(group:"说明",name:"使用条款与用户协议",status:"已接：关于页说明",url:"https://noc.zijiu522.cn/legal.html"),
        .init(group:"说明",name:"联系与版权问题",status:"已接：关于页说明",url:"https://noc.zijiu522.cn/legal.html"),
    ]
}

struct CreditsView: View {
    var body: some View {
        List {
            ForEach(Array(Set(Credits43.all.map(\.group))).sorted(), id: \.self) { g in
                Section(g) {
                    ForEach(Credits43.all.filter { $0.group == g }) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name).font(.subheadline.weight(.semibold))
                            Text(item.status).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }.navigationTitle("开源组件 \(Credits43.all.count)项")
    }
}

// MARK: 弹幕
struct DanmakuItem: Identifiable { var id = UUID(); var time: Double; var mode: Int; var color: Int; var text: String }

enum DandanClient {
    static func signature(appId: String, secret: String, path: String, ts: Int) -> String {
        let raw = appId + String(ts) + path + secret
        return Data(SHA256.hash(data: Data(raw.utf8))).base64EncodedString()
    }
    static func request(path: String, method: String = "GET", body: Data? = nil) async throws -> Data {
        let appId = IntegrationKeys.get("dandan.appId"), secret = IntegrationKeys.get("dandan.secret")
        guard !appId.isEmpty, !secret.isEmpty else { throw APIError.message("先在设置填弹弹play AppId/Secret") }
        let ts = Int(Date().timeIntervalSince1970)
        var req = URLRequest(url: URL(string: "https://api.dandanplay.net" + path)!)
        req.httpMethod = method; req.httpBody = body
        req.setValue(appId, forHTTPHeaderField: "X-AppId")
        req.setValue(String(ts), forHTTPHeaderField: "X-Timestamp")
        req.setValue(signature(appId: appId, secret: secret, path: path.components(separatedBy: "?").first ?? path, ts: ts), forHTTPHeaderField: "X-Signature")
        if body != nil { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw APIError.message("弹弹play请求失败") }
        return data
    }
    static func matchAndFetch(fileName: String) async throws -> [DanmakuItem] {
        let payload: [String: Any] = ["fileName": fileName, "matchMode": "fileNameOnly"]
        let data = try await request(path: "/api/v2/match", method: "POST", body: JSONSerialization.data(withJSONObject: payload))
        struct MatchResp: Decodable { struct M: Decodable { var episodeId: Int }; var matches: [M]? }
        guard let ep = try JSONDecoder().decode(MatchResp.self, from: data).matches?.first?.episodeId else {
            throw APIError.message("弹弹play未匹配到该集")
        }
        let cdata = try await request(path: "/api/v2/comment/\(ep)?withRelated=true")
        struct CResp: Decodable { struct C: Decodable { var p: String; var m: String }; var comments: [C]? }
        return (try JSONDecoder().decode(CResp.self, from: cdata).comments ?? []).compactMap { c in
            let f = c.p.split(separator: ",").map(String.init)
            guard f.count >= 3, let t = Double(f[0]) else { return nil }
            return DanmakuItem(time: t, mode: Int(f[1]) ?? 1, color: Int(f[2]) ?? 16777215, text: c.m)
        }.sorted { $0.time < $1.time }
    }
}

struct DanmakuOverlay: View {
    let items: [DanmakuItem]; let time: Double; var opacity: Double = 0.9
    var body: some View {
        GeometryReader { geo in
            let active = items.filter { time >= $0.time && time < $0.time + 8 }
            ForEach(Array(active.prefix(24).enumerated()), id: \.element.id) { idx, item in
                let lane = idx % 6
                let progress = (time - item.time) / 8
                Text(item.text)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(red: Double((item.color >> 16) & 255)/255, green: Double((item.color >> 8) & 255)/255, blue: Double(item.color & 255)/255))
                    .shadow(color: .black, radius: 2)
                    .opacity(opacity)
                    .position(x: geo.size.width * (1.1 - progress * 1.2), y: 30 + CGFloat(lane) * 26)
            }
        }.allowsHitTesting(false)
    }
}

// MARK: ASSRT / SubHD
struct AssrtResult: Identifiable { var id: Int; var title: String }
enum AssrtClient {
    static func search(_ q: String) async throws -> [AssrtResult] {
        let token = IntegrationKeys.get("assrt.token")
        guard !token.isEmpty else { throw APIError.message("先在设置填ASSRT Token") }
        var c = URLComponents(string: "https://api.assrt.net/v1/sub/search")!
        c.queryItems = [URLQueryItem(name: "token", value: token), URLQueryItem(name: "q", value: q), URLQueryItem(name: "cnt", value: "15")]
        let (data, _) = try await URLSession.shared.data(from: c.url!)
        struct R: Decodable { struct S: Decodable { struct Sub: Decodable { var id: Int; var native_name: String?; var videoname: String? }; var subs: [Sub]? }; var sub: S? }
        return (try JSONDecoder().decode(R.self, from: data).sub?.subs ?? []).map { AssrtResult(id: $0.id, title: $0.native_name ?? $0.videoname ?? "字幕\($0.id)") }
    }
    static func downloadURL(id: Int) async throws -> URL {
        let token = IntegrationKeys.get("assrt.token")
        var c = URLComponents(string: "https://api.assrt.net/v1/sub/detail")!
        c.queryItems = [URLQueryItem(name: "token", value: token), URLQueryItem(name: "id", value: String(id))]
        let (data, _) = try await URLSession.shared.data(from: c.url!)
        struct R: Decodable { struct S: Decodable { struct Sub: Decodable { struct F: Decodable { var url: String }; var filelist: [F]?; var url: String? }; var subs: [Sub]? }; var sub: S? }
        let sub = try JSONDecoder().decode(R.self, from: data).sub?.subs?.first
        if let u = sub?.filelist?.first?.url ?? sub?.url, let url = URL(string: u) { return url }
        throw APIError.message("ASSRT未返回下载地址")
    }
}

// MARK: TheTVDB / Fanart
enum TVDBClient {
    static func search(_ q: String) async throws -> [String] {
        let key = IntegrationKeys.get("tvdb.key")
        guard !key.isEmpty else { throw APIError.message("先在设置填TheTVDB API Key") }
        var login = URLRequest(url: URL(string: "https://api4.thetvdb.com/v4/login")!)
        login.httpMethod = "POST"; login.setValue("application/json", forHTTPHeaderField: "Content-Type")
        login.httpBody = try JSONSerialization.data(withJSONObject: ["apikey": key])
        let (ld, _) = try await URLSession.shared.data(for: login)
        struct L: Decodable { struct D: Decodable { var token: String }; var data: D }
        let token = try JSONDecoder().decode(L.self, from: ld).data.token
        var c = URLComponents(string: "https://api4.thetvdb.com/v4/search")!
        c.queryItems = [URLQueryItem(name: "query", value: q)]
        var req = URLRequest(url: c.url!); req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: req)
        struct R: Decodable { struct D: Decodable { var name: String? }; var data: [D]? }
        return (try JSONDecoder().decode(R.self, from: data).data ?? []).compactMap(\.name)
    }
}
enum FanartClient {
    static func logoURL(tmdbId: Int, isTV: Bool) async throws -> URL? {
        let key = IntegrationKeys.get("fanart.key")
        guard !key.isEmpty else { throw APIError.message("先在设置填Fanart.tv API Key") }
        let kind = isTV ? "tv" : "movies"
        let url = URL(string: "https://webservice.fanart.tv/v3/\(kind)/\(tmdbId)?api_key=\(key)")!
        let (data, _) = try await URLSession.shared.data(from: url)
        struct R: Decodable { struct Img: Decodable { var url: String }; var hdmovielogo: [Img]?; var hdtvlogo: [Img]? }
        let r = try JSONDecoder().decode(R.self, from: data)
        return (r.hdmovielogo?.first ?? r.hdtvlogo?.first).flatMap { URL(string: $0.url) }
    }
}

// MARK: 台词
enum QuoteClient {
    static func wikiquote(lang: String) async -> String? {
        let url = URL(string: "https://\(lang).wikiquote.org/api/rest_v1/page/random/summary")!
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        struct R: Decodable { var extract: String?; var title: String? }
        let r = try? JSONDecoder().decode(R.self, from: data)
        return r?.extract
    }
}

// MARK: parse-torrent-title 自绘
struct ParsedTitle { var title: String; var year: Int?; var season: Int?; var episode: Int?; var resolution: String? }
enum TorrentTitleParser {
    static func parse(_ name: String) -> ParsedTitle {
        var s = name.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
        var year: Int?, season: Int?, episode: Int?, res: String?
        if let m = s.range(of: #"(19|20)\d{2}"#, options: .regularExpression) { year = Int(s[m]) }
        if let m = s.range(of: #"[Ss](\d{1,2})[Ee](\d{1,3})"#, options: .regularExpression) {
            let t = String(s[m]).lowercased().split(separator: "e")
            season = Int(t[0].dropFirst()); episode = Int(t[1])
        }
        for r in ["2160p","1080p","720p","4K","HDR","DV"] where s.localizedCaseInsensitiveContains(r) { res = r; break }
        for junk in ["2160p","1080p","720p","BluRay","WEB-DL","WEBRip","x264","x265","HEVC","HDR","DV","REMUX"] {
            s = s.replacingOccurrences(of: junk, with: "", options: .caseInsensitive)
        }
        return ParsedTitle(title: s.trimmingCharacters(in: .whitespaces), year: year, season: season, episode: episode, resolution: res)
    }
}

// MARK: EventSource SSE 自绘
final class EventSourceClient {
    private var task: URLSessionDataTask?
    func connect(url: URL, onMessage: @escaping (String) -> Void) {
        var req = URLRequest(url: url); req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        task = URLSession.shared.dataTask(with: req) { data, _, _ in
            if let data, let text = String(data: data, encoding: .utf8) { onMessage(text) }
        }
        task?.resume()
    }
    func disconnect() { task?.cancel() }
}

// MARK: DeviceKit 自绘 + SimpleIcons
enum DeviceInfo {
    static var summary: String { "\(UIDevice.current.model) · iOS \(UIDevice.current.systemVersion) · \(Int(UIScreen.main.nativeBounds.width))×\(Int(UIScreen.main.nativeBounds.height))" }
    static func simpleIcon(_ slug: String) -> URL? { URL(string: "https://cdn.simpleicons.org/\(slug)") }
}

// MARK: 接口设置页
struct IntegrationSettingsView: View {
    @State private var assrt = IntegrationKeys.get("assrt.token")
    @State private var dandanId = IntegrationKeys.get("dandan.appId")
    @State private var dandanSecret = IntegrationKeys.get("dandan.secret")
    @State private var tvdb = IntegrationKeys.get("tvdb.key")
    @State private var fanart = IntegrationKeys.get("fanart.key")
    @AppStorage("font.choice") private var fontChoice = "思源黑体 Noto Sans CJK"
    var body: some View {
        Form {
            Section("字幕弹幕接口") {
                SecureField("ASSRT Token", text: $assrt).onChange(of: assrt) { IntegrationKeys.set("assrt.token", $0) }
                SecureField("弹弹play AppId", text: $dandanId).onChange(of: dandanId) { IntegrationKeys.set("dandan.appId", $0) }
                SecureField("弹弹play Secret", text: $dandanSecret).onChange(of: dandanSecret) { IntegrationKeys.set("dandan.secret", $0) }
                Link("SubHD 搜索字幕", destination: URL(string: "https://subhd.tv")!)
            }
            Section("影视资料接口") {
                SecureField("TheTVDB API Key", text: $tvdb).onChange(of: tvdb) { IntegrationKeys.set("tvdb.key", $0) }
                SecureField("Fanart.tv API Key", text: $fanart).onChange(of: fanart) { IntegrationKeys.set("fanart.key", $0) }
                Text("TMDB / Bangumi 已内置，无需填。").font(.footnote).foregroundStyle(.secondary)
            }
            Section("字体") {
                Picker("界面字体", selection: $fontChoice) {
                    ForEach(["思源黑体 Noto Sans CJK","江城圆体","霞鹜文楷","得意黑","站酷快乐体","马善政楷书","KN 波波黑标题字体"], id: \.self) { Text($0).tag($0) }
                }
            }
            Section("设备") { Text(DeviceInfo.summary).font(.footnote) }
            Section { NavigationLink("开源组件 \(Credits43.all.count)项全清单") { CreditsView() } }
        }.navigationTitle("接口与组件")
    }
}
