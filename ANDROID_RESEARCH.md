# BP Player Android → NOCTRA iOS 研究笔记

研究对象：[Main8986/bp-player-android](https://github.com/Main8986/bp-player-android)，已克隆到本工作区 `bp-player-android/` 并阅读关键源码。以下区分“仓库实际实现”与“iOS 端建议”，不是声称 Android 版本已经有 iOS onboarding。

## Android 项目实际结构

此项目为 Java 原生 Android 客户端（不是网页套壳；仓库无 Kotlin/Gradle 工程）。主导航/页面宿主在 `src/com/yamada/embypocket/MainActivity.java`；首页卡片与剧场式头图在 `HomePage.java`、`HeroPager.java`，继续观看在 `ContinueRow.java`、`ResumeRail.java`；媒体浏览在 `LibraryActivity.java` / `LibraryDeck.java`；详情、媒体源与剧集选择在 `DetailActivity.java`、`DetailData.java`、`DetailResourceLookup.java`。

Emby 网络协议集中于 `EmbyApi.java`：服务器公开信息、`Users/AuthenticateByName` 登录、用户媒体库 `Users/{userId}/Views`、`Items`、`Items/Resume`、`Items/Latest`、详情、`Shows/{id}/Seasons` 与 `Shows/{id}/Episodes`。带服务器认证的海报请求也应走统一 API/图片层。认证和服务器管理在 `ServerConnections.java`、`ServersPage.java`、`ServerLinesPage.java`、`ServerSwitcher.java` 等；这里是服务器管理功能，不应照搬成强制开屏弹窗。

播放职责在 `Playback.java`、`PlayerActivity.java` 和 `play/PlaybackBackend.java`：播放器后端抽象分别由 `ExoBackend.java` / `MpvBackend.java` 实现；以 Emby `Items/{id}/PlaybackInfo` 为媒体源协商入口，再处理 DirectPlay、DirectStream、Transcode/服务端返回的 URL。`PlaybackReport.java` 负责开始、播放中、暂停/停止等 Emby 会话状态，使用 ticks（毫秒 × 10,000），携带 ItemId、MediaSourceId、PlaySessionId、PositionTicks 和实际 PlayMethod。播放位置也由 Emby UserData 驱动首页继续观看，不应只留在本地。

播放器还有音轨/字幕偏好与选择（`AudioPrefs.java`、`SubtitlePrefs.java`、`Subtitles.java`），PiP（`PlayerActivity.java` + Android Manifest），倍速列表 0.5×–3×，多服务器/备用线路与播放切换。Android 的 Activity/播放器后端不能直接平移到 iOS。

## iOS 对应设计

| Android 责任 | iOS 原生实现建议 |
|---|---|
| Activity/导航 | SwiftUI `TabView`/`NavigationStack`；首页、库、服务器、设置分开导航 |
| Emby API | `URLSession` + `Codable` 的 API client；统一处理 base path、状态码、URL 编码、认证头 |
| Server/Store/Vault | 服务器配置放本地可恢复存储；token/密码只放 iOS Keychain |
| 图片加载 | 带 Emby 认证头的请求 + `NSCache`；支持取消、缓存、图像标签失效 |
| Playback.java | `PlaybackResolver` 先请求 PlaybackInfo，按 MediaSource/设备能力协商，保留服务器的 PlaySessionId、URL 和起播偏移 |
| PlaybackBackend | `AVPlayer`/`AVPlayerItem` + AVKit；PiP 走系统 Picture in Picture；播放进度由独立 reporter 上报 |
| 详情与剧集 | SwiftUI 详情页 + 季/集列表；轨道选择用 AVPlayer 实际媒体选择组，不能假设 Android 轨道索引在 iOS 相同 |
| 首次连接 | 动态 Poster Wall / onboarding 后进入主界面；Emby 连接只在独立服务器管理页编辑，不自动弹 modal |

## 兼容边界与授权

AVPlayer 是首选 iOS 原生后端，可获得系统后台播放/PiP 和 Apple 设备的 HDR/Dolby Vision 能力；但最终 DV 是否点亮取决于 iOS、设备、片源 Profile/容器与服务端返回流。AVPlayer 对 MKV、编码、外挂字幕/音轨等能力不等价于 Android 的 ExoPlayer/libmpv；不支持时应依据 PlaybackInfo 请求 Emby 转码并告知降画质，而不是声称“原画必定可播”。

源码复刻应保留 Emby API 语义与用户体验，不逐行搬运 Android Activity/View。仓库含 Android 专用 Media3 jar、`.so`、libmpv/FFmpeg 原生库；这些不能当作 iOS framework 使用，且部分组件有独立 GPL 许可义务。当前 iOS 工程不打包或复制上述 Android 二进制/源码。

## 验证范围

源码级架构研究已完成；Android 应用未在本环境构建或运行。当前运行环境是 iSH/Linux，没有 Xcode/iOS SDK，因此原生 iOS `.xcodeproj` 需要在 Mac/Xcode 上最终编译、签名和真机验证；本项目不会把静态检查冒称为 Xcode build 或真实 Emby 播放测试。
