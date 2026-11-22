import SwiftUI
import AppKit
import BackupCore

// MARK: - 设计基调
//
// 整套界面借用 AirPods 配对卡片的设计语言：居中的产品图、克制的标题与说明、
// 一枚胶囊主按钮，以及作为次要操作的无边框文字按钮。所有控件均为 SwiftUI 原生组件。

enum CardMetrics {
    static let heroRadius: CGFloat = 30
    static let radius: CGFloat = 20
    static let innerRadius: CGFloat = 14
    static let padding: CGFloat = 20
    static let spacing: CGFloat = 18
    static let contentWidth: CGFloat = 620
    static let heroWidth: CGFloat = 520
}

extension Animation {
    /// 配对卡片出现与状态切换时使用的回弹曲线。
    static var cardSpring: Animation { .spring(response: 0.45, dampingFraction: 0.82) }
}

extension View {
    func cardSurface(radius: CGFloat = CardMetrics.radius, elevated: Bool = false) -> some View {
        self
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(.separator.opacity(0.55))
            }
            .shadow(color: .black.opacity(elevated ? 0.09 : 0), radius: elevated ? 26 : 0,
                    x: 0, y: elevated ? 12 : 0)
    }

    /// 页面统一的居中栏宽，让标题、卡片和按钮始终落在同一条视觉轴线上。
    func cardColumn(width: CGFloat = CardMetrics.contentWidth) -> some View {
        self.frame(maxWidth: width)
            .frame(maxWidth: .infinity)
    }

    /// 接近 AirPods 卡片的大圆角标题字。
    func roundedTitle(_ style: Font.TextStyle = .title2) -> some View {
        self.font(.system(style, design: .rounded, weight: .semibold))
    }
}

// MARK: - 产品图

/// 配对卡片中央的产品图位置：柔和的圆角色块承载原生 SF Symbols 图标，
/// 右下角的状态徽章模拟配对画面上的连接指示。
struct HeroArtwork: View {
    let symbol: String
    var tint: Color = .accentColor
    var badge: String?
    var badgeTint: Color = .accentColor
    var active = false
    var size: CGFloat = 112

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var appeared = false
    @ViewState private var sweep = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            // 两层错位的背板，用平面层次代替立体模型。
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(tint.opacity(0.07))
                .frame(width: size * 0.88, height: size * 0.88)
                .rotationEffect(.degrees(-9))
                .offset(x: -size * 0.07, y: size * 0.05)
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(tint.opacity(0.10))
                .frame(width: size * 0.94, height: size * 0.94)
                .rotationEffect(.degrees(6))
                .offset(x: size * 0.05, y: size * 0.02)

            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(LinearGradient(colors: [tint.opacity(0.24), tint.opacity(0.08)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [tint.opacity(0.35), tint.opacity(0.08)],
                                                     startPoint: .top, endPoint: .bottom))
                }
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.40, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(tint)
                        .contentTransition(.symbolEffect(.replace))
                        .shadow(color: tint.opacity(0.25), radius: 6, y: 2)
                }
                // 一道缓慢扫过的光泽。
                .overlay {
                    if !reduceMotion {
                        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                            .fill(LinearGradient(colors: [.clear, .white.opacity(active ? 0.30 : 0.16), .clear],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: size * 0.42)
                            .rotationEffect(.degrees(18))
                            .offset(x: sweep ? size * 1.5 : -size * 1.5)
                            .mask(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
                    }
                }
                .shadow(color: tint.opacity(0.18), radius: 14, y: 7)

            if let badge {
                Image(systemName: badge)
                    .font(.system(size: size * 0.13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: size * 0.28, height: size * 0.28)
                    .background(badgeTint, in: .circle)
                    .overlay { Circle().strokeBorder(Color(nsColor: .controlBackgroundColor), lineWidth: 3) }
                    .shadow(color: badgeTint.opacity(0.35), radius: 6, y: 2)
                    .padding(-4)
                    .contentTransition(.symbolEffect(.replace))
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(width: size, height: size)
        .scaleEffect(appeared ? (active && !reduceMotion ? 1.03 : 1) : 0.82)
        .opacity(appeared ? 1 : 0)
        .onAppear {
            withAnimation(.cardSpring) { appeared = true }
            sweep = true
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 2.6).repeatForever(autoreverses: false), value: sweep)
        .animation(reduceMotion ? nil : .easeInOut(duration: 1.6).repeatForever(autoreverses: true), value: active)
        .accessibilityHidden(true)
    }
}

// MARK: - 配对卡片

/// 居中产品图 + 标题 + 说明 + 操作区。总览、空状态和弹窗共用这一套骨架。
struct PairingCard<Artwork: View, Content: View, Actions: View>: View {
    @ViewBuilder var artwork: Artwork
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            artwork
                .padding(.bottom, 20)
            Text(title)
                .roundedTitle(.title)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle {
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                    .frame(maxWidth: 400)
            }
            content
            actions
                .padding(.top, 22)
        }
        .padding(.horizontal, 30)
        .padding(.vertical, 30)
        .frame(maxWidth: .infinity)
        .cardSurface(radius: CardMetrics.heroRadius, elevated: true)
    }
}

