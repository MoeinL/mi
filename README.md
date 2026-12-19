# YueTune

YueTune 是一个干净、纯粹的 iOS 原生音乐播放器，使用 SwiftUI + AVPlayer 从零编写。1.5.0 起采用**纯净插件壳**设计：默认不内置任何在线曲源，只有添加插件源并安装插件（或自行添加 JS 音源 / 自定义 JSON 接口）后才有音乐可听；内置 Audius 免费曲源作为可选开关默认关闭。

- 应用名称：YueTune
- Bundle ID：`com.yuetune.app`
- 版本：1.5.0（Build 9）
- 最低系统：iOS 16.0（兼容 iOS 16–27）
- 依赖：仅系统框架，无任何第三方库

## 功能

- **发现**：默认展示干净的迷你空状态（音乐图标 +「尚未添加音乐插件」+「添加插件源并安装插件后即可浏览推荐与听歌」+「去添加插件源」按钮，点按直接打开设置里的插件源）。安装带 `coda.home@1` / `coda.charts@1` 能力的插件（如网易云音乐、汽水音乐）后，以全宽极简卡片渲染插件真实的推荐货架与榜单；有本地最近播放时保留「最近播放」条。顶部带状态栏磨砂遮罩，滚动内容不会撞到时间。
- **搜索**：默认来源为第一个已安装的可搜索插件；来源芯片只列出已安装插件与用户自己添加的自定义 JSON 接口（可选的 Audius 仅在设置里手动开启后出现），没有任何内置芯片与内置回退搜索。没有任何可用来源时展示干净的迷你空状态与「去添加插件源」按钮。插件返回的登录 / 权限 / 网络错误会原样显示中文提示（`auth-required` 时提示到「设置 → 插件详情 → 账号登录」完成登录），不会伪装成 0 首。弹出键盘时悬浮迷你播放条固定在屏幕底部，不会顶到「搜索」标题或搜索框上。
- **插件源与插件**：设置最顶部为「插件源与插件」，可订阅 `index.json` 插件源（例如 `https://cdn.jsdelivr.net/gh/GJY1026/coda-plugins@main/index.json`），浏览索引里的插件列表并在安装前校验 `sha256`；支持安装 `.codaplugin`（标准 ZIP，内置零依赖 stored / deflate 解压，拒绝路径穿越）或直接 `.js`，也可从文件导入 `.codaplugin` / `.zip`。已安装插件支持启用 / 停用、查看 `plugin.json` 信息与 SHA256、一键「验证加载」、查看运行日志与卸载。安装并启用的 `.codaplugin` 会直接接入真实搜索、播放、歌词与发现页：搜索页调用插件的 `search@1.searchSongs`；播放时先调用插件的 `playback.audio@1.getAudioSource`（支持 `qualityOptions` 音质选择与逐级回退），失败时可回退到解析型插件（如映匣），再回退直链；歌词优先调用插件的 `lyrics@1.getLyrics`（兼容 LRC、KRC / YRC 逐字歌词并转换为标准 LRC），失败时回退 LRCLIB；发现页渲染插件的 `coda.home@1` 推荐货架与 `coda.charts@1` 榜单预览；每个插件详情页内置「账号登录」，支持扫码（`createQr` / `checkLogin`，二维码本地生成）、短信验证码（`sendSmsCode` / `smsLogin`）、网页登录（`openWebSession`）与退出登录，凭据保存在系统钥匙串。
- **JS 音源脚本**：设置中「插件源与插件」下方为「JS 音源脚本」，内置基于系统 `JavaScriptCore` 的自定义音源脚本引擎，兼容标准 LX 风格的 `.js` 音源脚本（`globalThis.lx`、`on` / `send` / `request`、`utils.crypto.md5`、`utils.buffer`、`utils.zlib`、`setTimeout`、`console` 与文件头 `@name` / `@version` / `@author` 元数据）。可「从文件导入」「从 URL 下载导入」或「粘贴脚本代码」，查看平台标签、初始化状态与运行日志，并一键验证初始化或启用为当前 JS 音源。启用后播放歌曲时优先尝试用当前 JS 脚本解析播放地址，失败或未启用时无缝回退原有直链。
- **自定义 JSON 接口**：设置中作为可选高级音源，可保存多个 JSON 接口，点选即切换为当前搜索源，支持左滑或菜单编辑 / 删除，点「添加音乐源」填写名称与接口地址；「测试接口」会用 `hello` 真实请求一次并显示「连接成功 · 返回 X 首」或真实 HTTP / 解析错误。
  - 地址可包含 `{query}` 占位符；未包含时会自动追加 `term` 与 `limit` 查询参数。
  - 支持顶层数组 `[...]`，或 `{ "results": [...] }`、`{ "data": [...] }`、`{ "songs": [...] }`、`{ "list": [...] }`、`{ "items": [...] }`、`{ "tracks": [...] }`，以及嵌套的 `{ "data": { "songs": [...] } }`、`{ "data": { "list": [...] } }`、`{ "result": { "songs": [...] } }`。
  - 单条歌曲字段支持：`title` / `name` / `songName`（也兼容 `trackName` / `song`）、`artist` / `singer` / `author` / `artists`、`album` / `albumName`、`artwork_url` / `artworkUrl` / `cover` / `pic` / `picUrl`、`stream_url` / `streamUrl` / `url` / `audio` / `playUrl` / `preview_url`、`duration` / `dt` / `length`。
  - 搜索结果按「歌名 + 歌手」去重，不按时长过滤，长串烧保持可搜索。
  - 旧版本保存的单个自定义接口地址会在首次启动时自动迁移为一条自定义音乐源。
