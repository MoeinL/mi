import SwiftUI

/// A self-contained first-run experience. Artwork is intentionally local-only.
struct OnboardingView: View {
    let completion: () -> Void
    @State private var page = 0
    @State private var progress: CGFloat = 0
    @State private var transitioning = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private struct TimerID: Equatable {
        let page: Int
        let scenePhase: ScenePhase
        let reducedMotion: Bool
    }

    private func resetTiming(for nextPage: Int) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            transitioning = true
            progress = nextPage == 5 ? 1 : 0
        }
    }

    private func selectPage(_ nextPage: Int) {
        guard nextPage != page, (0..<6).contains(nextPage) else { return }
        resetTiming(for: nextPage)
        page = nextPage
    }

    private func advance() {
        guard !transitioning, scenePhase == .active else { return }
        if page < 5 { selectPage(page + 1) } else { completion() }
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                OBBackground()
                VStack(spacing: 0) {
                    HStack {
                        Spacer()
                        Button(action: completion) {
                            Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
                                .frame(width: 42, height: 42).contentShape(Rectangle())
                        }
                        .accessibilityLabel("跳過引導")
                    }.padding(.horizontal, 18)
                    TabView(selection: Binding(get: { page }, set: { selectPage($0) })) {
                        OBPage1(reducedMotion: reduceMotion, active: page == 0).tag(0)
                        OBPage2(reducedMotion: reduceMotion, active: page == 1).tag(1)
                        OBPage3(reducedMotion: reduceMotion, active: page == 2).tag(2)
                        OBPage4(reducedMotion: reduceMotion, active: page == 3).tag(3)
                        OBPage5(reducedMotion: reduceMotion, active: page == 4).tag(4)
                        OBPage6(reducedMotion: reduceMotion, active: page == 5).tag(5)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.45), value: page)
                    .accessibilityLabel("引導頁面")
                    .accessibilityValue("第 \(page + 1) 頁，共 6 頁")
                    .frame(maxHeight: .infinity)
                    OBFooter(page: page, progress: progress, isTransitioning: transitioning || scenePhase != .active, advance: advance, reducedMotion: reduceMotion)
                        .padding(.horizontal, 22)
                        .padding(.bottom, max(proxy.safeAreaInsets.bottom, 12))
                }
            }
        }
        .tint(.blue)
        .preferredColorScheme(.light)
        .onChange(of: scenePhase) { _ in resetTiming(for: page) }
        .task(id: TimerID(page: page, scenePhase: scenePhase, reducedMotion: reduceMotion)) {
            let timerID = TimerID(page: page, scenePhase: scenePhase, reducedMotion: reduceMotion)
            guard !Task.isCancelled else { return }
            resetTiming(for: timerID.page)
            guard timerID.scenePhase == .active else { return }
            do {
                // Every entry, including the first page and foreground resume, gets a short lock.
                try await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled,
                      timerID == TimerID(page: page, scenePhase: scenePhase, reducedMotion: reduceMotion) else { return }
                transitioning = false
                guard timerID.page < 5 else { return }
                if !timerID.reducedMotion {
                    withAnimation(.linear(duration: 5)) { progress = 1 }
                }
                try await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, scenePhase == .active,
                      timerID == TimerID(page: page, scenePhase: scenePhase, reducedMotion: reduceMotion) else { return }
                selectPage(timerID.page + 1)
            } catch {
                // A page, scene phase, or accessibility change cancels this timer.
                return
            }
        }
    }
}

private struct OBBackground: View {
    var body: some View {
        ZStack {
            Color.white
            Circle().fill(Color.pink.opacity(0.22)).frame(width: 360).blur(radius: 80).offset(x: -150, y: -300)
            Circle().fill(Color.purple.opacity(0.18)).frame(width: 300).blur(radius: 80).offset(x: 170, y: -180)
            Circle().fill(Color.blue.opacity(0.18)).frame(width: 370).blur(radius: 80).offset(x: 130, y: 330)
        }.ignoresSafeArea()
    }
}

