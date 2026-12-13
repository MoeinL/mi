import SwiftUI
import Combine
import UIKit

private final class DImageCache {
    static let shared = DImageCache()
    private let memory = NSCache<NSURL, UIImage>()
    private let session: URLSession
    private init() {
        memory.countLimit = 400
        memory.totalCostLimit = 120 * 1024 * 1024
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 500 * 1024 * 1024, diskPath: "fmao_img_cache")
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: cfg)
    }
    func cached(_ url: URL) -> UIImage? { memory.object(forKey: url as NSURL) }
    func load(_ url: URL) async -> UIImage? {
        if let hit = memory.object(forKey: url as NSURL) { return hit }
        var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 15)
        req.setValue("Fmao/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let img = UIImage(data: data) else { return nil }
        memory.setObject(img, forKey: url as NSURL, cost: data.count)
        return img
    }
}

private struct DCachedImage<Placeholder: View>: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    @ViewBuilder let placeholder: () -> Placeholder
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                if contentMode == .fit {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            } else {
                placeholder()
            }
        }
        .onAppear {
            if image == nil, let url, let hit = DImageCache.shared.cached(url) {
                image = hit
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            if let hit = DImageCache.shared.cached(url) {
                image = hit
                return
            }
            image = await DImageCache.shared.load(url)
        }
    }
}

// Native discovery surface. TMDB is opt-in; bundled demo-poster assets are preview art only.
struct DiscoverDashboardView: View {
    @EnvironmentObject var store: AppStore
    private let embeddedTMDBKey = TMDBKeyVault.read()
    @AppStorage("discover.moduleOrder.v1") private var savedOrder = ""
    @AppStorage("discover.visibleModules.v1") private var savedVisible = "__all__"
    @StateObject private var catalog = DDiscoverCatalog()
    @State private var editing = false
    @State private var heroIndex = 0
    @State private var heroLogos: [Int: URL] = [:]
    @State private var sceneCategory = "欧美剧"

    private let defaults = DDiscoverModule.allCases
    private var moduleOrder: [DDiscoverModule] {
        let decoded = savedOrder.split(separator: ",").compactMap { DDiscoverModule(rawValue: String($0)) }
        return decoded.count == defaults.count && Set(decoded).count == defaults.count ? decoded : defaults
    }

    private var visibleModules: Set<DDiscoverModule> {
        if savedVisible == "__all__" { return Set(defaults) }
        return Set(savedVisible.split(separator: ",").compactMap { DDiscoverModule(rawValue: String($0)) })
    }

