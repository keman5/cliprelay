#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MacMenuPreviewAnchors: PreferenceKey {
    var row: Anchor<CGRect>?
    var title: Anchor<CGRect>?
    static let defaultValue = Self()

    static func reduce(value: inout Self, nextValue: () -> Self) {
        let next = nextValue()
        value.row = next.row ?? value.row
        value.title = next.title ?? value.title
    }
}

enum MacMenuPreviewContent: Equatable {
    case image(CGImage)
    case text(AttributedString)

    static func == (left: Self, right: Self) -> Bool {
        switch (left, right) {
        case let (.image(a), .image(b)): a === b
        case let (.text(a), .text(b)): a == b
        default: false
        }
    }

    var imageSize: CGSize? {
        guard case let .image(image) = self else { return nil }
        return CGSize(width: image.width, height: image.height)
    }
}

struct MacMenuPreview: View {
    let summary: Summary
    let library: Library
    let row: CGRect
    let titleWidth: CGFloat
    let scheme: ColorScheme
    let maskSensitive: Bool
    let maskCodes: Bool
    @State private var image: CGImage?
    @State private var clip: Clip?

    private var preview: MacMenuPreviewContent? {
        if let image { return .image(image) }
        guard let clip else { return nil }
        return MacMenuPreviewText.content(for: clip, row: summary, titleWidth: titleWidth,
                                          maskSensitive: maskSensitive, maskCodes: maskCodes,
                                          tint: MacPalette(scheme).accent)
    }

    var body: some View {
        PreviewAnchor(content: preview, row: row, scheme: scheme)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task {
                do { try await Task.sleep(for: .milliseconds(90)) }
                catch { return }
                if summary.macKind == .image {
                    let result = await ClipAttachment.load(summary.id, from: library, thumbnailLimit: 1440)?.thumbnail
                    if !Task.isCancelled { image = result }
                } else {
                    let result = await Task.detached { [id = summary.id, library] in try? library.clip(id) }.value
                    if !Task.isCancelled { clip = result }
                }
            }
    }

    private struct PreviewAnchor: NSViewRepresentable {
        let content: MacMenuPreviewContent?
        let row: CGRect
        let scheme: ColorScheme

        func makeNSView(context: Context) -> MacMenuPreviewAnchorView { MacMenuPreviewAnchorView() }

        func updateNSView(_ view: MacMenuPreviewAnchorView, context: Context) {
            view.update(content: content, row: row, scheme: scheme)
        }

        static func dismantleNSView(_ view: MacMenuPreviewAnchorView, coordinator: ()) {
            view.dismiss()
        }
    }
}

struct MacMenuPreviewPlacement: Equatable {
    static let arrowWidth: CGFloat = 12
    static let imageInset: CGFloat = 9
    static let textInset: CGFloat = 15
    private static let screenInset: CGFloat = 8
    private static let menuGap: CGFloat = 2

    let frame: CGRect
    let arrowOnLeft: Bool
    let arrowY: CGFloat

    init?(menu: CGRect, rowY: CGFloat, visibleFrame: CGRect, imageSize: CGSize?) {
        let screen = visibleFrame.insetBy(dx: Self.screenInset, dy: Self.screenInset)
        let heightLimit = min(imageSize == nil ? 328 : 480, screen.height)
        guard heightLimit >= 100 else { return nil }
        let ratio = imageSize.flatMap { $0.height > 0 && $0.width > 0 ? $0.width / $0.height : nil }
        let verticalInsets = Self.imageInset * 2
        let horizontalInsets = verticalInsets + Self.arrowWidth
        let preferredWidth = ratio.map { min(684, max(100, (heightLimit - verticalInsets) * $0 + horizontalInsets)) } ?? 564
        let right = screen.maxX - menu.maxX - Self.menuGap
        let left = menu.minX - screen.minX - Self.menuGap
        if right >= preferredWidth {
            arrowOnLeft = true
        } else if left >= preferredWidth {
            arrowOnLeft = false
        } else {
            arrowOnLeft = right >= left
        }
        let width = min(preferredWidth, arrowOnLeft ? right : left)
        guard width >= (imageSize == nil ? 140 : 100) else { return nil }
        let height = ratio.map { min(heightLimit, max(72, (width - horizontalInsets) / $0 + verticalInsets)) } ?? heightLimit
        let x = arrowOnLeft ? menu.maxX + Self.menuGap : menu.minX - Self.menuGap - width
        let y = min(max(rowY - height / 2, screen.minY), screen.maxY - height)
        frame = CGRect(x: x, y: y, width: width, height: height)
        arrowY = min(max(y + height - rowY, 28), height - 28)
    }
}

