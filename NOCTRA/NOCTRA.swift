import SwiftUI
import AVKit
import AVFoundation
import Security
import UIKit

@main
struct NoctraApp: App {
    @StateObject private var store = AppStore()
    var body: some Scene { WindowGroup { RootView().environmentObject(store) } }
}

struct ServerProfile: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var baseURL: String
    var userID: String
    var username: String
}

struct MediaItem: Codable, Identifiable, Hashable {
    var Id: String
    var Name: String
    var mediaType: String?
    var Overview: String?
    var RunTimeTicks: Int64?
    var ImageTags: [String:String]?
    var UserData: UserData?
    var ProductionYear: Int?
    var CommunityRating: Double?
    var IndexNumber: Int?
    var ParentIndexNumber: Int?
    var SeriesId: String?
    var ProviderIds: [String:String]?
    var PremiereDate: String?
    enum CodingKeys: String, CodingKey {
        case Id, Name, Overview, RunTimeTicks, ImageTags, UserData, ProductionYear
        case CommunityRating, IndexNumber, ParentIndexNumber, SeriesId, ProviderIds, PremiereDate
        case mediaType = "Type"
    }
    var hasTMDBMetadata: Bool { ProviderIds?.keys.contains { $0.lowercased() == "tmdb" } ?? false }
    var id: String { Id }
    struct UserData: Codable, Hashable { var PlaybackPositionTicks: Int64?; var Played: Bool? }
}
struct ItemsResponse: Codable { var Items: [MediaItem]? }

