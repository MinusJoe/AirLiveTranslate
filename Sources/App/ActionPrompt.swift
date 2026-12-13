import SwiftUI
import UIKit

/// Action labels in system alerts are text-only on iPhone. Each presentation
/// layer owns a single prompt, including sheets that cover the main tab bar.
struct PromptAction {
    let title: String
    let icon: AirLiveSymbol
    let destructive: Bool
    let perform: @MainActor () -> Void

    init(_ title: String, _ icon: AirLiveSymbol, destructive: Bool = false,
         perform: @escaping @MainActor () -> Void) {
        self.title = title
        self.icon = icon
        self.destructive = destructive
        self.perform = perform
    }
}

struct ActionPrompt {
    let title: String
    let message: String
    let primary: PromptAction
    let alternate: PromptAction?
    let onCancel: @MainActor () -> Void

    init(_ title: String, message: String = "", primary: PromptAction, alternate: PromptAction? = nil,
         onCancel: @escaping @MainActor () -> Void = {}) {
        self.title = title
        self.message = message
        self.primary = primary
        self.alternate = alternate
        self.onCancel = onCancel
    }
}

@MainActor
final class PromptPresenter: ObservableObject {
    struct Request: Identifiable {
        let id = UUID()
        let owner: UUID
        let prompt: ActionPrompt
        let presented: Binding<Bool>
    }

    @Published private(set) var current: Request?

    func show(_ prompt: ActionPrompt, owner: UUID, presented: Binding<Bool>) {
        guard current == nil else {
            if current?.owner != owner {
                presented.wrappedValue = false
                prompt.onCancel()
            }
            return
        }
        guard presented.wrappedValue else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        current = Request(owner: owner, prompt: prompt, presented: presented)
    }

    func finish(_ id: UUID, action: PromptAction? = nil) {
        guard let request = current, request.id == id else { return }
        current = nil
        guard request.presented.wrappedValue else { return }
        request.presented.wrappedValue = false
        if let action { action.perform() } else { request.prompt.onCancel() }
    }

    func dismiss(owner: UUID) {
        if let request = current, request.owner == owner { finish(request.id) }
    }
}

private struct PromptSource: ViewModifier {
    @EnvironmentObject private var presenter: PromptPresenter
    @State private var owner = UUID()
    @Binding var presented: Bool
    let prompt: ActionPrompt?

    func body(content: Content) -> some View {
        content
            .onChange(of: presented, initial: true) { _, visible in
                if visible, let prompt { presenter.show(prompt, owner: owner, presented: $presented) }
                else { presenter.dismiss(owner: owner) }
            }
            .onDisappear { presenter.dismiss(owner: owner) }
    }
}

private struct PromptHost: ViewModifier {
    @StateObject private var presenter = PromptPresenter()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .disabled(presenter.current != nil)
            .allowsHitTesting(presenter.current == nil)
            .accessibilityHidden(presenter.current != nil)
            .environmentObject(presenter)
            .overlay {
                if let request = presenter.current {
                    PromptPanel(request: request, presenter: presenter)
                        .id(request.id)
                        .transition(reduceMotion ? .identity : .opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: presenter.current?.id)
    }
}

private struct PromptPanel: View {
    let request: PromptPresenter.Request
    let presenter: PromptPresenter
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @AccessibilityFocusState private var titleFocused: Bool

    private var prompt: ActionPrompt { request.prompt }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: AudioTheme.sheetRadius, style: .continuous)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(contrast == .increased ? 0.50 : 0.32)
                .ignoresSafeArea().contentShape(Rectangle()).accessibilityHidden(true)
            ViewThatFits(in: .vertical) {
                panelContent.fixedSize(horizontal: false, vertical: true)
                ScrollView { panelContent }.scrollBounceBehavior(.basedOnSize)
            }
            .frame(maxWidth: typeSize.isAccessibilitySize ? 370 : 292)
            .background(AudioTheme.card.opacity(opaque || contrast == .increased ? 1 : 0.84), in: shape)
            .glassSurface(in: shape, role: .panel)
            .clipShape(shape)
            .shadow(color: Color.black.opacity(0.14), radius: 23, y: 9)
            .padding(AudioTheme.pageInset)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { presenter.finish(request.id) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .interactiveDismissDisabled()
        .onAppear { titleFocused = true }
    }

    private var panelContent: some View {
        VStack(spacing: AudioTheme.itemGap) {
            Text(verbatim: prompt.title)
                .font(.headline).foregroundStyle(AudioTheme.text)
                .accessibilityAddTraits(.isHeader).accessibilityFocused($titleFocused)
            if !prompt.message.isEmpty {
                Text(verbatim: prompt.message).font(.footnote).foregroundStyle(AudioTheme.secondary)
                    .padding(.horizontal, AudioTheme.itemGap)
            }
            actions.padding(.top, AudioTheme.itemGap)
        }
        .multilineTextAlignment(.center)
        .padding(AudioTheme.rowInset)
        .padding(.top, AudioTheme.itemGap)
    }

    private var actions: some View {
        VStack(spacing: 0) {
            if let alternate = prompt.alternate {
                choice(prompt.primary)
                Divider()
                choice(alternate)
                Divider()
                cancel
            } else {
                cancel
                Divider()
                choice(prompt.primary)
            }
        }
        .buttonStyle(.plain)
        .background(AudioTheme.card, in: AudioTheme.cardShape)
    }

    private var cancel: some View {
        Button(role: .cancel) { presenter.finish(request.id) } label: {
            actionLabel("取消", icon: .close, tint: AudioTheme.secondary)
        }
        .keyboardShortcut(.cancelAction)
    }

    private func choice(_ action: PromptAction) -> some View {
        Button(role: action.destructive ? .destructive : nil) {
            presenter.finish(request.id, action: action)
        } label: {
            actionLabel(action.title, icon: action.icon,
                        tint: action.destructive ? AudioTheme.destructive : AudioTheme.accent)
        }
    }

    private func actionLabel(_ title: String, icon: AirLiveSymbol, tint: Color) -> some View {
        HStack(spacing: AudioTheme.sectionGap) {
            ActionGlyph(icon.rawValue, tint: tint)
            Text(verbatim: title).font(.subheadline.weight(.medium))
                .foregroundStyle(tint).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 9).padding(.horizontal, AudioTheme.cardInset)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

extension View {
    func actionPromptHost() -> some View { modifier(PromptHost()) }

    func actionPrompt(_ title: String, isPresented: Binding<Bool>, message: String = "",
                      action: String, icon: AirLiveSymbol, destructive: Bool = false,
                      alternate: PromptAction? = nil, onCancel: @escaping @MainActor () -> Void = {},
                      perform: @escaping @MainActor () -> Void) -> some View {
        let primary = PromptAction(action, icon, destructive: destructive, perform: perform)
        let prompt = ActionPrompt(title, message: message, primary: primary, alternate: alternate, onCancel: onCancel)
        return modifier(PromptSource(presented: isPresented, prompt: prompt))
    }

    func actionPrompt<Item>(item: Binding<Item?>, content: (Item) -> ActionPrompt) -> some View {
        let presented = Binding<Bool>(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
        return modifier(PromptSource(presented: presented, prompt: item.wrappedValue.map(content)))
    }
}
