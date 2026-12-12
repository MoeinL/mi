import Foundation
import SwiftUI
import UIKit
import AVFoundation
import AVKit
import VideoToolbox

/// Conservative Apple playback profile. No MKV/WebM/DTS claim, no fake HDR capability.
enum DeviceCapabilities {
    static func nativeContainer(_ value:String?)->Bool {
        ["mp4","m4v","mov","mpegts","ts","m3u8"].contains(value?.lowercased() ?? "")
    }
    static func playbackRequest(userID:String,ticks:Int64,forceTranscode:Bool)->[String:Any] {
        let codecs=VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) ? "h264,hevc":"h264"
        let profile:[String:Any]=[
            "Name":"NOCTRA AVFoundation",
            "MaxStreamingBitrate":2_147_483_647,
            "MaxStaticBitrate":2_147_483_647,
            "DirectPlayProfiles":[["Container":"mp4,m4v,mov","Type":"Video","VideoCodec":codecs,"AudioCodec":"aac,ac3,eac3,mp3,alac"]],
            "TranscodingProfiles":[[
                "Container":"ts","Type":"Video","VideoCodec":"h264","AudioCodec":"aac",
                "Protocol":"hls","Context":"Streaming","MaxAudioChannels":"2",
                "MinSegments":2,"SegmentLength":6,"BreakOnNonKeyFrames":false
            ]],
            // Subtitle selection is AVKit's native HLS media selection. No unsupported sidecar promises.
            "SubtitleProfiles":[["Format":"vtt","Method":"Hls"],["Format":"pgssub","Method":"Encode"],["Format":"dvdsub","Method":"Encode"],["Format":"ass","Method":"Encode"]],
            "CodecProfiles":[["Type":"Video","Codec":"h264","Conditions":[
                ["Condition":"LessThanEqual","Property":"VideoBitDepth","Value":"8","IsRequired":true]
            ]]]
        ]
        return ["UserId":userID,"StartTimeTicks":max(0,ticks),"MaxStreamingBitrate":2_147_483_647,
                "EnableDirectPlay":!forceTranscode,"EnableDirectStream":!forceTranscode,
                "EnableTranscoding":true,"AllowVideoStreamCopy":!forceTranscode,"AllowAudioStreamCopy":!forceTranscode,
                "DeviceProfile":profile]
    }
}

struct StreamSelection {
    let original:Bool
    let path:String?
    let playMethod:String
    let mode:String
    static func select(source:PlaybackResponse.Source,forceTranscode:Bool)throws->StreamSelection {
        if !forceTranscode,source.SupportsDirectPlay == true,DeviceCapabilities.nativeContainer(source.Container) {
            return .init(original:true,path:nil,playMethod:"DirectPlay",mode:"Direct Play · 原始画质 · 不转码")
        }
        if let path=source.TranscodingUrl,!path.isEmpty {
            let parts=URLComponents(string:path)?.queryItems ?? []
            let video=parts.first(where:{$0.name.lowercased()=="videocodec"})?.value?.lowercased()
            let audio=parts.first(where:{$0.name.lowercased()=="audiocodec"})?.value?.lowercased()
            if !forceTranscode,video=="copy" {
                return .init(original:false,path:path,playMethod:"DirectStream",mode:audio=="copy" ? "Direct Stream · 无损封装适配":"Direct Stream · 视频原样 / 音频适配")
            }
            return .init(original:false,path:path,playMethod:"Transcode",mode:forceTranscode ? "AVFoundation 不兼容 · Emby HLS 转码":"Emby 判定不兼容 · HLS 转码")
        }
        if !forceTranscode,source.SupportsDirectStream==true,DeviceCapabilities.nativeContainer(source.Container),let path=source.DirectStreamUrl,!path.isEmpty {
            return .init(original:false,path:path,playMethod:"DirectStream",mode:"Direct Stream · 服务器兼容流")
        }
        throw APIError.message("Emby 未提供 AVFoundation 可用的媒体流。检查服务器转码权限、转码器与网络；MKV / WebDAV 不代表 iOS 可直放。")
    }
}

/// AVPlayerViewController provides PiP, AirPlay and native audio/subtitle selection.
struct NativePlayerController: UIViewControllerRepresentable {
    let player:AVPlayer
    func makeUIViewController(context:Context)->AVPlayerViewController {
        let controller=AVPlayerViewController()
        controller.player=player
        controller.allowsPictureInPicturePlayback=true
        controller.canStartPictureInPictureAutomaticallyFromInline=true
        controller.updatesNowPlayingInfoCenter=true
        controller.showsPlaybackControls=true
        return controller
    }
    func updateUIViewController(_ uiViewController:AVPlayerViewController,context:Context) {
        if uiViewController.player !== player { uiViewController.player=player }
    }
}
