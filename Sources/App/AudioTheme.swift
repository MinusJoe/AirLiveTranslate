import SwiftUI
import UIKit

enum AirLiveTypeface: String, CaseIterable, Identifiable {
    case system, rounded, serif
    static let key = "appearance.typeface"
    static let standard: Self = .system
    var id: Self { self }
    var name: String {
        switch self {
        case .system: return "iOS 标准"
        case .rounded: return "iOS 圆体"
        case .serif: return "iOS 衬线"
        }
    }
    var design: Font.Design {
        switch self {
        case .rounded: return .rounded
        case .system: return .default
        case .serif: return .serif
        }
    }
}

extension EnvironmentValues {
    @Entry var airLiveTypeface: AirLiveTypeface = .standard
}

enum AudioTheme {
    private static func rgb(_ value: Int) -> UIColor {
        UIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    private static func pair(_ day: Int, _ night: Int) -> Color {
        Color(uiColor: UIColor { traits in rgb(traits.userInterfaceStyle == .dark ? night : day) })
    }
    static let canvas = pair(0xF2F6FC, 0x0B1424)
    static let card = pair(0xFFFFFF, 0x182538)
    static let text = pair(0x142641, 0xEEF4FF)
    static let secondary = pair(0x536680, 0xA9BCD7)
    static let separator = pair(0xDCE5F0, 0x32425E)
    static let surface = pair(0xF3F6FA, 0x19263B)
    static let blueWash = pair(0xEBF3FF, 0x172F53)
    static let glassTrack = pair(0xDDE8F4, 0x203249)
    static let glassLight = pair(0xB7D9F8, 0x254971)
    static let glassDepth = pair(0x8DBFF9, 0x26568F)
    static let glassMist = pair(0xD8F4FF, 0x143C56)
    static let accent = pair(0x1753C9, 0x92BCFF)
    static let highlight = pair(0xCFE1FF, 0x354E76)
    static let button = pair(0x1854D4, 0x2A60CC)
    static let meta = Font.caption.weight(.medium)
    static let headline = Font.title3.weight(.semibold)
    static let actionHeight: CGFloat = 50
}

private struct TranscriptToolTypography: ViewModifier {
    let weight: Font.Weight
    @ScaledMetric(relativeTo: .subheadline) private var points: CGFloat = 14
    @Environment(\.airLiveTypeface) private var typeface

    func body(content: Content) -> some View {
        content.font(.system(size: points, weight: weight, design: typeface.design))
    }
}

private struct CaptionTypography: ViewModifier {
    let scale: CGFloat
    @AppStorage(CaptionSize.key) private var points = CaptionSize.standard
    @Environment(\.airLiveTypeface) private var typeface
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17

    init(scale: CGFloat) { self.scale = scale }

    func body(content: Content) -> some View {
        let size = CGFloat(points) * bodySize / 17 * scale
        content.font(.system(size: size, weight: .regular, design: typeface.design)).lineSpacing(size * 0.18)
            .fixedSize(horizontal: false, vertical: true)
    }
}

enum AudioGlassRole {
    case tool, lens, selection, primary, panel
}

/// A quiet, non-glass rail behind the single moving glass selection.
struct GlassChoiceTrack: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            if reduceTransparency || contrast == .increased {
                Capsule().fill(AudioTheme.glassTrack)
            } else {
                Capsule().fill(LinearGradient(
                    colors: [AudioTheme.glassLight.opacity(0.57), AudioTheme.glassTrack.opacity(0.62),
                             AudioTheme.glassLight.opacity(0.38)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                .overlay {
                    Capsule().strokeBorder(AudioTheme.secondary.opacity(0.09), lineWidth: 0.75)
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct GlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let role: AudioGlassRole
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    private var material: Glass {
        switch role {
        case .tool:
            return .regular.tint(AudioTheme.glassLight.opacity(colorScheme == .dark ? 0.25 : 0.15))
                .interactive(!reduceMotion)
        // The parent control owns the gesture. A second interactive effect
        // would compete with the selection's position and lift animations.
        case .lens: return .regular.tint(AudioTheme.card.opacity(0.52))
        case .selection: return .regular.tint(AudioTheme.button)
        case .primary: return .regular.tint(AudioTheme.button).interactive(!reduceMotion)
        case .panel: return .regular
        }
    }

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency || contrast == .increased {
            content.background(role == .primary || role == .selection ? AudioTheme.button : AudioTheme.card, in: shape)
                .overlay { shape.strokeBorder(AudioTheme.secondary.opacity(0.65), lineWidth: 1).allowsHitTesting(false) }
        } else {
            // Let the system render highlights so they follow motion and the
            // current backdrop instead of pinning a second rim above the glass.
            content.glassEffect(material, in: shape)
        }
    }
}

private struct AudioPageBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            AudioTheme.canvas
            if !reduceTransparency && contrast != .increased {
                // Keep the center quiet for reading. The two corners supply
                // color variation to the navigation and playback controls.
                RadialGradient(colors: [AudioTheme.glassDepth.opacity(0.72), AudioTheme.glassLight.opacity(0.46), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: 344)
                RadialGradient(colors: [AudioTheme.glassMist.opacity(0.90), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 227)
                RadialGradient(colors: [AudioTheme.glassDepth.opacity(0.55), AudioTheme.glassLight.opacity(0.36), .clear],
                               center: .bottomLeading, startRadius: 0, endRadius: 332)
            }
        }
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct DialogueMark: View {
    var body: some View {
        Image("BrandMark").resizable().scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Wrap related controls when their full labels won't fit on one line.
struct AdaptiveRow<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { content }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 6) { content }
        }
    }
}

struct AudioSectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.subheadline.weight(.bold)).foregroundStyle(AudioTheme.secondary)
            .textCase(nil).accessibilityAddTraits(.isHeader)
    }
}