private struct OBFooter: View {
    let page: Int
    let progress: CGFloat
    let isTransitioning: Bool
    let advance: () -> Void
    let reducedMotion: Bool
    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 7) {
                ForEach(0..<6, id: \.self) { index in
                    if index == page {
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.gray.opacity(0.20))
                                Capsule().fill(Color.blue).frame(width: proxy.size.width * min(max(progress, 0), 1))
                            }
                        }.frame(width: 34, height: 7)
                    } else {
                        Capsule().fill(index < page ? Color.blue : Color.gray.opacity(0.20))
                            .frame(width: 7, height: 7)
                    }
                }
            }
            .id(page) // Discard the previous page's in-flight fill animation.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("引導進度，第 \(page + 1) 頁，共 6 頁")
            Button(action: advance) {
                Text(page == 5 ? "開始使用" : "繼續")
                    .font(.system(size: 17, weight: .bold)).foregroundColor(.white)
                    .frame(maxWidth: .infinity).frame(height: 56)
                    .background(isTransitioning ? Color.gray : Color.blue, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(OBPressStyle())
            .disabled(isTransitioning)
            .accessibilityLabel(page == 5 ? "開始使用" : "下一頁")
        }
    }
}

private struct OBPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1).animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

private struct OBPageShell<Content: View>: View {
    let title: String; let subtitle: String; let active: Bool; let reducedMotion: Bool; @ViewBuilder let content: Content
    @State private var revealed = false
    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                content.frame(minHeight: 250).padding(.horizontal, 18)
                VStack(spacing: 9) {
                    Text(title).font(.system(size: 31, weight: .bold, design: .rounded)).multilineTextAlignment(.center)
                    Text(subtitle).font(.system(size: 16)).foregroundColor(.secondary).multilineTextAlignment(.center).lineSpacing(3)
                }.padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 16)
                    .blur(radius: revealed ? 0 : 10).opacity(revealed ? 1 : 0)
                    .onChange(of: active) { isActive in
                        if !isActive {
                            var transaction = Transaction(); transaction.disablesAnimations = true
                            withTransaction(transaction) { revealed = false }
                        } else if reducedMotion { revealed = true }
                        else { withAnimation(.easeOut(duration: 0.45)) { revealed = true } }
                    }
                    .onAppear { if active { if reducedMotion { revealed = true } else { withAnimation(.easeOut(duration: 0.45)) { revealed = true } } } }
            }.frame(maxWidth: .infinity).padding(.top, 6)
        }
    }
}

private struct OBPoster: View {
    let number: Int; var radius: CGFloat = 12
    var body: some View {
        GeometryReader { proxy in
            Image("demo-poster-\(String(format: "%02d", number))")
                .resizable().scaledToFill()
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .accessibilityHidden(true)
        }
    }
}

private struct OBPage1: View {
    let reducedMotion: Bool
    let active: Bool
    var body: some View { OBPageShell(title: "你的影像宇宙", subtitle: "把喜愛的故事，收進一個安靜而漂亮的地方。", active: active, reducedMotion: reducedMotion) {
        OBDepthPosters(reducedMotion: reducedMotion, active: active)
    }.accessibilityElement(children: .combine).accessibilityLabel("你的影像宇宙。把喜愛的故事，收進一個安靜而漂亮的地方。") }
}
private struct OBDepthPosters: View {
    let reducedMotion: Bool
    let active: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reducedMotion || !active)) { context in
            let t = reducedMotion ? 0.0 : context.date.timeIntervalSinceReferenceDate
            ZStack {
                OBPoster(number: 3).frame(width: 126, height: 188).blur(radius: 5).opacity(0.65).rotationEffect(.degrees(-10)).offset(x: -104 + CGFloat(sin(t * 0.34) * 15), y: 12)
                OBPoster(number: 7).frame(width: 148, height: 216).blur(radius: 2).opacity(0.82).rotationEffect(.degrees(9)).offset(x: 105 + CGFloat(cos(t * 0.27) * 13), y: -2)
                OBPoster(number: 1).frame(width: 170, height: 246).overlay {
                    VStack {
                        Text("N").font(.system(size: 28, weight: .black, design: .rounded)).foregroundStyle(.white)
                            .frame(width: 54, height: 54)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.72), lineWidth: 1.2))
                            .shadow(color: .black.opacity(0.3), radius: 10, y: 5)
                            .padding(.top, 16)
                        Spacer()
                    }
                }.shadow(color: .black.opacity(0.22), radius: 24, y: 16).offset(x: CGFloat(sin(t * 0.18) * 7), y: CGFloat(cos(t * 0.22) * 4))
            }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.top, 20)
        }
    }
}

