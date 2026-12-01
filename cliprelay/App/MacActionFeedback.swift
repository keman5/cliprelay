#if os(macOS)
import Combine
import SwiftUI

@MainActor final class MacClipboardToastState: ObservableObject {
    @Published private(set) var message: String?
    private let duration: Duration
    private var remaining: Duration = .zero
    private var deadline: ContinuousClock.Instant?
    private var timer: Task<Void, Never>?
    private var hoveredViews: Set<UUID> = []

    init(duration: Duration = .seconds(5)) {
        self.duration = duration
    }

    func show(_ message: String) {
        self.message = message
        remaining = duration
        restartTimer()
    }

    func setHovered(_ hovered: Bool, by view: UUID) {
        let wasHovered = !hoveredViews.isEmpty
        if hovered { hoveredViews.insert(view) }
        else { hoveredViews.remove(view) }
        let isHovered = !hoveredViews.isEmpty
        guard wasHovered != isHovered, message != nil else { return }
        if let deadline { remaining = max(.zero, ContinuousClock.now.duration(to: deadline)) }
        restartTimer()
    }

    func dismiss() {
        stopTimer()
        hoveredViews.removeAll()
        message = nil
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
        deadline = nil
    }

    private func restartTimer() {
        stopTimer()
        guard hoveredViews.isEmpty else { return }
        let deadline = ContinuousClock.now.advanced(by: remaining)
        self.deadline = deadline
        timer = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }
}

struct MacClipboardToast: View {
    @ObservedObject var state: MacClipboardToastState
    @State private var viewID = UUID()

    var body: some View {
        if let message = state.message {
            HStack(alignment: .top, spacing: 10) {
                ViewThatFits(in: .vertical) {
                    report(message)
                    ScrollView { report(message) }
                }
                .frame(maxHeight: 120)
                Button { state.dismiss() } label: {
                    Image(systemName: "xmark").padding(3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss clipboard report")
            }
            .padding(10)
            .frame(width: 290)
            .fixedSize(horizontal: false, vertical: true)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary) }
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            .contentShape(Rectangle())
            .onHover { state.setHovered($0, by: viewID) }
            .onDisappear { state.setHovered(false, by: viewID) }
            .accessibilityIdentifier("mac.clipboard.toast")
        }
    }

    private func report(_ message: String) -> some View {
        Text(verbatim: message)
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

struct MacActionFeedback {
    let target: String
    let message: String
}

private struct MacActionAnchors: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { first, _ in first })
    }
}

extension View {
    func macClipboardToast(_ state: MacClipboardToastState) -> some View {
        overlay(alignment: .bottomTrailing) {
            MacClipboardToast(state: state).padding(10)
        }
    }

    func macFeedbackTarget(_ target: String) -> some View {
        anchorPreference(key: MacActionAnchors.self, value: .bounds) { [target: $0] }
    }

    func macFeedbackOverlay(_ feedback: MacActionFeedback?,
                            copyConfirmation: PassthroughSubject<String, Never>? = nil) -> some View {
        overlayPreferenceValue(MacActionAnchors.self) { anchors in
            if let feedback, let anchor = anchors[feedback.target] {
                GeometryReader { geometry in
                    let button = geometry[anchor]
                    let size = geometry.size
                    if button.intersects(CGRect(origin: .zero, size: size)) {
                        let above = button.midY > size.height / 2
                        let width = min(300, max(0, size.width - 16))
                        let x = min(max(8, button.maxX - width), max(8, size.width - width - 8))
                        Text(verbatim: feedback.message)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .lineLimit(4)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
                            .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
                            .frame(width: width, alignment: .trailing)
                            .padding(.leading, x)
                            .padding(above ? .bottom : .top, above ? size.height - button.minY + 5 : button.maxY + 5)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: above ? .bottomLeading : .topLeading)
                            .accessibilityIdentifier("mac.action.feedback")
                    }
                }
                .allowsHitTesting(false)
            }
            if let copyConfirmation {
                GeometryReader { geometry in
                    MacCopyFeedback(confirmation: copyConfirmation) { target in
                        guard let anchor = anchors[target] else { return nil }
                        let rect = geometry[anchor]
                        let visible = rect.intersection(CGRect(origin: .zero, size: geometry.size))
                        return visible.isEmpty ? nil : visible
                    }
                }
                .allowsHitTesting(false)
            }
        }
    }
}

private struct MacCopyFeedback: View {
    let confirmation: PassthroughSubject<String, Never>
    let frameForTarget: (String) -> CGRect?
    @State private var toast: Toast?

    private struct Toast {
        let id = UUID()
        let frame: CGRect
    }

    var body: some View {
        Color.clear
            .overlay {
                if let toast {
                    MacCopyToastPlacement(target: toast.frame) {
                        MacCopyToast(animateCheck: true).fixedSize().id(toast.id)
                    }
                }
            }
            .onReceive(confirmation) { target in
                // Keep the action's position if copying removes the row.
                guard let frame = frameForTarget(target) else { return }
                toast = Toast(frame: frame)
            }
            .task(id: toast?.id) {
                guard let id = toast?.id else { return }
                do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                if toast?.id == id { toast = nil }
            }
    }
}

private struct MacCopyToastPlacement: Layout {
    let target: CGRect

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let toast = subviews.first else { return }
        let size = toast.sizeThatFits(.unspecified)
        let inset: CGFloat = 8
        let below = target.maxY + 6
        let above = target.minY - 6 - size.height
        let x = max(inset, min(target.maxX - size.width, bounds.width - size.width - inset))
        let y = max(inset, min(below + size.height <= bounds.height - inset ? below : above,
                               bounds.height - size.height - inset))
        toast.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), anchor: .topLeading,
                    proposal: ProposedViewSize(size))
    }
}
#endif