@MainActor final class MacMenuPreviewAnchorView: NSView {
    private(set) var preview: MacMenuPreviewContent?
    private var row: CGRect = .zero
    private var scheme: ColorScheme = .light
    private var panel: MacMenuPreviewPanel?
    private var content: NSHostingView<MacMenuPreviewBubble>?
    private var placement: MacMenuPreviewPlacement?

    override var isFlipped: Bool { true }

    func update(content: MacMenuPreviewContent?, row: CGRect, scheme: ColorScheme) {
        let changed = preview != content || self.scheme != scheme
        preview = content
        self.row = row
        self.scheme = scheme
        refresh(contentChanged: changed)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    override func layout() {
        super.layout()
        refresh()
    }

    func dismiss() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        self.panel = nil
        content = nil
        placement = nil
    }

    private func refresh(contentChanged: Bool = false) {
        guard let window, window.isVisible, let screen = window.screen, let preview else {
            dismiss()
            return
        }
        let rowInWindow = convert(row, to: nil)
        let rowY = window.convertToScreen(rowInWindow).midY
        guard let position = MacMenuPreviewPlacement(menu: window.frame, rowY: rowY,
                                                  visibleFrame: screen.visibleFrame, imageSize: preview.imageSize) else {
            dismiss()
            return
        }
        guard contentChanged || placement != position else { return }
        placement = position
        let bubble = MacMenuPreviewBubble(content: preview, position: position, scheme: scheme)
        if let panel, let content {
            content.rootView = bubble
            panel.setFrame(position.frame, display: true)
            panel.invalidateShadow()
        } else {
            let panel = MacMenuPreviewPanel(contentRect: position.frame, parent: window)
            let host = NSHostingView(rootView: bubble)
            panel.contentView = host
            self.panel = panel
            content = host
            window.addChildWindow(panel, ordered: .above)
            panel.orderFront(nil)
        }
    }
}

private final class MacMenuPreviewPanel: NSPanel {
    init(contentRect: CGRect, parent: NSWindow) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        level = parent.level
        collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct MacMenuPreviewBubble: View {
    let content: MacMenuPreviewContent
    let position: MacMenuPreviewPlacement
    let scheme: ColorScheme

    var body: some View {
        let palette = MacPalette(scheme)
        let shape = MacMenuPreviewBubbleShape(arrowOnLeft: position.arrowOnLeft, arrowY: position.arrowY)
        Group {
            switch content {
            case let .image(image):
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(MacMenuPreviewPlacement.imageInset)
            case let .text(text):
                Text(text)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.text)
                    .lineSpacing(3)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(MacMenuPreviewPlacement.textInset)
            }
        }
        .padding(position.arrowOnLeft ? .leading : .trailing, MacMenuPreviewPlacement.arrowWidth)
        .frame(width: position.frame.width, height: position.frame.height)
        .background(palette.surface, in: shape)
        .overlay { shape.stroke(palette.line, lineWidth: 1) }
    }
}

private struct MacMenuPreviewBubbleShape: Shape {
    let arrowOnLeft: Bool
    let arrowY: CGFloat

    func path(in rect: CGRect) -> Path {
        let tip = rect.minX + 0.5
        let edge = tip + MacMenuPreviewPlacement.arrowWidth
        let right = rect.maxX - 0.5
        let top = rect.minY + 0.5
        let bottom = rect.maxY - 0.5
        let radius: CGFloat = 14
        let y = rect.minY + arrowY
        var path = Path()
        path.move(to: CGPoint(x: edge + radius, y: top))
        path.addArc(tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right, y: bottom), radius: radius)
        path.addArc(tangent1End: CGPoint(x: right, y: bottom), tangent2End: CGPoint(x: edge, y: bottom), radius: radius)
        path.addArc(tangent1End: CGPoint(x: edge, y: bottom), tangent2End: CGPoint(x: edge, y: y + 13), radius: radius)
        path.addLine(to: CGPoint(x: edge, y: y + 13))
        path.addQuadCurve(to: CGPoint(x: edge - 3, y: y + 8), control: CGPoint(x: edge, y: y + 10))
        path.addLine(to: CGPoint(x: tip + 2, y: y + 2))
        path.addQuadCurve(to: CGPoint(x: tip + 2, y: y - 2), control: CGPoint(x: tip - 1, y: y))
        path.addLine(to: CGPoint(x: edge - 3, y: y - 8))
        path.addQuadCurve(to: CGPoint(x: edge, y: y - 13), control: CGPoint(x: edge, y: y - 10))
        path.addArc(tangent1End: CGPoint(x: edge, y: top), tangent2End: CGPoint(x: right, y: top), radius: radius)
        path.closeSubpath()
        if arrowOnLeft { return path }
        return path.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: rect.minX + rect.maxX, ty: 0))
    }
}
#endif