    var body: some View {
        NavigationStack {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 30) {
                ForEach(moduleOrder.filter { visibleModules.contains($0) }, id: \.self) { module in
                    section(module)
                }
                Button { editing = true } label: { Label("編輯發現頁布局", systemImage: "slider.horizontal.3").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 14) }.buttonStyle(.plain)
                Color.clear.frame(height: 12)
            }
            .padding(.bottom, 16)
        }
        .refreshable { await catalog.reload(key: embeddedTMDBKey); await store.loadHome() }
        .background(Color.white.ignoresSafeArea())
        .foregroundStyle(Color.black)
        .ignoresSafeArea(edges: .top)
        .toolbar(.hidden, for: .navigationBar)
        }
        .task(id: store.active?.id) { await store.loadHome() }
        .task(id: embeddedTMDBKey) { await catalog.load(key: embeddedTMDBKey) }
        .task(id: catalog.trending.first?.id) {
            for heroItem in catalog.trending.prefix(6) {
                await loadHeroLogo(for: heroItem)
            }
        }
        .sheet(isPresented: $editing) {
            DDiscoverLayoutEditor(order: moduleOrder, visible: visibleModules) { order, visible in
                savedOrder = order.map(\.rawValue).joined(separator: ",")
                savedVisible = visible.map(\.rawValue).sorted().joined(separator: ",")
            }
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .preferredColorScheme(.light)
    }

    @ViewBuilder private func section(_ module: DDiscoverModule) -> some View {
        switch module {
        case .hero: hero
        case .continueWatching: continueWatching
        case .ranked: ranked
        case .filmScenes: filmScenes
        case .animation: animation
        case .shortcuts: shortcuts
        case .topTen: topTen
        case .providers: providers
        }
    }

    private var hero: some View {
        let items = catalog.trending
        let item = items.isEmpty ? nil : items[heroIndex % items.count]
        let heroHeight: CGFloat = 540
        return ZStack(alignment: .bottom) {
            Color.clear
                .frame(height: heroHeight)
                .overlay {
                    if let path = item?.backdropPath, let url = catalog.imageURL(path, size: "w1280") {
                        DCachedImage(url: url, contentMode: .fill) { heroFallback }
                    } else { heroFallback }
                }
                .clipped()
            LinearGradient(colors: [.clear, .black.opacity(0.23), .black.opacity(0.88)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .center, spacing: 10) {
                if let item, let logoURL = heroLogos[item.id] {
                    DCachedImage(url: logoURL, contentMode: .fit) { heroTitleText(item) }
                        .frame(maxWidth: 260, maxHeight: 84)
                        .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
                } else {
                    heroTitleText(item)
                }
                if let item {
                    Text("\(item.mediaType == "tv" ? "影集" : "電影") · \(item.exactDate.isEmpty ? "日期未公布" : item.exactDate)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.88))
                } else {
                    Text("Fmao · 等待推荐")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.88))
                }
                if let item, !item.overview.isEmpty {
                    Text(item.overview).font(.subheadline).lineLimit(2).lineSpacing(3).multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.95))
                } else {
                    Text(item == nil ? (catalog.apiKeyMissing ? "新增 TMDB API Key，即可浏览即时电影与影集推荐。" : "正在准备今日推荐内容。") : "尚无简介")
                        .font(.subheadline).lineLimit(2).lineSpacing(3).multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.95))
                }
                if let item, item.voteAverage > 0 {
                    Label(String(format: "%.1f", item.voteAverage), systemImage: "star.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.yellow)
                }
                if items.count > 1 {
                    HStack(spacing: 5) {
                        ForEach(items.prefix(6).indices, id: \.self) { i in
                            Capsule()
                                .fill(i == heroIndex % items.count ? .white : .white.opacity(0.42))
                                .frame(width: i == heroIndex % items.count ? 17 : 5, height: 5)
                        }
                    }
                }
            }.padding(.horizontal, 28).padding(.bottom, 140).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: heroHeight).background(Color(white: 0.18))
                .overlay(alignment: .bottom) { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .white.opacity(0.82), location: 0.58), .init(color: .white, location: 1)], startPoint: .top, endPoint: .bottom).frame(height: 132).allowsHitTesting(false) }
                .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
                    guard catalog.trending.count > 1 else { return }
                    withAnimation(.easeInOut(duration: 0.35)) { heroIndex = (heroIndex + 1) % min(6, catalog.trending.count) }
                }
                .gesture(DragGesture(minimumDistance: 24).onEnded { value in
                    let count = min(6, catalog.trending.count)
                    guard count > 1 else { return }
                    if value.translation.width < -35 { heroIndex = (heroIndex + 1) % count }
                    else if value.translation.width > 35 { heroIndex = (heroIndex - 1 + count) % count }
                })
                .contentShape(Rectangle()).onTapGesture { if !items.isEmpty { heroIndex = (heroIndex + 1) % min(6, items.count) } }
        .frame(height: heroHeight).accessibilityElement(children: .combine).accessibilityHint("左右滑動或點按切換焦點推薦")
        .task(id: item?.id) {
            if let item { await loadHeroLogo(for: item) }
        }
    }
    private func heroTitleText(_ item: DTMDBTitle?) -> some View {
        Text(item?.title ?? "探索你的下一部\n心頭好")
            .font(.system(size: 38, weight: .bold, design: .rounded))
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.4), radius: 5, y: 2)
    }
    @MainActor private func loadHeroLogo(for item: DTMDBTitle) async {
        guard heroLogos[item.id] == nil else { return }
        let key = embeddedTMDBKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let type = item.mediaType == "tv" ? "tv" : "movie"
        guard var components = URLComponents(string: "https://api.themoviedb.org/3/\(type)/\(item.id)/images") else { return }
        components.queryItems = [URLQueryItem(name: "api_key", value: key), URLQueryItem(name: "language", value: "zh-CN"), URLQueryItem(name: "include_image_language", value: "zh,en,null")]
        guard let url = components.url else { return }
        var request = URLRequest(url: url); request.timeoutInterval = 10
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let result = try? JSONDecoder().decode(DTMDBLogoResponse.self, from: data),
              let path = result.logos.first?.filePath,
              let logoURL = URL(string: "https://image.tmdb.org/t/p/w500\(path)") else { return }
        heroLogos[item.id] = logoURL
    }
    private var heroFallback: some View { ZStack { Color(white: 0.13); Image(systemName: "sparkles.tv").font(.system(size: 38)).foregroundStyle(.white.opacity(0.36)) } }

    private var continueWatching: some View {
        VStack(alignment: .leading, spacing: 13) {
            heading("正在觀看", subtitle: "接著播放")
            if store.resume.isEmpty {
                HStack(spacing: 13) {
                    Image(systemName: store.active == nil ? "tv" : "checkmark.circle").font(.title2).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(store.active == nil ? "連接 Emby 以同步觀看進度" : "目前沒有待續看的內容").font(.subheadline.weight(.semibold))
                        Text("播放進度僅顯示 Emby 實際資料").font(.caption).foregroundStyle(.secondary)
                    }; Spacer()
                }.padding(16).background(Color.black.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) { ForEach(store.resume) { item in resumeCard(item) } }
                }
            }
            if let quote = catalog.quote {
                Button { Task { await catalog.loadQuote() } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "quote.opening").font(.caption).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(quote.text).font(.caption).foregroundStyle(.primary).lineLimit(2)
                            Text("—— \(quote.source)").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Color.black.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain)
            }
        }.padding(.horizontal, 20)
    }
    private func resumeCard(_ item: MediaItem) -> some View {
        let duration = max(1, Double(item.RunTimeTicks ?? 0) / 10_000_000)
        let position = max(0, Double(item.UserData?.PlaybackPositionTicks ?? 0) / 10_000_000)
        let progress = min(1, position / duration)
        return NavigationLink { DetailView(item: item) } label: {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                artwork(for: item, fallback: posterName(item.Id), ratio: 16/9).frame(width: 290, height: 164).clipped()
                LinearGradient(colors: [.clear, .black.opacity(0.62)], startPoint: .center, endPoint: .bottom)
                HStack { Text("看到 \(timeLabel(position))"); Spacer() }.font(.caption.weight(.semibold)).foregroundStyle(.white).padding(12)
                VStack { Spacer(); GeometryReader { g in ZStack(alignment: .leading) { Capsule().fill(.white.opacity(0.42)); Capsule().fill(.white).frame(width: g.size.width * progress) } }.frame(height: 3) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.Name).font(.subheadline.weight(.bold)).lineLimit(1)
                Text(resumeSubtitle(item)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.padding(11)
        }.frame(width: 290).background(.white).clipShape(RoundedRectangle(cornerRadius: 17)).overlay(RoundedRectangle(cornerRadius: 17).stroke(.black.opacity(0.08), lineWidth: 1))
        }.buttonStyle(.plain)
    }
    private func resumeSubtitle(_ item: MediaItem) -> String {
        var bits: [String] = []
        if let season = item.ParentIndexNumber, let episode = item.IndexNumber { bits.append(String(format: "第 %d 季 · 第 %d 集", season, episode)) }
        else if let year = item.ProductionYear { bits.append(String(year)) }
        bits.append(store.active?.name ?? "Emby")
        return bits.joined(separator: "  ·  ")
    }

    private var ranked: some View { posterGrid(title: "熱門排行", subtitle: "大家正在看的內容", items: catalog.trending, offset: 0, limit: 8) }
    private var animation: some View {
        VStack(alignment: .leading, spacing: 18) {
            posterRail(title: "動畫片單", subtitle: "動畫探索", items: catalog.animation.isEmpty ? [] : catalog.animation)
            if !catalog.bangumiItems.isEmpty {
                VStack(alignment: .leading, spacing: 11) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Bangumi 今日新番").font(.headline.weight(.bold))
                        Text("实时番组放送表").font(.caption).foregroundStyle(.secondary)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 11) {
                            ForEach(catalog.bangumiItems.prefix(12)) { bgm in
                                VStack(alignment: .leading, spacing: 6) {
                                    ZStack(alignment: .topTrailing) {
                                        Group {
                                            if let url = bgm.coverURL {
                                                DCachedImage(url: url, contentMode: .fill) { neutralArtwork }
                                            } else { neutralArtwork }
                                        }
                                        .frame(width: 116, height: 164).clipped().clipShape(RoundedRectangle(cornerRadius: 12))
                                        if bgm.score > 0 {
                                            Text(String(format: "%.1f", bgm.score))
                                                .font(.caption2.weight(.bold)).foregroundStyle(.white)
                                                .padding(.horizontal, 6).padding(.vertical, 3)
                                                .background(Color.black.opacity(0.68), in: Capsule()).padding(5)
                                        }
                                    }
                                    Text(bgm.displayName).font(.caption.weight(.semibold)).lineLimit(1)
                                    Text((bgm.airDate?.isEmpty == false ? bgm.airDate! : "连载中")).font(.caption2).foregroundStyle(.secondary)
                                }.frame(width: 116, alignment: .leading)
                            }
                        }
                    }
                }.padding(.horizontal, 20)
            }
        }
    }
    private var filmScenes: some View {
        VStack(alignment: .leading, spacing: 13) {
            heading("时下热门剧集", subtitle: "欧美剧 · 韩剧 · 日剧 · 短剧")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) { ForEach(["欧美剧", "韩剧", "日剧", "短剧"], id: \.self) { category in Button { sceneCategory = category } label: { Text(category).font(.caption.weight(.semibold)).foregroundStyle(sceneCategory == category ? .white : .black).padding(.horizontal, 14).padding(.vertical, 8).background(sceneCategory == category ? Color.blue : Color.gray.opacity(0.13), in: Capsule()) } } }
            }
            let titles = sceneCategory == "韩剧" ? catalog.korean : sceneCategory == "日剧" ? catalog.japanese : sceneCategory == "短剧" ? catalog.shortForm : catalog.series
            if titles.isEmpty { emptyHint(sceneCategory == "短剧" ? (catalog.didLoad ? "TMDB 短时长筛选无结果（单集时长 ≤20 分钟）" : "正在查询单集不超过20分钟的影集…") : (catalog.didLoad ? "此分类暂时没有结果" : "正在加载 TMDB 影集…")) }
            else { ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) { ForEach(Array(titles.prefix(8).enumerated()), id: \.element.id) { i, item in
                    NavigationLink { DTMDBMetadataDetail(item: item) } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        ZStack(alignment: .bottomLeading) {
                            artwork(for: item, fallback: posterName(item.id), ratio: 16/9).frame(width: 270, height: 152).clipped()
                            LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                            Text(item.title).font(.subheadline.weight(.bold)).foregroundStyle(.white).lineLimit(1).padding(11)
                        }.clipShape(RoundedRectangle(cornerRadius: 15))
                        Text("\(item.year)  ·  \(genreName(item.genreIDs.first))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(width: 270)
                    }.buttonStyle(.plain)
                } }
            }
            }
        }.padding(.horizontal, 20)
    }
    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 13) {
            heading("快速探索", subtitle: "挑一個方向開始")
            HStack(alignment: .top, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(["高分电影", "剧集", "短剧", "动画"], id: \.self) { category in
                        Button { sceneCategory = category == "高分电影" ? "欧美剧" : category == "剧集" ? "欧美剧" : category } label: {
                            VStack(spacing: 6) {
                                ZStack(alignment: .bottomTrailing) {
                                    RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.12)).frame(width: 68, height: 72)
                                    Image(systemName: category == "电影" ? "film" : category == "动画" ? "sparkles.tv" : category == "短剧" ? "play.rectangle" : "tv").font(.title2).foregroundStyle(.blue).frame(width: 68, height: 72)
                                    Image(["demo-poster-03", "demo-poster-06", "demo-poster-09", "demo-poster-11"][(["高分电影", "剧集", "短剧", "动画"].firstIndex(of: category) ?? 0)]).resizable().scaledToFill().frame(width: 25, height: 34).clipShape(RoundedRectangle(cornerRadius: 4)).rotationEffect(.degrees(7)).offset(x: 3, y: 2)
                                }
                                Text(category).font(.caption2.weight(.semibold)).lineLimit(1)
                            }.frame(maxWidth: .infinity)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }.padding(.horizontal, 20)
    }
    private var topTen: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("流媒体 Top 10", subtitle: "来自 TMDB Watch Providers 的地区剧集榜")
            if catalog.providers.isEmpty { emptyHint(catalog.didLoad ? "TMDB 未返回可用平台" : "正在载入播出平台…") }
            else { ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(catalog.providers.prefix(10).enumerated()), id: \.element.id) { _, provider in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack { Image(systemName: "laurel.leading").foregroundStyle(Color(red: 0.72, green: 0.57, blue: 0.28)); Text(provider.name.uppercased()).font(.caption.weight(.black)).lineLimit(1); Image(systemName: "laurel.trailing").foregroundStyle(Color(red: 0.72, green: 0.57, blue: 0.28)) }.frame(maxWidth: .infinity)
                            let titles = catalog.providerTitles[provider.id] ?? []
                            if titles.isEmpty { emptyHint("此平台暂无匹配剧集") }
                            else { ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 7) { ForEach(Array(titles.prefix(10).enumerated()), id: \.element.id) { rank, item in
                                    NavigationLink { DTMDBMetadataDetail(item: item) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        ZStack(alignment: .topLeading) { artwork(for: item, fallback: posterName(item.id), ratio: 2/3).frame(width: 55, height: 80).clipped(); Text("\(rank + 1)").font(.caption2.weight(.black)).foregroundStyle(.white).padding(4).background(Color.black.opacity(0.58), in: Circle()).padding(3) }
                                        Text(item.title).font(.system(size: 9, weight: .medium)).lineLimit(1).frame(width: 55, alignment: .leading)
                                    }
                                    }.buttonStyle(.plain)
                                } }
                            } }
                        }.padding(13).frame(width: 326, alignment: .leading).background(Color.gray.opacity(0.08), in: RoundedRectangle(cornerRadius: 20))
                    }
                }
            }
            }
        }.padding(.horizontal, 20)
    }
    private var providers: some View {
        VStack(alignment: .leading, spacing: 13) {
            heading("播出平台", subtitle: "平台 Logo · 2 × 3 斜拼片单")
            if catalog.providers.isEmpty { emptyHint(catalog.apiKeyMissing ? "载入 Watch Providers 平台目录" : (catalog.didLoad ? "平台目录暂不可用" : "正在载入平台…")) }
            else { ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) { ForEach(Array(catalog.providers.prefix(8).enumerated()), id: \.element.id) { i, provider in
                    let titles = catalog.providerTitles[provider.id] ?? []
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 6) {
                            if let path = provider.logoPath, let url = catalog.imageURL(path, size: "w92") {
                                DCachedImage(url: url, contentMode: .fit) {
                                    Text(provider.name).font(.caption.weight(.bold)).lineLimit(2)
                                }.frame(width: 80, height: 44)
                            } else { Text(provider.name).font(.subheadline.weight(.bold)).lineLimit(2) }
                            Text("TMDB · \(titles.count) 部").font(.caption2).foregroundStyle(.secondary)
                        }.frame(width: 82, alignment: .leading)
                        Spacer(minLength: 0)
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 4), count: 3), spacing: 4) {
                            ForEach(0..<6, id: \.self) { n in
                                if !titles.isEmpty {
                                    artwork(for: titles[n % titles.count], fallback: posterName(titles[n % titles.count].id), ratio: 2/3).frame(width: 34, height: 44).clipShape(RoundedRectangle(cornerRadius: 5))
                                } else {
                                    neutralArtwork.frame(width: 34, height: 44).clipShape(RoundedRectangle(cornerRadius: 5))
                                }
                            }
                        }.rotationEffect(.degrees(8))
                    }.padding(13).frame(width: 265, height: 138).background(Color.gray.opacity(0.08), in: RoundedRectangle(cornerRadius: 18)).clipShape(RoundedRectangle(cornerRadius: 18))
                } }
            } }
        }.padding(.horizontal, 20)
    }

    private func posterGrid(title: String, subtitle: String, items: [DTMDBTitle], offset: Int, limit: Int) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            heading(title, subtitle: subtitle)
            if items.isEmpty {
                emptyHint(catalog.apiKeyMissing ? "輸入 TMDB API Key 載入即時片單" : (catalog.didLoad ? "片單暫無結果" : "TMDB 載入中"))
            } else {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 11), count: 4), spacing: 14) {
                ForEach(Array(items.prefix(limit).enumerated()), id: \.element.id) { rank, item in
                    NavigationLink { DTMDBMetadataDetail(item: item) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            ZStack(alignment: .topLeading) {
                                artwork(for: item, fallback: posterName(item.id), ratio: 2/3).frame(maxWidth: .infinity).aspectRatio(2/3, contentMode: .fit).clipped().clipShape(RoundedRectangle(cornerRadius: 11))
                                Text(String(format: "%02d", rank + 1)).font(.caption2.weight(.black)).foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 5).background(.black.opacity(0.7), in: Capsule()).padding(6)
                            }
                            Text(item.title).font(.caption.weight(.semibold)).lineLimit(1)
                            Text(item.year).font(.caption2).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain)
                }
            }
            }
        }.padding(.horizontal, 20)
    }
    private func posterRail(title: String, subtitle: String, items: [DTMDBTitle]) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            heading(title, subtitle: subtitle)
            if items.isEmpty {
                emptyHint(catalog.apiKeyMissing ? "設定 TMDB API Key 後載入動畫片單" : (catalog.didLoad ? "動畫片單暫無結果" : "動畫片單載入中"))
            } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 11) { ForEach(Array(items.prefix(8).enumerated()), id: \.element.id) { _, item in
                    NavigationLink { DTMDBMetadataDetail(item: item) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            artwork(for: item, fallback: posterName(item.id), ratio: 2/3).frame(width: 126, height: 189).clipped().clipShape(RoundedRectangle(cornerRadius: 12))
                            Text(item.title).font(.caption.weight(.semibold)).lineLimit(1)
                            Text(item.year).font(.caption2).foregroundStyle(.secondary)
                        }.frame(width: 126, alignment: .leading)
                    }.buttonStyle(.plain)
                } }
            }
            }
        }.padding(.horizontal, 20)
    }
    private func shortcutCard(_ title: String, detail: String, image: String, color: Color, height: CGFloat) -> some View {
        Button { sceneCategory = title } label: {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 18).fill(color)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) { Text(title).font(.subheadline.weight(.bold)); Text(detail).font(.caption).foregroundStyle(.black.opacity(0.65)); Text("探索片單  ›").font(.caption2.weight(.semibold)).foregroundStyle(.blue) }
                    Spacer(minLength: 0)
                    Image(image).resizable().scaledToFill().frame(width: 48, height: 64).clipShape(RoundedRectangle(cornerRadius: 7)).rotationEffect(.degrees(5)).shadow(radius: 4)
                }.padding(12)
            }.frame(height: height)
        }.buttonStyle(.plain).clipShape(RoundedRectangle(cornerRadius: 18)).accessibilityLabel("探索：\(title)")
    }
    private func artwork(for item: MediaItem, fallback: String, ratio: CGFloat) -> some View {
        AuthenticatedPoster(item: item)
            .environmentObject(store)
            .accessibilityLabel(item.Name)
    }
    private func artwork(for item: DTMDBTitle, fallback: String, ratio: CGFloat) -> some View {
        Group {
            let selectedPath = ratio > 1 ? (item.backdropPath ?? item.posterPath) : (item.posterPath ?? item.backdropPath)
            let imageSize = ratio > 1 ? (item.backdropPath != nil ? "w780" : "w500") : (item.posterPath != nil ? "w500" : "w780")
            if let path = selectedPath, let url = catalog.imageURL(path, size: imageSize) {
                DCachedImage(url: url, contentMode: .fill) { neutralArtwork }
            } else { neutralArtwork }
        }.background(Color(white: 0.92))
    }
    private var neutralArtwork: some View { ZStack { Color(white: 0.91); Image(systemName: "film").font(.title2).foregroundStyle(.gray.opacity(0.65)) } }
    private func heading(_ title: String, subtitle: String) -> some View {
        let items: [DTMDBTitle]
        let embyItems: [MediaItem]
        switch title {
        case "正在觀看": items = []; embyItems = store.resume
        case "熱門排行": items = catalog.trending; embyItems = []
        case "動畫片單": items = catalog.animation; embyItems = []
        case "时下热门剧集": items = sceneCategory == "韩剧" ? catalog.korean : sceneCategory == "日剧" ? catalog.japanese : sceneCategory == "短剧" ? catalog.shortForm : catalog.series; embyItems = []
        case "流媒体 Top 10": items = Array(Set(catalog.providerTitles.values.flatMap { $0 }.map(\.id))).compactMap { id in catalog.providerTitles.values.flatMap { $0 }.first(where: { $0.id == id }) }; embyItems = []
        case "播出平台": items = catalog.providerTitles.values.flatMap { $0 }; embyItems = []
        default: items = catalog.trending; embyItems = []
        }
        return NavigationLink { DDiscoverSeeAllView(title: title, items: items, embyItems: embyItems) } label: {
            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 3) { Text(title).font(.title3.weight(.bold)); Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary).padding(.trailing, 2)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func emptyHint(_ text: String) -> some View {
        HStack(spacing: 9) { Image(systemName: "info.circle").foregroundStyle(.secondary); Text(text).font(.caption).foregroundStyle(.secondary) }.padding(.vertical, 8)
    }
    private func posterName(_ id: Int) -> String { posterName(String(id)) }
    private func posterName(_ id: String) -> String {
        let n = id.utf8.reduce(0) { ($0 + Int($1)) % 12 } + 1
        return "demo-poster-\(String(format: "%02d", n))"
    }
    private func timeLabel(_ seconds: Double) -> String {
        let s = Int(seconds); return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
    private func genreName(_ id: Int?) -> String { DDiscoverCatalog.genreNames[id ?? -1] ?? "精選" }
}

private enum DDiscoverModule: String, CaseIterable, Identifiable {
    case hero = "hero", continueWatching = "continue", ranked = "ranked", filmScenes = "scenes", animation = "animation", shortcuts = "shortcuts", topTen = "top10", providers = "providers"
    var id: String { rawValue }
    var title: String {
        switch self { case .hero: return "焦點輪播"; case .continueWatching: return "正在觀看"; case .ranked: return "熱門排行"; case .filmScenes: return "電影與影集"; case .animation: return "動畫片單"; case .shortcuts: return "快速探索"; case .topTen: return "串流熱門 Top 10"; case .providers: return "平台片單" }
    }
}

private struct DDiscoverLayoutEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var order: [DDiscoverModule]
    @State private var visible: Set<DDiscoverModule>
    let onSave: ([DDiscoverModule], Set<DDiscoverModule>) -> Void
    init(order: [DDiscoverModule], visible: Set<DDiscoverModule>, onSave: @escaping ([DDiscoverModule], Set<DDiscoverModule>) -> Void) {
        _order = State(initialValue: order); _visible = State(initialValue: visible); self.onSave = onSave
    }
    var body: some View {
        NavigationView {
            List {
                Section { ForEach(Array(order.enumerated()), id: \.element.id) { index, module in
                    HStack(spacing: 12) {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                        Text(module.title).font(.body)
                        Spacer()
                        Toggle("顯示", isOn: Binding(get: { visible.contains(module) }, set: { isOn in
                            if isOn { visible.insert(module) } else { visible.remove(module) }
                        })).labelsHidden()
                        Button { move(index, -1) } label: { Image(systemName: "chevron.up.circle") }.disabled(index == 0)
                        Button { move(index, 1) } label: { Image(systemName: "chevron.down.circle") }.disabled(index == order.count - 1)
                    }.buttonStyle(.plain)
                }.onMove(perform: move) }
                Section { Text("開關模組顯示，並使用上下箭頭或拖曳調整八個模組順序。") }.font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle("編輯發現頁").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("重設") { order = DDiscoverModule.allCases; visible = Set(DDiscoverModule.allCases) } }
                ToolbarItem(placement: .navigationBarTrailing) { Button("完成") { onSave(order, visible); dismiss() }.fontWeight(.semibold) }
            }
        }.navigationViewStyle(.stack)
    }
    private func move(_ from: Int, _ delta: Int) {
        let to = from + delta
        guard order.indices.contains(from), order.indices.contains(to) else { return }
        let value = order.remove(at: from); order.insert(value, at: to)
    }
    private func move(from source: IndexSet, to destination: Int) { order.move(fromOffsets: source, toOffset: destination) }
}