- **内置 Audius 免费曲源（可选，默认关闭）**：设置中「内置曲源（可选）」提供「内置 Audius 免费曲源」开关，默认关闭；关闭时发现页与搜索页保持纯净空状态。手动开启后搜索页出现 Audius 来源芯片，发现页追加「Audius 精选」货架。Audius 客户端使用公开免费的 Audius REST API（`https://api.audius.co/v1/tracks/search` 与 `/v1/tracks/{id}/stream`），无需密钥和注册；内置干净曲源过滤 `isCleanTrack` / `filterCleanTracks`，会丢弃标题 / 风格 / 标签命中杂音关键词（`remix`、`mashup`、`slowed`、`reverb`、`nightcore`、`sped up`、`bootleg`、`flip`、`vip edit`、`dj mix`、`dj set`、`nonstop`、`club mix`、`best remixes`、`megamix`、`type beat`、`karaoke`、`cover`、`8d audio`、`bass boosted`、`live set`、`podcast`、`freestyle`、`demo`、`leak`、`teaser`、`snippet`）的上传，并丢弃不足 60 秒的过短片段，最后按规范化「歌名 + 歌手」去重。内置曲源不再提供 30 秒试听片段回退。
- **音乐库**：喜欢的音乐、自定义播放列表（新建 / 重命名 / 删除 / 添加歌曲）、最近播放、本地导入音频（mp3 / m4a / flac / wav 等），右上角齿轮进入设置。
- **全屏播放页**：从封面提取主色渐变背景、可拖动进度条、播放 / 暂停 / 上一首 / 下一首、随机与循环模式、收藏、播放队列、添加到歌单；AVPlayer 快起播配置，缓冲时播放按钮与迷你条显示加载转圈，缓冲超过 12 秒提示「网络较慢，正在缓冲…」，加载失败显示「播放失败」并可一键重试。
- **同步歌词**：优先使用插件 `lyrics@1.getLyrics` 返回的歌词，未返回时回退公开 LRCLIB 歌词库获取 LRC 歌词；切歌时立即清空上一首歌词并显示加载状态，无歌词时提示「暂无同步歌词」；随播放进度滚动并高亮当前行，点按任意行可跳转；可一键切换封面 / 歌词。
- **后台播放**：`AVAudioSession` 播放类别 + `UIBackgroundModes: audio`，支持锁屏、控制中心与耳机线控（`MPRemoteCommandCenter` / `MPNowPlayingInfoCenter`），处理来电打断与耳机拔出自动暂停。
- **本地持久化**：喜欢的音乐、歌单、最近播放、播放队列、音乐源选择、自定义音乐源列表、Audius 可选开关与播放偏好保存在本机。

