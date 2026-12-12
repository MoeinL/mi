# NOCTRA for iOS

原生 SwiftUI / UIKit / AVFoundation / AVKit 的 Emby 客户端项目。没有 Web 容器、第三方依赖、mpv、FFmpeg 或复制来的 Android 播放器实现。Android 仓库仅用于功能映射研究，见 `ANDROID_RESEARCH.md`（由委托方提供）。

## Xcode 构建

1. macOS 安装 Xcode 15 或更新版本，打开 `NOCTRA.xcodeproj`。
2. 选择 `NOCTRA` scheme 和 iOS Simulator（iOS 16+）或已签名设备；在 Signing & Capabilities 选自己的 Team（Bundle ID 默认 `com.noctra.emby`，可改）。
3. 运行 `⌘R`。命令行可执行 `xcodebuild -project NOCTRA.xcodeproj -scheme NOCTRA -destination 'platform=iOS Simulator,name=iPhone 16' build`（按本机模拟器名称调整）。
4. 离线静态契约检查：`python3 tests/static_checks.py`。共享 Xcode scheme `NOCTRA` 同时包含 App 与 `NOCTRATests` 单元测试 target；Simulator 执行 `⌘U`，或运行 `xcodebuild -project NOCTRA.xcodeproj -scheme NOCTRA -destination 'platform=iOS Simulator,name=iPhone 16' test`。

此交付环境是 Alpine Linux/iSH：没有 `xcodebuild`、Apple iOS SDK 或 Swift 编译器，无法在这里真实编译、运行 Simulator、测 PiP / HDR / AVPlayer，不能把静态检查结果当作编译或真机验证。须在 macOS/Xcode 完成实际构建与设备验收。

## 页面与交互

- 每次冷启动显示原生 Splash：海报卡片分列错峰弹入、缩放/上移、缓慢漂移，标题淡入上移，按钮后续出现。卡片是明确标注的视觉引导，不是虚构媒体库；新用户可跳过或体验多页 onboarding。回访用户每次也看到进场动画，但不被强迫经过 onboarding。系统“减弱动态效果”时跳过漂移/位移，直接呈现内容。
- 首页无连接要求；未配置服务器时展示空状态，不自动跳转、不弹出连接表单。服务器管理是 Tab 独立全页，添加服务器和状态反馈始终在此页内，连接全过程无 modal / sheet / alert。
- 连接后：Emby views 资源库、真实媒体项目、继续观看、详情、剧季/集、播放断点续播；服务器列表支持删除并删除 Keychain token。

## Emby / 播放

使用 Emby `Users/AuthenticateByName`、`Users/{user}/Items`、`Items/{id}/PlaybackInfo` 及 `Sessions/Playing/{Start,Progress,Stopped}`。播放请求提交保守的 Apple 能力 `DeviceProfile`：先检查 PlaybackInfo 返回的可直放源；仅保守允许 AVFoundation 常见 MP4/M4V/MOV/HLS/TS direct play。遇不支持容器/源，由服务器返回 DirectStream/Transcoding URL，解析 `VideoCodec=copy` 以区分重封装和转码；AVPlayerItem readiness 失败时重新协商一次 Emby 转码。播放器明确显示协商模式，失败显示错误；AVPlayerViewController 提供原生 PiP、AirPlay、系统控制、音轨/字幕，外层提供倍速。周期性、开始、停止上报进度，并停止 Emby active encoding。

设备 profile 是保守能力声明，不是编解码器全覆盖保证。MKV、WebDAV、自定义路径、DTS/TrueHD、字幕烧录及特定容器需要服务端提供设备可解码流，需在实际服务器上测试。HDR / Dolby Vision 是否以 HDR/DV 方式显示必须由真实 iOS、硬件、AVFoundation 和片源 profile 决定；项目不伪称“强制 HDR”。PiP 声明由 AVKit 实现，尚未设备验证。

令牌只写 iOS Keychain；服务器清单 UserDefaults 不保存 token / 密码。密码只在内存用于一次登录，连接后立即清空。媒体播放流 URL 按 Emby 认证协议附加 api_key；拒绝跨来源绝对 URL 携带 token。请为服务器使用 HTTPS。

## HTTP / ATS

工程没有开启 `NSAllowsArbitraryLoads`。`Info.plist` 仅启用 `NSAllowsLocalNetworking`，让 ATS 接受用户主动输入的局域网自建 HTTP 地址；它不是全局关闭 ATS，也不为远端明文 HTTP 增加豁免。公共网络 HTTP 可能被 ATS 拒绝，建议 HTTPS。HTTP 下用户密码（登录请求）与令牌/媒体流可能遭局域网监听或篡改；仅在用户信任的私有 LAN 使用。TLS 证书校验不被绕过。

## 目录

- `NOCTRA.xcodeproj/` — 可由 Xcode 打开的 iOS App project。
- `NOCTRA/NOCTRA.swift` — SwiftUI 页面、Emby API、数据和 Keychain。
- `NOCTRA/PlaybackSupport.swift` — PlaybackInfo 能力 profile 与流决策。
- `NOCTRA/NativeViews.swift` — AVPlayer 状态机、AVKit 和认证海报视图。
- `NOCTRATests/` — XCTest 离线模型测试源码。
- `tests/static_checks.py` — 本机可运行静态检查。
