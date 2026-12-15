import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

typealias ProfileAvatarPicker = (@escaping (URL) -> Void) -> Void

struct ProfileAvatar: View, Equatable {
    private static let defaultImage = Bundle.main.url(forResource: "DefaultAvatar", withExtension: "jpg")
        .flatMap { NSImage(contentsOf: $0) }

    let data: Data?
    let size: CGFloat

    var body: some View {
        Group {
            if let image = data.flatMap({ NSImage(data: $0) }) ?? Self.defaultImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Text(PersonalProfile.defaultAvatar)
                    .font(.system(size: size * 0.68))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.primary.opacity(0.065))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay { Circle().strokeBorder(Color.primary.opacity(0.10)) }
        .accessibilityHidden(true)
    }
}

struct ProfileEditor: View {
    @Binding var profile: PersonalProfile
    let chooseAvatar: ProfileAvatarPicker
    @State private var avatarError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                ProfileAvatar(data: profile.avatarData, size: 42).equatable()
                Text("头像").fontWeight(.medium)
                Spacer(minLength: 4)
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        if profile.avatarData != nil {
                            Button("恢复默认") {
                                profile.avatarData = nil
                                avatarError = false
                            }
                            .accessibilityLabel("恢复默认头像")
                        }
                        Button(profile.avatarData == nil ? "选择图片…" : "更换图片…") {
                            chooseAvatar(importAvatar)
                        }
                        .accessibilityLabel(profile.avatarData == nil ? "选择头像图片" : "更换头像图片")
                    }
                }
            }
            .padding(.vertical, 10)

            if avatarError {
                Label("无法读取这张图片，请重新选择。", systemImage: "exclamationmark.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .padding(.bottom, 10)
            }

            Divider()
            SettingsRow("昵称", detail: "最多 \(PersonalProfile.nicknameLimit) 个字符。") {
                TextField("昵称", text: $profile.nickname, prompt: Text(PersonalProfile.defaultNickname))
                    .accessibilityLabel("昵称")
                    .frame(width: 164)
            }
            .onChange(of: profile.avatarData) { _, _ in avatarError = false }
        }
    }

    private func importAvatar(_ url: URL) {
        guard let data = ProfileImage.thumbnail(from: url) else {
            avatarError = true
            return
        }
        profile.avatarData = data
        avatarError = false
    }
}

enum ProfileImage {
    static func thumbnail(from url: URL) -> Data? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 192
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