private struct DTMDBLogoResponse: Decodable {
    struct Logo: Decodable { let filePath: String; enum CodingKeys: String, CodingKey { case filePath = "file_path" } }
    let logos: [Logo]
}

private struct DTMDBMetadataDetail: View {
    let item: DTMDBTitle
    @EnvironmentObject private var store: AppStore
    @State private var logoURL: URL?
    @State private var isLoadingLogo = false
    @State private var matchedEmby: MediaItem?
    @State private var checkedEmby = false
    private var mediaLabel: String { item.mediaType == "tv" ? "影集" : "电影" }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ZStack(alignment: .bottomLeading) {
                    Color.clear
                        .frame(height: 250)
                        .overlay {
                            if let path = item.backdropPath, let url = URL(string: "https://image.tmdb.org/t/p/w1280\(path)") {
                                DCachedImage(url: url, contentMode: .fill) { Color(white: 0.14) }
                            } else { Color(white: 0.14) }
                        }
                        .clipped()
                    LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .center, endPoint: .bottom)
                    if let logoURL {
                        DCachedImage(url: logoURL, contentMode: .fit) {
                            Text(item.title).font(.largeTitle.bold()).foregroundStyle(.white)
                        }.frame(maxWidth: 260, maxHeight: 85).padding(18)
                    } else { Text(item.title).font(.largeTitle.bold()).foregroundStyle(.white).padding(18) }
                }
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Text(mediaLabel); Text("·"); Text(item.year == "—" ? "日期未公布" : item.year)
                        if item.voteAverage > 0 { Text("·"); Label(String(format: "%.1f", item.voteAverage), systemImage: "star.fill").foregroundStyle(.orange) }
                    }.font(.subheadline).foregroundStyle(.secondary)
                    if let matched = matchedEmby {
                        NavigationLink { DetailView(item: matched) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "play.fill")
                                Text(item.mediaType == "tv" ? "在 Emby 中查看剧集并播放" : "在 Emby 中立即播放")
                                    .fontWeight(.semibold)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .foregroundStyle(.white)
                            .background(Color.blue, in: RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(.plain)
                    } else if store.active == nil {
                        Text("连接 Emby 服务器后，将自动匹配库内影片并显示播放按钮").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    } else if checkedEmby {
                        Text("当前已连 Emby 媒体库暂无此片（TMDB ID: \(item.id)）").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    } else {
                        Text("正在匹配 Emby 媒体库…").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(item.overview.isEmpty ? "TMDB 尚未提供简介。" : item.overview).font(.body).foregroundStyle(.primary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 24)
            }
        }
        .frame(maxWidth: .infinity).background(Color.white)
        .navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task(id: item.id) {
            async let logoTask: Void = loadLogo()
            if store.active != nil {
                matchedEmby = await store.findByTMDB(item.id, mediaType: item.mediaType)
                checkedEmby = true
            }
            _ = await logoTask
        }
    }
    @MainActor private func loadLogo() async {
        let key = TMDBKeyVault.read()
        guard !isLoadingLogo, !key.isEmpty else { return }
        isLoadingLogo = true
        defer { isLoadingLogo = false }
        let type = item.mediaType == "tv" ? "tv" : "movie"
        guard var components = URLComponents(string: "https://api.themoviedb.org/3/\(type)/\(item.id)/images") else { return }
        components.queryItems = [URLQueryItem(name: "api_key", value: key), URLQueryItem(name: "language", value: "zh-CN"), URLQueryItem(name: "include_image_language", value: "zh,en,null")]
        guard let url = components.url else { return }
        var request = URLRequest(url: url); request.timeoutInterval = 12
        guard let (data, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
              let result = try? JSONDecoder().decode(DTMDBLogoResponse.self, from: data),
              let path = result.logos.first?.filePath else { return }
        logoURL = URL(string: "https://image.tmdb.org/t/p/w500\(path)")
    }
}

