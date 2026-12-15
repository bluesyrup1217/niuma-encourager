import AppKit
import SwiftUI

struct DailyAdviceOrb: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var advice: DailyAdvice
    @State private var presented = false
    @State private var pinned = false
    @State private var hoveringOrb = false
    @State private var hoveringBubble = false
    @State private var dismissal: Task<Void, Never>?

    var body: some View {
        Button {
            pinned.toggle()
            presented = pinned
        } label: {
            AdviceBadge(isActive: hoveringOrb || pinned || presented)
                .frame(width: 32, height: 32)
                .frame(width: 38, height: 34)
                .contentShape(Circle())
                .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("AI 每日建议")
        .onHover { inside in
            hoveringOrb = inside
            if inside {
                dismissal?.cancel()
                presented = true
            } else {
                dismissAfterHover()
            }
        }
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            DailyAdviceBubble(state: store.privacyMode ? .hidden : advice.state,
                              startMinutes: store.startMinutes, isEnabled: advice.isEnabled,
                              refresh: { advice.refresh(store: store) },
                              setEnabled: { advice.setEnabled($0, store: store) })
            .onHover { inside in
                hoveringBubble = inside
                if inside { dismissal?.cancel() }
                else { dismissAfterHover() }
            }
        }
        .onChange(of: presented) { _, open in
            if !open {
                pinned = false
                hoveringBubble = false
                dismissal?.cancel()
            }
        }
        .onDisappear { dismissal?.cancel() }
    }

    private func dismissAfterHover() {
        dismissal?.cancel()
        guard !pinned, !hoveringOrb, !hoveringBubble else { return }
        dismissal = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled && !pinned && !hoveringOrb && !hoveringBubble { presented = false }
        }
    }
}

private struct AdviceBadge: View {
    // OpenAI Agents SDK 官方文档中的原始 SVG，随应用一起打包。
    private static let blossom = Bundle.main.url(forResource: "OpenAIBlossom", withExtension: "svg")
        .flatMap { NSImage(contentsOf: $0) }
    var isActive: Bool = false

    var body: some View {
        if #available(macOS 26.0, *) {
            ZStack {
                if let blossom = Self.blossom {
                    Image(nsImage: blossom)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .padding(5)
                } else {
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .semibold))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(isActive ? Theme.accentText : .primary)
            .glassEffect(.regular.tint(Theme.accent.opacity(isActive ? 0.28 : 0.10)).interactive(), in: Circle())
            .contentShape(Circle())
        } else {
            let tile = RoundedRectangle(cornerRadius: 9, style: .continuous)
            ZStack {
                tile.fill(.white)
                tile.strokeBorder(.black.opacity(0.10), lineWidth: 0.65)
                if let blossom = Self.blossom {
                    Image(nsImage: blossom)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .padding(0.5)
                } else {
                    Image(systemName: "sparkles")
                        .font(.system(size: 15, weight: .semibold))
                }
            }
            .foregroundStyle(.black)
        }
    }
}

struct DailyAdviceBubble: View {
    let state: DailyAdvice.State
    let startMinutes: Int
    let isEnabled: Bool
    let refresh: () -> Void
    let setEnabled: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkle")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("今日 AI 建议")
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if isEnabled && state != .hidden && state != .disabled {
                    IconButton(symbol: "arrow.clockwise", help: "重新生成 AI 建议", accented: true, action: refresh)
                        .disabled(state == .loading)
                        .opacity(state == .loading ? 0.45 : 1)
                }
            }

            switch state {
            case .disabled:
                message("每天在设定的上班时间，将昨天和本期的打卡天数、工时、加班及休息汇总发送到服务器，同时告知今天是否为工作日。")
                Divider()
                HStack(spacing: 12) {
                    Text("服务器按负载调度模型请求")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("开启每日建议") { setEnabled(true) }
                        .liquidGlassButton(prominent: true)
                        .fixedSize()
                }
            case .hidden:
                message("隐私模式下已暂停每日建议。解锁后可继续查看。")
            case .waiting:
                message("每天 \(Fmt.clock(startMinutes)) 后自动生成建议。电脑开机后首次运行应用时也会补生成。")
            case .missingCredential:
                message("这台 Mac 尚未配置 AI 内测凭证。配置后会自动生成。")
            case .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    message("正在整理今天的建议…")
                }
            case .unavailable:
                message("暂时无法生成建议，稍后会自动重试。")
            case let .ready(text):
                answer(text)
            case let .refreshFailed(previous, reason):
                answer(previous)
                message(reason)
            }

            if isEnabled && state != .hidden {
                Button("关闭自动建议") { setEnabled(false) }
                    .buttonStyle(PopoverActionButtonStyle(compact: true))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(width: 292, alignment: .leading)
        .padding(16)
    }

    private func answer(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 13))
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private func message(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
    }
}
