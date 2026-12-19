# YueTune

YueTune 是一个干净、纯粹的 iOS 原生音乐播放器，使用 SwiftUI + AVPlayer 从零编写。

- 应用名称：YueTune
- Bundle ID：`com.yuetune.app`
- 版本：1.4.0（Build 8）
- 最低系统：iOS 16.0（兼容 iOS 16–27）
- 依赖：仅系统框架，无任何第三方库

## 功能

- **发现**：每日精选、最近播放（同一首歌去重后展示）、六个快捷分类（流行 / 华语 / 欧美 / 日语 / 纯音乐 / 摇滚）与横向歌曲货架；货架固定使用干净、官方专辑封面的 iTunes 目录并按「歌名 + 歌手」去重；顶部带状态栏磨砂遮罩，滚动内容不会撞到时间。
- **搜索**：输入即搜，默认使用免密钥、免注册的公开 Audius 完整曲源，可播放整首歌曲（包括超长串烧，不按时长过滤）；结果按「歌名 + 歌手」去重；不可用时自动回退 iTunes Search 试听片段。弹出键盘时悬浮迷你播放条固定在屏幕底部，不会顶到「搜索」标题或搜索框上。
- **音乐源**：设置中可在「默认完整曲源 · Audius」「iTunes 试听」之间切换，并管理多个自定义音乐源（点选切换、编辑、删除、添加前可真实测试接口）。
- **JS 音源脚本**：内置基于系统 `JavaScriptCore` 的自定义音源脚本引擎，兼容标准 LX 风格的 `.js` 音源脚本（`globalThis.lx`、`on` / `send` / `request`、`utils.crypto.md5`、`utils.buffer`、`utils.zlib`、`setTimeout`、`console` 与文件头 `@name` / `@version` / `@author` 元数据）。设置中可「从文件导入」「从 URL 下载导入」或「粘贴脚本代码」，查看平台标签、初始化状态与运行日志，并一键验证初始化或启用为当前 JS 音源。启用后播放歌曲时优先尝试用当前 JS 脚本解析播放地址，失败或未启用时无缝回退原有直链，Audius / iTunes / 自定义 JSON 音乐源照常工作。
- **插件源与插件**：设置中可订阅 `index.json` 插件源（例如 `https://cdn.jsdelivr.net/gh/GJY1026/coda-plugins@main/index.json`），浏览索引里的插件列表并在安装前校验 `sha256`；支持安装 `.codaplugin`（标准 ZIP，内置零依赖 stored / deflate 解压，拒绝路径穿越）或直接 `.js`，也可从文件导入 `.codaplugin` / `.zip`。已安装插件支持启用 / 停用、查看 `plugin.json` 信息与 SHA256、一键「验证加载」、查看运行日志与卸载。**安装并启用的 `.codaplugin` 会直接接入真实搜索、播放、歌词与发现页**：搜索页的来源选择器会列出已安装的搜索插件（如汽水音乐、网易云音乐）和只做播放解析的插件（如映匣），选中后输入即调用插件的 `search@1.searchSongs` 并展示真实结果；插件返回的登录 / 权限 / 网络错误会原样显示中文提示，不会伪装成 0 首；播放时先调用插件的 `playback.audio@1.getAudioSource`（支持 `qualityOptions` 音质选择与逐级回退），失败时可回退到解析型插件，再回退直链；歌词优先调用插件的 `lyrics@1.getLyrics`（兼容 LRC、KRC / YRC 逐字歌词并转换为标准 LRC），失败时回退 LRCLIB；发现页会追加插件的 `coda.home@1` 推荐货架与 `coda.charts@1` 榜单预览；每个插件详情页内置「账号登录」，支持扫码（`createQr` / `checkLogin`，二维码本地生成）、短信验证码（`sendSmsCode` / `smsLogin`）、网页登录（`openWebSession`）与退出登录，凭据保存在系统钥匙串。
- **音乐库**：喜欢的音乐、自定义播放列表（新建 / 重命名 / 删除 / 添加歌曲）、最近播放、本地导入音频（mp3 / m4a / flac / wav 等），右上角齿轮进入设置。
- **全屏播放页**：从封面提取主色渐变背景、可拖动进度条、播放 / 暂停 / 上一首 / 下一首、随机与循环模式、收藏、播放队列、添加到歌单；AVPlayer 快起播配置，缓冲时播放按钮与迷你条显示加载转圈，缓冲超过 12 秒提示「网络较慢，正在缓冲…」，加载失败显示「播放失败」并可一键重试。
- **同步歌词**：自动从公开 LRCLIB 歌词库获取 LRC 歌词，切歌时立即清空上一首歌词并显示加载状态，无歌词时提示「暂无同步歌词」；随播放进度滚动并高亮当前行，点按任意行可跳转；可一键切换封面 / 歌词。
- **后台播放**：`AVAudioSession` 播放类别 + `UIBackgroundModes: audio`，支持锁屏、控制中心与耳机线控（`MPRemoteCommandCenter` / `MPNowPlayingInfoCenter`），处理来电打断与耳机拔出自动暂停。
- **本地持久化**：喜欢的音乐、歌单、最近播放、播放队列、音乐源选择、自定义音乐源列表与播放偏好保存在本机。