extension PairingCard where Content == EmptyView {
    init(@ViewBuilder artwork: () -> Artwork, title: String, subtitle: String? = nil,
         @ViewBuilder actions: () -> Actions) {
        self.artwork = artwork()
        self.title = title
        self.subtitle = subtitle
        self.content = EmptyView()
        self.actions = actions()
    }
}

// MARK: - 按钮

/// 胶囊形主按钮，对应配对卡片上的「连接」。
struct CapsuleButton: View {
    let title: String
    var systemImage: String?
    var prominent = true
    var fillsWidth = true
    let action: () -> Void

    var body: some View {
        styled
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .hoverLift(1.015)
    }

    @ViewBuilder
    private var styled: some View {
        if prominent {
            base.buttonStyle(CapsuleProminentStyle())
        } else {
            base.buttonStyle(.bordered)
        }
    }

    private var base: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .padding(.horizontal, fillsWidth ? 0 : 10)
        }
    }
}

/// 配对卡片上的主按钮样式：主题色胶囊、白色文字、按压回弹。
struct CapsuleProminentStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(
                Capsule()
                    .fill(LinearGradient(colors: [Color.accentColor.opacity(0.95), Color.accentColor],
                                         startPoint: .top, endPoint: .bottom))
            )
            .shadow(color: .accentColor.opacity(enabled ? 0.28 : 0), radius: 10, y: 4)
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.965 : 1)
            .brightness(configuration.isPressed ? -0.04 : 0)
            .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: configuration.isPressed)
    }
}

/// 次要操作：配对卡片下方的纯文字按钮。
struct TextActionButton: View {
    let title: String
    var systemImage: String?
    var tint: Color = .accentColor
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(tint)
        .controlSize(.regular)
    }
}

// MARK: - 状态徽章与分组卡片

struct StatusPill: View {
    let title: String
    var symbol: String?
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol) }
            Text(title)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(tint.opacity(0.12), in: .capsule)
        .lineLimit(1)
    }
}

/// 信息分组卡片：原生 Label 标题 + 卡片内容。
struct InfoCard<Content: View>: View {
    var title: String?
    var systemImage: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title {
                if let systemImage {
                    Label(title, systemImage: systemImage)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                } else {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            content
        }
        .padding(CardMetrics.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }
}

/// 卡片内的一行键值信息，直接使用原生 LabeledContent。
struct CardRow<Content: View>: View {
    let label: String
    @ViewBuilder var value: Content

    init(_ label: String, @ViewBuilder value: () -> Content) {
        self.label = label
        self.value = value()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            value
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.trailing)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

extension CardRow where Content == Text {
    init(_ label: String, value: String) {
        self.label = label
        self.value = Text(value)
    }
}

// MARK: - 页面骨架

/// 可滚动页面：内容在窗口中居中，并保持卡片之间的统一节奏。
struct CardPage<Content: View>: View {
    var width: CGFloat = CardMetrics.contentWidth
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: CardMetrics.spacing) {
                content
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 22)
            .cardColumn(width: width)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// 以表格或表单为主的页面：整块内容收进一张大卡片。
struct CardTablePage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(CardMetrics.spacing)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 窗口背景

struct CardWindowBackground: View {
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            LinearGradient(colors: [Color.accentColor.opacity(0.07), .clear],
                           startPoint: .top, endPoint: .center)
        }
        .ignoresSafeArea()
    }
}

// MARK: - 全局动效
//
// 页面切换、卡片出现与消失、内容移动、指针悬停都走同一套曲线；
// 系统开启「减弱动态效果」时全部退化为淡入淡出或直接呈现。

extension View {
    /// 卡片出现 / 消失：轻微上浮 + 缩放 + 透明度。
    func cardTransition() -> some View {
        self.transition(.asymmetric(
            insertion: .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.98)),
            removal: .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.99))
        ))
    }

    /// 指针悬停时轻微浮起，模拟配对卡片上按钮的按压反馈。
    func hoverLift(_ amount: CGFloat = 1.02) -> some View {
        modifier(HoverLift(amount: amount))
    }

    /// 数值变化时使用统一的弹簧曲线。
    func spring<V: Equatable>(_ value: V) -> some View {
        self.animation(.cardSpring, value: value)
    }

    /// 卡片按顺序上浮入场，滚动到可视区域时同样生效。
    func staggered(_ index: Int) -> some View {
        modifier(StaggeredAppear(index: index))
    }
}

private struct StaggeredAppear: ViewModifier {
    let index: Int
    @ViewState private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 14)
            .onAppear {
                guard !shown else { return }
                withAnimation(reduceMotion ? .easeInOut(duration: 0.12) : .cardSpring.delay(Double(index) * 0.05)) {
                    shown = true
                }
            }
    }
}

private struct HoverLift: ViewModifier {
    let amount: CGFloat
    @ViewState private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(hovering && enabled && !reduceMotion ? amount : 1)
            .animation(.snappy(duration: 0.18), value: hovering)
            .onHover { hovering = $0 }
    }
}

/// 页面级切换：新页从右侧滑入，旧页向左淡出。
struct PageTransition: ViewModifier {
    let forward: Bool

    func body(content: Content) -> some View {
        content.transition(.asymmetric(
            insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)
        ))
    }
}