@MainActor
final class AppStore: ObservableObject {
    @Published var servers: [ServerProfile] = []
    @Published var active: ServerProfile?
    @Published var items: [MediaItem] = []
    @Published var resume: [MediaItem] = []
    @Published var selected: MediaItem?
    @Published var status = ""
    @Published var token = ""
    @Published var user = ""
    @Published var password = ""
    @Published var baseURL = ""
    @Published var serverName = ""
    @Published var isLoading = false
    private let keychain = TokenVault()
    init() {
        servers = (try? JSONDecoder().decode([ServerProfile].self, from: UserDefaults.standard.data(forKey:"servers") ?? Data())) ?? []
        if let s = servers.first { activate(s) }
    }
    func activate(_ server: ServerProfile) { if active?.id != server.id { items=[];resume=[];status="" }; active=server; token=keychain.read(server.id) ?? "" }
    func connect() async {
        isLoading=true;status="正在连接 Emby…"
        do {
            let base = try normalized(baseURL)
            let device = UIDevice.current
            let payload: [String:Any] = ["Username":user,"Pw":password]
            let authURL=try makeURL(base:base,path:"Users/AuthenticateByName")
            var req = URLRequest(url:authURL); req.httpMethod="POST"
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
            req.setValue("MediaBrowser Client=\"NOCTRA\", Device=\"\(device.model)\", DeviceId=\"\(deviceID)\", Version=\"1.0\"",forHTTPHeaderField:"X-Emby-Authorization")
            req.httpBody = try JSONSerialization.data(withJSONObject:payload)
            let (data,response)=try await URLSession.shared.data(for:req)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw APIError.message("认证失败，请检查地址、用户名和密码。") }
            let auth=try JSONDecoder().decode(AuthResponse.self,from:data)
            guard let userID=auth.User?.Id,let accessToken=auth.AccessToken,!userID.isEmpty,!accessToken.isEmpty else {throw APIError.message("Emby 返回了缺失的用户或令牌信息")}
            let profile=ServerProfile(id:base.absoluteString+"|"+userID,name:serverName.isEmpty ? base.host ?? "Emby" : serverName,baseURL:base.absoluteString,userID:userID,username:user)
            keychain.save(accessToken,for:profile.id)
            if let i=servers.firstIndex(where:{$0.id==profile.id}) { servers[i]=profile } else { servers.append(profile) }
            active=profile;token=accessToken;password="";persist();status="连接成功";isLoading=false
            await loadHome()
        } catch { status=error.localizedDescription;isLoading=false }
    }
    func libraries() async throws -> [MediaItem] {
        let response:ItemsResponse=try await get("Users/\(active?.userID ?? "")/Views",query:[:])
        return response.Items ?? []
    }
    func libraryItems(_ id:String,start:Int) async throws -> [MediaItem] {
        let fields="Overview,PrimaryImageAspectRatio,ImageTags,UserData,MediaSources,ProductionYear,CommunityRating,RunTimeTicks,ProviderIds"
        let response:ItemsResponse=try await get("Users/\(active?.userID ?? "")/Items",query:["ParentId":id,"Recursive":"true","Fields":fields,"StartIndex":String(start),"Limit":"40","SortBy":"DateCreated,SortName","SortOrder":"Descending"])
        return response.Items ?? []
    }
    func seasons(_ seriesID:String) async throws -> [MediaItem] {
        let response:ItemsResponse=try await get("Shows/\(seriesID)/Seasons",query:["UserId":active?.userID ?? "","Fields":"Overview,UserData,ImageTags,RunTimeTicks,ProviderIds","SortBy":"IndexNumber"])
        return response.Items ?? []
    }
    func episodes(seriesID:String,seasonID:String) async throws -> [MediaItem] {
        let response:ItemsResponse=try await get("Shows/\(seriesID)/Episodes",query:["UserId":active?.userID ?? "","SeasonId":seasonID,"Fields":"Overview,UserData,MediaSources,ImageTags,RunTimeTicks,PremiereDate,CommunityRating,ProviderIds","SortBy":"IndexNumber"])
        return response.Items ?? []
    }
    /// PlaybackInfo without starting a session: used by the detail page for quality caps and media facts.
    func mediaSources(_ item:MediaItem) async -> [PlaybackResponse.Source] {
        guard let s=active, !token.isEmpty else { return [] }
        do {
            let url=try endpoint("Items/\(item.Id)/PlaybackInfo",query:["UserId":s.userID])
            var req=URLRequest(url:url); req.httpMethod="POST"
            req.setValue(authHeader,forHTTPHeaderField:"X-Emby-Authorization")
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
            req.httpBody=try JSONSerialization.data(withJSONObject:["UserId":s.userID])
            let (data,response)=try await URLSession.shared.data(for:req)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            return try JSONDecoder().decode(PlaybackResponse.self,from:data).MediaSources ?? []
        } catch { return [] }
    }
    func findByTMDB(_ tmdbID: Int, mediaType: String) async -> MediaItem? {
        guard let s = active, !token.isEmpty else { return nil }
        let fields = "Overview,PrimaryImageAspectRatio,ImageTags,UserData,MediaSources,ProductionYear,CommunityRating,RunTimeTicks,ProviderIds"
        let types = mediaType == "tv" ? "Series" : "Movie"
        if let response: ItemsResponse = try? await get("Users/\(s.userID)/Items", query: [
            "AnyProviderIdEquals": "Tmdb.\(tmdbID)",
            "IncludeItemTypes": types,
            "Recursive": "true",
            "Fields": fields,
            "Limit": "5"
        ]), let match = response.Items?.first {
            return match
        }
        return nil
    }
    func removeServers(_ offsets:IndexSet) {
        let removed=offsets.map{servers[$0]}
        for server in removed {keychain.delete(server.id)}
        servers.remove(atOffsets:offsets)
        if let current=active,removed.contains(where:{$0.id==current.id}) {active=nil;token="";items=[];resume=[]}
        persist()
    }
    func loadHome() async {
        guard let s=active, !token.isEmpty else { items=[];resume=[];status="";return }
        status="正在加载你的媒体库…"
        let fields="Overview,ImageTags,UserData,ProductionYear,CommunityRating,RunTimeTicks,ProviderIds"
        var latestItems:[MediaItem]=[]
        var loadError=""
        do {
            let response:ItemsResponse=try await get("Users/\(s.userID)/Items",query:["SortBy":"DateCreated,SortName","SortOrder":"Descending","Limit":"24","Recursive":"true","IncludeItemTypes":"Movie,Series","Fields":fields])
            latestItems=response.Items ?? []
        } catch { loadError=error.localizedDescription }
        var resumeItems:[MediaItem]=[]
        do {
            let response:ItemsResponse=try await get("Users/\(s.userID)/Items/Resume",query:["Limit":"20","MediaTypes":"Video","Fields":fields])
            resumeItems=response.Items ?? []
        } catch { if loadError.isEmpty { loadError=error.localizedDescription } }
        if latestItems.isEmpty {
            do {
                let views=try await libraries()
                for library in views.prefix(8) {
                    latestItems += (try? await libraryItems(library.Id,start:0)) ?? []
                    if latestItems.count >= 24 { break }
                }
            } catch { if loadError.isEmpty { loadError=error.localizedDescription } }
        }
        guard !Task.isCancelled, active?.id == s.id else { return }
        var seen=Set<String>()
        items=Array(latestItems.filter{seen.insert($0.Id).inserted}.prefix(24))
        resume=resumeItems
        status=(items.isEmpty && resume.isEmpty) ? (loadError.isEmpty ? "Emby 已连接，但媒体库暂时没有可展示的影片。" : loadError) : ""
    }
    func children(_ item: MediaItem) async -> [MediaItem] {
        guard let s=active else { return [] }
        do { let r: ItemsResponse = try await get("Users/\(s.userID)/Items/\(item.Id)/Children",query:["SortBy":"ParentIndexNumber,IndexNumber","Fields":"Overview,MediaSources,UserData"]); return r.Items ?? [] } catch { return [] }
    }
    func playback(_ item: MediaItem, forceTranscode:Bool=false) async throws -> PlaybackPlan {
        guard let s=active else { throw APIError.message("尚未连接服务器") }
        let url=try endpoint("Items/\(item.Id)/PlaybackInfo",query:["UserId":s.userID])
        var req=URLRequest(url:url); req.httpMethod="POST"; req.setValue(authHeader,forHTTPHeaderField:"X-Emby-Authorization"); req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        var caps=DeviceCapabilities.playbackRequest(userID:s.userID,ticks:item.UserData?.PlaybackPositionTicks ?? 0,forceTranscode:forceTranscode)
        caps["IsPlayback"]=true
        req.httpBody=try JSONSerialization.data(withJSONObject:caps)
        let (data,response)=try await URLSession.shared.data(for:req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw APIError.message("Emby 播放协商失败") }
        let result=try JSONDecoder().decode(PlaybackResponse.self,from:data)
        guard let sources=result.MediaSources,!sources.isEmpty else { throw APIError.message("服务器未返回可播放媒体源：\(result.ErrorCode ?? "未知错误")") }
        let source = (!forceTranscode ? sources.first(where:{$0.SupportsDirectPlay == true && DeviceCapabilities.nativeContainer($0.Container)}) : nil)
            ?? sources.first(where:{$0.TranscodingUrl != nil || $0.DirectStreamUrl != nil}) ?? sources[0]
        let selection=try StreamSelection.select(source:source,forceTranscode:forceTranscode)
        let stream:URL
        if selection.original {
            stream=try endpoint("Videos/\(item.Id)/stream",query:["Static":"true","MediaSourceId":source.Id ?? ""])
        } else {
            stream=try resolveStream(selection.path ?? "")
        }
        let final=try authorizedURL(stream.absoluteString)
        return PlaybackPlan(url:final,mode:selection.mode,ticks:item.UserData?.PlaybackPositionTicks ?? 0,duration:item.RunTimeTicks ?? 0,item:item,sessionID:result.PlaySessionId ?? "",sourceID:source.Id ?? "",playMethod:selection.playMethod,server:s,credential:token)
    }
    func report(_ plan:PlaybackPlan,position:Double,event:String="Progress",paused:Bool=false) async throws {
        guard position.isFinite else { return }
        let body:[String:Any]=["ItemId":plan.item.Id,"MediaSourceId":plan.sourceID,"PositionTicks":Int64(max(0,position)*10_000_000),"PlaySessionId":plan.sessionID,"IsPaused":paused,"CanSeek":true,"PlayMethod":plan.playMethod]
        let endpointSuffix:String
        switch event {case "Progress":endpointSuffix="Progress";case "Stopped":endpointSuffix="Stopped";case "Start":endpointSuffix="Start";default:endpointSuffix="Progress"}
        var r=URLRequest(url:try makeURL(base:URL(string:plan.server.baseURL)!,path:"Sessions/Playing/"+endpointSuffix))
        r.httpMethod="POST"; r.setValue(authorization(token:plan.credential),forHTTPHeaderField:"X-Emby-Authorization");r.setValue("application/json",forHTTPHeaderField:"Content-Type")
        r.httpBody=try JSONSerialization.data(withJSONObject:body)
        let (_,response)=try await URLSession.shared.data(for:r)
        guard let http=response as? HTTPURLResponse,(200..<300).contains(http.statusCode) else {throw APIError.message("播放进度上报失败")}
    }
    func stopTranscoding(_ plan:PlaybackPlan) async {
        guard !plan.sessionID.isEmpty,let base=URL(string:plan.server.baseURL) else{return}
        var c=URLComponents(url:(try? makeURL(base:base,path:"Videos/ActiveEncodings")) ?? base,resolvingAgainstBaseURL:false)!
        c.queryItems=[URLQueryItem(name:"DeviceId",value:deviceID),URLQueryItem(name:"PlaySessionId",value:plan.sessionID)]
        var r=URLRequest(url:c.url!);r.httpMethod="DELETE";r.setValue(authorization(token:plan.credential),forHTTPHeaderField:"X-Emby-Authorization")
        _=try? await URLSession.shared.data(for:r)
    }
    private func resolveStream(_ path:String)throws->URL {
        guard let s=active,let base=URL(string:s.baseURL),!path.isEmpty else {throw APIError.message("Emby 未提供兼容的流地址")}
        if let absolute=URL(string:path),absolute.scheme != nil {
            guard ["http","https"].contains(absolute.scheme?.lowercased() ?? ""),absolute.host?.lowercased()==base.host?.lowercased(),absolute.port==base.port,absolute.scheme==base.scheme else {throw APIError.message("Emby 返回了跨来源媒体地址。为保护令牌，已拒绝携带凭证访问。")}
            return absolute
        }
        if path.hasPrefix("/") {guard let u=URL(string:path,relativeTo:base)?.absoluteURL else {throw APIError.message("无效流地址")};return u}
        guard let u=URL(string:path,relativeTo:base.appendingPathComponent("/"))?.absoluteURL else {throw APIError.message("无效流地址")}; return u
    }
    func imageURL(_ item:MediaItem) -> URL? { guard let tag=item.ImageTags?["Primary"] else{return nil}; return try? endpoint("Items/\(item.Id)/Images/Primary",query:["tag":tag,"maxWidth":"800"]) }
    /// Image URL carrying the token as a query item so the shared DCachedImage loader can fetch it.
    func publicImageURL(_ item:MediaItem,width:Int=640) -> URL? {
        guard !token.isEmpty, let tag=item.ImageTags?["Primary"], !tag.isEmpty else { return nil }
        return try? endpoint("Items/\(item.Id)/Images/Primary",query:["tag":tag,"maxWidth":"\(width)","api_key":token])
    }
    private var deviceID:String { UIDevice.current.identifierForVendor?.uuidString ?? "noctra-ios" }
    private func authorization(token:String)->String { "MediaBrowser Token=\"\(token)\", Client=\"NOCTRA\", Device=\"iOS\", DeviceId=\"\(deviceID)\", Version=\"1.0\"" }
    private var authHeader:String { authorization(token:token) }
    private func normalized(_ value:String)throws->URL { guard let u=URL(string:value.trimmingCharacters(in:.whitespacesAndNewlines)),["http","https"].contains(u.scheme?.lowercased() ?? ""),u.host != nil else { throw APIError.message("请输入有效的 http(s) 服务器地址") }; return u }
    private func makeURL(base origin:URL,path:String,query:[String:String]=[:])throws->URL {
        var base=origin
        let tail=base.path.lowercased()
        if tail.hasSuffix("/web/index.html") || tail.hasSuffix("/web/index.htm") {base.deleteLastPathComponent();base.deleteLastPathComponent()}
        else if tail.hasSuffix("/web") || tail.hasSuffix("/emby") {base.deleteLastPathComponent()}
        let prefix=base.path.trimmingCharacters(in:CharacterSet(charactersIn:"/"))
        var url=base
        if !prefix.lowercased().hasSuffix("emby"){url.appendPathComponent("emby")}
        for part in path.split(separator:"/"){url.appendPathComponent(String(part))}
        if !query.isEmpty {var c=URLComponents(url:url,resolvingAgainstBaseURL:false)!;c.queryItems=query.map{URLQueryItem(name:$0.key,value:$0.value)};url=c.url!}
        return url
    }
    private func endpoint(_ path:String,query:[String:String]=[:])throws->URL {
        guard let s=active,let origin=URL(string:s.baseURL) else { throw APIError.message("未连接服务器") }
        return try makeURL(base:origin,path:path,query:query)
    }
    private func authorizedURL(_ string:String)throws->URL {
        guard var c=URLComponents(string:string) else { throw APIError.message("无效播放地址") }
        var q=c.queryItems ?? []
        guard !q.contains(where:{$0.name.lowercased()=="api_key"}) else {guard let u=c.url else{throw APIError.message("无效播放地址")};return u}
        q.append(URLQueryItem(name:"api_key",value:token));c.queryItems=q
        guard let u=c.url else { throw APIError.message("无效播放地址") };return u
    }
    private func get<T:Decodable>(_ path:String,query:[String:String]) async throws->T { var r=URLRequest(url:try endpoint(path,query:query)); r.setValue(authHeader,forHTTPHeaderField:"X-Emby-Authorization"); let (d,res)=try await URLSession.shared.data(for:r); guard (res as? HTTPURLResponse)?.statusCode == 200 else { throw APIError.message("Emby 请求失败") }; return try JSONDecoder().decode(T.self,from:d) }
    private func persist(){ UserDefaults.standard.set(try? JSONEncoder().encode(servers),forKey:"servers") }
}
struct AuthResponse:Decodable { var AccessToken:String?; var User:User?; struct User:Decodable { var Id:String? } }
struct PlaybackResponse:Decodable {
 var MediaSources:[Source]?
 var PlaySessionId:String?
 var ErrorCode:String?
 struct Source:Decodable {
   var Id:String?; var Path:String?; var Container:String?; var SupportsDirectPlay:Bool?; var SupportsDirectStream:Bool?; var SupportsTranscoding:Bool?
   var DirectStreamUrl:String?; var TranscodingUrl:String?
   var Name:String?; var Size:Int64?; var BitRate:Int?; var RunTimeTicks:Int64?
   var MediaStreams:[MediaStream]?
 }
 struct MediaStream:Decodable {
   var StreamType:String?; var Codec:String?; var Language:String?; var DisplayTitle:String?; var Title:String?
   var Width:Int?; var Height:Int?; var BitRate:Int?; var FrameRate:Double?; var Channels:Int?; var ChannelLayout:String?
   var VideoRange:String?; var ColorSpace:String?; var ColorPrimaries:String?; var ColorTransfer:String?; var BitDepth:Int?
   var Profile:String?; var IsDefault:Bool?; var SampleRate:Int?
   enum CodingKeys:String,CodingKey { case StreamType = "Type" }
 }
}
struct PlaybackPlan {
 var url:URL;var mode:String;var ticks:Int64;var duration:Int64;var item:MediaItem;var sessionID:String;var sourceID:String;var playMethod:String
 var server:ServerProfile;var credential:String
}
enum APIError:LocalizedError { case message(String); var errorDescription:String? { if case .message(let s)=self{return s}; return nil } }