## 音乐源

设置中提供内置曲源与自定义音乐源管理：

- **默认完整曲源 · Audius**：使用公开免费的 Audius REST API（`https://api.audius.co/v1/tracks/search` 与 `/v1/tracks/{id}/stream`），无需密钥和注册，可播放完整歌曲；当 Audius 出错或没有结果时自动回退到 iTunes 试听。
- **iTunes 试听**：公开免费的 iTunes Search API，返回 30 秒试听片段，速度快、覆盖全。
- **自定义音乐源**：在「自定义音乐源」中可保存多个 JSON 接口，点选任意一条即切换为当前音乐源，支持左滑或菜单编辑 / 删除，点「添加音乐源」填写名称与接口地址；「测试接口」会用 `hello` 真实请求一次并显示「连接成功 · 返回 X 首」或真实 HTTP / 解析错误。
  - 地址可包含 `{query}` 占位符；未包含时会自动追加 `term` 与 `limit` 查询参数。
  - 支持顶层数组 `[...]`，或 `{ "results": [...] }`、`{ "data": [...] }`、`{ "songs": [...] }`、`{ "list": [...] }`、`{ "items": [...] }`、`{ "tracks": [...] }`，以及嵌套的 `{ "data": { "songs": [...] } }`、`{ "data": { "list": [...] } }`、`{ "result": { "songs": [...] } }`。
  - 单条歌曲字段支持：`title` / `name` / `songName`（也兼容 `trackName` / `song`）、`artist` / `singer` / `author` / `artists`、`album` / `albumName`、`artwork_url` / `artworkUrl` / `cover` / `pic` / `picUrl`、`stream_url` / `streamUrl` / `url` / `audio` / `playUrl` / `preview_url`、`duration` / `dt` / `length`。
  - 搜索结果按「歌名 + 歌手」去重，不按时长过滤，长串烧保持可搜索。
  - 旧版本保存的单个自定义接口地址会在首次启动时自动迁移为一条自定义音乐源。
- **JS 音源脚本**：在「JS 音源脚本」中导入 `.js` 脚本后，列表会显示名称、版本、作者、平台标签（`wy` / `tx` / `kg` / `kw` / `mg`）与实时初始化状态（就绪 / 加载失败 + 原因）；点开详情可查看解析信息、最近运行日志，执行「验证初始化」、启用 / 停用或删除。
  - 脚本元数据保存在 `UserDefaults`，脚本正文单独存放在 `Documents/js-sources/{id}.js`，不占用 `UserDefaults` 空间。
  - 脚本运行在独立的串行队列与独立 `JSContext` 中，初始化与地址解析均带 15 秒超时保护，不会卡住界面。
  - 搜索页顶部曲源徽标在启用 JS 音源时会显示「JS 音源 · 脚本名」。
