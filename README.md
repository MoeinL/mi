# YueTune

YueTune 是一个干净、纯粹的 iOS 原生音乐播放器，使用 SwiftUI + AVPlayer 从零编写。

- 应用名称：YueTune
- Bundle ID：`com.yuetune.app`
- 版本：1.1.1（Build 3）
- 最低系统：iOS 16.0（兼容 iOS 16–27）
- 依赖：仅系统框架，无任何第三方库

## 功能

- **发现**：每日精选、最近播放（同一首歌去重后展示）、六个快捷分类（流行 / 华语 / 欧美 / 日语 / 纯音乐 / 摇滚）与横向歌曲货架；货架固定使用干净、官方专辑封面的 iTunes 目录并按「歌名 + 歌手」去重；顶部带状态栏磨砂遮罩，滚动内容不会撞到时间。
- **搜索**：输入即搜，默认使用免密钥、免注册的公开 Audius 完整曲源，可播放整首歌曲（包括超长串烧，不按时长过滤）；结果按「歌名 + 歌手」去重；不可用时自动回退 iTunes Search 试听片段。
- **音乐源**：设置中可在「默认完整曲源」「iTunes 试听」「自定义源」之间切换。
- **音乐库**：喜欢的音乐、自定义播放列表（新建 / 重命名 / 删除 / 添加歌曲）、最近播放、本地导入音频（mp3 / m4a / flac / wav 等），右上角齿轮进入设置。
- **全屏播放页**：从封面提取主色渐变背景、可拖动进度条、播放 / 暂停 / 上一首 / 下一首、随机与循环模式、收藏、播放队列、添加到歌单；AVPlayer 快起播配置，缓冲时播放按钮与迷你条显示加载转圈，缓冲超过 12 秒提示「网络较慢，正在缓冲…」，加载失败显示「播放失败」并可一键重试。
- **同步歌词**：自动从公开 LRCLIB 歌词库获取 LRC 歌词，切歌时立即清空上一首歌词并显示加载状态，无歌词时提示「暂无同步歌词」；随播放进度滚动并高亮当前行，点按任意行可跳转；可一键切换封面 / 歌词。
- **后台播放**：`AVAudioSession` 播放类别 + `UIBackgroundModes: audio`，支持锁屏、控制中心与耳机线控（`MPRemoteCommandCenter` / `MPNowPlayingInfoCenter`），处理来电打断与耳机拔出自动暂停。
- **本地持久化**：喜欢的音乐、歌单、最近播放、播放队列、音乐源选择、自定义音乐源与播放偏好保存在本机。

## 音乐源

设置中提供三种音乐源：

- **默认完整曲源**：使用公开免费的 Audius REST API（`https://api.audius.co/v1/tracks/search` 与 `/v1/tracks/{id}/stream`），无需密钥和注册，可播放完整歌曲；当 Audius 出错或没有结果时自动回退到 iTunes 试听。
- **iTunes 试听**：公开免费的 iTunes Search API，返回 30 秒试听片段，速度快、覆盖全。
- **自定义源**：填入任意返回 JSON 的音乐 API 地址（留空时使用默认完整曲源）：
  - 地址可包含 `{query}` 占位符；未包含时会自动追加 `term` 与 `limit` 查询参数。
  - 支持 `{ "results": [ ... ] }`（也兼容 `data` / `tracks`）或顶层数组。
  - 单条歌曲字段支持：`title` / `trackName` / `name`、`artist` / `artistName`、`album` / `collectionName`、`artwork_url` / `artworkUrl` / `cover` / `image`、`stream_url` / `streamUrl` / `url` / `preview_url` / `previewUrl` / `audio`、`duration`。

## 构建

项目使用 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 生成 Xcode 工程：

```bash
xcodegen generate
open YueTune.xcodeproj
```

GitHub Actions 工作流会自动运行静态契约测试、编译 Release 设备包并打包未签名 `YueTune.ipa` 作为构建产物。

## 测试

```bash
python3 -m unittest discover -s tests -v
```

测试覆盖工程配置、Info.plist 契约（名称、Bundle ID、后台音频、ATS）、LRC 解析规则、Swift 源码完整性、音频引擎特性（快起播、缓冲转圈、失败重试）、音乐源选择与 Audius 客户端（不按时长过滤）、搜索结果与发现页去重、顶部安全区遮罩、歌词切换清理、底部留白与深色模式自适应、迷你播放器外观以及仓库清洁检查。

## 说明

- 在线搜索、完整曲源与歌词分别来自公开免费的 Audius REST API、iTunes Search API 与 LRCLIB，仅用于个人学习与试用。
- 本项目为独立编写的干净实现。
