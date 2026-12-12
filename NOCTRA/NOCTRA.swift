import SwiftUI
import AVKit
import AVFoundation
import Security

@main
struct NoctraApp: App {
    @StateObject private var store = AppStore()
    var body: some Scene { WindowGroup { RootView().environmentObject(store).preferredColorScheme(.dark) } }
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
    enum CodingKeys: String, CodingKey {
        case Id, Name, Overview, RunTimeTicks, ImageTags, UserData, ProductionYear
        case CommunityRating, IndexNumber, ParentIndexNumber, SeriesId, ProviderIds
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
    func activate(_ server: ServerProfile) { active=server; token=keychain.read(server.id) ?? "" }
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
        let response:ItemsResponse=try await get("Shows/\(seriesID)/Seasons",query:["UserId":active?.userID ?? "","Fields":"Overview,UserData","SortBy":"IndexNumber"])
        return response.Items ?? []
    }
    func episodes(seriesID:String,seasonID:String) async throws -> [MediaItem] {
        let response:ItemsResponse=try await get("Shows/\(seriesID)/Episodes",query:["UserId":active?.userID ?? "","SeasonId":seasonID,"Fields":"Overview,UserData,MediaSources","SortBy":"IndexNumber"])
        return response.Items ?? []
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
 @EnvironmentObject var store:AppStore
 @AppStorage("onboardingDone") private var onboardingDone=false
 @State private var tab=0
 @State private var showLaunch=true
 var body:some View {
   ZStack {
     Color.noctra.ignoresSafeArea()
     TabView(selection:$tab) {
       HomeView().tabItem{Label("发现",systemImage:"sparkles")}.tag(0)
       LibrariesView().tabItem{Label("媒体库",systemImage:"square.grid.2x2")}.tag(1)
       ServersView().tabItem{Label("服务器",systemImage:"server.rack")}.tag(2)
       SettingsView().tabItem{Label("设置",systemImage:"slider.horizontal.3")}.tag(3)
     }.tint(.white)
     if showLaunch {
       LaunchExperienceView(isFirstRun:!onboardingDone) {
         onboardingDone=true
         withAnimation(.easeOut(duration:0.45)){ showLaunch=false }
       }
       .transition(.opacity)
       .zIndex(10)
     }
   }
 }
}

struct LaunchExperienceView:View {
 let isFirstRun:Bool
 let completion:()->Void
 @Environment(\.accessibilityReduceMotion) private var reduceMotion
 @State private var entered=false
 @State private var drifting=false
 @State private var showCopy=false
 @State private var showControls=false
 @State private var page=0
 @State private var showingOnboarding=false
 private let slides=[
   ("你的影音，回到光影本身。","原生体验 · 私有媒体 · 无边界观影"),
   ("一座属于你的影厅","海报墙、继续观看、媒体库、剧季与断点续播。"),
   ("画质，由片源与设备共同决定","优先 Direct Play；不兼容时才交给 Emby Direct Stream 或 Transcode。")
 ]
 private let posterTones:[Color]=[
   Color(red:0.28,green:0.18,blue:0.15), Color(red:0.09,green:0.20,blue:0.24),
   Color(red:0.22,green:0.13,blue:0.24), Color(red:0.18,green:0.20,blue:0.12),
   Color(red:0.10,green:0.12,blue:0.19), Color(red:0.27,green:0.21,blue:0.10)
 ]
 var body:some View {
   ZStack {
     LinearGradient(colors:[Color(red:0.025,green:0.035,blue:0.05),.black,Color(red:0.12,green:0.07,blue:0.05)],startPoint:.topLeading,endPoint:.bottomTrailing).ignoresSafeArea()
     PosterWall(entered:entered,drifting:drifting,reduceMotion:reduceMotion,tones:posterTones)
       .opacity(showingOnboarding ? 0.22 : 0.72)
       .blur(radius:showingOnboarding ? 3 : 0)
     LinearGradient(colors:[.black.opacity(0.04),.black.opacity(0.25),.black.opacity(0.94)],startPoint:.top,endPoint:.bottom).ignoresSafeArea()
     VStack(alignment:.leading,spacing:18) {
       HStack {
         Text("N  /  NOCTRA").font(.system(size:13,weight:.bold,design:.rounded)).tracking(3)
         Spacer()
         if isFirstRun && showingOnboarding { Button("跳过") { completion() }.foregroundStyle(.white.opacity(0.68)) }
       }
       Spacer()
       if showingOnboarding {
         onboardingCopy
       } else {
         Text("PRIVATE CINEMA").font(.caption.weight(.bold)).tracking(4).foregroundStyle(.orange)
           .opacity(showCopy ? 1:0).offset(y:showCopy ? 0:12)
         Text("NOCTRA").font(.system(size:54,weight:.light,design:.serif)).tracking(1)
           .opacity(showCopy ? 1:0).offset(y:showCopy ? 0:22)
         Text("让私人影像收藏重新拥有光、声与空间。")
           .font(.system(size:18,weight:.medium)).foregroundStyle(.white.opacity(0.68))
           .opacity(showCopy ? 1:0).offset(y:showCopy ? 0:22)
         Text("海报墙为动态视觉引导，不代表你的真实片库。")
           .font(.caption2).foregroundStyle(.white.opacity(0.42)).opacity(showCopy ? 1:0)
         if isFirstRun {
           Button { withAnimation(.spring(response:0.7,dampingFraction:0.9)){ showingOnboarding=true } } label:{
             HStack{Text("进入影厅").fontWeight(.semibold);Spacer();Image(systemName:"arrow.right")}
               .padding(16).background(.white,in:RoundedRectangle(cornerRadius:15)).foregroundStyle(.black)
           }.opacity(showControls ? 1:0).offset(y:showControls ? 0:18)
         } else {
           HStack(spacing:8){ProgressView().tint(.white);Text("正在进入影厅").font(.caption).foregroundStyle(.white.opacity(0.62))}
             .opacity(showControls ? 1:0)
         }
       }
     }.padding(28).padding(.top,20)
   }
   .onAppear { playEntrance() }
 }
 private var onboardingCopy:some View {
   VStack(alignment:.leading,spacing:18){
     Text(String(format:"0%d",page+1)).font(.caption.monospacedDigit()).foregroundStyle(.orange)
     Text(slides[page].0).font(.system(size:37,weight:.light,design:.serif)).id("title\(page)").transition(.move(edge:.trailing).combined(with:.opacity))
     Text(slides[page].1).font(.body).foregroundStyle(.white.opacity(0.62)).id("body\(page)").transition(.opacity)
     HStack { ForEach(0..<slides.count,id:\.self){i in Capsule().fill(i==page ? .white:.white.opacity(0.22)).frame(width:i==page ? 28:8,height:5)}; Spacer() }
     Button {
       if page==slides.count-1 { completion() } else { withAnimation(.spring(response:0.55,dampingFraction:0.88)){page += 1} }
     } label: { HStack{Text(page==slides.count-1 ? "开始探索":"继续").fontWeight(.semibold);Spacer();Image(systemName:"arrow.right")}.padding(16).background(.orange,in:RoundedRectangle(cornerRadius:15)).foregroundStyle(.black) }
   }
 }
 private func playEntrance(){
   if reduceMotion {
     entered=true; showCopy=true; showControls=true
     if !isFirstRun { DispatchQueue.main.asyncAfter(deadline:.now()+1.2){completion()} }
     return
   }
   withAnimation(.spring(response:1.05,dampingFraction:0.78)){entered=true}
   DispatchQueue.main.asyncAfter(deadline:.now()+0.5){withAnimation(.easeOut(duration:0.8)){showCopy=true}}
   DispatchQueue.main.asyncAfter(deadline:.now()+1.0){withAnimation(.easeOut(duration:0.65)){showControls=true}}
   DispatchQueue.main.asyncAfter(deadline:.now()+1.15){withAnimation(.easeInOut(duration:3.2).repeatForever(autoreverses:true)){drifting=true}}
   if !isFirstRun { DispatchQueue.main.asyncAfter(deadline:.now()+2.6){completion()} }
 }
}

struct PosterWall:View {
 let entered:Bool; let drifting:Bool; let reduceMotion:Bool; let tones:[Color]
 var body:some View {
   GeometryReader { geo in
     HStack(spacing:12){
       posterColumn([0,1,2],height:geo.size.height,delay:0.02,drift:-10)
       posterColumn([3,4,5],height:geo.size.height,delay:0.14,drift:13).offset(y:-48)
       posterColumn([1,5,0],height:geo.size.height,delay:0.27,drift:-8).offset(y:26)
     }
     .rotationEffect(.degrees(-5)).scaleEffect(1.14).offset(x:-26,y:-18)
   }.allowsHitTesting(false)
 }
 private func posterColumn(_ indices:[Int],height:CGFloat,delay:Double,drift:CGFloat)->some View {
   VStack(spacing:12){ForEach(Array(indices.enumerated()),id:\.offset){position,index in
     RoundedRectangle(cornerRadius:16)
       .fill(LinearGradient(colors:[tones[index],tones[index].opacity(0.45),.black],startPoint:.topLeading,endPoint:.bottomTrailing))
       .overlay(alignment:.bottomLeading){VStack(alignment:.leading,spacing:4){Text(["AFTERGLOW","ARCHIVE 09","NIGHT FRAME","LUMEN","PARALLAX","SILHOUETTE"][index]).font(.caption2.weight(.bold)).tracking(1);Text("NOCTRA COLLECTION").font(.system(size:7)).foregroundStyle(.white.opacity(0.55))}.padding(10)}
       .frame(width:132,height:188)
       .shadow(color:.black.opacity(0.4),radius:18,y:10)
       .scaleEffect(entered ? 1:0.72)
       .opacity(entered ? 1:0)
       .offset(y:entered ? ((drifting && !reduceMotion) ? drift:0):90)
       .animation(reduceMotion ? nil:.spring(response:0.9,dampingFraction:0.78).delay(delay+Double(position)*0.11),value:entered)
   }}
 }
}
struct HomeView:View {
 @EnvironmentObject var store:AppStore
 var body:some View { NavigationStack { ScrollView { VStack(alignment:.leading,spacing:26) {
   if let hero=store.items.first { ZStack(alignment:.bottomLeading) { poster(hero).frame(height:440).clipped().overlay(LinearGradient(colors:[.clear,.black.opacity(0.9)],startPoint:.center,endPoint:.bottom)); VStack(alignment:.leading,spacing:10){Text("NOCTRA  /  FEATURED").font(.caption2.weight(.bold)).tracking(2).foregroundStyle(.orange); Text(hero.Name).font(.system(size:34,weight:.light,design:.serif)); Text(hero.Overview ?? "你的私人影像收藏").lineLimit(2).font(.subheadline).foregroundStyle(.white.opacity(0.7)); NavigationLink(value:hero){Label("查看作品",systemImage:"arrow.right").font(.subheadline.weight(.semibold)).padding(.top,8)} }.padding(22) }.clipShape(RoundedRectangle(cornerRadius:22)).padding(.horizontal,16) }
   if store.active == nil || (store.items.isEmpty && store.resume.isEmpty) {
     VStack(alignment:.leading,spacing:12){
       Text(store.active == nil ? "欢迎来到 NOCTRA":"影厅已连接").font(.title2.weight(.light))
       if store.active != nil && store.status == "正在加载你的媒体库…" { ProgressView("正在读取资源库与影片…").tint(.orange) }
       Text(store.active == nil ? "连接你自己的 Emby 服务器后，这里会出现真实媒体。现在也可以先探索应用。" : (store.status.isEmpty ? "正在从你的 Emby 资源库读取影片。" : store.status)).font(.subheadline).foregroundStyle(.white.opacity(0.62))
       NavigationLink(destination:ServersView()){Label(store.active == nil ? "前往服务器页面":"管理服务器与资源库",systemImage:"server.rack").padding(.vertical,8).foregroundStyle(.orange)}
     }.padding(20).frame(maxWidth:.infinity,alignment:.leading).background(.white.opacity(0.045),in:RoundedRectangle(cornerRadius:18)).padding(.horizontal,18)
   }
   shelf("继续观看",items:store.resume)
   shelf("最近加入",items:store.items)
   if store.items.contains(where:{$0.hasTMDBMetadata}) || store.resume.contains(where:{$0.hasTMDBMetadata}) {
     HStack(spacing:5){Text("影片資訊來源");Text("TheMovieDB").fontWeight(.semibold)}.font(.caption2).foregroundStyle(.white.opacity(0.48)).padding(.horizontal,18).padding(.top,2)
   }
   if !store.status.isEmpty { Text(store.status).font(.caption).foregroundStyle(.orange).padding(.horizontal,18) }
 }.padding(.top,8) }.refreshable { await store.loadHome() }.background(Color.noctra).navigationTitle("NOCTRA").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement:.topBarTrailing){ NavigationLink(destination:ServersView()){Image(systemName:"plus.circle").foregroundStyle(.white)} } }.navigationDestination(for:MediaItem.self){DetailView(item:$0)}.task(id:store.active?.id){await store.loadHome()} } }
 @ViewBuilder func poster(_ item:MediaItem)->some View { AuthenticatedPoster(item:item).frame(maxWidth:.infinity,maxHeight:.infinity).clipped() }
 func shelf(_ title:String,items:[MediaItem])->some View { VStack(alignment:.leading,spacing:12){ HStack{Text(title).font(.title3.weight(.semibold)); Spacer(); Image(systemName:"arrow.right").font(.caption).foregroundStyle(.white.opacity(0.5)) }.padding(.horizontal,18); ScrollView(.horizontal,showsIndicators:false){HStack(spacing:12){ForEach(items){item in NavigationLink(value:item){VStack(alignment:.leading,spacing:7){poster(item).frame(width:144,height:205).clipShape(RoundedRectangle(cornerRadius:12));Text(item.Name).font(.caption.weight(.medium)).lineLimit(1).foregroundStyle(.white); if let ticks=item.UserData?.PlaybackPositionTicks,let length=item.RunTimeTicks,length>0 {ProgressView(value:Double(ticks),total:Double(length)).tint(.orange)} }}}}.padding(.horizontal,18)} } }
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
           Text(item.Name).font(.largeTitle.weight(.light))
           Text([item.ProductionYear.map{String($0)},item.CommunityRating.map{String(format:"★ %.1f",$0)}].compactMap{$0}.joined(separator:"   ")).font(.subheadline).foregroundStyle(.white.opacity(0.7))
         }.padding(20)
       }.frame(height:420).clipped().clipShape(RoundedRectangle(cornerRadius:18))
       if item.mediaType != "Series" && item.mediaType != "Season" {
         NavigationLink(destination:PlaybackView(item:item)){
           Label((item.UserData?.PlaybackPositionTicks ?? 0)>0 ? "继续观看 · 断点续播":"立即播放",systemImage:"play.fill")
             .frame(maxWidth:.infinity).padding(15).background(.orange,in:RoundedRectangle(cornerRadius:13)).foregroundStyle(.black).fontWeight(.bold)
         }
         Text("画质优先原始流 · 进入播放前由 Emby 与 Apple 能力协商").font(.caption).foregroundStyle(.secondary)
       }
       if let overview=item.Overview,!overview.isEmpty {Text(overview).foregroundStyle(.white.opacity(0.72))}
       if !seasons.isEmpty {
         Picker("剧季",selection:$selectedSeason){ForEach(seasons){season in Text(season.Name).tag(season.Id)}}.pickerStyle(.menu)
         .onChange(of:selectedSeason){value in Task {await loadEpisodes(value)}}
       }
       if loading {ProgressView("正在读取剧集…")}
       ForEach(episodes){episode in
         NavigationLink(destination:DetailView(item:episode)){
           HStack(spacing:12){
             Text(String(format:"E%02d",episode.IndexNumber ?? 0)).font(.caption.monospacedDigit()).foregroundStyle(.orange)
             VStack(alignment:.leading,spacing:4){Text(episode.Name).foregroundStyle(.white);if (episode.UserData?.PlaybackPositionTicks ?? 0)>0 {Text("继续观看").font(.caption2).foregroundStyle(.secondary)}}
             Spacer();Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
           }.padding(14).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:12))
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
 var body:some View {
   VStack(spacing:0){
     HStack{Text(engine.mode).font(.caption).foregroundStyle(.orange);Spacer();Menu("\(engine.rate, specifier:"%.2g")×"){
       ForEach([Float(0.75),1,1.25,1.5,2],id:\.self){rate in Button("\(rate, specifier:"%.2g")×"){engine.setRate(rate)}}
     }}.padding(12).background(Color.noctra)
     ZStack{Color.black;if let player=engine.player {NativePlayerController(player:player)}else{ProgressView("正在协商画质…")}}
     if !engine.error.isEmpty {Text(engine.error).font(.caption).foregroundStyle(.orange).padding(12)}
     Text("PiP / AirPlay / 音轨与字幕可从原生播放控制栏操作").font(.caption2).foregroundStyle(.secondary).padding(8)
   }.background(Color.black).navigationTitle(item.Name).navigationBarTitleDisplayMode(.inline)
   .task {await engine.start(item:item,store:store)}
   .onDisappear {engine.stop()}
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
         HStack{Image(systemName:"rectangle.stack.fill").font(.title2).foregroundStyle(.orange);Text(library.Name).font(.headline);Spacer();Image(systemName:"arrow.up.right")}.padding(24).background(.white.opacity(0.045),in:RoundedRectangle(cornerRadius:18))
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
         VStack(alignment:.leading,spacing:8){AuthenticatedPoster(item:item).frame(height:218).clipped().clipShape(RoundedRectangle(cornerRadius:12));Text(item.Name).font(.caption).lineLimit(1).foregroundStyle(.white)}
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
 @AppStorage("onboardingDone") private var onboardingDone=true
 var body:some View {NavigationStack{List{
   Section("播放"){LabeledContent("播放器",value:"AVPlayer / AVKit");LabeledContent("画质协商",value:"Emby PlaybackInfo");LabeledContent("字幕与容器",value:"按 iOS / 服务器支持")}
   Section("格式说明"){Text("MKV、WebDAV、自定义协议或特定音轨未必能由 iOS AVFoundation 直接播放；播放能力取决于 Emby 暴露的流、容器与设备 profile。不兼容时由 Emby 重封装或转码，实际方式显示在播放器顶部。HDR / Dolby Vision 是否真正显示取决于 iOS 版本、硬件、AVFoundation 与原始片源 profile。无任何强制 HDR 标记。")}
   Section("引导"){Button("下次冷启动重新显示多页引导"){onboardingDone=false};Text("每次冷启动都会播放海报墙入场；开启系统“减弱动态效果”时改为静态淡入。")}
   Section("关于"){Text("NOCTRA · 原生 iOS 客户端");Text("不含 mpv / FFmpeg / 第三方依赖")}
 }.scrollContentBackground(.hidden).background(Color.noctra).navigationTitle("设置")}}
}
extension Color { static let noctra=Color(red:0.035,green:0.043,blue:0.055) }