struct AudioActionLabel: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let symbol: AirLiveSymbol
    var level: Float?
    var listening = false
    var body: some View {
        HStack(spacing: 10) {
            Image(airLive: symbol).font(.subheadline.weight(.semibold)).accessibilityHidden(true)
            Text(title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            if let level, listening, !typeSize.isAccessibilitySize {
                let strength = level.isFinite ? Double(min(1, max(0, level))) : 0
                Image(airLive: .inputSignal)
                    .font(.subheadline.weight(.medium))
                    .opacity(reduceMotion ? 0.85 : 0.55 + 0.45 * strength)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: AudioTheme.actionHeight)
        .foregroundStyle(Color.white)
        .glassSurface(in: Capsule(), role: .primary)
        .contentShape(Capsule())
    }
}

struct AudioPageTitle: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title).font(AudioTheme.headline).foregroundStyle(AudioTheme.text)
            .accessibilityAddTraits(.isHeader).padding(.vertical, 4)
    }
}

extension View {
    func trackTranscriptScroll(following: Binding<Bool>, hasContent: Bool, proxy: ScrollViewProxy, bottom: String) -> some View {
        onScrollPhaseChange { previous, phase, context in
            switch phase {
            case .interacting, .decelerating:
                following.wrappedValue = false
            case .idle:
                // A tap to inspect a paragraph or a completed programmatic scroll
                // must not turn following back on while the user reads that paragraph.
                guard previous == .interacting || previous == .decelerating else { return }
                let geometry = context.geometry
                following.wrappedValue = geometry.contentSize.height - geometry.visibleRect.maxY <= 44
            default: break
            }
        }
        .safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) {
            if hasContent && !following.wrappedValue {
                Button {
                    following.wrappedValue = true
                    proxy.scrollTo(bottom, anchor: .bottom)
                } label: {
                    Label("回到最新", systemImage: AirLiveSymbol.follow.rawValue)
                        .font(.caption.weight(.medium)).padding(.horizontal, 12).frame(minHeight: 44)
                }
                .buttonStyle(.plain).glassSurface(in: Capsule(), role: .tool).padding(.trailing, 20)
            }
        }
    }

    func captionLine(scale: CGFloat = 1) -> some View { modifier(CaptionTypography(scale: scale)) }

    func transcriptToolFont(_ weight: Font.Weight = .regular) -> some View {
        modifier(TranscriptToolTypography(weight: weight))
    }

    func captionCard(emphasized: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        return self.frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(AudioTheme.card, in: shape)
            .overlay {
                shape.strokeBorder(emphasized ? AudioTheme.accent.opacity(0.48) : AudioTheme.separator, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }

    func glassSurface<S: InsettableShape>(in shape: S, role: AudioGlassRole) -> some View {
        modifier(GlassSurface(shape: shape, role: role))
    }

    func audioPage() -> some View {
        self.foregroundStyle(AudioTheme.text).tint(AudioTheme.accent)
            .background { AudioPageBackdrop() }
    }
    func audioList() -> some View {
        self.listStyle(.insetGrouped).scrollContentBackground(.hidden).audioPage()
    }
    func surfaceRow() -> some View {
        self.listRowBackground(AudioTheme.card)
            .listRowSeparatorTint(AudioTheme.separator)
    }
}