final class TokenVault {
    func save(_ token:String,for key:String) { let data=Data(token.utf8); let query:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"NOCTRA.Emby.Token",kSecAttrAccount as String:key]; SecItemDelete(query as CFDictionary); var q=query; q[kSecValueData as String]=data; SecItemAdd(q as CFDictionary,nil) }
    func read(_ key:String)->String? { let q:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"NOCTRA.Emby.Token",kSecAttrAccount as String:key,kSecReturnData as String:true,kSecMatchLimit as String:kSecMatchLimitOne]; var value:CFTypeRef?; guard SecItemCopyMatching(q as CFDictionary,&value)==errSecSuccess,let d=value as? Data else{return nil}; return String(data:d,encoding:.utf8) }
    func delete(_ key:String){SecItemDelete([kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"NOCTRA.Emby.Token",kSecAttrAccount as String:key] as CFDictionary)}
}

struct RootView:View {
 @AppStorage("onboardingSixPagesDone") private var onboardingDone=false
 @State private var tab=0
 @State private var showingSearch=false
 @State private var showingAddServer=false
 @State private var splashDone=false
 private let titles=["发现","媒体库","服务器","设置"]
 private let symbols=["sparkles","square.grid.2x2","server.rack","slider.horizontal.3"]
 var body:some View {
   Group {
     if !splashDone { SplashView { splashDone=true } }
     else if !onboardingDone { OnboardingView { onboardingDone=true } }
     else {
       Group {
           switch tab {
           case 0: DiscoverDashboardView()
           case 1: LibrariesView()
           case 2: ServersView()
           default: SettingsView()
           }
         }
         .safeAreaInset(edge:.bottom,spacing:0) {
         HStack(spacing:10) {
           HStack(spacing:2) {
             ForEach(0..<4,id:\.self) { index in
               Button {
                 lightHaptic()
                 withAnimation(.easeInOut(duration:0.18)) { tab=index }
               } label: {
                 VStack(spacing:4) {
                   Image(systemName:symbols[index]).font(.system(size:16,weight:tab == index ? .semibold : .regular))
                   Text(titles[index]).font(.system(size:10,weight:tab == index ? .semibold : .regular))
                 }.foregroundStyle(tab == index ? Color.black : Color.secondary)
                   .frame(maxWidth:.infinity).frame(height:52)
                   .background(tab == index ? Color.black.opacity(0.07) : Color.clear,in:Capsule())
               }.buttonStyle(.plain)
             }
           }.padding(5).background(.regularMaterial,in:Capsule()).overlay(Capsule().stroke(Color.black.opacity(0.06),lineWidth:1)).shadow(color:.black.opacity(0.12),radius:16,y:6)
           Button {
             lightHaptic()
             if tab == 2 { showingAddServer=true } else { showingSearch=true }
           } label: {
             Image(systemName: tab == 2 ? "plus" : "magnifyingglass").font(.system(size:18,weight:.semibold)).foregroundStyle(.black)
               .frame(width:54,height:54).background(.regularMaterial,in:Circle()).overlay(Circle().stroke(Color.black.opacity(0.06),lineWidth:1)).shadow(color:.black.opacity(0.12),radius:16,y:6)
           }.buttonStyle(.plain).accessibilityLabel(tab == 2 ? "添加服务器或资源库" : "搜索")
         }.padding(.horizontal,18).padding(.bottom,8)
       }
       .sheet(isPresented:$showingSearch){SearchView()}
       .sheet(isPresented:$showingAddServer){ServerAddSheet()}
     }
   }.preferredColorScheme(.light)
 }
 private func lightHaptic() { UIImpactFeedbackGenerator(style:.light).impactOccurred() }
}
struct ServerAddSheet: View {
 @EnvironmentObject private var store: AppStore
 @Environment(\.dismiss) private var dismiss
 var body: some View {
   NavigationStack {
     Form {
       Section("连接信息") {
         TextField("服务器名称（可选）", text: $store.serverName)
           .textInputAutocapitalization(.words)
         TextField("服务器地址", text: $store.baseURL)
           .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
         TextField("用户名", text: $store.user)
           .textInputAutocapitalization(.never).autocorrectionDisabled()
         SecureField("密码", text: $store.password)
       }
       Section {
         Button {
           Task {
             await store.connect()
             if store.status == "连接成功" { dismiss() }
           }
         } label: {
           HStack { Spacer(); if store.isLoading { ProgressView().padding(.trailing, 6) }; Text(store.isLoading ? "正在连接…" : "连接并添加服务器").fontWeight(.semibold); Spacer() }
         }.disabled(store.isLoading || store.baseURL.isEmpty || store.user.isEmpty || store.password.isEmpty)
       }
       if !store.status.isEmpty { Section { Text(store.status).font(.footnote).foregroundStyle(store.status == "连接成功" ? Color.green : Color.secondary) } }
     }
     .navigationTitle("添加服务器或资源库")
     .navigationBarTitleDisplayMode(.inline)
     .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("取消") { dismiss() } } }
   }
   .preferredColorScheme(.light)
 }
}
struct SearchView:View {
 @EnvironmentObject var store:AppStore
 @Environment(\.dismiss) private var dismiss
 @State private var query=""
 private var results:[MediaItem] { let all=store.items+store.resume; guard !query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{return all};return all.filter{$0.Name.localizedCaseInsensitiveContains(query)} }
 var body:some View { NavigationStack { List {
   if results.isEmpty { VStack(spacing:12) { Image(systemName:"magnifyingglass").font(.largeTitle).foregroundStyle(.secondary); Text(query.isEmpty ? "搜索媒体" : "没有匹配结果").font(.headline); Text(query.isEmpty ? "搜索已加载的 Emby 影片和剧集。" : "请尝试其他关键词，或先连接服务器并刷新发现页。").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center) }.frame(maxWidth:.infinity).padding(.vertical,50) }
   ForEach(results,id:\.Id){item in NavigationLink(destination:DetailView(item:item)){HStack{AuthenticatedPoster(item:item).frame(width:48,height:68).clipped().clipShape(RoundedRectangle(cornerRadius:6));Text(item.Name).foregroundStyle(.primary)}}}
 }.searchable(text:$query,prompt:"影片、剧集").navigationTitle("搜索").navigationBarTitleDisplayMode(.inline).toolbar{ToolbarItem(placement:.navigationBarTrailing){Button("完成"){dismiss()}}} } }
}

