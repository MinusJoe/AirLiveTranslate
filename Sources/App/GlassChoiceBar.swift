import SwiftUI
import UIKit

struct GlassChoice<Value: Hashable>: Identifiable {
    let id: Value
    let title: String
    var symbol: AirLiveSymbol? = nil
}

/// Physical positions run from 0 (the leftmost cell) to count - 1.
/// Only the release selects an option. Tracking never changes an audio route.
struct LensContact {
    let start: CGPoint
    private(set) var dragging = false
    private(set) var cancelled = false

    init(at point: CGPoint) { start = point }

    mutating func position(at point: CGPoint, in bounds: CGRect, count: Int) -> CGFloat? {
        guard !cancelled, count > 0, bounds.width > 0 else { return nil }
        let dx = abs(point.x - start.x), dy = abs(point.y - start.y)
        if !dragging, max(dx, dy) >= 7 {
            if dy > dx { cancelled = true; return nil }
            dragging = true
        }
        guard bounds.contains(point) else { return nil }
        let x = (dragging ? point.x : start.x) - bounds.minX
        let cell = x / bounds.width * CGFloat(count)
        return min(CGFloat(count - 1), max(0, dragging ? cell - 0.5 : floor(cell)))
    }
}

/// A clear touch surface allows UIScrollView to cancel a contact normally.
/// The visible SwiftUI buttons keep keyboard activation and the accessible picker.
private struct LensTouchSurface: UIViewRepresentable {
    let count: Int
    let selectedIndex: Int?
    let preview: (CGFloat?) -> Void
    let finish: (Int?) -> Void
    @Environment(\.isEnabled) private var enabled

    init(count: Int, selectedIndex: Int?, preview: @escaping (CGFloat?) -> Void, finish: @escaping (Int?) -> Void) {
        self.count = count
        self.selectedIndex = selectedIndex
        self.preview = preview
        self.finish = finish
    }

    final class Surface: UIView {
        var count = 0
        var selectedIndex: Int?
        var contact: LensContact?
        var preview: ((CGFloat?) -> Void)?
        var finish: ((Int?) -> Void)?
        private var hold: Task<Void, Never>?
        private var revealed = false

        func clearContact() {
            hold?.cancel()
            hold = nil
            contact = nil
            revealed = false
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let point = touches.first?.location(in: self), contact == nil else { return }
            contact = LensContact(at: point)
            guard let position = contact?.position(at: point, in: bounds, count: count) else { return }
            if Int(position) == selectedIndex {
                revealed = true
                preview?(position)
            } else {
                // A quick tap travels from the old selection; a held lens appears under the finger.
                hold = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
                    guard let self, self.contact != nil else { return }
                    self.revealed = true
                    self.preview?(position)
                }
            }
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard contact != nil, let point = touches.first?.location(in: self) else { return }
            let position = contact?.position(at: point, in: bounds, count: count)
            if position == nil || contact?.dragging == true {
                hold?.cancel()
                revealed = true
            }
            if revealed { preview?(position) }
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard var gesture = contact else { return }
            clearContact()
            let position = touches.first.flatMap { gesture.position(at: $0.location(in: self), in: bounds, count: count) }
            finish?(position.map { Int($0.rounded()) })
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            clearContact()
            finish?(nil)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { clearContact() }
        }
    }

    func makeUIView(context: Context) -> Surface {
        let surface = Surface()
        surface.backgroundColor = .clear
        surface.isOpaque = false
        surface.isMultipleTouchEnabled = false
        surface.accessibilityElementsHidden = true
        return surface
    }

    func updateUIView(_ surface: Surface, context: Context) {
        if !enabled || surface.count != count || surface.selectedIndex != selectedIndex { surface.clearContact() }
        surface.count = count
        surface.selectedIndex = selectedIndex
        surface.isUserInteractionEnabled = enabled
        surface.preview = preview
        surface.finish = finish
    }
}

