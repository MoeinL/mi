import XCTest
@testable import NOCTRA

final class PlaybackNegotiationTests:XCTestCase {
    func testAVFoundationSafeContainerCatalog() {
        XCTAssertTrue(DeviceCapabilities.nativeContainer("m4v"))
        XCTAssertTrue(DeviceCapabilities.nativeContainer("M3U8"))
        XCTAssertFalse(DeviceCapabilities.nativeContainer("mkv"))
        XCTAssertFalse(DeviceCapabilities.nativeContainer("webm"))
    }
    func testDirectPlayWinsAndDoesNotTranscode() throws {
        let source=PlaybackResponse.Source(Id:"src",Path:"/media/movie.mkv",Container:"mkv",SupportsDirectPlay:true,SupportsDirectStream:true,SupportsTranscoding:true,DirectStreamUrl:nil,TranscodingUrl:nil)
        // Even when Emby claims support, this conservative iOS profile rejects MKV.
        XCTAssertThrowsError(try StreamSelection.select(source:source,forceTranscode:false))
        let mp4=PlaybackResponse.Source(Id:"mp4",Path:"/media/movie.mp4",Container:"mp4",SupportsDirectPlay:true,SupportsDirectStream:true,SupportsTranscoding:true,DirectStreamUrl:nil,TranscodingUrl:nil)
        let choice=try StreamSelection.select(source:mp4,forceTranscode:false)
        XCTAssertTrue(choice.original)
        XCTAssertEqual(choice.playMethod,"DirectPlay")
    }
    func testTranscodeExplicitlyIdentified() throws {
        let source=PlaybackResponse.Source(Id:"x",Path:nil,Container:"mkv",SupportsDirectPlay:false,SupportsDirectStream:false,SupportsTranscoding:true,DirectStreamUrl:nil,TranscodingUrl:"/Videos/1/master.m3u8?VideoCodec=h264&AudioCodec=aac")
        let choice=try StreamSelection.select(source:source,forceTranscode:false)
        XCTAssertEqual(choice.playMethod,"Transcode")
        XCTAssertTrue(choice.mode.contains("转码"))
    }
    func testDirectStreamCopyWhenServerReportsCopyVideo() throws {
        let source=PlaybackResponse.Source(Id:"x",Path:nil,Container:"mkv",SupportsDirectPlay:false,SupportsDirectStream:true,SupportsTranscoding:true,DirectStreamUrl:nil,TranscodingUrl:"/Videos/1/stream?VideoCodec=copy&AudioCodec=aac")
        let choice=try StreamSelection.select(source:source,forceTranscode:false)
        XCTAssertEqual(choice.playMethod,"DirectStream")
        XCTAssertTrue(choice.mode.contains("视频原样"))
    }
    func testForceTranscodeDisablesDirectModes() throws {
        let source=PlaybackResponse.Source(Id:"x",Path:nil,Container:"mp4",SupportsDirectPlay:true,SupportsDirectStream:true,SupportsTranscoding:true,DirectStreamUrl:nil,TranscodingUrl:"/Videos/1/master.m3u8?VideoCodec=h264&AudioCodec=aac")
        let choice=try StreamSelection.select(source:source,forceTranscode:true)
        XCTAssertEqual(choice.playMethod,"Transcode")
    }
    func testProfileNeverAdvertisesMKVOrWebDAVDirectPlay() {
        let profile=DeviceCapabilities.playbackRequest(userID:"offline-user",ticks:0,forceTranscode:false)
        let object=profile["DeviceProfile"] as! [String:Any]
        let direct=object["DirectPlayProfiles"] as! [[String:Any]]
        let containers=direct[0]["Container"] as! String
        XCTAssertFalse(containers.contains("mkv"))
        XCTAssertFalse(containers.contains("webm"))
        XCTAssertFalse(containers.lowercased().contains("webdav"))
        XCTAssertEqual(profile["EnableTranscoding"] as? Bool,true)
    }
    func testCredentialServerProfileContainsNoPasswordOrToken() throws {
        let profile=ServerProfile(id:"u",name:"Sample",baseURL:"https://emby.example.invalid",userID:"u",username:"demo")
        let json=String(data:try JSONEncoder().encode(profile),encoding:.utf8)!
        XCTAssertFalse(json.lowercased().contains("password"))
        XCTAssertFalse(json.lowercased().contains("token"))
    }
}