private struct OBPage2: View {
    let reducedMotion: Bool
    let active: Bool
    var body: some View { OBPageShell(title: "所有格式，都在一起", subtitle: "電影、影集與特別收藏，瀏覽起來始終流暢。", active: active, reducedMotion: reducedMotion) { OBStreamingRows(reducedMotion: reducedMotion, active: active) }
        .accessibilityElement(children: .combine).accessibilityLabel("所有格式，都在一起。電影、影集與特別收藏，瀏覽起來始終流暢。") }
}
private struct OBStreamingRows: View {
    let reducedMotion: Bool
    let active: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reducedMotion || !active)) { c in
            let t = reducedMotion ? 0 : c.date.timeIntervalSinceReferenceDate
            VStack(spacing: 10) {
                OBRow(items: [5, 9, 2], size: CGSize(width: 162, height: 92), offset: CGFloat(sin(t * 0.35) * 36))
                OBRow(items: [4, 8, 11, 6], size: CGSize(width: 82, height: 116), offset: CGFloat(cos(t * 0.28) * -30))
                OBRow(items: [10, 12, 3], size: CGSize(width: 176, height: 58), offset: CGFloat(sin(t * 0.24) * 42))
            }.frame(maxWidth: .infinity, maxHeight: .infinity).clipped().mask(LinearGradient(colors: [.clear, .black.opacity(0.9), .black, .black, .white, .clear], startPoint: .top, endPoint: .bottom))
        }
    }
}
private struct OBRow: View {
    let items: [Int]; let size: CGSize; let offset: CGFloat
    var body: some View { HStack(spacing: 10) { ForEach(Array(items.enumerated()), id: \.offset) { _, n in OBPoster(number: n).frame(width: size.width, height: size.height) } }.fixedSize().offset(x: offset) }
}