struct GlassChoiceBar<Value: Hashable>: View {
    @ScaledMetric private var segmentWidth: CGFloat
    let labelStyle: Font.TextStyle
    let title: String
    @Binding var selection: Value
    let choices: [GlassChoice<Value>]
    @State private var touchPosition: CGFloat?
    @Environment(\.layoutDirection) private var direction
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ title: String, selection: Binding<Value>, labelStyle: Font.TextStyle = .footnote, choices: [GlassChoice<Value>]) {
        self.title = title
        self.labelStyle = labelStyle
        _segmentWidth = ScaledMetric(wrappedValue: 106, relativeTo: labelStyle)
        _selection = selection
        self.choices = choices
    }

    private func physicalIndex(_ index: Int) -> Int {
        direction == .rightToLeft ? choices.count - 1 - index : index
    }

    private func settle(on index: Int?) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.28, extraBounce: 0.035)) {
            touchPosition = nil
        }
        guard enabled, let index, choices.indices.contains(index) else { return }
        let value = choices[physicalIndex(index)].id
        if selection != value { selection = value }
    }

    var body: some View {
        let index = choices.firstIndex { $0.id == selection }
        let resting = index.map { CGFloat(physicalIndex($0)) }
        let visiblePosition = touchPosition ?? resting
        let highlighted = visiblePosition.map { physicalIndex(Int($0.rounded())) }
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 0), count: max(1, choices.count))
        LazyVGrid(columns: columns, spacing: 0) {
            ForEach(choices.indices, id: \.self) { i in
                let choice = choices[i]
                Button {
                    if enabled, selection != choice.id { selection = choice.id }
                } label: {
                    HStack(spacing: 4) {
                        if let symbol = choice.symbol { Image(airLive: symbol).accessibilityHidden(true) }
                        Text(choice.title).multilineTextAlignment(.center)
                    }
                    .font(.system(labelStyle, weight: .semibold))
                    .foregroundStyle(i == highlighted ? AudioTheme.accent : AudioTheme.secondary)
                    .padding(.horizontal, 4).padding(.vertical, 9)
                    .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .background {
            GeometryReader { track in
                if let visiblePosition, !choices.isEmpty {
                    let width = track.size.width / CGFloat(choices.count)
                    let lifted = touchPosition != nil && !reduceMotion
                    // Widest while crossing a divider. Position continues to
                    // follow the finger directly, including on a reversal.
                    let crossing = abs(visiblePosition - visiblePosition.rounded()) * 2
                    Color.clear.glassSurface(in: Capsule(), role: .lens)
                        .frame(width: width, height: max(0, track.size.height - 16))
                        .scaleEffect(x: lifted ? 1.02 + 0.055 * crossing : 1,
                                     y: lifted ? 1.09 - 0.055 * crossing : 1)
                        .animation(reduceMotion ? nil : .snappy(duration: 0.19), value: lifted)
                        .position(x: width * (visiblePosition + 0.5), y: track.size.height / 2)
                }
            }
            .environment(\.layoutDirection, .leftToRight)
            .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: selection)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        .overlay {
            LensTouchSurface(count: choices.count, selectedIndex: index.map(physicalIndex), preview: { position in
                if enabled && !reduceMotion { touchPosition = position }
            }, finish: settle)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 2)
        .background { GlassChoiceTrack().padding(.vertical, 6) }
        .frame(maxWidth: segmentWidth * CGFloat(choices.count) + 4)
        .onChange(of: enabled) { _, active in if !active { touchPosition = nil } }
        .onChange(of: selection) { _, _ in touchPosition = nil }
        .onChange(of: reduceMotion) { _, _ in touchPosition = nil }
        .onDisappear { touchPosition = nil }
        .accessibilityRepresentation {
            Picker(title, selection: $selection) {
                ForEach(choices) { choice in Text(choice.title).tag(choice.id) }
            }.pickerStyle(.segmented)
        }
    }
}