## 插件宿主接口

`.codaplugin` 是标准 ZIP 包，内含 `plugin.json`（`id`、`name`、`version`、`author`、`description`、`main`、`host`、`permissions`，名称与说明支持纯字符串或 `zh-Hans` / `en` 本地化字典）与入口 JS 及同目录资源文件。内置纯 Swift ZIP 解压器（Central Directory + Local File Header 解析、`Compression` 框架 deflate 解压、CRC32 校验、拒绝 `..` / 绝对路径 / 符号链接），插件文件解压到 `Documents/plugins/{id}/`，不依赖任何第三方库。

插件运行在独立的 `JavaScriptCore` 上下文与串行队列中，提供完整的 `coda` 宿主接口：`codec`（UTF-8 / Hex / Base64 / 拼接，纯 JS 实现保持真实 `Uint8Array`）、`crypto`（MD5 / SHA1 / SHA256 / HMAC-SHA1 / HMAC-SHA256 / AES-CBC / AES-ECB / 随机字节 / UUID）、`storage`（按插件隔离的持久键值 JSON）、`secrets`（系统钥匙串保存、卸载时清除）、`net`（`fetch` / `upload`：方法、请求头、查询、字符串与二进制请求体、Cookie 罐持久化、`redirect: 'manual'` 手动重定向、超时、`Set-Cookie` 原始读取、`text` / `json` / `bytes` / `arrayBuffer` 响应）、`files`（`describe` 文件描述）、`ui`（`openPage` 网页登录桥与 `openWebSession` 可视化登录窗口）、`i18n`、`log`、`sources`（`register` 能力注册与 `error` 可读错误）；`module.exports.activate(coda)` 插件与 LX 风格脚本都能加载、列出完整能力并在日志缓冲区中记录。`coda.sources.register` 注册的 `search@1`、`playback.audio@1`、`lyrics@1`、`auth@1`、`catalog@1`、`coda.home@1`、`coda.charts@1` 等能力由宿主按需调用。插件详情页可查看完整 `plugin.json` 信息、SHA256、执行「验证加载」、在「账号登录」区完成扫码 / 短信 / 网页登录或退出，并卸载插件（同时清理钥匙串凭据与账号缓存）。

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

测试覆盖工程配置、Info.plist 契约（名称、Bundle ID、后台音频、ATS）、LRC 解析规则、Swift 源码完整性、音频引擎特性（快起播、缓冲转圈、失败重试）、纯净插件壳契约（发现 / 搜索默认不调用内置曲源、空状态与「去添加插件源」、Audius 默认关闭与设置开关）、Audius 干净曲源过滤（杂音关键词与 60 秒下限镜像）、多自定义音乐源持久化与旧地址迁移、扩展 JSON 解析形态、接口测试按钮、JS 音源脚本引擎（`JavaScriptCore`、`globalThis.lx`、`on` / `send` / `request`、`md5`、头部元数据解析、15 秒超时）、`JSSourceScript` 文件存储、三种导入方式（文件 / URL / 粘贴）、插件源索引（`LocalizedText`、`index.json` 解析）、ZIP 解压（stored / deflate、路径穿越拒绝、SHA256 校验）、`PluginService` 安装 / 验证 / 运行时契约、插件商店界面与 `project.pbxproj` 新文件注册、键盘弹出时迷你播放条不顶起、搜索结果与发现页去重、顶部安全区遮罩、歌词切换清理、底部留白与深色模式自适应、迷你播放器外观以及仓库清洁检查。

## 说明

- 本项目为独立编写的干净实现。
- 默认不内置任何在线曲源；可选的内置 Audius 免费曲源默认关闭，开启后仅用于个人学习与试用。歌词回退使用公开 LRCLIB 歌词库。
