import SwiftUI
import UIKit

/// A filled speech bubble with a waveform cut out of the same silhouette.
/// The transparent bars work on both tinted glass and plain list surfaces.
struct AssistantGlyph: View {
    var size: CGFloat = 20

    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 12, y: 1.5))
            path.addCurve(to: CGPoint(x: 23.5, y: 11.25),
                          control1: CGPoint(x: 19, y: 1.5), control2: CGPoint(x: 23.5, y: 5.5))
            path.addCurve(to: CGPoint(x: 12, y: 21),
                          control1: CGPoint(x: 23.5, y: 17.2), control2: CGPoint(x: 18.6, y: 21))
            path.addQuadCurve(to: CGPoint(x: 9.1, y: 20.7), control: CGPoint(x: 10.5, y: 21))
            path.addQuadCurve(to: CGPoint(x: 3.5, y: 23), control: CGPoint(x: 6.5, y: 22.6))
            path.addQuadCurve(to: CGPoint(x: 3, y: 22.15), control: CGPoint(x: 2.4, y: 23.1))
            path.addQuadCurve(to: CGPoint(x: 4, y: 18.4), control: CGPoint(x: 4, y: 20.3))
            path.addQuadCurve(to: CGPoint(x: 0.5, y: 11.25), control: CGPoint(x: 0.5, y: 15.5))
            path.addCurve(to: CGPoint(x: 12, y: 1.5),
                          control1: CGPoint(x: 0.5, y: 5.5), control2: CGPoint(x: 5, y: 1.5))
            path.closeSubpath()
            for (index, height) in [5, 12, 8, 4].enumerated() {
                let bar = CGRect(x: 5.1 + 3.8 * CGFloat(index), y: 11.25 - CGFloat(height) / 2,
                                 width: 2.4, height: CGFloat(height))
                path.addRoundedRect(in: bar, cornerSize: CGSize(width: 1.2, height: 1.2))
            }
        }
        .applying(CGAffineTransform(scaleX: size / 24, y: size / 24))
        .fill(style: FillStyle(eoFill: true))
        .frame(width: size, height: size)
    }
}

struct AssistantDockKey: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] { [] }
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

/// One overlay for the four navigation stacks. System sheets and confirmation panels take precedence.
struct AssistantHost: ViewModifier {
    static let enabledKey = "assistant.orb.enabled"
    @AppStorage(AssistantHost.enabledKey) private var enabled = true
    @Binding var presented: Bool
    @StateObject private var session = AssistantSession()
    @State private var keyboard = false
    @EnvironmentObject private var preferences: MeetingModelPreferences
    @EnvironmentObject private var workspace: TranslationWorkspace
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .overlayPreferenceValue(AssistantDockKey.self) { anchors in
                if enabled && !presented && !keyboard && phase == .active {
                    GeometryReader { proxy in
                        let screen = CGRect(origin: .zero, size: proxy.size)
                        let dock = anchors.map { proxy[$0] }
                            .filter { $0.intersects(screen) && $0.maxY > screen.midY }
                            .map(\.minY).min()
                        let bounds = AssistantOrbBounds(size: proxy.size,
                            topInset: proxy.safeAreaInsets.top, bottomInset: proxy.safeAreaInsets.bottom,
                            dockTop: dock)
                        if bounds.fits {
                            AssistantOrb(bounds: bounds) { presented = true }
                        }
                    }
                }
            }
            .audioSheet(isPresented: $presented) {
                AssistantPanel(session: session)
                    .presentationDetents([.medium, .large])
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboard = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboard = false
            }
            .onChange(of: presented) { _, open in
                if !open { session.cancel() }
            }
            .onChange(of: enabled) { _, active in
                if !active { presented = false; session.clear() }
            }
            .onChange(of: preferences.assistant) { _, _ in session.clear() }
            .onChange(of: workspace.preferLocal) { _, enabled in
                if enabled { session.clear() }
            }
            .onChange(of: phase) { _, next in
                if next == .background {
                    session.clear()
                    presented = false
                    keyboard = false
                }
            }
    }
}

private struct AssistantOrb: View {
    let bounds: AssistantOrbBounds
    let open: () -> Void
    @AppStorage("assistant.orb.trailing") private var trailing = true
    @AppStorage("assistant.orb.height") private var fraction = 0.90
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var offset: CGSize = .zero

    var body: some View {
        let point = bounds.center(trailing: trailing, fraction: fraction, offset: offset)
        let moving = offset != .zero
        AssistantGlyph(size: moving ? 25 : 19)
            .foregroundStyle(.white)
            .frame(width: moving ? 44 : 32, height: moving ? 44 : 32)
            .glassSurface(in: Circle(), role: .primary)
            .shadow(color: AudioTheme.button.opacity(0.18), radius: 5, y: 2)
            .offset(x: moving ? 0 : (trailing ? 5 : -5))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .gesture(drag.exclusively(before: TapGesture().onEnded { _ in open() }))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("AI 助手")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open() }
            .accessibilityAction(named: "切换左右位置") { trailing.toggle() }
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: fraction = max(0, fraction - 0.15)
                case .decrement: fraction = min(1, fraction + 0.15)
                @unknown default: break
                }
            }
            .position(point)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .updating($offset) { value, state, _ in state = value.translation }
            .onEnded { value in
                let point = bounds.center(trailing: trailing, fraction: fraction, offset: value.translation)
                let next = bounds.snap(point, previous: fraction)
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                    trailing = next.trailing
                    fraction = next.fraction
                }
            }
    }
}