struct DiscoverView:View {
 @EnvironmentObject var store:AppStore
 var body:some View { NavigationStack { ScrollView { VStack(alignment:.leading,spacing:26) {
   if let hero=store.items.first { ZStack(alignment:.bottomLeading) { poster(hero).frame(height:440).clipped().overlay(LinearGradient(colors:[.clear,.black.opacity(0.9)],startPoint:.center,endPoint:.bottom)); VStack(alignment:.leading,spacing:10){Text("Fmao  /  FEATURED").font(.caption2.weight(.bold)).tracking(2).foregroundStyle(.orange); Text(hero.Name).font(.system(size:34,weight:.light,design:.serif)); Text(hero.Overview ?? "你的私人影像收藏").lineLimit(2).font(.subheadline).foregroundStyle(.black.opacity(0.68)); NavigationLink(value:hero){Label("查看作品",systemImage:"arrow.right").font(.subheadline.weight(.semibold)).padding(.top,8)} }.padding(22) }.clipShape(RoundedRectangle(cornerRadius:22)).padding(.horizontal,16) }
   if store.active == nil || (store.items.isEmpty && store.resume.isEmpty) {
     VStack(alignment:.leading,spacing:12){
       Text(store.active == nil ? "欢迎来到 Fmao":"影厅已连接").font(.title2.weight(.light))
       if store.active != nil && store.status == "正在加载你的媒体库…" { ProgressView("正在读取资源库与影片…").tint(.orange) }
       Text(store.active == nil ? "连接你自己的 Emby 服务器后，这里会出现真实媒体。现在也可以先探索应用。" : (store.status.isEmpty ? "正在从你的 Emby 资源库读取影片。" : store.status)).font(.subheadline).foregroundStyle(.black.opacity(0.62))
       NavigationLink(destination:ServersView()){Label(store.active == nil ? "前往服务器页面":"管理服务器与资源库",systemImage:"server.rack").padding(.vertical,8).foregroundStyle(.orange)}
     }.padding(20).frame(maxWidth:.infinity,alignment:.leading).background(.black.opacity(0.045),in:RoundedRectangle(cornerRadius:18)).padding(.horizontal,18)
   }
   shelf("继续观看",items:store.resume)
   shelf("最近加入",items:store.items)
   if store.items.contains(where:{$0.hasTMDBMetadata}) || store.resume.contains(where:{$0.hasTMDBMetadata}) {
     HStack(spacing:5){Text("影片資訊來源");Text("TheMovieDB").fontWeight(.semibold)}.font(.caption2).foregroundStyle(.secondary).padding(.horizontal,18).padding(.top,2)
   }
   if !store.status.isEmpty { Text(store.status).font(.caption).foregroundStyle(.orange).padding(.horizontal,18) }
 }.padding(.top,8) }.refreshable { await store.loadHome() }.background(Color.noctra).navigationTitle("Fmao").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement:.navigationBarTrailing){ NavigationLink(destination:ServersView()){Image(systemName:"plus.circle").foregroundStyle(.primary)} } }.navigationDestination(for:MediaItem.self){DetailView(item:$0)}.task(id:store.active?.id){await store.loadHome()} } }
 @ViewBuilder func poster(_ item:MediaItem)->some View { AuthenticatedPoster(item:item).frame(maxWidth:.infinity,maxHeight:.infinity).clipped() }
 func shelf(_ title:String,items:[MediaItem])->some View { VStack(alignment:.leading,spacing:12){ HStack{Text(title).font(.title3.weight(.semibold)); Spacer(); Image(systemName:"arrow.right").font(.caption).foregroundStyle(.secondary) }.padding(.horizontal,18); ScrollView(.horizontal,showsIndicators:false){HStack(spacing:12){ForEach(items){item in NavigationLink(value:item){VStack(alignment:.leading,spacing:7){poster(item).frame(width:144,height:205).clipShape(RoundedRectangle(cornerRadius:12));Text(item.Name).font(.caption.weight(.medium)).lineLimit(1).foregroundStyle(.primary); if let ticks=item.UserData?.PlaybackPositionTicks,let length=item.RunTimeTicks,length>0 {ProgressView(value:Double(ticks),total:Double(length)).tint(.orange)} }}}}.padding(.horizontal,18)} } }
}
struct DetailView:View {
 @EnvironmentObject var store:AppStore
 let item:MediaItem
 @State private var seasons:[MediaItem]=[]
 @State private var episodes:[MediaItem]=[]
 @State private var selectedSeason:String=""
 @State private var error=""
 @State private var loading=false
 var body:some View {
   ScrollView {
     VStack(alignment:.leading,spacing:20){
       ZStack(alignment:.bottomLeading){
         AuthenticatedPoster(item:item).frame(height:420).clipped()
         LinearGradient(colors:[.clear,.black],startPoint:.center,endPoint:.bottom)
         VStack(alignment:.leading,spacing:8){
           Text(item.mediaType?.uppercased() ?? "FEATURE").font(.caption).tracking(2).foregroundStyle(.orange)
           Text(item.Name).font(.largeTitle.weight(.light)).foregroundStyle(.white)
           Text([item.ProductionYear.map{String($0)},item.CommunityRating.map{String(format:"★ %.1f",$0)}].compactMap{$0}.joined(separator:"   ")).font(.subheadline).foregroundStyle(.white.opacity(0.85))
         }.padding(20)
       }.frame(height:420).clipped().clipShape(RoundedRectangle(cornerRadius:18))
       if item.mediaType != "Series" && item.mediaType != "Season" {
         NavigationLink(destination:PlaybackView(item:item)){
           Label((item.UserData?.PlaybackPositionTicks ?? 0)>0 ? "继续观看 · 断点续播":"立即播放",systemImage:"play.fill")
             .frame(maxWidth:.infinity).padding(15).background(.orange,in:RoundedRectangle(cornerRadius:13)).foregroundStyle(.black).fontWeight(.bold)
         }
         Text("画质优先原始流 · 进入播放前由 Emby 与 Apple 能力协商").font(.caption).foregroundStyle(.secondary)
       }
       if let overview=item.Overview,!overview.isEmpty {Text(overview).foregroundStyle(.black.opacity(0.72))}
       if !seasons.isEmpty {
         Picker("剧季",selection:$selectedSeason){ForEach(seasons){season in Text(season.Name).tag(season.Id)}}.pickerStyle(.menu)
         .onChange(of:selectedSeason){value in Task {await loadEpisodes(value)}}
       }
       if loading {ProgressView("正在读取剧集…")}
       ForEach(episodes){episode in
         NavigationLink(destination:DetailView(item:episode)){
           HStack(spacing:12){
             Text(String(format:"E%02d",episode.IndexNumber ?? 0)).font(.caption.monospacedDigit()).foregroundStyle(.orange)
             VStack(alignment:.leading,spacing:4){Text(episode.Name).foregroundStyle(.primary);if (episode.UserData?.PlaybackPositionTicks ?? 0)>0 {Text("继续观看").font(.caption2).foregroundStyle(.secondary)}}
             Spacer();Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
           }.padding(14).background(.black.opacity(0.055),in:RoundedRectangle(cornerRadius:12))
         }
       }
       if !error.isEmpty {Text(error).font(.footnote).foregroundStyle(.orange)}
     }.padding(18)
   }.background(Color.noctra).navigationBarTitleDisplayMode(.inline).task {await load()}
 }
 private func load() async {
   guard item.mediaType=="Series" || item.mediaType=="Season" else {return}
   loading=true
   do {
     if item.mediaType=="Series" {
       seasons=try await store.seasons(item.Id)
       if let first=seasons.first {selectedSeason=first.Id;await loadEpisodes(first.Id)}
     } else {episodes=try await store.episodes(seriesID:item.SeriesId ?? "",seasonID:item.Id)}
   }catch{self.error=error.localizedDescription}
   loading=false
 }
 private func loadEpisodes(_ seasonID:String) async {
   loading=true
   do {let result=try await store.episodes(seriesID:item.Id,seasonID:seasonID);if selectedSeason==seasonID{episodes=result;error=""}}catch let caught{self.error=caught.localizedDescription}
   loading=false
 }
}

