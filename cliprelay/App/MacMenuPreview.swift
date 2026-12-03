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
    let includeUntruncatedText: Bool
    @State private var image: CGImage?
    @State private var clip: Clip?

    private var preview: MacMenuPreviewContent? {
        if let image { return .image(image) }
        guard let clip else { return nil }
        return MacMenuPreviewText.content(for: clip, row: summary, titleWidth: titleWidth,
                                          maskSensitive: maskSensitive, maskCodes: maskCodes,
                                          tint: MacPalette(scheme).accent,
                                          includeUntruncatedText: includeUntruncatedText)
    }

    var body: some View {
        PreviewAnchor(content: preview, row: row, scheme: scheme)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task {
                do { try await Task.sleep(for: .milliseconds(90)) }
                catch { return }
                if summary.historyKind == .image {
                    let result = await ClipAttachment.load(summary.id, from: library.databaseURL, thumbnailLimit: 1440)?.thumbnail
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

@MainActor struct MacMenuPreviewPlacement: Equatable {
    static let imageInset: CGFloat = 9
    static let textInset: CGFloat = 15
    private static let screenInset: CGFloat = 8
    // Include the one-point outline so the two borders share the same stroke.
    private static let panelOverlap = MacMenuBubbleShape.arrowDepth + 1
    private static let horizontalOffset: CGFloat = 2

    let frame: CGRect
    let arrowY: CGFloat

    init?(menu: CGRect, rowY: CGFloat, visibleFrame: CGRect, content: MacMenuPreviewContent) {
        let screen = visibleFrame.insetBy(dx: Self.screenInset, dy: Self.screenInset)
        let imageSize = content.imageSize
        let heightLimit = min(imageSize == nil ? 328 : 480, screen.height)
        guard heightLimit >= 100 else { return nil }
        let availableWidth = menu.minX - screen.minX
        guard availableWidth >= (imageSize == nil ? 140 : 100) else { return nil }
        let ratio = imageSize.flatMap { $0.height > 0 && $0.width > 0 ? $0.width / $0.height : nil }
        let verticalInsets = Self.imageInset * 2
        let horizontalInsets = verticalInsets + MacMenuBubbleShape.arrowDepth
        let preferredWidth = ratio.map { min(684, max(100, (heightLimit - verticalInsets) * $0 + horizontalInsets)) } ?? 564
        let width = min(preferredWidth, availableWidth + Self.panelOverlap)
        let height: CGFloat
        switch content {
        case .image:
            guard let ratio else { return nil }
            height = min(heightLimit, max(72, (width - horizontalInsets) / ratio + verticalInsets))
        case .text(let text):
            let bodyWidth = width - MacMenuBubbleShape.arrowDepth
            let host = NSHostingView(rootView: MacMenuPreviewBubble.textBody(text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: bodyWidth, alignment: .leading))
            height = min(heightLimit, ceil(host.fittingSize.height))
        }
        let x = menu.minX + Self.panelOverlap - width + Self.horizontalOffset
        let y = min(max(rowY - height / 2, screen.minY), screen.maxY - height)
        frame = CGRect(x: x, y: y, width: width, height: height)
        let arrowInset = min(28, height / 2)
        arrowY = min(max(frame.maxY - rowY, arrowInset), height - arrowInset)
    }
}

@MainActor final class MacMenuPreviewAnchorView: NSView {
    private(set) var preview: MacMenuPreviewContent?
    private var row: CGRect = .zero
    private var scheme: ColorScheme = .light
    private var panel: MacMenuPreviewPanel?
    private var content: NSHostingView<MacMenuPreviewBubble>?
    private var placement: MacMenuPreviewPlacement?
    private var lastLayout: (menu: CGRect, rowY: CGFloat, screen: CGRect)?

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
        lastLayout = nil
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
        let layout = (menu: window.frame, rowY: rowY, screen: screen.visibleFrame)
        if let lastLayout, !contentChanged,
           lastLayout.menu == layout.menu, lastLayout.rowY == layout.rowY, lastLayout.screen == layout.screen { return }
        lastLayout = layout
        guard let position = MacMenuPreviewPlacement(menu: window.frame, rowY: rowY,
                                                     visibleFrame: screen.visibleFrame, content: preview) else {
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
        let shape = MacMenuBubbleShape(arrow: .right(position.arrowY), cornerRadius: 14)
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
                Self.textBody(text)
                    .foregroundStyle(palette.text)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .padding(.trailing, MacMenuBubbleShape.arrowDepth)
        .frame(width: position.frame.width, height: position.frame.height)
        .background(palette.surface, in: shape)
        .overlay { shape.stroke(palette.line, lineWidth: 1) }
    }

    static func textBody(_ text: AttributedString) -> some View {
        Text(text)
            .font(.system(size: 14))
            .lineSpacing(3)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(MacMenuPreviewPlacement.textInset)
    }
}

struct MacMenuBubbleShape: Shape {
    enum Arrow {
        case top(CGFloat)
        case right(CGFloat)
    }

    static let arrowDepth: CGFloat = 12
    let arrow: Arrow?
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        switch arrow {
        case .top(let offset):
            return topArrowPath(in: rect, offset: offset)
        case .right(let offset):
            let rotated = CGRect(x: 0, y: 0, width: rect.height, height: rect.width)
            return topArrowPath(in: rotated, offset: offset)
                .applying(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: rect.maxX, ty: rect.minY))
        case nil:
            return RoundedRectangle(cornerRadius: cornerRadius).path(in: rect.insetBy(dx: 0.5, dy: 0.5))
        }
    }

    private func topArrowPath(in rect: CGRect, offset: CGFloat) -> Path {
        let bounds = rect.insetBy(dx: 0.5, dy: 0.5)
        let left = bounds.minX
        let right = bounds.maxX
        let tip = bounds.minY
        let top = tip + Self.arrowDepth
        let bottom = bounds.maxY
        let center = min(max(rect.minX + offset, left + 1), right - 1)
        let halfBase: CGFloat = 13
        let widthScale = min(1, (center - left) / (2 * halfBase), (right - center) / (2 * halfBase))
        let leftRadius = min(cornerRadius, center - halfBase * widthScale - left)
        let rightRadius = min(cornerRadius, right - center - halfBase * widthScale)
        func arrowPoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: center + x * widthScale, y: tip + y)
        }

        var path = Path()
        path.move(to: CGPoint(x: left + leftRadius, y: top))
        path.addLine(to: arrowPoint(-halfBase, Self.arrowDepth))
        path.addQuadCurve(to: arrowPoint(-8, Self.arrowDepth - 3), control: arrowPoint(-10, Self.arrowDepth))
        path.addLine(to: arrowPoint(-2, 2))
        path.addQuadCurve(to: arrowPoint(2, 2), control: arrowPoint(0, -1))
        path.addLine(to: arrowPoint(8, Self.arrowDepth - 3))
        path.addQuadCurve(to: arrowPoint(halfBase, Self.arrowDepth), control: arrowPoint(10, Self.arrowDepth))
        path.addArc(tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right, y: bottom), radius: rightRadius)
        path.addArc(tangent1End: CGPoint(x: right, y: bottom), tangent2End: CGPoint(x: left, y: bottom), radius: cornerRadius)
        path.addArc(tangent1End: CGPoint(x: left, y: bottom), tangent2End: CGPoint(x: left, y: top), radius: cornerRadius)
        path.addArc(tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: center, y: top), radius: leftRadius)
        path.closeSubpath()
        return path
    }
}
#endif
