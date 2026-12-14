import SwiftUI

/// Single launch animation: a dark, tilted, multi-column poster wall.
/// Replaces the old two-step entry (logo splash + six-page onboarding).
/// Auto-enters the home screen in ~2.2s, tap to skip,
/// Reduce Motion = static wall with a quick fade.
struct PosterWallLaunchView: View {
    let completion: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    @State private var finished = false

    private let columns: [[Int]] = [
        [1, 5, 9, 3],
        [2, 6, 10, 4],
        [7, 11, 8, 12]
    ]
    private let speeds: [Double] = [44, -54, 38]

    private func finish() {
        guard !finished else { return }
        finished = true
        completion()
    }

    var body: some View {
        GeometryReader { proxy in
            let posterWidth = proxy.size.width * 0.36
            let posterHeight = posterWidth * 1.5
            let spacing: CGFloat = 14
            let period = 4 * (posterHeight + spacing)

            ZStack {
                Color.black.ignoresSafeArea()

                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
                    let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
                    HStack(alignment: .top, spacing: spacing) {
                        ForEach(Array(columns.enumerated()), id: \.offset) { columnIndex, posters in
                            VStack(spacing: spacing) {
                                ForEach(0..<16, id: \.self) { i in
                                    Image("demo-poster-\(String(format: "%02d", posters[i % posters.count]))")
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: posterWidth, height: posterHeight)
                                        .clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .stroke(Color.white.opacity(0.14), lineWidth: 1)
                                        )
                                        .shadow(color: .black.opacity(0.55), radius: 16, y: 10)
                                }
                            }
                            .offset(y: columnOffset(column: columnIndex, time: t, period: period))
                        }
                    }
                    .rotationEffect(.degrees(reduceMotion ? 0 : -8))
                    .scaleEffect(shown ? 1.12 : (reduceMotion ? 1.12 : 1.3))
                    .opacity(shown ? 1 : 0)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
                .ignoresSafeArea()

                // Dark vignette so the wall reads as a backdrop, never a white flash.
                LinearGradient(
                    colors: [.black.opacity(0.88), .black.opacity(0.25), .black.opacity(0.35), .black.opacity(0.92)],
                    startPoint: .top, endPoint: .bottom
                )
                .ignoresSafeArea()

                Circle().fill(Color.orange.opacity(0.28)).frame(width: 320).blur(radius: 90)
                    .offset(x: -120, y: -260)
                Circle().fill(Color.pink.opacity(0.24)).frame(width: 300).blur(radius: 90)
                    .offset(x: 130, y: 280)

                VStack(spacing: 18) {
                    Spacer()
                    ZStack {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 84, height: 84)
                            .shadow(color: .pink.opacity(0.45), radius: 28, y: 12)
                        Image(systemName: "play.fill")
                            .foregroundStyle(.white)
                            .font(.system(size: 32, weight: .bold))
                            .offset(x: 3)
                    }
                    Text("Fmao")
                        .font(.system(size: 46, weight: .black, design: .rounded))
                        .tracking(1)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 14, y: 6)
                    Text("你的影像宇宙")
                        .font(.system(size: 16, weight: .medium))
                        .tracking(4)
                        .foregroundStyle(.white.opacity(0.82))
                    Spacer()
                    Text("点按跳过")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                        .padding(.bottom, max(proxy.safeAreaInsets.bottom, 16))
                }
                .scaleEffect(shown || reduceMotion ? 1 : 0.86)
                .offset(y: shown || reduceMotion ? 0 : 26)
                .opacity(shown ? 1 : 0)
            }
            .background(Color.black)
        }
        .preferredColorScheme(.dark)
        .contentShape(Rectangle())
        .onTapGesture { finish() }
        .accessibilityLabel("Fmao 启动动画，点按跳过")
        .task {
            withAnimation(reduceMotion ? .easeIn(duration: 0.25) : .spring(response: 0.85, dampingFraction: 0.82)) {
                shown = true
            }
            try? await Task.sleep(nanoseconds: reduceMotion ? 700_000_000 : 2_200_000_000)
            if !Task.isCancelled { finish() }
        }
    }

    private func columnOffset(column: Int, time: Double, period: CGFloat) -> CGFloat {
        guard !reduceMotion, period > 0 else { return -period / 2 }
        let speed = speeds[column % speeds.count]
        let travelled = (time * abs(speed)).truncatingRemainder(dividingBy: Double(period))
        // Up columns drift from 0 to -period; the down column from -period to 0.
        // The poster sequence repeats every `period`, so the loop is seamless.
        return speed >= 0 ? -CGFloat(travelled) - period / 2 : CGFloat(travelled) - period - period / 2
    }
}