struct PlaybackView:View {
 @EnvironmentObject var store:AppStore
 let item:MediaItem
 @StateObject private var engine=PlaybackEngine()
 @StateObject private var mpvCoord=MPVMetalPlayerView.Coordinator()
 @AppStorage("player.kernel") private var kernel="mpv"
 @State private var planURL:URL?
 @State private var modeText=""
 @State private var danmaku:[DanmakuItem]=[]
 @State private var showDanmaku=true
 @State private var mpvTime=0.0
 @State private var mpvDuration=0.0
 @State private var mpvPaused=false
 @State private var status=""
 @State private var assrtResults:[AssrtResult]=[]
 var body:some View {
   VStack(spacing:0){
     HStack{
       Picker("内核",selection:$kernel){Text("mpv/FFmpeg").tag("mpv");Text("AVPlayer").tag("av")}.pickerStyle(.segmented).frame(width:190)
       Spacer()
       Button(showDanmaku ? "弹幕开":"弹幕关"){showDanmaku.toggle()}.font(.caption)
       Menu("倍速"){ForEach([0.75,1.0,1.25,1.5,2.0],id:\.self){r in Button("\(r,specifier:"%.2g")×"){mpvCoord.player?.setRate(r);engine.setRate(Float(r))}}}
     }.padding(10).background(Color.black).foregroundStyle(.white)
     ZStack{
       Color.black
       if kernel=="mpv" {
         if let url=planURL {
           MPVMetalPlayerView(coordinator:mpvCoord).play(url)
             .onPropertyChange{_,name,data in
               if name=="time-pos" {mpvTime=data as? Double ?? mpvTime}
               if name=="duration" {mpvDuration=data as? Double ?? mpvDuration}
               if name=="pause" {mpvPaused=data as? Bool ?? mpvPaused}
             }
         } else { ProgressView("mpv协商原始流…").tint(.white) }
       } else if let player=engine.player { NativePlayerController(player:player) }
       else { ProgressView("正在协商画质…").tint(.white) }
       if showDanmaku && !danmaku.isEmpty { DanmakuOverlay(items:danmaku,time:mpvTime) }
     }
     .gesture(DragGesture(minimumDistance:30).onEnded{ v in
       if abs(v.translation.width)>abs(v.translation.height) { mpvCoord.player?.seekBy(v.translation.width>0 ? 10 : -10) }
       else if v.startLocation.x < 160 { UIScreen.main.brightness=max(0.05,min(1,UIScreen.main.brightness - v.translation.height/600)) }
     })
     .onTapGesture(count:2){ mpvCoord.player?.togglePause() }
     HStack(spacing:18){
       Button{mpvCoord.player?.seekBy(-10)}label:{Image(systemName:"gobackward.10")}
       Button{mpvCoord.player?.togglePause()}label:{Image(systemName:mpvPaused ? "play.fill":"pause.fill")}
       Button{mpvCoord.player?.seekBy(10)}label:{Image(systemName:"goforward.10")}
       Text("\(Int(mpvTime)/60):\(String(format:"%02d",Int(mpvTime)%60)) / \(Int(mpvDuration)/60):\(String(format:"%02d",Int(mpvDuration)%60))").font(.caption.monospacedDigit())
       Spacer()
       Button("音轨"){mpvCoord.player?.cycleAudio()}.font(.caption)
       Button("字幕轨"){mpvCoord.player?.cycleSubtitle()}.font(.caption)
     }.padding(12).background(Color.black).foregroundStyle(.white)
     if mpvDuration>0 { Slider(value:Binding(get:{mpvTime},set:{mpvCoord.player?.seek(to:$0)}),in:0...mpvDuration).padding(.horizontal,12).background(Color.black) }
     HStack{
       Button("加载弹幕"){Task{await loadDanmaku()}}.font(.caption)
       Button("ASSRT搜字幕"){Task{await searchAssrt()}}.font(.caption)
       Spacer(); Text(modeText).font(.caption2).foregroundStyle(.orange).lineLimit(1)
     }.padding(10).background(Color.black).foregroundStyle(.white)
     if !assrtResults.isEmpty {
       List(assrtResults){r in Button(r.title){Task{await loadAssrt(r)}}.font(.caption)}.frame(height:120)
     }
     if !status.isEmpty {Text(status).font(.caption).foregroundStyle(.orange).padding(8).background(Color.black)}
     if !engine.error.isEmpty {Text(engine.error).font(.caption).foregroundStyle(.orange).padding(8)}
   }.background(Color.black).navigationTitle(item.Name).navigationBarTitleDisplayMode(.inline)
   .task { await start() }
   .onDisappear { engine.stop(); mpvCoord.player?.pause() }
 }
 private func start() async {
   do {
     let plan=try await store.playback(item)
     planURL=plan.url; modeText="mpv/FFmpeg · "+plan.mode
     if plan.ticks>0 { try? await Task.sleep(nanoseconds:800_000_000); mpvCoord.player?.seek(to:Double(plan.ticks)/10_000_000) }
   } catch { status=error.localizedDescription; kernel="av"; await engine.start(item:item,store:store) }
   if kernel=="av" { await engine.start(item:item,store:store) }
 }
 private func loadDanmaku() async {
   do { danmaku=try await DandanClient.matchAndFetch(fileName:item.Name); status="弹幕 \(danmaku.count) 条" }
   catch { status=error.localizedDescription }
 }
 private func searchAssrt() async {
   do { assrtResults=try await AssrtClient.search(item.Name); status="ASSRT \(assrtResults.count) 个字幕，点一个加载" }
   catch { status=error.localizedDescription }
 }
 private func loadAssrt(_ r:AssrtResult) async {
   do { let u=try await AssrtClient.downloadURL(id:r.id); mpvCoord.player?.addSubtitle(u); status="字幕已加载：\(r.title)" }
   catch { status=error.localizedDescription }
 }
}

