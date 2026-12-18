import AppKit
import UniformTypeIdentifiers
import WeChatStickersCore

protocol StickerTileViewDelegate: AnyObject {
    func tile(_ tile: StickerTileView, didHover hovering: Bool)
    func tile(_ tile: StickerTileView, dragURLFor rendered: RenderedSticker) -> URL?
    func tile(_ tile: StickerTileView, didRequestReveal rendered: RenderedSticker)
    func tile(_ tile: StickerTileView, didRequestRetryAt index: Int)
}

/// One sticker cell in the grid. Shows a static thumbnail, animates GIFs on
/// hover, and starts a file drag (mimicking Finder) when dragged.
final class StickerTileView: NSView, NSDraggingSource {
    enum State {
        case loading
        case ready(RenderedSticker)
        case failed(String)
    }

    let sticker: Sticker
    var index: Int = 0
    weak var delegate: StickerTileViewDelegate?

    private(set) var state: State = .loading

    private let imageView = NSImageView()
    private let placeholderView = NSImageView()
    private let failedView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false
    private var mouseDownOnFailed = false
    private var cachedThumbnail: NSImage?
    private var cachedAnimatedImage: NSImage?
    private var isShowingAnimatedImage = false

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    override var isFlipped: Bool { true }

    init(sticker: Sticker) {
        self.sticker = sticker
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        setupSubviews()
        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupSubviews() {
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.imageFrameStyle = .none
        imageView.animates = false
        imageView.isHidden = true
        addSubview(imageView)

        placeholderView.translatesAutoresizingMaskIntoConstraints = false
        placeholderView.image = Self.symbol("photo", pointSize: 22)
        placeholderView.contentTintColor = .tertiaryLabelColor
        placeholderView.imageScaling = .scaleProportionallyDown
        addSubview(placeholderView)

        failedView.translatesAutoresizingMaskIntoConstraints = false
        failedView.image = Self.symbol("exclamationmark.triangle", pointSize: 20)
        failedView.contentTintColor = .secondaryLabelColor
        failedView.imageScaling = .scaleProportionallyDown
        failedView.isHidden = true
        addSubview(failedView)

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            imageView.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),

            placeholderView.centerXAnchor.constraint(equalTo: centerXAnchor),
            placeholderView.centerYAnchor.constraint(equalTo: centerYAnchor),
            placeholderView.widthAnchor.constraint(equalToConstant: 28),
            placeholderView.heightAnchor.constraint(equalToConstant: 28),

            failedView.centerXAnchor.constraint(equalTo: centerXAnchor),
            failedView.centerYAnchor.constraint(equalTo: centerYAnchor),
            failedView.widthAnchor.constraint(equalToConstant: 28),
            failedView.heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    private static func symbol(_ name: String, pointSize: CGFloat) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
    }

    // MARK: - State

    func setState(_ newState: State) {
        state = newState
        cachedThumbnail = nil
        cachedAnimatedImage = nil
        isShowingAnimatedImage = false

        switch newState {
        case .loading:
            placeholderView.isHidden = false
            imageView.isHidden = true
            imageView.image = nil
            imageView.animates = false
            failedView.isHidden = true
            toolTip = "加载中…"
        case .ready(let rendered):
            placeholderView.isHidden = true
            failedView.isHidden = true
            imageView.isHidden = false
            imageView.animates = false
            if let thumb = NSImage(contentsOf: rendered.thumbnailURL) {
                cachedThumbnail = thumb
                imageView.image = thumb
            } else if let fallback = NSImage(contentsOf: rendered.fileURL) {
                cachedThumbnail = fallback
                imageView.image = fallback
            }
            toolTip = tooltipText(for: rendered)
            if isHovered {
                applyHoverImage()
            }
        case .failed(let message):
            placeholderView.isHidden = true
            imageView.isHidden = true
            imageView.image = nil
            imageView.animates = false
            failedView.isHidden = false
            toolTip = "加载失败：\(message)\n点击重试"
        }
        updateAppearance()
    }