private struct DTMDBTitle: Decodable, Identifiable {
    let id: Int
    let title: String
    let overview: String
    let posterPath: String?
    let backdropPath: String?
    let voteAverage: Double
    let releaseDate: String
    let firstAirDate: String
    var mediaType: String
    let genreIDs: [Int]
    var exactDate: String { releaseDate.isEmpty ? firstAirDate : releaseDate }
    var year: String { exactDate.isEmpty ? "—" : String(exactDate.prefix(4)) }
    enum CodingKeys: String, CodingKey { case id, title, name, originalTitle = "original_title", originalName = "original_name", overview, posterPath = "poster_path", backdropPath = "backdrop_path", voteAverage = "vote_average", releaseDate = "release_date", firstAirDate = "first_air_date", mediaType = "media_type", genreIDs = "genre_ids" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(Int.self, forKey: .id)) ?? 0
        title = (try? c.decode(String.self, forKey: .title)) ?? (try? c.decode(String.self, forKey: .name)) ?? (try? c.decode(String.self, forKey: .originalTitle)) ?? (try? c.decode(String.self, forKey: .originalName)) ?? "未命名"
        overview = (try? c.decode(String.self, forKey: .overview)) ?? ""
        posterPath = try? c.decodeIfPresent(String.self, forKey: .posterPath)
        backdropPath = try? c.decodeIfPresent(String.self, forKey: .backdropPath)
        voteAverage = (try? c.decode(Double.self, forKey: .voteAverage)) ?? 0
        releaseDate = (try? c.decode(String.self, forKey: .releaseDate)) ?? ""
        firstAirDate = (try? c.decode(String.self, forKey: .firstAirDate)) ?? ""
        mediaType = (try? c.decode(String.self, forKey: .mediaType)) ?? "movie"
        genreIDs = (try? c.decode([Int].self, forKey: .genreIDs)) ?? []
    }
}
private struct DTMDBList: Decodable { let results: [DTMDBTitle] }
private struct DTMDBProviderList: Decodable { let results: [DTMDBProvider] }
private struct DTMDBProvider: Decodable, Identifiable {
    let providerID: Int
    let name: String
    let logoPath: String?
    var id: Int { providerID }
    enum CodingKeys: String, CodingKey { case providerID = "provider_id", name = "provider_name", logoPath = "logo_path" }
}