- **插件源与插件**：在「插件源与插件」中粘贴 `index.json` 地址订阅插件源，列表显示仓库名称、插件数量与更新时间，点按进入浏览全部插件（名称、版本、作者、标签、说明）；安装 / 更新按钮会实时显示进度与真实错误提示，安装前按索引提供的 `sha256` 校验安装包。
  - `.codaplugin` 是标准 ZIP 包，内含 `plugin.json`（`id`、`name`、`version`、`author`、`description`、`main`、`host`、`permissions`，名称与说明支持纯字符串或 `zh-Hans` / `en` 本地化字典）与入口 JS 及同目录资源文件。
  - 内置纯 Swift ZIP 解压器（Central Directory + Local File Header 解析、`Compression` 框架 deflate 解压、CRC32 校验、拒绝 `..` / 绝对路径 / 符号链接），插件文件解压到 `Documents/plugins/{id}/`，不依赖任何第三方库。
  - 插件运行在独立的 `JavaScriptCore` 上下文与串行队列中，提供完整的 `coda` 宿主接口：`codec`（UTF-8 / Hex / Base64 / 拼接，纯 JS 实现保持真实 `Uint8Array`）、`crypto`（MD5 / SHA1 / SHA256 / HMAC-SHA1 / HMAC-SHA256 / AES-CBC / AES-ECB / 随机字节 / UUID）、`storage`（按插件隔离的持久键值 JSON）、`secrets`（系统钥匙串保存、卸载时清除）、`net`（`fetch` / `upload`：方法、请求头、查询、字符串与二进制请求体、Cookie 罐持久化、`redirect: 'manual'` 手动重定向、超时、`Set-Cookie` 原始读取、`text` / `json` / `bytes` / `arrayBuffer` 响应）、`files`（`describe` 文件描述）、`ui`（`openPage` 网页登录桥与 `openWebSession` 可视化登录窗口）、`i18n`、`log`、`sources`（`register` 能力注册与 `error` 可读错误）；`module.exports.activate(coda)` 插件与 LX 风格脚本都能加载、列出完整能力并在日志缓冲区中记录。`coda.sources.register` 注册的 `search@1`、`playback.audio@1`、`lyrics@1`、`auth@1`、`catalog@1`、`coda.home@1`、`coda.charts@1` 等能力由宿主按需调用。
  - 插件详情页可查看完整 `plugin.json` 信息、SHA256、执行「验证加载」（导出键、注册音源与最近日志缓冲区）、在「账号登录」区完成扫码 / 短信 / 网页登录或退出，并卸载插件（同时清理钥匙串凭据与账号缓存）。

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

测试覆盖工程配置、Info.plist 契约（名称、Bundle ID、后台音频、ATS）、LRC 解析规则、Swift 源码完整性、音频引擎特性（快起播、缓冲转圈、失败重试）、音乐源选择与 Audius 客户端（不按时长过滤）、多自定义音乐源持久化与旧地址迁移、扩展 JSON 解析形态、接口测试按钮、JS 音源脚本引擎（`JavaScriptCore`、`globalThis.lx`、`on` / `send` / `request`、`md5`、头部元数据解析、15 秒超时）、`JSSourceScript` 文件存储、三种导入方式（文件 / URL / 粘贴）、插件源索引（`LocalizedText`、`index.json` 解析）、ZIP 解压（stored / deflate、路径穿越拒绝、SHA256 校验）、`PluginService` 安装 / 验证 / 运行时契约、插件商店界面与 `project.pbxproj` 新文件注册、键盘弹出时迷你播放条不顶起、搜索结果与发现页去重、顶部安全区遮罩、歌词切换清理、底部留白与深色模式自适应、迷你播放器外观以及仓库清洁检查。

## 说明

- 在线搜索、完整曲源与歌词分别来自公开免费的 Audius REST API、iTunes Search API 与 LRCLIB，仅用于个人学习与试用。
- 本项目为独立编写的干净实现。