struct LibrariesView:View {
 @EnvironmentObject var store:AppStore
 @State private var libraries:[MediaItem]=[]
 @State private var error=""
 var body:some View {
   NavigationStack {
     ScrollView{VStack(alignment:.leading,spacing:20){
       Text("你的私人收藏").font(.largeTitle.weight(.light)).padding(.horizontal,18)
       ForEach(libraries){library in NavigationLink(destination:LibraryContentsView(library:library)){
         HStack{Image(systemName:"rectangle.stack.fill").font(.title2).foregroundStyle(.orange);Text(library.Name).font(.headline);Spacer();Image(systemName:"arrow.up.right")}.padding(24).background(.black.opacity(0.045),in:RoundedRectangle(cornerRadius:18))
       }.padding(.horizontal,18)}
       if store.active==nil {Text("连接服务器后，这里会列出 Emby 中的电影、剧集及其他媒体库。").foregroundStyle(.secondary).padding(18)}
       if !error.isEmpty {Text(error).foregroundStyle(.orange).padding(18)}
     }.padding(.top,20)}.background(Color.noctra).navigationTitle("媒体库").navigationBarTitleDisplayMode(.inline)
     .task(id:store.active?.id){guard store.active != nil else{return};do{libraries=try await store.libraries();error=""}catch{self.error=error.localizedDescription}}
   }
 }
}
struct LibraryContentsView:View {
 @EnvironmentObject var store:AppStore
 let library:MediaItem
 @State private var items:[MediaItem]=[]
 @State private var error=""
 @State private var loading=false
 @State private var hasMore=true
 var body:some View {
   ScrollView{
     LazyVGrid(columns:[GridItem(.adaptive(minimum:140),spacing:14)],spacing:22){
       ForEach(items){item in NavigationLink(destination:DetailView(item:item)){
         VStack(alignment:.leading,spacing:8){AuthenticatedPoster(item:item).frame(height:218).clipped().clipShape(RoundedRectangle(cornerRadius:12));Text(item.Name).font(.caption).lineLimit(1).foregroundStyle(.primary)}
       }}
     }.padding(18)
     if hasMore {Button(loading ? "读取中…":"载入更多"){Task{await load()}}.disabled(loading).padding()}
     if !error.isEmpty {Text(error).foregroundStyle(.orange).font(.caption).padding()}
   }.background(Color.noctra).navigationTitle(library.Name).task{if items.isEmpty{await load()}}
 }
 private func load() async {guard !loading else{return};loading=true;do{let batch=try await store.libraryItems(library.Id,start:items.count);let known=Set(items.map(\.Id));items.append(contentsOf:batch.filter{!known.contains($0.Id)});hasMore=batch.count==40;error=""}catch let caught{self.error=caught.localizedDescription};loading=false}
}