private struct DBangumiItem: Decodable, Identifiable {
    struct Images: Decodable { let large: String?; let common: String? }
    struct Rating: Decodable { let score: Double? }
    let id: Int
    let name: String
    let nameCn: String?
    let airDate: String?
    let images: Images?
    let rating: Rating?
    var displayName: String { (nameCn?.isEmpty == false ? nameCn : nil) ?? name }
    var score: Double { rating?.score ?? 0 }
    var coverURL: URL? {
        guard let s = images?.large ?? images?.common else { return nil }
        return URL(string: s.replacingOccurrences(of: "http://", with: "https://"))
    }
    enum CodingKeys: String, CodingKey { case id, name, nameCn = "name_cn", airDate = "air_date", images, rating }
}
private struct DBangumiDay: Decodable { let items: [DBangumiItem] }
private struct DHitokotoResp: Decodable { let hitokoto: String; let from: String? }
private struct DMovieQuote { let text: String; let source: String }

@MainActor private final class DDiscoverCatalog: ObservableObject {
    @Published var trending: [DTMDBTitle] = []
    @Published var series: [DTMDBTitle] = []
    @Published var korean: [DTMDBTitle] = []
    @Published var japanese: [DTMDBTitle] = []
    @Published var shortForm: [DTMDBTitle] = []
    @Published var animation: [DTMDBTitle] = []
    @Published var bangumiItems: [DBangumiItem] = []
    @Published var quote: DMovieQuote? = DMovieQuote(text: "不要温顺地走进那个良夜。", source: "星际穿越")
    @Published var providers: [DTMDBProvider] = []
    @Published var providerTitles: [Int: [DTMDBTitle]] = [:]
    @Published var apiKeyMissing = true
    @Published var didLoad = false
    private var currentKey = ""
    static let genreNames: [Int: String] = [28:"動作",12:"冒險",16:"動畫",35:"喜劇",80:"犯罪",99:"紀錄",18:"劇情",10751:"家庭",14:"奇幻",36:"歷史",27:"恐怖",10402:"音樂",9648:"懸疑",10749:"愛情",878:"科幻",10770:"電視電影",53:"驚悚",10752:"戰爭",37:"西部",10759:"動作冒險",10762:"兒童",10763:"新聞",10764:"實境",10765:"科幻奇幻",10766:"肥皂劇",10767:"談話",10768:"戰爭政治"]