    private func tooltipText(for rendered: RenderedSticker) -> String {
        let date = Self.dateFormatter.string(from: sticker.modifiedAt)
        let format = rendered.isAnimated ? "\(rendered.finalFormat.displayName) 动图" : rendered.finalFormat.displayName
        let dimensions = rendered.pixelWidth > 0 && rendered.pixelHeight > 0 ? "\(rendered.pixelWidth)×\(rendered.pixelHeight)" : ""
        let size = (try? rendered.fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        var parts = [date, format]
        if !dimensions.isEmpty { parts.append(dimensions) }
        if size > 0 { parts.append(Self.formattedByteCount(size)) }
        return parts.joined(separator: " · ")
    }

    private static func formattedByteCount(_ bytes: Int) -> String {
        if bytes >= 1024 * 1024 {
            return String(format: "%.1f MB", Double(bytes) / 1024.0 / 1024.0)
        }
        if bytes >= 1024 {
            return "\(bytes / 1024) KB"
        }
        return "\(bytes) B"
    }

    // MARK: - Appearance

    private func updateAppearance() {
        let baseBackground = NSColor.labelColor.withAlphaComponent(0.055).cgColor
        let hoverBackground = NSColor.labelColor.withAlphaComponent(0.11).cgColor
        let baseBorder = NSColor.labelColor.withAlphaComponent(0.07).cgColor
        let hoverBorder = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor

        layer?.backgroundColor = isHovered ? hoverBackground : baseBackground
        layer?.borderWidth = isHovered ? 1.5 : 1
        layer?.borderColor = isHovered ? hoverBorder : baseBorder
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    /// Re-applies dynamic colors after a light/dark appearance change.
    func refreshAppearance() {
        updateAppearance()
    }

    private func applyHoverImage() {
        guard case .ready(let rendered) = state else { return }
        if isHovered {
            guard rendered.isAnimated, !isShowingAnimatedImage else { return }
            let size = (try? rendered.fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let decodedPixels = Int64(rendered.pixelWidth) * Int64(rendered.pixelHeight) * Int64(max(1, rendered.frameCount))
            let hasKnownDimensions = rendered.pixelWidth > 0 && rendered.pixelHeight > 0
            // Keep hover playback light: skip huge files / long high-res GIFs
            // (decoded RGBA memory is roughly pixels * 4).
            guard size <= 3 * 1024 * 1024,
                  !hasKnownDimensions || decodedPixels <= 16_000_000 else { return }
            if cachedAnimatedImage == nil {
                cachedAnimatedImage = NSImage(contentsOf: rendered.fileURL)
            }
            if let animated = cachedAnimatedImage {
                imageView.animates = false
                imageView.image = animated
                imageView.animates = true
                isShowingAnimatedImage = true
            }
        } else if isShowingAnimatedImage {
            imageView.animates = false
            if cachedThumbnail == nil {
                cachedThumbnail = NSImage(contentsOf: rendered.thumbnailURL)
            }
            imageView.image = cachedThumbnail
            isShowingAnimatedImage = false
            // Release the full animated GIF image while not hovered to keep
            // memory low.
            cachedAnimatedImage = nil
        }
    }

    /// Stops hover animation and restores static thumbnail state. Called when
    /// the panel hides, refreshes, or scrolls the tile offscreen.
    func resetHover() {
        guard isHovered || isShowingAnimatedImage else { return }
        isHovered = false
        updateAppearance()
        applyHoverImage()
        cachedAnimatedImage = nil
    }

    // MARK: - Tracking / hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        updateAppearance()
        applyHoverImage()
        delegate?.tile(self, didHover: true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        updateAppearance()
        applyHoverImage()
        delegate?.tile(self, didHover: false)
    }

    // MARK: - Mouse / dragging

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
        if case .failed = state {
            mouseDownOnFailed = true
        } else {
            mouseDownOnFailed = false
        }
    }

    override func mouseUp(with event: NSEvent) {
        if mouseDownOnFailed, !didStartDrag, case .failed = state {
            delegate?.tile(self, didRequestRetryAt: index)
        }
        mouseDownOnFailed = false
        mouseDownPoint = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let down = mouseDownPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        let dx = point.x - down.x
        let dy = point.y - down.y
        guard dx * dx + dy * dy >= 9 else { return }
        guard case .ready(let rendered) = state else { return }
        let fileURL = delegate?.tile(self, dragURLFor: rendered) ?? rendered.fileURL
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }

        didStartDrag = true
        let pasteboardItem = StickerPasteboard.fileURLItem(for: fileURL)
        let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
        let dragImage = imageView.image ?? cachedThumbnail ?? NSImage(size: bounds.size)
        let side: CGFloat = 72
        let dragFrame = NSRect(
            x: bounds.midX - side / 2,
            y: bounds.midY - side / 2,
            width: side,
            height: side
        )
        draggingItem.setDraggingFrame(dragFrame, contents: dragImage)
        let session = beginDraggingSession(with: [draggingItem], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .none
    }

    // MARK: - NSDraggingSource

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        // Nothing to do; kept for future drag feedback.
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        // Reset state so a subsequent drag can start cleanly.
        didStartDrag = false
        mouseDownPoint = nil
        if isHovered {
            resetHover()
            delegate?.tile(self, didHover: false)
        }
    }

    // MARK: - Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        switch state {
        case .ready(let rendered):
            let reveal = NSMenuItem(
                title: "在 Finder 中显示",
                action: #selector(revealInFinder(_:)),
                keyEquivalent: ""
            )
            reveal.target = self
            reveal.representedObject = rendered
            menu.addItem(reveal)
        case .failed:
            let retry = NSMenuItem(title: "重试", action: #selector(retryFromMenu(_:)), keyEquivalent: "")
            retry.target = self
            menu.addItem(retry)
        case .loading:
            break
        }
        return menu.items.isEmpty ? nil : menu
    }

    @objc private func revealInFinder(_ sender: NSMenuItem) {
        guard let rendered = sender.representedObject as? RenderedSticker else { return }
        delegate?.tile(self, didRequestReveal: rendered)
    }

    @objc private func retryFromMenu(_ sender: Any) {
        delegate?.tile(self, didRequestRetryAt: index)
    }
}