struct ServersView:View {
 @EnvironmentObject var store:AppStore
 var body:some View {
   NavigationStack{
     Form{
       Section("服务器管理"){
         Text("连接你的 Emby，唤醒私人影像收藏。").font(.headline)
         Text("连接表单始终在本页内；不会自动打开、弹出或要求首次强制登录。").font(.footnote).foregroundStyle(.secondary)
       }
       Section("添加 Emby 服务器"){
         TextField("https://emby.example.com（支持反代子路径）",text:$store.baseURL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
         TextField("显示名称（可选）",text:$store.serverName)
         TextField("用户名",text:$store.user).textInputAutocapitalization(.never).autocorrectionDisabled()
         SecureField("密码 · 不会保存",text:$store.password)
         if store.baseURL.lowercased().hasPrefix("http://"){Text("HTTP 不加密，密码与令牌可能被网络监听。建议配置 HTTPS。").font(.caption).foregroundStyle(.orange)}
         Button {Task{await store.connect()}} label:{HStack{Spacer();if store.isLoading{ProgressView()}else{Text("连接 Emby").fontWeight(.semibold)};Spacer()}}
           .disabled(store.isLoading || store.baseURL.isEmpty || store.user.isEmpty)
       }.disabled(store.isLoading)
       if !store.status.isEmpty {Section("连接状态"){Text(store.status).font(.footnote).foregroundStyle(.orange).textSelection(.enabled)}}
       if !store.servers.isEmpty {
         Section("已保存服务器 · 左滑移除"){
           ForEach(store.servers){server in
             Button {store.activate(server);Task{await store.loadHome()}} label:{
               HStack{VStack(alignment:.leading,spacing:6){Text(server.name).foregroundStyle(.primary);Text(server.baseURL).font(.caption).foregroundStyle(.secondary)};Spacer();if store.active?.id==server.id {Image(systemName:"checkmark.circle.fill").foregroundStyle(.orange)}}
             }
           }.onDelete{indices in store.removeServers(indices)}
         }
       }
       Section {Text("认证令牌只存 iOS Keychain；服务器列表只保存地址与用户标识，不含密码或令牌。不忽略 TLS 证书错误。")}
     }.scrollContentBackground(.hidden).background(Color.noctra).navigationTitle("服务器")
   }
 }
}
struct SettingsView:View {
 @State private var showingOnboarding=false
 @State private var tmdbKey=TMDBKeyVault.read()
 var body:some View {NavigationStack{List{
   Section("TMDB API") { SecureField("TMDB API Key",text:$tmdbKey).textInputAutocapitalization(.never).autocorrectionDisabled().onChange(of:tmdbKey){value in TMDBKeyVault.save(value)}; Text("内置 TMDB Key 已预填，也可在此替换；更改保存在此设备的 iOS Keychain。清空可停用 TMDB 推荐。内置值可从 App 提取，请留意使用额度。") .font(.footnote).foregroundStyle(.secondary) }
   Section("接口与组件"){NavigationLink("接口设置 · 43项组件清单"){IntegrationSettingsView()}}
   Section("播放"){LabeledContent("播放器",value:"mpv/FFmpeg + AVPlayer双内核");LabeledContent("画质协商",value:"Emby PlaybackInfo");LabeledContent("字幕与容器",value:"mpv libass ASS/SRT/VTT/PGS")}
   Section("格式说明"){Text("MKV、WebDAV、自定义协议或特定音轨未必能由 iOS AVFoundation 直接播放；播放能力取决于 Emby 暴露的流、容器与设备 profile。不兼容时由 Emby 重封装或转码，实际方式显示在播放器顶部。HDR / Dolby Vision 是否真正显示取决于 iOS 版本、硬件、AVFoundation 与原始片源 profile。无任何强制 HDR 标记。")}
   Section("引导"){Button("重看引导页"){showingOnboarding=true};Text("六页全屏引导使用内置演示海报，无需联网或连接 Emby。支持系统“减弱动态效果”。")}
   Section("服务器与字幕"){NavigationLink("添加 Jellyfin / Plex 服务器"){MultiServerAddView()};NavigationLink("字幕设置与本地字幕"){SubtitleSettingsView()};Text("Emby 在“服务器”页添加；Jellyfin/Plex 在此添加，令牌只存 Keychain，不存明文密码。在线字幕与弹幕源未查证前不自动启用。").font(.footnote).foregroundStyle(.secondary)}
   Section("关于"){Text("Fmao · 原生 iOS 客户端");Text("Bundle ID: org.fmao.player");Text("基于 AVFoundation 原生内核构建")}
 }.scrollContentBackground(.hidden).background(Color.noctra).navigationTitle("设置")}.fullScreenCover(isPresented:$showingOnboarding){OnboardingView { showingOnboarding=false }}}
}
extension Color { static let noctra=Color.white }

enum TMDBKeyVault {
 private static let service="NOCTRA.TMDB.APIKey", account="user-supplied", bundledFallback="226348f35f223ea73ae3c54ee112a0ae"
 static func read()->String { let q:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:account,kSecReturnData as String:true,kSecMatchLimit as String:kSecMatchLimitOne];var result:CFTypeRef?;guard SecItemCopyMatching(q as CFDictionary,&result)==errSecSuccess,let data=result as? Data else{return bundledFallback};return String(data:data,encoding:.utf8) ?? bundledFallback }
 static func save(_ value:String) { let q:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:account];SecItemDelete(q as CFDictionary);var item=q;item[kSecValueData as String]=Data(value.trimmingCharacters(in:.whitespacesAndNewlines).utf8);item[kSecAttrAccessible as String]=kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;SecItemAdd(item as CFDictionary,nil) }
}