    func imageURL(_ path: String, size: String) -> URL? { URL(string: "https://image.tmdb.org/t/p/\(size)\(path)") }
    func reload(key: String) async {
        currentKey = ""
        didLoad = false
        await load(key: key)
    }
    func loadQuote() async {
        guard let url = URL(string: "https://v1.hitokoto.cn/?c=h") else { return }
        var req = URLRequest(url: url); req.timeoutInterval = 8
        if let (data, resp) = try? await URLSession.shared.data(for: req),
           (resp as? HTTPURLResponse)?.statusCode == 200,
           let res = try? JSONDecoder().decode(DHitokotoResp.self, from: data),
           !res.hitokoto.isEmpty {
            quote = DMovieQuote(text: res.hitokoto, source: (res.from?.isEmpty == false ? res.from! : "影视台词"))
        }
    }
    private func loadBangumi() async -> [DBangumiItem] {
        guard let url = URL(string: "https://api.bgm.tv/calendar") else { return [] }
        var req = URLRequest(url: url); req.timeoutInterval = 10
        req.setValue("Fmao/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let days = try? JSONDecoder().decode([DBangumiDay].self, from: data) else { return [] }
        return Array(days.flatMap(\.items).prefix(16))
    }

    func load(key: String) async {
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
        apiKeyMissing = clean.isEmpty
        didLoad = false
        guard !clean.isEmpty else { trending = []; animation = []; series = []; korean = []; japanese = []; shortForm = []; providers = []; providerTitles = [:]; currentKey = ""; didLoad = false; return }
        guard currentKey != clean else { return }
        currentKey = clean
        didLoad = false
        async let trendingResult = request("trending/all/week", key: clean, type: DTMDBList.self)
        async let animationResult = request("discover/movie", key: clean, extra: ["with_genres":"16", "sort_by":"popularity.desc"], type: DTMDBList.self)
        async let seriesResult = request("discover/tv", key: clean, extra: ["with_origin_country":"US|GB|CA|AU", "sort_by":"popularity.desc", "language":"zh-CN"], type: DTMDBList.self)
        async let koreanResult = request("discover/tv", key: clean, extra: ["with_origin_country":"KR", "sort_by":"popularity.desc", "language":"zh-CN"], type: DTMDBList.self)
        async let japaneseResult = request("discover/tv", key: clean, extra: ["with_origin_country":"JP", "sort_by":"popularity.desc", "language":"zh-CN"], type: DTMDBList.self)
        async let shortResult = request("discover/tv", key: clean, extra: ["with_runtime.lte":"20", "with_runtime.gte":"1", "sort_by":"popularity.desc", "language":"zh-CN"], type: DTMDBList.self)
        async let providerResult = request("watch/providers/tv", key: clean, extra: ["watch_region":"US"], type: DTMDBProviderList.self)
        async let bgmResult = loadBangumi()
        async let quoteTask: Void = loadQuote()
        let (trend, anim, tv, kr, jp, short, prov, bgm, _) = await (trendingResult, animationResult, seriesResult, koreanResult, japaneseResult, shortResult, providerResult, bgmResult, quoteTask)
        guard currentKey == clean else { return }
        bangumiItems = bgm
        trending = Array((trend?.results ?? []).filter { $0.id > 0 }.prefix(20))
        animation = Array((anim?.results ?? []).filter { $0.id > 0 }.prefix(20))
        series = Array((tv?.results ?? []).filter { $0.id > 0 }.prefix(20).map { var title = $0; title.mediaType = "tv"; return title })
        korean = Array((kr?.results ?? []).filter { $0.id > 0 }.prefix(20).map { var title = $0; title.mediaType = "tv"; return title })
        japanese = Array((jp?.results ?? []).filter { $0.id > 0 }.prefix(20).map { var title = $0; title.mediaType = "tv"; return title })
        shortForm = Array((short?.results ?? []).filter { $0.id > 0 }.prefix(20).map { var title = $0; title.mediaType = "tv"; return title })
        providers = Array((prov?.results ?? []).filter { !$0.name.isEmpty }.prefix(10))
        providerTitles = [:]
        didLoad = (trend != nil || anim != nil || tv != nil || kr != nil || jp != nil || short != nil || prov != nil)
        await withTaskGroup(of: (Int, [DTMDBTitle]).self) { group in
            for provider in providers {
                let providerID = provider.id
                group.addTask {
                    let result = await self.request("discover/tv", key: clean, extra: ["with_watch_providers": String(providerID), "watch_region": "US", "sort_by": "popularity.desc", "language": "zh-CN"], type: DTMDBList.self)
                    let titles = (result?.results ?? []).prefix(10).map { item -> DTMDBTitle in var copy = item; copy.mediaType = "tv"; return copy }
                    return (providerID, Array(titles))
                }
            }
            for await (providerID, titles) in group { providerTitles[providerID] = titles }
        }
    }
    private func request<T: Decodable>(_ endpoint: String, key: String, extra: [String: String] = [:], type: T.Type) async -> T? {
        guard var components = URLComponents(string: "https://api.themoviedb.org/3/\(endpoint)") else { return nil }
        components.queryItems = [URLQueryItem(name: "api_key", value: key), URLQueryItem(name: "language", value: "zh-CN")] + extra.filter { $0.key != "language" }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { return nil }
        do {
            var request = URLRequest(url: url); request.timeoutInterval = 18
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try JSONDecoder().decode(T.self, from: data)
        } catch { return nil }
    }
}


private struct DDiscoverSeeAllView: View {
    let title: String
    let items: [DTMDBTitle]
    let embyItems: [MediaItem]
    @EnvironmentObject private var store: AppStore
    @State private var sortMode = 0
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)
    private var sortedItems: [DTMDBTitle] {
        switch sortMode {
        case 1: return items.sorted { $0.voteAverage > $1.voteAverage }
        case 2: return items.sorted { $0.exactDate > $1.exactDate }
        default: return items
        }
    }
    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .center, spacing: 17) {
                if !sortedItems.isEmpty {
                    ForEach(sortedItems) { item in
                        NavigationLink { DTMDBMetadataDetail(item: item) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                DCachedImage(url: imageURL(item.posterPath ?? item.backdropPath), contentMode: .fill) {
                                    Rectangle().fill(Color.gray.opacity(0.12)).overlay(Image(systemName: "film").foregroundStyle(.gray))
                                }.frame(maxWidth: .infinity).aspectRatio(2/3, contentMode: .fit).clipped().clipShape(RoundedRectangle(cornerRadius: 10))
                                Text(item.title).font(.caption.weight(.semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                Text(item.exactDate.isEmpty ? "日期未公布" : item.exactDate).font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }.buttonStyle(.plain)
                    }
                } else if !embyItems.isEmpty {
                    ForEach(embyItems) { item in
                        NavigationLink { DetailView(item: item) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                AuthenticatedPoster(item: item).environmentObject(store).frame(maxWidth: .infinity).aspectRatio(2/3, contentMode: .fit).clipped().clipShape(RoundedRectangle(cornerRadius: 10))
                                Text(item.Name).font(.caption.weight(.semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                Text(item.ProductionYear.map { String($0) } ?? "日期未公布").font(.caption2).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                    }
                }
            }.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 28)
            if sortedItems.isEmpty && embyItems.isEmpty {
                VStack(spacing: 10) { Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary); Text("暂無片單").font(.headline); Text("此栏目完整列表目前没有可显示内容。已连接 Emby 后可在續看栏目查看进度。").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                    .frame(maxWidth: .infinity).padding(.top, 70)
            }
        }
        .frame(maxWidth: .infinity).background(Color.white)
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button("依热度排序") { sortMode = 0 }
                    Button("依评分排序") { sortMode = 1 }
                    Button("依日期排序") { sortMode = 2 }
                } label: { Image(systemName: "ellipsis") }
                .accessibilityLabel("列表选项")
            }
        }
    }
    private func imageURL(_ path: String?) -> URL? {
        guard let path else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/w500\(path)")
    }
}
