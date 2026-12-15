import AppKit
import SwiftUI

enum LiquidGlassVariant {
    case regular
    case clear

    @available(macOS 26.0, *)
    var glass: Glass {
        switch self {
        case .regular: return .regular
        case .clear: return .clear
        }
    }
}

enum LiquidGlassTransitionKind {
    case matchedGeometry
    case materialize
    case identity

    @available(macOS 26.0, *)
    var transition: GlassEffectTransition {
        switch self {
        case .matchedGeometry: return .matchedGeometry
        case .materialize: return .materialize
        case .identity: return .identity
        }
    }
}

/// 在 macOS 26+ 使用 GlassEffectContainer 统一合批并启用相邻液态玻璃融合与形变，低版本透明透传。
struct GlassGroup<Content: View>: View {
    let spacing: CGFloat?
    let content: Content

    init(spacing: CGFloat? = 12, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

/// 在 macOS 26+ 使用原生 NSGlassEffectView 承载浮窗与工具窗口背景，macOS 14–15 回退到 NSVisualEffectView。
struct LiquidGlassWindowBackground: NSViewRepresentable {
    var style: LiquidGlassVariant = .regular
    var cornerRadius: CGFloat = 16
    var tintColor: NSColor? = nil

    func makeNSView(context: Context) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = style == .clear ? .clear : .regular
            glass.cornerRadius = cornerRadius
            glass.tintColor = tintColor
            return glass
        }
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if #available(macOS 26.0, *), let glass = nsView as? NSGlassEffectView {
            glass.style = style == .clear ? .clear : .regular
            glass.cornerRadius = cornerRadius
            glass.tintColor = tintColor
        }
    }
}

@available(macOS 26.0, *)
private func makeLiquidGlass(_ variant: LiquidGlassVariant, tint: Color?, interactive: Bool) -> Glass {
    var glass = variant.glass
    if let tint {
        glass = glass.tint(tint)
    }
    return glass.interactive(interactive)
}

extension View {
    /// 容器级默认按钮样式：macOS 26.1+ 使用纯透无着色 .glass(.regular.interactive())，低版本回退 .bordered。
    @ViewBuilder
    func liquidGlassButtonStyle() -> some View {
        if #available(macOS 26.1, *) {
            self
                .buttonStyle(.glass(.regular.interactive()))
                .buttonBorderShape(.capsule)
        } else if #available(macOS 26.0, *) {
            self
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
        } else {
            self.buttonStyle(.bordered)
        }
    }

    /// 单个标准按钮的液态玻璃样式适配：支持普通/强调/着色/高透变体。
    @ViewBuilder
    func liquidGlassButton(prominent: Bool = false, tint: Color? = nil, clear: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                if let tint {
                    self
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                        .tint(tint)
                } else {
                    self
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                }
            } else if #available(macOS 26.1, *) {
                let glass = makeLiquidGlass(clear ? .clear : .regular, tint: tint, interactive: true)
                self
                    .buttonStyle(.glass(glass))
                    .buttonBorderShape(.capsule)
            } else if let tint {
                self
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .tint(tint)
            } else {
                self
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
            }
        } else {
            if prominent {
                if let tint {
                    self.buttonStyle(.borderedProminent).tint(tint)
                } else {
                    self.buttonStyle(.borderedProminent)
                }
            } else if let tint {
                self.buttonStyle(.bordered).tint(tint)
            } else {
                self.buttonStyle(.bordered)
            }
        }
    }

    /// 通用液态玻璃表面修饰器，macOS 26+ 使用原生 .glassEffect，低版本保持原有底色和描边。
    /// 注意：不要在祖先带 rotationEffect 的视图上使用 .glassEffect（macOS 26+ 的 SDFLayer 会错位并撑大背景）。
    @ViewBuilder
    func liquidGlassSurface<S: InsettableShape>(
        _ variant: LiquidGlassVariant = .regular,
        tint: Color? = nil,
        interactive: Bool = false,
        in shape: S,
        fallbackFill: Color? = nil,
        fallbackStroke: Color? = nil,
        fallbackStrokeWidth: CGFloat = 1
    ) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(makeLiquidGlass(variant, tint: tint, interactive: interactive), in: shape)
        } else {
            self
                .background {
                    if let fallbackFill {
                        shape.fill(fallbackFill)
                    }
                }
                .overlay {
                    if let fallbackStroke {
                        shape.strokeBorder(fallbackStroke, lineWidth: fallbackStrokeWidth)
                            .allowsHitTesting(false)
                    }
                }
        }
    }

    /// 替代旧 .regularMaterial 卡片的液态玻璃容器修饰器。
    /// 注意：不要在祖先带 rotationEffect 的视图上使用 .glassEffect（macOS 26+ 的 SDFLayer 会错位并撑大背景）。
    @ViewBuilder
    func liquidGlassCard<S: Shape, Fallback: View>(
        _ variant: LiquidGlassVariant = .regular,
        tint: Color? = nil,
        interactive: Bool = false,
        in shape: S,
        @ViewBuilder fallback: () -> Fallback
    ) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(makeLiquidGlass(variant, tint: tint, interactive: interactive), in: shape)
        } else {
            self.background(fallback())
        }
    }

    /// 交互式液态玻璃胶囊选择标签（用于摸鱼快捷分钟、支出分类、每周出勤日等）。
    @ViewBuilder
    func liquidGlassPill(
        selected: Bool,
        tint: Color = Theme.accent,
        selectedOpacity: Double = 0.32,
        prominentSelected: Bool = false,
        interactive: Bool = true,
        fallbackCornerRadius: CGFloat = 999,
        fallbackSelectedFill: Color = Theme.accentBg,
        fallbackUnselectedFill: Color = Color.primary.opacity(0.055),
        fallbackSelectedStroke: Color = Color.clear
    ) -> some View {
        if #available(macOS 26.0, *) {
            let glassTint: Color? = selected ? (prominentSelected ? tint : tint.opacity(selectedOpacity)) : nil
            self
                .glassEffect(makeLiquidGlass(.regular, tint: glassTint, interactive: interactive), in: Capsule())
                .contentShape(Capsule())
        } else {
            let shape = RoundedRectangle(cornerRadius: fallbackCornerRadius, style: .continuous)
            self
                .background(selected ? fallbackSelectedFill : fallbackUnselectedFill, in: shape)
                .overlay {
                    if fallbackSelectedStroke != .clear {
                        shape.strokeBorder(selected ? fallbackSelectedStroke : Color.clear, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(shape)
        }
    }

    @ViewBuilder
    func liquidGlassID<ID: Hashable & Sendable>(_ id: ID?, in namespace: Namespace.ID) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffectID(id, in: namespace)
        } else {
            self
        }
    }

    @ViewBuilder
    func liquidGlassUnion<ID: Hashable & Sendable>(id: ID?, namespace: Namespace.ID) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffectUnion(id: id, namespace: namespace)
        } else {
            self
        }
    }

    @ViewBuilder
    func liquidGlassTransition(_ kind: LiquidGlassTransitionKind) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffectTransition(kind.transition)
        } else {
            self
        }
    }

    @ViewBuilder
    func liquidScrollEdge(_ edges: Edge.Set = .vertical, hard: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            self.scrollEdgeEffectStyle(hard ? .hard : .soft, for: edges)
        } else {
            self
        }
    }
}
