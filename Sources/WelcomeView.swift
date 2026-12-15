import AppKit
import SwiftUI

struct WelcomeView: View {
    static let popoverSize = NSSize(width: 340, height: 318)
    let start: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            WelcomeWorkBadge()

            VStack(spacing: 7) {
                Text("牛马，欢迎上岗")
                    .font(.system(size: 26, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("设好个人资料、月薪和作息，在菜单栏看每一秒的进账。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Button("开始使用", action: start)
                .liquidGlassButton(prominent: true)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .tint(Theme.accent)
                .padding(.top, 4)
        }
        .padding(.horizontal, 24)
        .frame(width: Self.popoverSize.width, height: Self.popoverSize.height)
    }
}

struct OnboardingPopoverView: View {
    @EnvironmentObject var store: AppStore
    @State private var showsSetup: Bool
    let chooseAvatar: ProfileAvatarPicker
    let resize: (CGSize) -> Void

    init(startsWithSetup: Bool, chooseAvatar: @escaping ProfileAvatarPicker, resize: @escaping (CGSize) -> Void) {
        _showsSetup = State(initialValue: startsWithSetup)
        self.chooseAvatar = chooseAvatar
        self.resize = resize
    }

    var body: some View {
        if showsSetup {
            SetupView(settings: store.settings, chooseAvatar: chooseAvatar, resize: resize)
        } else {
            WelcomeView {
                showsSetup = true
                resize(SetupView.profileSize)
            }
        }
    }
}

struct WelcomeWorkBadge: View {
    var body: some View {
        ZStack {
            Ellipse()
                .fill(RadialGradient(
                    colors: [Theme.accent.opacity(0.25), .clear],
                    center: .center,
                    startRadius: 15,
                    endRadius: 125
                ))
                .frame(width: 250, height: 158)

            Circle()
                .trim(from: 0.04, to: 0.82)
                .stroke(Theme.accent.opacity(0.24), lineWidth: 1)
                .frame(width: 185, height: 185)
                .rotationEffect(.degrees(-30))
                .scaleEffect(y: 0.68)
            Circle()
                .trim(from: 0.12, to: 0.92)
                .stroke(Theme.accent.opacity(0.17), style: StrokeStyle(lineWidth: 1, dash: [2, 5]))
                .frame(width: 225, height: 225)
                .rotationEffect(.degrees(22))
                .scaleEffect(y: 0.65)
            ForEach(0..<12) { index in
                let angle = Double(index) * .pi / 6
                Capsule()
                    .fill(Theme.accent.opacity(index.isMultiple(of: 3) ? 0.45 : 0.25))
                    .frame(width: 1.5, height: index.isMultiple(of: 3) ? 7 : 4)
                    .rotationEffect(.radians(angle + .pi / 2))
                    .offset(x: cos(angle) * 93, y: sin(angle) * 63)
            }
            Image(systemName: "sparkle")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(Theme.accent)
                .offset(x: 103, y: -38)
            Image(systemName: "sparkle")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.accent.opacity(0.65))
                .offset(x: -103, y: 34)
            Image(systemName: "sparkle")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.accent.opacity(0.44))
                .offset(x: -86, y: -48)
            Circle()
                .fill(Theme.accent.opacity(0.28))
                .frame(width: 5, height: 5)
                .offset(x: 116, y: 24)

            // macOS 26+ 的 .glassEffect（SwiftUI.SDFLayer）在 rotationEffect 下会错位并撑大背景，旋转工牌使用材质底面。
            VStack(spacing: 0) {
                Capsule()
                    .fill(Theme.accent)
                    .frame(width: 23, height: 11)
                    .overlay(alignment: .center) {
                        Capsule()
                            .fill(.white.opacity(0.55))
                            .frame(width: 12, height: 2)
                    }

                VStack(spacing: 2) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 76, height: 76)
                    Text("开工工牌")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(width: 106, height: 107)
                .background {
                    RoundedRectangle(cornerRadius: 17, style: .continuous)
                        .fill(.regularMaterial)
                        .overlay {
                            RoundedRectangle(cornerRadius: 17, style: .continuous)
                                .strokeBorder(.white.opacity(0.36), lineWidth: 1)
                        }
                }
                .shadow(color: .black.opacity(0.15), radius: 13, y: 6)
            }
            .rotationEffect(.degrees(-9))
        }
        .frame(width: 260, height: 156)
        .accessibilityHidden(true)
    }
}