private struct OBPage3: View {
    let reducedMotion: Bool
    let active: Bool
    var body: some View { OBPageShell(title: "你的收藏，有它的秩序", subtitle: "用標籤與票券整理每一場值得記住的放映。", active: active, reducedMotion: reducedMotion) { OBTickets(reducedMotion: reducedMotion, active: active) }
        .accessibilityElement(children: .combine).accessibilityLabel("你的收藏，有它的秩序。用標籤與票券整理每一場值得記住的放映。") }
}
private struct OBTickets: View {
    let reducedMotion: Bool
    let active: Bool
    var body: some View { ZStack { OBTicket(number: 8, title: "MIDNIGHT RUN", angle: -8, delay: 0, reducedMotion: reducedMotion, active: active).offset(x: -58, y: 12); OBTicket(number: 2, title: "THE ARCHIVE", angle: 0, delay: 0.08, reducedMotion: reducedMotion, active: active); OBTicket(number: 11, title: "LAST LIGHT", angle: 8, delay: 0.16, reducedMotion: reducedMotion, active: active).offset(x: 58, y: 12) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
}
private struct OBTicket: View {
    let number: Int; let title: String; let angle: Double; let delay: Double; let reducedMotion: Bool; let active: Bool
    @State private var show = false
    private func reveal() { if reducedMotion { show = true } else { withAnimation(.spring(response: 0.55, dampingFraction: 0.78).delay(delay)) { show = true } } }
    var body: some View { HStack(spacing: 10) { OBPoster(number: number, radius: 7).frame(width: 64, height: 106); VStack(alignment: .leading, spacing: 8) { Text("NOCTRA").font(.system(size: 9, weight: .bold)).tracking(1.3); Text(title).font(.system(size: 11, weight: .bold)).lineLimit(2); Spacer(); HStack(spacing: 2) { ForEach(0..<12, id: \.self) { i in Rectangle().fill(Color.black.opacity(i.isMultiple(of: 3) ? 0.9 : 0.35)).frame(width: i.isMultiple(of: 3) ? 2 : 1, height: 20) } } }.frame(maxWidth: .infinity, alignment: .leading) }.padding(12).frame(width: 214, height: 130).background { OBTicketShape().fill(Color.white, style: FillStyle(eoFill: true)) }.clipShape(Rectangle()).shadow(color: .black.opacity(0.14), radius: 12, y: 8).rotationEffect(.degrees(show ? angle : 0)).scaleEffect(show ? 1 : 0.85).opacity(show ? 1 : 0).onAppear { if active { reveal() } }.onChange(of: active) { isActive in if isActive { reveal() } else { var transaction = Transaction(); transaction.disablesAnimations = true; withTransaction(transaction) { show = false } } }.accessibilityHidden(true) }
}
private struct OBTicketShape: Shape {
    func path(in r: CGRect) -> Path { var p = Path(); let mid = r.midY; p.addRoundedRect(in: r, cornerSize: CGSize(width: 10, height: 10)); p.addEllipse(in: CGRect(x: -10, y: mid - 13, width: 26, height: 26)); p.addEllipse(in: CGRect(x: r.maxX - 16, y: mid - 13, width: 26, height: 26)); return p }
}

private struct OBPage4: View {
    let reducedMotion: Bool
    let active: Bool
    var body: some View { OBPageShell(title: "接著看，永不錯過", subtitle: "在一張卡片裡，掌握正在追的進度與下一集。", active: active, reducedMotion: reducedMotion) { OBSeriesCard(reducedMotion: reducedMotion, active: active) }
        .accessibilityElement(children: .combine).accessibilityLabel("接著看，永不錯過。在一張卡片裡，掌握正在追的進度與下一集。") }
}
private struct OBSeriesCard: View {
    let reducedMotion: Bool; let active: Bool; @State private var appeared = false
    private func animate() { if reducedMotion { appeared = true } else { withAnimation(.spring(response: 0.55, dampingFraction: 0.78)) { appeared = true } } }
    var body: some View { VStack(alignment: .leading, spacing: 15) {
        HStack(spacing: 14) { OBPoster(number: 12, radius: 10).frame(width: 88, height: 126); VStack(alignment: .leading, spacing: 8) { HStack { Text("THE LAST OF US").font(.system(size: 16, weight: .bold)); Spacer(); Image(systemName: "play.fill").font(.caption) }; Text("S1 · E04  Please Hold My Hand").font(.caption).foregroundColor(.secondary); Spacer(); HStack(spacing: 7) { Image(systemName: "play.tv"); Text("HBO Max") }.font(.caption2).foregroundColor(.secondary); Text("完結").font(.caption2.weight(.bold)).padding(.horizontal, 8).padding(.vertical, 4).background(Color.green.opacity(0.14), in: Capsule()).foregroundColor(.green) }.frame(maxHeight: .infinity, alignment: .top) }
        VStack(alignment: .leading, spacing: 7) { HStack { Text("進度").font(.caption.weight(.semibold)); Spacer(); Text("68%").font(.caption.weight(.bold)) }; GeometryReader { geo in ZStack(alignment: .leading) { Capsule().fill(Color.black.opacity(0.08)); Capsule().fill(Color.blue).frame(width: geo.size.width * (appeared ? 0.68 : 0)) } }.frame(height: 7) }
    }.padding(18).frame(maxWidth: 390).frame(height: 198).background(.white, in: RoundedRectangle(cornerRadius: 22, style: .continuous)).shadow(color: .black.opacity(0.1), radius: 22, y: 12).scaleEffect(appeared ? 1 : 0.94).opacity(appeared ? 1 : 0).onAppear { if active { animate() } }.onChange(of: active) { isActive in if isActive { animate() } else { var transaction = Transaction(); transaction.disablesAnimations = true; withTransaction(transaction) { appeared = false } } }.accessibilityLabel("The Last of Us，第一季第四集，進度百分之六十八，已完結") }
}

private struct OBPage5: View {
    let reducedMotion: Bool
    let active: Bool
    var body: some View { OBPageShell(title: "熟悉的服務，一眼看見", subtitle: "不同媒體來源的服務標誌，陪你探索個人影像宇宙。", active: active, reducedMotion: reducedMotion) { OBOrbit(reducedMotion: reducedMotion, active: active) }
        .accessibilityElement(children: .combine).accessibilityLabel("熟悉的服務，一眼看見。不同媒體來源的服務標誌，陪你探索個人影像宇宙。") }
}
private struct OBOrbit: View {
    let reducedMotion: Bool
    let active: Bool
    private let services = [("Emby", "play.tv.fill"), ("Plex", "rectangle.stack.fill"), ("Cloud", "cloud.fill"), ("Home", "house.fill")]
    var body: some View { TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reducedMotion || !active)) { c in
        let t = reducedMotion ? 0 : c.date.timeIntervalSinceReferenceDate * 0.35
        ZStack { Circle().stroke(Color.black.opacity(0.08), style: StrokeStyle(lineWidth: 1, dash: [4, 6])).frame(width: 226, height: 226); OBPoster(number: 1, radius: 22).frame(width: 116, height: 168).shadow(color: .black.opacity(0.18), radius: 22, y: 10)
            ForEach(Array(services.enumerated()), id: \.offset) { index, item in let a = t + Double(index) * .pi / 2; OBServiceIcon(name: item.0, symbol: item.1).offset(x: CGFloat(cos(a) * 113), y: CGFloat(sin(a) * 113)) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityElement(children: .ignore).accessibilityLabel("NOCTRA，連接 Emby、Plex、Cloud 與 Home")
    } }
}
private struct OBServiceIcon: View {
    let name: String; let symbol: String
    var body: some View { VStack(spacing: 3) { Image(systemName: symbol).font(.system(size: 17, weight: .semibold)); Text(name).font(.system(size: 9, weight: .semibold)) }.foregroundColor(.black).frame(width: 58, height: 58).background(.white, in: Circle()).shadow(color: .black.opacity(0.12), radius: 10, y: 4) }
}

private struct OBPage6: View {
    let reducedMotion: Bool
    let active: Bool
    var body: some View { OBPageShell(title: "看見你的觀看節奏", subtitle: "簡單的統計，讓每一段時間都更有意義。", active: active, reducedMotion: reducedMotion) { OBStats(reducedMotion: reducedMotion, active: active) }
        .accessibilityElement(children: .combine).accessibilityLabel("看見你的觀看節奏。簡單的統計，讓每一段時間都更有意義。演示數據，僅供示意。") }
}
private struct OBStats: View {
    let reducedMotion: Bool; let active: Bool; @State private var progress: CGFloat = 0
    private func animate() { if reducedMotion { progress = 1 } else { withAnimation(.easeOut(duration: 0.9)) { progress = 1 } } }
    var body: some View { VStack(spacing: 10) {
        HStack(spacing: 10) { OBStatCard(title: "本週觀看", value: "12.4 小時") { OBHourlyBars(progress: progress) }.frame(maxWidth: .infinity); OBStatCard(title: "觀看趨勢", value: "近 24 小時") { OBAreaChart(progress: progress) }.frame(maxWidth: .infinity) }
        OBStatCard(title: "每週節奏", value: "日均 1.8 小時") { OBWeekBars(progress: progress) }.frame(maxWidth: .infinity)
        Text("演示數據 · 內置演示海報 · 非可播放資源").font(.system(size: 10)).foregroundColor(.secondary)
        Text("影片資訊來源 TheMovieDB · NOCTRA 與其非附屬關係").font(.system(size: 9)).foregroundColor(.secondary)
    }.padding(.vertical, 6).onAppear { if active { animate() } }.onChange(of: active) { isActive in if isActive { animate() } else { var transaction = Transaction(); transaction.disablesAnimations = true; withTransaction(transaction) { progress = 0 } } }
    }
}
private struct OBStatCard<Content: View>: View {
    let title: String; let value: String; @ViewBuilder let content: () -> Content
    var body: some View { VStack(alignment: .leading, spacing: 10) { Text(title).font(.caption.weight(.medium)).foregroundColor(.secondary); Text(value).font(.system(size: 20, weight: .bold, design: .rounded)); content().frame(height: 62) }.padding(14).background(.white.opacity(0.82), in: RoundedRectangle(cornerRadius: 18, style: .continuous)).shadow(color: .black.opacity(0.07), radius: 14, y: 6) }
}
private struct OBHourlyBars: View {
    let progress: CGFloat; let values: [CGFloat] = [0.28, 0.45, 0.8, 0.55, 0.35, 0.7, 0.92, 0.58]
    var body: some View { GeometryReader { g in HStack(alignment: .bottom, spacing: 6) { ForEach(Array(values.enumerated()), id: \.offset) { _, value in Capsule().fill(Color.blue.opacity(0.72)).frame(height: max(3, g.size.height * value * progress)) } }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom) } }
}
private struct OBAreaChart: View {
    let progress: CGFloat
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let values: [CGFloat] = [0.72, 0.55, 0.64, 0.34, 0.48, 0.25, 0.38, 0.16, 0.3]
            OBAreaShape(values: values, reveal: progress).fill(LinearGradient(colors: [Color.purple.opacity(0.38), Color.purple.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                .overlay(OBAreaShape(values: values, reveal: progress).stroke(Color.purple, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)))
        }
    }
}
private struct OBAreaShape: Shape {
    var values: [CGFloat]; var reveal: CGFloat
    var animatableData: CGFloat { get { reveal } set { reveal = newValue } }
    func path(in rect: CGRect) -> Path {
        guard values.count > 1 else { return Path() }
        let count = max(2, Int(CGFloat(values.count - 1) * reveal) + 1)
        let points = Array(values.prefix(count)).enumerated().map { i, v in CGPoint(x: rect.width * CGFloat(i) / CGFloat(values.count - 1), y: rect.height * v) }
        var p = Path(); p.move(to: CGPoint(x: points[0].x, y: rect.maxY)); p.addLine(to: points[0])
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i], dx = (b.x - a.x) / 3
            p.addCurve(to: b, control1: CGPoint(x: a.x + dx, y: a.y), control2: CGPoint(x: b.x - dx, y: b.y))
        }
        p.addLine(to: CGPoint(x: points.last!.x, y: rect.maxY)); p.closeSubpath(); return p
    }
}
private struct OBDonut: View {
    let progress: CGFloat
    var body: some View { ZStack { Circle().stroke(Color.purple.opacity(0.14), lineWidth: 10); Circle().trim(from: 0, to: 0.78 * progress).stroke(Color.purple, style: StrokeStyle(lineWidth: 10, lineCap: .round)).rotationEffect(.degrees(-90)); Image(systemName: "chart.bar.fill").foregroundColor(.purple) }.padding(5) }
}
private struct OBWeekBars: View {
    let progress: CGFloat; let values: [CGFloat] = [0.5, 0.72, 0.38, 0.86, 0.62, 0.95, 0.48]
    var body: some View { GeometryReader { g in HStack(alignment: .bottom, spacing: 8) { ForEach(Array(values.enumerated()), id: \.offset) { index, value in VStack(spacing: 5) { RoundedRectangle(cornerRadius: 4).fill(index == 3 ? Color.purple : Color.purple.opacity(0.22)).frame(height: max(3, g.size.height * value * progress)); Text(["一", "二", "三", "四", "五", "六", "日"][index]).font(.system(size: 9)).foregroundColor(.secondary) } }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom) } } }
}
