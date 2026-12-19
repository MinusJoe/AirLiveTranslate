import SwiftUI
import UIKit

enum AssistantIcon: String, CaseIterable {
    case ink = "AssistantInk"
    case tingTing = "AssistantTingTing"

    static let key = "assistant.icon"
    static let standard: Self = .tingTing

    static func resolve(_ stored: String) -> Self {
        Self(rawValue: stored) ?? standard
    }

    var title: String {
        switch self {
        case .ink: "墨声"
        case .tingTing: "听听"
        }
    }

    func glyph(size: CGFloat) -> some View {
        Image(rawValue)
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
    }
}

/// Observe the preference at the point of use so open screens update in place.
struct AssistantGlyph: View {
    @AppStorage(AssistantIcon.key) private var stored = AssistantIcon.standard.rawValue
    var size: CGFloat = 20

    var body: some View { AssistantIcon.resolve(stored).glyph(size: size) }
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
            .onChange(of: workspace.saveHistory) { _, _ in session.clear() }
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
        AssistantGlyph(size: moving ? 44 : 32)
            .shadow(color: Color.black.opacity(0.16), radius: 3, y: 2)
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
