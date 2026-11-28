import AppKit

/// AI 창의 탭 하나. 몸통을 누르면 고르고, 안쪽 X 로 닫는다.
final class AITabItemView: NSView {
    let id: UUID
    let label = NSTextField(labelWithString: "")
    let closeButton: NSButton
    private var spinner: NSProgressIndicator?
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    var isSelected = false { didSet { updateAppearance() } }
    private var isHovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    static let height: CGFloat = 26
    static let minimumWidth: CGFloat = 84
    static let maximumWidth: CGFloat = 172

    init(id: UUID, title: String, busy: Bool) {
        self.id = id
        let image = NSImage(systemSymbolName: "xmark", accessibilityDescription: L10n.tr("ai.tab.close"))?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        closeButton = NSButton(image: image ?? NSImage(), target: nil, action: nil)
        super.init(frame: .zero)
        label.stringValue = title
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: 12)
        label.toolTip = title
        addSubview(label)
        closeButton.isBordered = false
        closeButton.imagePosition = .imageOnly
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.toolTip = L10n.tr("ai.tab.close")
        closeButton.setAccessibilityLabel(L10n.tr("ai.tab.close") + " " + title)
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        addSubview(closeButton)
        if busy {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.isDisplayedWhenStopped = false
            spinner.setAccessibilityLabel(L10n.tr("ai.waiting"))
            spinner.startAnimation(nil)
            addSubview(spinner)
            self.spinner = spinner
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(title)
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 제목이 다 보이는 폭. 너무 길면 잘라 쓴다.
    var preferredWidth: CGFloat {
        let text = (label.stringValue as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width
        let width = 12 + (spinner == nil ? 0 : 16) + ceil(text) + 8 + 6 + 16 + 6
        return min(max(width, Self.minimumWidth), Self.maximumWidth)
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 12
        if let spinner {
            spinner.frame = NSRect(x: x, y: (bounds.height - 12) / 2, width: 12, height: 12)
            x += 16
        }
        let closeSize: CGFloat = 16
        closeButton.frame = NSRect(x: bounds.width - closeSize - 6, y: (bounds.height - closeSize) / 2,
                                   width: closeSize, height: closeSize)
        let labelHeight = label.intrinsicContentSize.height
        label.frame = NSRect(x: x, y: (bounds.height - labelHeight) / 2,
                             width: max(0, closeButton.frame.minX - 6 - x), height: labelHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        if isSelected {
            NSColor.controlBackgroundColor.setFill()
            shape.fill()
            NSColor.separatorColor.setStroke()
            shape.lineWidth = 1
            shape.stroke()
        } else if isHovered {
            NSColor.labelColor.withAlphaComponent(0.07).setFill()
            shape.fill()
        }
    }

    private func updateAppearance() {
        label.font = .systemFont(ofSize: 12, weight: isSelected ? .semibold : .regular)
        label.textColor = isSelected ? .labelColor : .secondaryLabelColor
        setAccessibilityValue(isSelected)
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) { onSelect?() }
    override func accessibilityPerformPress() -> Bool { onSelect?(); return true }
    @objc private func closeClicked() { onClose?() }
}

/// 탭을 왼쪽부터 순서대로 놓는 줄. 넘치면 옆으로 밀어 본다.
final class AITabBarView: NSView {
    private final class FlippedView: NSView { override var isFlipped: Bool { true } }
    private let scroll = NSScrollView()
    private let strip = FlippedView()
    private(set) var items: [AITabItemView] = []
    private let spacing: CGFloat = 4
    private let inset: CGFloat = 3

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .allowed
        scroll.verticalScrollElasticity = .none
        scroll.documentView = strip
        addSubview(scroll)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel(L10n.tr("ai.title"))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: AITabItemView.height + inset * 2) }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
    }
    override var wantsUpdateLayer: Bool { true }

    func setItems(_ items: [AITabItemView]) {
        for item in self.items { item.removeFromSuperview() }
        self.items = items
        for item in items { strip.addSubview(item) }
        needsLayout = true
        layoutSubtreeIfNeeded()
        if let selected = items.first(where: \.isSelected) { strip.scrollToVisible(selected.frame.insetBy(dx: -inset, dy: 0)) }
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        var x = inset
        for item in items {
            item.frame = NSRect(x: x, y: inset, width: item.preferredWidth, height: AITabItemView.height)
            x = item.frame.maxX + spacing
        }
        strip.frame = NSRect(x: 0, y: 0, width: max(x - spacing + inset, scroll.contentSize.width), height: bounds.height)
    }
}
