import SwiftUI
import AVFoundation
import UIKit

@MainActor
final class PlaybackEngine:ObservableObject {
    @Published private(set) var player:AVPlayer?
    @Published private(set) var mode=""
    @Published private(set) var error=""
    @Published var rate:Float=1
    private var timeObserver:Any?
    private var stateObservers:[NSObjectProtocol]=[]
    private var plan:PlaybackPlan?
    private weak var store:AppStore?
    private var reportedStart=false
    private var didRetryTranscode=false
    private var sourceItem:MediaItem?
    func start(item:MediaItem,store:AppStore) async {
        guard player==nil else{return}
        self.store=store;sourceItem=item
        do {
            var selected=try await store.playback(item)
            var candidate=AVPlayer(url:selected.url)
            let playable=await Self.isPlayable(candidate.currentItem)
            if !playable && selected.playMethod != "Transcode" {
                selected=try await store.playback(item,forceTranscode:true)
                candidate=AVPlayer(url:selected.url)
                guard await Self.isPlayable(candidate.currentItem) else {throw APIError.message("AVFoundation 无法播放 Emby 返回的流。请检查转码器、网络与服务端播放能力。")}
            }
            plan=selected;mode=selected.mode;player=candidate
            candidate.allowsExternalPlayback=true
            if selected.ticks>0 { await candidate.seek(to:CMTime(value:selected.ticks,timescale:10_000_000)) }
            installProgress(for:candidate,plan:selected)
            installObservers(for:candidate,plan:selected)
            try? await store.report(selected,position:Double(selected.ticks)/10_000_000,event:"Start")
            reportedStart=true
            candidate.playImmediately(atRate:rate)
        }catch{self.error=error.localizedDescription}
    }
    private static func isPlayable(_ item:AVPlayerItem?) async -> Bool {
        guard let item else{return false}
        if item.status == .readyToPlay{return true}
        return await withCheckedContinuation { continuation in
            var observation:NSKeyValueObservation?
            observation=item.observe(\.status,options:[.initial,.new]){item,_ in
                if item.status != .unknown {observation?.invalidate();continuation.resume(returning:item.status == .readyToPlay)}
            }
        }
    }
    private func installProgress(for player:AVPlayer,plan:PlaybackPlan) {
        timeObserver=player.addPeriodicTimeObserver(forInterval:CMTime(seconds:12,preferredTimescale:1),queue:.main){[weak self] time in
            guard time.seconds.isFinite,let self else{return}
            Task{try? await self.store?.report(plan,position:time.seconds,paused:player.rate==0)}
        }
    }
    private func installObservers(for player:AVPlayer,plan:PlaybackPlan) {
        let center=NotificationCenter.default
        stateObservers.append(center.addObserver(forName:AVPlayerItem.didPlayToEndTimeNotification,object:player.currentItem,queue:.main){[weak self] _ in
            Task{try? await self?.store?.report(plan,position:Double(plan.duration)/10_000_000,event:"Stopped");await self?.store?.stopTranscoding(plan)}
        })
        stateObservers.append(center.addObserver(forName:AVPlayerItem.playbackStalledNotification,object:player.currentItem,queue:.main){[weak self] _ in Task { @MainActor in self?.error="播放暂时停滞：检查网络或 Emby 转码状态。" }})
        stateObservers.append(center.addObserver(forName:AVPlayerItem.failedToPlayToEndTimeNotification,object:player.currentItem,queue:.main){[weak self] note in
            let failure=(note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription ?? "AVPlayer 播放失败"
            Task{@MainActor in await self?.retryTranscode(reason:failure)}
        })
        stateObservers.append(center.addObserver(forName:AVPlayerItem.newErrorLogEntryNotification,object:player.currentItem,queue:.main){[weak self] _ in
            guard let self,player.currentItem?.status == .failed else{return}
            Task{@MainActor in await self.retryTranscode(reason:player.currentItem?.error?.localizedDescription ?? "AVPlayerItem status failed")}
        })
    }
    private func retryTranscode(reason:String) async {
        guard !didRetryTranscode,let sourceItem,let store,let oldPlan=plan,oldPlan.playMethod != "Transcode" else {error=reason;return}
        didRetryTranscode=true
        error="原始流播放失败，正在请求 Emby 转码…"
        if let timeObserver,let player {player.removeTimeObserver(timeObserver);self.timeObserver=nil}
        stateObservers.forEach(NotificationCenter.default.removeObserver);stateObservers=[]
        player?.pause();player=nil
        await store.stopTranscoding(oldPlan)
        do {
            let transcode=try await store.playback(sourceItem,forceTranscode:true)
            let fallback=AVPlayer(url:transcode.url)
            guard await Self.isPlayable(fallback.currentItem) else{throw APIError.message("Emby 转码流仍无法由 AVFoundation 播放")}
            plan=transcode;mode=transcode.mode;error=""
            player=fallback;installProgress(for:fallback,plan:transcode);installObservers(for:fallback,plan:transcode)
            try? await store.report(transcode,position:Double(transcode.ticks)/10_000_000,event:"Start")
            fallback.playImmediately(atRate:rate)
        }catch{self.error="原始流与转码流均不可播放：\(error.localizedDescription)"}
    }
    func setRate(_ value:Float){rate=value;if let player,player.timeControlStatus == .playing{player.rate=value}}
    func stop() {
        guard let player else{return}
        if let timeObserver {player.removeTimeObserver(timeObserver);self.timeObserver=nil}
        stateObservers.forEach(NotificationCenter.default.removeObserver);stateObservers=[]
        player.pause()
        if let plan {
            Task{if reportedStart {try? await store?.report(plan,position:player.currentTime().seconds,event:"Stopped")};await store?.stopTranscoding(plan)}
        }
        self.player=nil;self.plan=nil
    }
}

struct AuthenticatedPoster:View {
    @EnvironmentObject var store:AppStore
    let item:MediaItem
    @State private var image:UIImage?
    var body:some View {
        ZStack(alignment:.bottomLeading){
            if let image {Image(uiImage:image).resizable().scaledToFill()}
            else {Rectangle().fill(LinearGradient(colors:[Color.white.opacity(0.1),Color.black],startPoint:.topLeading,endPoint:.bottomTrailing))}
            Text(item.Name).font(.caption.weight(.semibold)).lineLimit(1).padding(9).shadow(color:.black,radius:5)
        }.task(id:item.Id){await load()}
    }
    private func load() async {
        guard let url=store.imageURL(item),!store.token.isEmpty else{return}
        var request=URLRequest(url:url);request.setValue("MediaBrowser Token=\"\(store.token)\", Client=\"NOCTRA\", Device=\"iOS\", DeviceId=\"noctra-ios\", Version=\"1.0\"",forHTTPHeaderField:"X-Emby-Authorization")
        if let (data,_)=try? await URLSession.shared.data(for:request),let decoded=UIImage(data:data){image=decoded}
    }
}
