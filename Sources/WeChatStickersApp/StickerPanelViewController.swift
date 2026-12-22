import AppKit
import WeChatStickersCore

/// Plain clipping container that owns the rounded-corner mask. The blur view
/// lives inside it as a regular subview so its behind-window backdrop layer is
/// clipped by the container's layer mask (avoiding translucent square corners
/// outside the rounded corners).
final class PanelContainerView: NSView {
    var onAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}

/// NSVisualEffectView providing the popover material. It is deliberately kept
/// square; `PanelContainerView` clips it to rounded corners.
final class PanelBackgroundView: NSVisualEffectView {}

/// Tabs shown in the panel header.
/// - `.recent`: merged cache + persisted stickers with the 3-day window and
///   pagination ("最近").
/// - `.favorites`: every persisted sticker from `business/emoticon/Persist`,
///   ordered by most recent use ("已保存"). WeChat stores saved favourites,
///   added sticker packs and browsed search results together in `Persist`;
///   only the encrypted `emoticon.db` can tell them apart, so the tab is named
///   "已保存" rather than "收藏".
enum StickerPanelTab: Int {
    case recent = 0
    case favorites = 1
}

/// Content view controller of the status-bar popover: header, sticker grid and
/// footer status bar, plus loading / permission / empty overlays.
final class StickerPanelViewController: NSViewController, StickerTileViewDelegate {
    private let store: StickerStore
    var onRequestClose: (() -> Void)?

    // MARK: - Data state

    private static let pageSize = 60
    private static let recentWindowDays: Int = max(1, Int((StickerRecency.defaultWindow / (24 * 60 * 60)).rounded()))

    /// Per-tab browsing state so switching tabs preserves pagination depth.
    private struct TabState {
        var stickers: [Sticker] = []
        var stickersByID: [String: Int] = [:]
        /// Recent tab: number of leading stickers inside the recency window.
        /// Favorites tab: equals `stickers.count` (no recency window).
        var recentCount = 0
        /// Recent tab only: whether older stickers beyond the window are unlocked.
        var olderUnlocked = false
        /// Number of tiles currently materialized in the grid.
        var displayedLimit = 0
        var isShowingRecentEmptyOverlay = false
    }

    private var currentTab: StickerPanelTab = .recent
    private var recentState = TabState()
    private var favoritesState = TabState()
    /// Logical IDs present in `business/emoticon/Persist`.
    private var persistedIDs: Set<String> = []

    private var activeState: TabState {
        get { currentTab == .recent ? recentState : favoritesState }
        set {
            if currentTab == .recent {
                recentState = newValue
            } else {
                favoritesState = newValue
            }
        }
    }

    private var stickers: [Sticker] {
        get { activeState.stickers }
        set { activeState.stickers = newValue }
    }

    private var stickersByID: [String: Int] {
        get { activeState.stickersByID }
        set { activeState.stickersByID = newValue }
    }

    private var recentCount: Int {
        get { activeState.recentCount }
        set { activeState.recentCount = newValue }
    }

    private var olderUnlocked: Bool {
        get { activeState.olderUnlocked }
        set { activeState.olderUnlocked = newValue }
    }

    private var displayedLimit: Int {
        get { activeState.displayedLimit }
        set { activeState.displayedLimit = newValue }
    }

    private var isShowingRecentEmptyOverlay: Bool {
        get { activeState.isShowingRecentEmptyOverlay }
        set { activeState.isShowingRecentEmptyOverlay = newValue }
    }

    private weak var activeSettingsMenu: NSMenu?
    private var renderedByID: [String: RenderedSticker] = [:]
    private var errorsByID: [String: String] = [:]
    private var requestedIDs: Set<String> = []
    private var currentRenderer: StickerRenderer?
    private var currentAccountDirectory: URL?
    private var currentFailure: StickerStore.Failure?
    private var hoveredStickerID: String?

    private var loadInFlight = false
    private var pendingRefresh = false
    private var loadGeneration = 0
    private var loadingWatchdog: DispatchWorkItem?
    private var isPanelVisible = false
    private var watcherStarted = false
    private let watcher = DirectoryWatcher()

    // MARK: - UI

    private let rootView = PanelContainerView()
    private let backgroundView = PanelBackgroundView()
    private let headerView = NSView()
    private let headerLine = NSView()
    private let tabControl = NSSegmentedControl(
        labels: ["最近", "已保存"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let refreshButton = NSButton()
    private let settingsButton = NSButton()
    private let scrollView = NSScrollView()
    private let gridView = StickerGridView()
    private let footerView = NSView()
    private let footerLine = NSView()
    private let hoverLabel = NSTextField(labelWithString: "拖动表情到其他应用")
    private let loadMoreButton = NSButton()
    private let statusContainer = NSView()
    private let statusStack = NSStackView()
    private let statusSpinner = NSProgressIndicator()
    private let statusIcon = NSImageView()
    private let statusTitle = NSTextField(labelWithString: "")
    private let statusDetail = NSTextField(wrappingLabelWithString: "")
    private let statusPrimaryButton = NSButton()
    private let statusSecondaryButton = NSButton()

    private static let footerDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    // MARK: - Init

    init(store: StickerStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadingWatchdog?.cancel()
        NotificationCenter.default.removeObserver(self)
        watcher.stop()
    }

    // MARK: - View lifecycle

    override func loadView() {
        rootView.frame = NSRect(x: 0, y: 0, width: 412, height: 486)
        rootView.autoresizingMask = [.width, .height]
        rootView.wantsLayer = true
        rootView.layer?.cornerRadius = 16
        rootView.layer?.cornerCurve = .continuous
        rootView.layer?.masksToBounds = true
        rootView.layer?.borderWidth = 1
        rootView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        view = rootView

        // The material view fills the rounded container and is clipped by it.
        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        backgroundView.material = .popover
        backgroundView.blendingMode = .behindWindow
        backgroundView.state = .active
        backgroundView.wantsLayer = true
        rootView.addSubview(backgroundView)
        NSLayoutConstraint.activate([
            backgroundView.topAnchor.constraint(equalTo: rootView.topAnchor),
            backgroundView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: rootView.bottomAnchor)
        ])

        rootView.onAppearanceChange = { [weak self] in
            self?.updateAppearance()
            guard let self else { return }
            for tile in self.gridView.tiles {
                tile.refreshAppearance()
            }
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(menuDidEndTracking(_:)),
            name: NSMenu.didEndTrackingNotification,
            object: nil
        )

        configureHeader()
        configureScrollView()
        configureFooter()
        configureStatus()
        configureLayout()
        updateAppearance()
        updateFooterText()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateDocumentSizeIfNeeded()
        ensureVisibleRenders()
    }

    // MARK: - UI setup

    private func configureHeader() {
        headerView.translatesAutoresizingMaskIntoConstraints = false

        tabControl.translatesAutoresizingMaskIntoConstraints = false
        tabControl.segmentStyle = .rounded
        tabControl.controlSize = .regular
        tabControl.font = .systemFont(ofSize: 12, weight: .medium)
        tabControl.selectedSegment = currentTab.rawValue
        tabControl.target = self
        tabControl.action = #selector(tabChanged(_:))
        tabControl.toolTip = "切换“最近”与“已保存”"
        tabControl.setWidth(54, forSegment: 0)
        tabControl.setWidth(64, forSegment: 1)
        headerView.addSubview(tabControl)

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = .systemFont(ofSize: 11, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.alignment = .right
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        headerView.addSubview(subtitleLabel)

        refreshButton.translatesAutoresizingMaskIntoConstraints = false
        refreshButton.isBordered = false
        refreshButton.setButtonType(.momentaryChange)
        refreshButton.imageScaling = .scaleProportionallyDown
        refreshButton.contentTintColor = .secondaryLabelColor
        refreshButton.toolTip = "刷新"
        refreshButton.target = self
        refreshButton.action = #selector(refreshClicked)
        if let symbol = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "刷新") {
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            refreshButton.image = symbol.withSymbolConfiguration(config)
        }
        headerView.addSubview(refreshButton)

        settingsButton.translatesAutoresizingMaskIntoConstraints = false
        settingsButton.isBordered = false
        settingsButton.setButtonType(.momentaryChange)
        settingsButton.imageScaling = .scaleProportionallyDown
        settingsButton.contentTintColor = .secondaryLabelColor
        settingsButton.toolTip = "设置"
        settingsButton.target = self
        settingsButton.action = #selector(settingsClicked)
        if let symbol = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "设置") {
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            settingsButton.image = symbol.withSymbolConfiguration(config)
        }
        headerView.addSubview(settingsButton)

        headerLine.translatesAutoresizingMaskIntoConstraints = false
        headerLine.wantsLayer = true
        headerLine.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        headerView.addSubview(headerLine)

        NSLayoutConstraint.activate([
            tabControl.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 12),
            tabControl.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            settingsButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -12),
            settingsButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            settingsButton.widthAnchor.constraint(equalToConstant: 26),
            settingsButton.heightAnchor.constraint(equalToConstant: 26),

            refreshButton.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor, constant: -2),
            refreshButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            refreshButton.widthAnchor.constraint(equalToConstant: 26),
            refreshButton.heightAnchor.constraint(equalToConstant: 26),

            subtitleLabel.trailingAnchor.constraint(equalTo: refreshButton.leadingAnchor, constant: -8),
            subtitleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            subtitleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: tabControl.trailingAnchor, constant: 8),

            headerLine.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            headerLine.trailingAnchor.constraint(equalTo: headerView.trailingAnchor),
            headerLine.bottomAnchor.constraint(equalTo: headerView.bottomAnchor),
            headerLine.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    // MARK: - Tabs

    @objc private func tabChanged(_ sender: NSSegmentedControl) {
        let tab = StickerPanelTab(rawValue: sender.selectedSegment) ?? .recent
        selectTab(tab)
    }

    private func selectTab(_ tab: StickerPanelTab) {
        guard tab != currentTab else { return }
        for tile in gridView.tiles {
            tile.resetHover()
        }
        hoveredStickerID = nil
        currentTab = tab
        tabControl.selectedSegment = tab.rawValue
        updateContentPresentation()
        updateHeaderSubtitle(refreshing: loadInFlight)
        reloadGrid()
        updateFooterText()
        scrollToTop()
        ensureVisibleRenders()
    }

    private func configureScrollView() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .allowed
        scrollView.contentView.drawsBackground = false
        scrollView.contentView.postsBoundsChangedNotifications = true

        gridView.frame = NSRect(x: 0, y: 0, width: 412, height: 200)
        gridView.autoresizingMask = [.width]
        gridView.tileProvider = { [weak self] index in
            self?.makeTile(at: index)
        }
        scrollView.documentView = gridView

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clipViewBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
    }

    private func configureFooter() {
        footerView.translatesAutoresizingMaskIntoConstraints = false

        footerLine.translatesAutoresizingMaskIntoConstraints = false
        footerLine.wantsLayer = true
        footerLine.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        footerView.addSubview(footerLine)

        hoverLabel.translatesAutoresizingMaskIntoConstraints = false
        hoverLabel.font = .systemFont(ofSize: 11, weight: .regular)
        hoverLabel.textColor = .secondaryLabelColor
        hoverLabel.lineBreakMode = .byTruncatingTail
        hoverLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hoverLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footerView.addSubview(hoverLabel)

        loadMoreButton.translatesAutoresizingMaskIntoConstraints = false
        loadMoreButton.isBordered = false
        loadMoreButton.setButtonType(.momentaryChange)
        loadMoreButton.font = .systemFont(ofSize: 11, weight: .medium)
        loadMoreButton.contentTintColor = .controlAccentColor
        loadMoreButton.target = self
        loadMoreButton.action = #selector(loadMoreClicked)
        loadMoreButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        loadMoreButton.setContentHuggingPriority(.required, for: .horizontal)
        loadMoreButton.isHidden = true
        footerView.addSubview(loadMoreButton)

        NSLayoutConstraint.activate([
            footerLine.leadingAnchor.constraint(equalTo: footerView.leadingAnchor),
            footerLine.trailingAnchor.constraint(equalTo: footerView.trailingAnchor),
            footerLine.topAnchor.constraint(equalTo: footerView.topAnchor),
            footerLine.heightAnchor.constraint(equalToConstant: 1),

            hoverLabel.leadingAnchor.constraint(equalTo: footerView.leadingAnchor, constant: 16),
            hoverLabel.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),
            hoverLabel.trailingAnchor.constraint(lessThanOrEqualTo: loadMoreButton.leadingAnchor, constant: -8),

            loadMoreButton.trailingAnchor.constraint(equalTo: footerView.trailingAnchor, constant: -12),
            loadMoreButton.centerYAnchor.constraint(equalTo: footerView.centerYAnchor)
        ])
    }

    private func configureStatus() {
        statusContainer.translatesAutoresizingMaskIntoConstraints = false
        statusContainer.isHidden = true

        statusStack.translatesAutoresizingMaskIntoConstraints = false
        statusStack.orientation = .vertical
        statusStack.alignment = .centerX
        statusStack.spacing = 10
        statusStack.detachesHiddenViews = true
        statusContainer.addSubview(statusStack)

        statusSpinner.style = .spinning
        statusSpinner.controlSize = .regular
        statusSpinner.isDisplayedWhenStopped = false
        statusSpinner.translatesAutoresizingMaskIntoConstraints = false

        statusIcon.imageScaling = .scaleProportionallyDown
        statusIcon.contentTintColor = .secondaryLabelColor
        statusIcon.translatesAutoresizingMaskIntoConstraints = false
        statusIcon.isHidden = true

        statusTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        statusTitle.textColor = .labelColor
        statusTitle.alignment = .center

        statusDetail.font = .systemFont(ofSize: 12, weight: .regular)
        statusDetail.textColor = .secondaryLabelColor
        statusDetail.alignment = .center
        statusDetail.isSelectable = true
        statusDetail.preferredMaxLayoutWidth = 320
        statusDetail.maximumNumberOfLines = 0
        statusDetail.lineBreakMode = .byWordWrapping

        configureStatusButton(statusPrimaryButton)
        statusPrimaryButton.action = #selector(statusPrimaryClicked)
        configureStatusButton(statusSecondaryButton)
        statusSecondaryButton.action = #selector(statusSecondaryClicked)

        statusStack.addArrangedSubview(statusSpinner)
        statusStack.addArrangedSubview(statusIcon)
        statusStack.addArrangedSubview(statusTitle)
        statusStack.addArrangedSubview(statusDetail)
        statusStack.addArrangedSubview(statusPrimaryButton)
        statusStack.addArrangedSubview(statusSecondaryButton)

        NSLayoutConstraint.activate([
            statusSpinner.widthAnchor.constraint(equalToConstant: 24),
            statusSpinner.heightAnchor.constraint(equalToConstant: 24),

            statusIcon.widthAnchor.constraint(equalToConstant: 36),
            statusIcon.heightAnchor.constraint(equalToConstant: 36),

            statusDetail.widthAnchor.constraint(lessThanOrEqualToConstant: 330),

            statusStack.centerXAnchor.constraint(equalTo: statusContainer.centerXAnchor),
            statusStack.centerYAnchor.constraint(equalTo: statusContainer.centerYAnchor, constant: -4),
            statusStack.leadingAnchor.constraint(greaterThanOrEqualTo: statusContainer.leadingAnchor, constant: 24),
            statusStack.trailingAnchor.constraint(lessThanOrEqualTo: statusContainer.trailingAnchor, constant: -24)
        ])
    }

    private func configureStatusButton(_ button: NSButton) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.font = .systemFont(ofSize: 12, weight: .regular)
        button.target = self
    }

    private func configureLayout() {
        rootView.addSubview(headerView)
        rootView.addSubview(scrollView)
        rootView.addSubview(footerView)
        rootView.addSubview(statusContainer)

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: rootView.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 46),

            scrollView.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footerView.topAnchor),

            footerView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            footerView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            footerView.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
            footerView.heightAnchor.constraint(equalToConstant: 28),

            statusContainer.topAnchor.constraint(equalTo: scrollView.topAnchor),
            statusContainer.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            statusContainer.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            statusContainer.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor)
        ])
    }

    private func updateAppearance() {
        rootView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        headerLine.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        footerLine.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        statusPrimaryButton.contentTintColor = .controlAccentColor
        statusSecondaryButton.contentTintColor = .controlAccentColor
    }

    // MARK: - Panel lifecycle

    func panelWillShow() {
        isPanelVisible = true
        startWatcherIfNeeded()
        reload()
    }

    func panelDidHide() {
        isPanelVisible = false
        stopWatcher()
        for tile in gridView.tiles {
            tile.resetHover()
        }
        hoveredStickerID = nil
        updateFooterText()
    }

    // MARK: - Watcher

    private func startWatcherIfNeeded() {
        guard isPanelVisible, !watcherStarted, currentFailure == nil else { return }
        let fm = FileManager.default
        let documents = store.config.xwechatRoot.deletingLastPathComponent()
        // Watch only the directories that actually affect the sticker list or
        // key discovery. Watching xwechat_files as a whole would fire on every
        // chat DB/WAL write and trigger a full scan about twice a second.
        var paths = [
            documents.appendingPathComponent("app_data/ilink/kvcomm", isDirectory: true).path,
            documents.appendingPathComponent("app_data/net/kvcomm", isDirectory: true).path,
            documents.appendingPathComponent("app_data/radium/ilink", isDirectory: true).path
        ]
        if let accountDir = currentAccountDirectory {
            paths.append(accountDir.appendingPathComponent("cache", isDirectory: true).path)
            let persist = accountDir.appendingPathComponent("business/emoticon/Persist", isDirectory: true)
            if fm.fileExists(atPath: persist.path) {
                paths.append(persist.path)
            } else {
                paths.append(accountDir.appendingPathComponent("business/emoticon", isDirectory: true).path)
            }
        } else {
            paths.append(store.config.xwechatRoot.path)
        }
        let started = watcher.start(paths: paths) { [weak self] in
            self?.reload()
        }
        if started {
            watcherStarted = true
        } else {
            // Keep watcherStarted false so a later handle(state:) retries.
            StickerLog.watcher.notice("sticker watcher did not start; auto-refresh inactive until next refresh")
        }
    }

    private func stopWatcher() {
        watcher.stop()
        watcherStarted = false
    }

    // MARK: - Reloading

    @objc private func refreshClicked() {
        reload()
    }

    func reload() {
        guard !loadInFlight else {
            pendingRefresh = true
            return
        }
        loadInFlight = true
        loadGeneration += 1
        let generation = loadGeneration
        let hasReadyData = !recentState.stickers.isEmpty && currentFailure == nil

        if !hasReadyData {
            showLoadingStatus()
            scheduleLoadingWatchdog(generation: generation)
        } else {
            updateHeaderSubtitle(refreshing: true)
        }
        refreshButton.isEnabled = false

        store.reload { [weak self] state in
            guard let self, self.loadGeneration == generation else { return }
            self.cancelLoadingWatchdog()
            self.loadInFlight = false
            self.refreshButton.isEnabled = true
            self.handle(state: state)
            if self.pendingRefresh {
                self.pendingRefresh = false
                self.reload()
            }
        }
    }

    private func scheduleLoadingWatchdog(generation: Int) {
        loadingWatchdog?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.loadGeneration == generation, self.loadInFlight else { return }
            // A TCC "access data from other apps" prompt blocks the read until
            // the user responds; surface a helpful hint in the meantime.
            self.statusDetail.stringValue = "正在读取微信数据。\n如果系统弹出“访问其他 App 的数据”提示，请点“允许”。"
        }
        loadingWatchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    private func cancelLoadingWatchdog() {
        loadingWatchdog?.cancel()
        loadingWatchdog = nil
    }

    private func handle(state: StickerStore.State) {
        switch state {
        case .failure(let failure):
            currentFailure = failure
            currentRenderer = nil
            recentState = TabState()
            favoritesState = TabState()
            persistedIDs = []
            hoveredStickerID = nil
            gridView.reloadTiles(count: 0)
            stopWatcher()
            showFailureStatus(failure)
            subtitleLabel.stringValue = "读取失败"
            updateFooterText()
        case .ready(let snapshot):
            currentFailure = nil
            currentRenderer = snapshot.renderer
            let oldFirstID = stickers.first?.id
            let accountChanged = snapshot.account.accountDirectory != currentAccountDirectory
            let changed = snapshot.stickers != recentState.stickers
                || snapshot.persistedIDs != persistedIDs
                || accountChanged
            currentAccountDirectory = snapshot.account.accountDirectory

            let failedIDs = Set(errorsByID.keys)
            if changed {
                persistedIDs = snapshot.persistedIDs

                // Recent tab: merged cache + persisted list with recency window.
                let previousLimit = recentState.displayedLimit
                let previousOlderUnlocked = recentState.olderUnlocked
                recentState.stickers = snapshot.stickers
                recentState.stickersByID = Self.makeIndex(snapshot.stickers)
                recentState.recentCount = StickerRecency.recentCount(in: snapshot.stickers, now: Date())
                if previousOlderUnlocked {
                    recentState.displayedLimit = min(snapshot.stickers.count, max(previousLimit, Self.pageSize))
                } else {
                    let base = previousLimit > 0 ? previousLimit : Self.pageSize
                    recentState.displayedLimit = min(recentState.recentCount, max(Self.pageSize, base))
                }
                recentState.olderUnlocked = previousOlderUnlocked

                // Favorites tab: every persisted sticker, newest use first. The
                // values come from the merged list so render cache entries are
                // shared between tabs for the same ID.
                let favorites = snapshot.stickers.filter { snapshot.persistedIDs.contains($0.id) }
                favoritesState = TabState(
                    stickers: favorites,
                    stickersByID: Self.makeIndex(favorites),
                    recentCount: favorites.count,
                    olderUnlocked: false,
                    displayedLimit: favorites.count,
                    isShowingRecentEmptyOverlay: false
                )

                // Keep rendered outputs only for unchanged sticker variants; a
                // changed source file (same ID, new mtime/size/encoding) must be
                // re-rendered with the new cache key. Compare against the merged
                // list, which is a superset of the favorites list.
                let mergedStickers = recentState.stickers
                let mergedIndex = recentState.stickersByID
                renderedByID = renderedByID.filter { id, rendered in
                    guard let index = mergedIndex[id], index < mergedStickers.count else { return false }
                    return mergedStickers[index] == rendered.sticker
                }
                // Allow failed stickers to retry after a data refresh.
                errorsByID.removeAll(keepingCapacity: true)
                requestedIDs = requestedIDs.intersection(Set(mergedStickers.map(\.id))).subtracting(failedIDs)
                hoveredStickerID = nil
                reloadGrid()
                let newFirstID = stickers.first?.id
                if oldFirstID == nil || newFirstID != oldFirstID {
                    scrollToTop()
                }
            } else {
                // Clear errors and allow failed items to be re-requested while
                // preserving in-flight/successful requests.
                errorsByID.removeAll(keepingCapacity: true)
                requestedIDs.subtract(failedIDs)
            }

            statusSpinner.stopAnimation(nil)
            updateContentPresentation()
            updateHeaderSubtitle(refreshing: false)
            updateFooterText()
            startWatcherIfNeeded()
            updateDocumentSizeIfNeeded()
            ensureVisibleRenders()
        }
    }

    private static func makeIndex(_ list: [Sticker]) -> [String: Int] {
        var map: [String: Int] = [:]
        map.reserveCapacity(list.count)
        for (index, sticker) in list.enumerated() {
            map[sticker.id] = index
        }
        return map
    }

    private func reloadGrid() {
        let count = min(displayedLimit, stickers.count)
        gridView.reloadTiles(count: count)
        updateDocumentSizeIfNeeded()
    }

    private func updateDocumentSizeIfNeeded() {
        let clipWidth = scrollView.contentView.bounds.width
        let width = clipWidth > 10 ? clipWidth : 412
        let count = min(displayedLimit, stickers.count)
        let height = StickerGridView.contentHeight(for: count)
        let target = NSRect(x: 0, y: 0, width: width, height: height)
        if gridView.frame != target {
            gridView.frame = target
        }
    }

    private func scrollToTop() {
        view.layoutSubtreeIfNeeded()
        let clipView = scrollView.contentView
        clipView.scroll(to: NSPoint(x: 0, y: 0))
        scrollView.reflectScrolledClipView(clipView)
    }

    private func updateContentPresentation() {
        statusSpinner.stopAnimation(nil)
        if currentFailure != nil {
            return
        }
        if loadInFlight && stickers.isEmpty {
            showLoadingStatus()
            return
        }
        switch currentTab {
        case .recent:
            if !stickers.isEmpty && recentCount == 0 && displayedLimit == 0 && !olderUnlocked {
                showRecentEmptyStatus()
                return
            }
        case .favorites:
            if stickers.isEmpty {
                showFavoritesEmptyStatus()
                return
            }
        }
        isShowingRecentEmptyOverlay = false
        statusContainer.isHidden = true
        scrollView.isHidden = false
    }

    private func updateHeaderSubtitle(refreshing: Bool) {
        if currentFailure != nil {
            subtitleLabel.stringValue = "读取失败"
            subtitleLabel.toolTip = nil
            return
        }
        if stickers.isEmpty {
            subtitleLabel.stringValue = refreshing ? "正在读取…" : ""
            subtitleLabel.toolTip = nil
            return
        }
        if currentTab == .favorites {
            var text = "共 \(stickers.count) 个 · 最近使用在前"
            if refreshing {
                text += " · 刷新中…"
            }
            subtitleLabel.stringValue = text
            subtitleLabel.toolTip = "微信本地保存的全部表情（收藏、已添加的表情包、表情搜索缓存），按最近使用时间排序"
            return
        }
        let days = Self.recentWindowDays
        var text: String
        if olderUnlocked {
            text = "共 \(stickers.count) 个 · 最新在前"
        } else if recentCount == 0 {
            text = "近 \(days) 天没有新表情"
        } else if recentCount < stickers.count {
            text = "近 \(days) 天 \(recentCount) 个 · 共 \(stickers.count) 个"
        } else {
            text = "近 \(days) 天 \(recentCount) 个 · 最新在前"
        }
        if refreshing {
            text += " · 刷新中…"
        }
        subtitleLabel.stringValue = text
        subtitleLabel.toolTip = "默认只加载最近 \(days) 天的新表情；可点击底部按钮继续往前翻看更早的表情"
    }

    // MARK: - Status overlays

    private func showLoadingStatus() {
        isShowingRecentEmptyOverlay = false
        statusContainer.isHidden = false
        scrollView.isHidden = true

        statusSpinner.isHidden = false
        statusSpinner.startAnimation(nil)
        statusIcon.isHidden = true
        statusTitle.stringValue = "正在读取微信表情…"
        statusDetail.stringValue = "首次运行需要定位解密密钥，请稍候。"
        statusPrimaryButton.isHidden = true
        statusSecondaryButton.isHidden = true
        subtitleLabel.stringValue = "正在读取…"
        hoverLabel.stringValue = ""
        loadMoreButton.isHidden = true
    }

    private func showFailureStatus(_ failure: StickerStore.Failure) {
        isShowingRecentEmptyOverlay = false
        statusContainer.isHidden = false
        scrollView.isHidden = true

        statusSpinner.stopAnimation(nil)
        statusSpinner.isHidden = true
        statusIcon.isHidden = false
        statusTitle.stringValue = failure.title
        statusDetail.stringValue = failure.detail
        let symbolName: String
        if failure.isPermissionDenied {
            symbolName = "lock.shield"
            statusPrimaryButton.title = "打开完全磁盘访问权限"
            statusSecondaryButton.title = "重新检测"
            statusSecondaryButton.isHidden = false
        } else {
            switch failure {
            case .noAccount, .noStickerFiles:
                symbolName = "face.smiling"
            case .seedNotFound:
                symbolName = "key.slash"
            default:
                symbolName = "exclamationmark.triangle"
            }
            statusPrimaryButton.title = "重新检测"
            statusSecondaryButton.isHidden = true
            statusSecondaryButton.title = ""
        }
        let config = NSImage.SymbolConfiguration(pointSize: 30, weight: .regular)
        statusIcon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        statusPrimaryButton.isHidden = false
        hoverLabel.stringValue = ""
        loadMoreButton.isHidden = true
    }

    private func showRecentEmptyStatus() {
        isShowingRecentEmptyOverlay = true
        statusContainer.isHidden = false
        scrollView.isHidden = true

        statusSpinner.stopAnimation(nil)
        statusSpinner.isHidden = true
        statusIcon.isHidden = false
        let config = NSImage.SymbolConfiguration(pointSize: 30, weight: .regular)
        statusIcon.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        let days = Self.recentWindowDays
        statusTitle.stringValue = "最近 \(days) 天没有新表情"
        statusDetail.stringValue = "共找到 \(stickers.count) 个更早的表情，可以继续往前翻看。"
        statusPrimaryButton.title = "查看更早的表情"
        statusPrimaryButton.isHidden = false
        statusSecondaryButton.isHidden = true
        statusSecondaryButton.title = ""
        hoverLabel.stringValue = ""
        loadMoreButton.isHidden = true
    }

    private func showFavoritesEmptyStatus() {
        isShowingRecentEmptyOverlay = false
        statusContainer.isHidden = false
        scrollView.isHidden = true

        statusSpinner.stopAnimation(nil)
        statusSpinner.isHidden = true
        statusIcon.isHidden = false
        let config = NSImage.SymbolConfiguration(pointSize: 30, weight: .regular)
        statusIcon.image = NSImage(systemSymbolName: "heart", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        statusTitle.stringValue = "还没有已保存的表情"
        statusDetail.stringValue = "在微信里收藏表情或添加表情包后，会显示在这里。"
        statusPrimaryButton.title = ""
        statusPrimaryButton.isHidden = true
        statusSecondaryButton.isHidden = true
        statusSecondaryButton.title = ""
        hoverLabel.stringValue = ""
        loadMoreButton.isHidden = true
    }

    @objc private func statusPrimaryClicked() {
        if isShowingRecentEmptyOverlay {
            revealOlderFromEmptyState()
            return
        }
        if let failure = currentFailure, failure.isPermissionDenied {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                NSWorkspace.shared.open(url)
            } else {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
            }
            return
        }
        reload()
    }

    @objc private func statusSecondaryClicked() {
        reload()
    }

    // MARK: - Settings menu

    @objc private func menuDidEndTracking(_ notification: Notification) {
        guard activeSettingsMenu != nil else { return }
        activeSettingsMenu = nil
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isPanelVisible, self.currentFailure == nil else { return }
            guard let window = self.view.window else { return }
            let mouse = NSEvent.mouseLocation
            // Menu was dismissed by clicking outside the panel: close the
            // panel too. Item clicks land inside/near the panel and keep it.
            if !window.frame.contains(mouse) {
                self.onRequestClose?()
            }
        }
    }

    private func makeSettingsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let launchItem = NSMenuItem(
            title: "开机启动",
            action: #selector(toggleLaunchAtLogin(_:)),
            keyEquivalent: ""
        )
        launchItem.target = self
        launchItem.state = LaunchAtLogin.isEnabled ? .on : .off
        menu.addItem(launchItem)
        let aboutItem = NSMenuItem(
            title: "关于",
            action: #selector(showAboutClicked(_:)),
            keyEquivalent: ""
        )
        aboutItem.target = self
        menu.addItem(aboutItem)
        return menu
    }

    @objc private func settingsClicked() {
        let menu = makeSettingsMenu()
        // NSMenu anchors the menu's top-left corner near the given point.
        // Compute a point in window coordinates so the menu appears just
        // below the gear button, right-aligned to it, then convert into the
        // (flipped) button's coordinate system.
        let menuSize = menu.size
        let buttonRectInWindow = settingsButton.convert(settingsButton.bounds, to: nil)
        // NSMenu's visual frame sits a few points above the anchor; 11pt puts
        // the visible top edge just below the header separator (~4pt below
        // the gear button).
        let gap: CGFloat = 11
        let desiredWindowPoint = NSPoint(
            x: buttonRectInWindow.maxX - menuSize.width,
            y: buttonRectInWindow.minY - gap
        )
        let pointInButton = settingsButton.convert(desiredWindowPoint, from: nil)
        activeSettingsMenu = menu
        menu.popUp(positioning: nil, at: pointInButton, in: settingsButton)
        activeSettingsMenu = nil
    }

    @objc private func toggleLaunchAtLogin(_ sender: Any?) {
        let target = !LaunchAtLogin.isEnabled
        do {
            try LaunchAtLogin.setEnabled(target)
            if target && LaunchAtLogin.requiresApproval {
                onRequestClose?()
                DispatchQueue.main.async {
                    Self.showInfoAlert(
                        title: "需要在系统设置中允许",
                        message: "已添加登录项。请在“系统设置 → 通用 → 登录项与扩展”中允许“\(AppIdentity.appName)”开机启动。"
                    )
                }
            }
        } catch {
            let message = error.localizedDescription
            onRequestClose?()
            DispatchQueue.main.async {
                Self.showInfoAlert(
                    title: "无法设置开机启动",
                    message: "系统拒绝了登录项设置：\(message)\n\n请确认正从正常签名并位于“应用程序”文件夹中的 .app 运行。"
                )
            }
        }
    }

    @objc private func showAboutClicked(_ sender: Any?) {
        onRequestClose?()
        DispatchQueue.main.async {
            AboutWindowController.shared.show()
        }
    }

    private static func showInfoAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: - Footer

    private func revealOlderFromEmptyState() {
        guard !stickers.isEmpty else { return }
        olderUnlocked = true
        displayedLimit = min(stickers.count, Self.pageSize)
        isShowingRecentEmptyOverlay = false
        statusContainer.isHidden = true
        scrollView.isHidden = false
        reloadGrid()
        updateHeaderSubtitle(refreshing: false)
        updateFooterText()
        scrollToTop()
        ensureVisibleRenders()
    }

    @objc private func loadMoreClicked() {
        guard displayedLimit < stickers.count else { return }
        if displayedLimit < recentCount {
            // Expand within the recent window first.
            displayedLimit = min(recentCount, displayedLimit + Self.pageSize)
        } else {
            // Recent window exhausted: start revealing older stickers.
            olderUnlocked = true
            displayedLimit = min(stickers.count, displayedLimit + Self.pageSize)
        }
        let count = min(displayedLimit, stickers.count)
        gridView.appendTiles(upTo: count)
        updateDocumentSizeIfNeeded()
        updateHeaderSubtitle(refreshing: false)
        updateFooterText()
        ensureVisibleRenders()
    }

    private func updateFooterText() {
        if !statusContainer.isHidden {
            hoverLabel.stringValue = ""
            loadMoreButton.isHidden = true
            loadMoreButton.title = ""
            return
        }
        if let id = hoveredStickerID, let index = stickersByID[id], index < stickers.count {
            hoverLabel.stringValue = infoText(for: stickers[index])
        } else {
            hoverLabel.stringValue = "拖动表情到其他应用"
        }

        if stickers.isEmpty {
            loadMoreButton.isHidden = true
            loadMoreButton.title = ""
        } else if displayedLimit < recentCount {
            let remaining = recentCount - displayedLimit
            loadMoreButton.isHidden = false
            loadMoreButton.title = "显示更多（剩 \(remaining)）"
        } else if displayedLimit < stickers.count {
            let remaining = stickers.count - displayedLimit
            loadMoreButton.isHidden = false
            loadMoreButton.title = "加载更早（剩 \(remaining)）"
        } else {
            loadMoreButton.isHidden = true
            loadMoreButton.title = ""
        }
    }

    private func infoText(for sticker: Sticker) -> String {
        let date = Self.footerDateFormatter.string(from: sticker.modifiedAt)
        if let rendered = renderedByID[sticker.id] {
            var parts = [date, rendered.isAnimated ? "\(rendered.finalFormat.displayName) 动图" : rendered.finalFormat.displayName]
            if rendered.pixelWidth > 0 && rendered.pixelHeight > 0 {
                parts.append("\(rendered.pixelWidth)×\(rendered.pixelHeight)")
            }
            return parts.joined(separator: " · ")
        }
        if errorsByID[sticker.id] != nil {
            return "\(date) · 加载失败，点击重试"
        }
        return "\(date) · 加载中…"
    }

    // MARK: - Tiles & rendering

    private func makeTile(at index: Int) -> StickerTileView? {
        guard index >= 0, index < stickers.count else { return nil }
        let sticker = stickers[index]
        let tile = StickerTileView(sticker: sticker)
        tile.index = index
        tile.delegate = self
        tile.setState(stateFor(stickerID: sticker.id))
        return tile
    }

    private func stateFor(stickerID: String) -> StickerTileView.State {
        if let rendered = renderedByID[stickerID] {
            return .ready(rendered)
        }
        if let error = errorsByID[stickerID] {
            return .failed(error)
        }
        return .loading
    }

    private func refreshTile(stickerID: String) {
        guard let index = stickersByID[stickerID], index < displayedLimit,
              let tile = gridView.tile(at: index), tile.sticker.id == stickerID else { return }
        tile.setState(stateFor(stickerID: stickerID))
    }

    private func requestRenders(in range: ClosedRange<Int>) {
        guard let renderer = currentRenderer else { return }
        let limit = min(displayedLimit, stickers.count)
        for index in range where index >= 0 && index < limit {
            let sticker = stickers[index]
            if renderedByID[sticker.id] != nil { continue }
            if errorsByID[sticker.id] != nil { continue }
            if requestedIDs.contains(sticker.id) { continue }
            requestedIDs.insert(sticker.id)
            renderer.render(sticker: sticker) { [weak self] result in
                self?.handleRenderResult(stickerID: sticker.id, result: result)
            }
        }
    }

    private func ensureVisibleRenders() {
        guard currentRenderer != nil, !stickers.isEmpty, !scrollView.isHidden else { return }
        let visible = gridView.visibleRect
        if let range = gridView.indices(intersecting: visible) {
            requestRenders(in: range)
        } else {
            let upper = min(stickers.count - 1, displayedLimit - 1)
            if upper >= 0 {
                requestRenders(in: 0...min(upper, 7))
            }
        }
    }

    private func handleRenderResult(stickerID: String, result: Result<RenderedSticker, Error>) {
        requestedIDs.remove(stickerID)
        // The merged (recent) list is the canonical superset of both tabs; it
        // contains the same Sticker values as the favorites list for shared IDs.
        guard let index = recentState.stickersByID[stickerID], index < recentState.stickers.count else {
            return // sticker was removed while rendering
        }
        let currentSticker = recentState.stickers[index]
        switch result {
        case .success(let rendered):
            if rendered.sticker != currentSticker {
                // A newer variant of this ID replaced the source while the old
                // render was in flight; request the current one instead.
                renderedByID.removeValue(forKey: stickerID)
                ensureVisibleRenders()
                refreshTile(stickerID: stickerID)
                return
            }
            renderedByID[stickerID] = rendered
            errorsByID[stickerID] = nil
        case .failure(let error):
            if case StickerRenderError.cancelled = error {
                return
            }
            errorsByID[stickerID] = error.localizedDescription
        }
        refreshTile(stickerID: stickerID)
        if hoveredStickerID == stickerID {
            updateFooterText()
        }
    }

    private func retrySticker(at index: Int) {
        guard index >= 0, index < stickers.count else { return }
        let sticker = stickers[index]
        errorsByID[sticker.id] = nil
        requestedIDs.remove(sticker.id)
        if let tile = gridView.tile(at: index), tile.sticker.id == sticker.id {
            tile.setState(.loading)
        }
        requestRenders(in: index...index)
    }

    @objc private func clipViewBoundsDidChange(_ notification: Notification) {
        updateDocumentSizeIfNeeded()
        // Stop hover animation if the hovered tile scrolled out of view.
        if let id = hoveredStickerID, let index = stickersByID[id], index < displayedLimit {
            let visible = gridView.visibleRect
            let frame = gridView.frameForItem(at: index)
            if !frame.intersects(visible), let tile = gridView.tile(at: index), tile.sticker.id == id {
                tile.resetHover()
                hoveredStickerID = nil
                updateFooterText()
            }
        }
        ensureVisibleRenders()
    }

    // MARK: - Diagnostics (UI snapshot / smoke tests)

    struct SnapshotStats {
        let contentVisible: Bool
        let loadingTiles: Int
        let readyTiles: Int
        let failedTiles: Int
        let totalStickers: Int
        let recentCount: Int
        let displayedLimit: Int
        let olderUnlocked: Bool
        let isRecentEmptyOverlay: Bool
        let statusTitle: String
        let statusDetail: String
        let subtitle: String
        let isFavoritesTab: Bool
        let favoritesCount: Int
    }

    func debugSnapshotStats() -> SnapshotStats {
        let visible = gridView.visibleRect
        let range = gridView.indices(intersecting: visible) ?? (0...max(0, min(displayedLimit, stickers.count) - 1))
        var loading = 0
        var ready = 0
        var failed = 0
        let limit = min(displayedLimit, stickers.count)
        for index in range where index < limit {
            guard let tile = gridView.tile(at: index) else { continue }
            switch tile.state {
            case .loading: loading += 1
            case .ready: ready += 1
            case .failed: failed += 1
            }
        }
        return SnapshotStats(
            contentVisible: statusContainer.isHidden && !scrollView.isHidden,
            loadingTiles: loading,
            readyTiles: ready,
            failedTiles: failed,
            totalStickers: stickers.count,
            recentCount: recentCount,
            displayedLimit: displayedLimit,
            olderUnlocked: olderUnlocked,
            isRecentEmptyOverlay: isShowingRecentEmptyOverlay,
            statusTitle: statusTitle.stringValue,
            statusDetail: statusDetail.stringValue,
            subtitle: subtitleLabel.stringValue,
            isFavoritesTab: currentTab == .favorites,
            favoritesCount: favoritesState.stickers.count
        )
    }

    // MARK: - Additional diagnostics for UI self-test

    func debugLoadMore() {
        loadMoreClicked()
    }

    func debugScrollToItem(_ index: Int) {
        guard index >= 0, index < gridView.tiles.count else { return }
        view.layoutSubtreeIfNeeded()
        let itemFrame = gridView.frameForItem(at: index)
        let clipView = scrollView.contentView
        let maxY = max(0, gridView.frame.height - clipView.bounds.height)
        let targetY = min(maxY, max(0, itemFrame.minY - 12))
        clipView.scroll(to: NSPoint(x: 0, y: targetY))
        scrollView.reflectScrolledClipView(clipView)
        ensureVisibleRenders()
    }

    func debugSimulateHover(_ index: Int, hovered: Bool) {
        guard let tile = gridView.tile(at: index) else { return }
        self.tile(tile, didHover: hovered)
    }

    var debugTileCount: Int { gridView.tiles.count }
    var debugRenderedCount: Int { renderedByID.count }
    var debugFooterText: String { hoverLabel.stringValue }
    var debugLoadMoreTitle: String { loadMoreButton.title }
    var debugLoadMoreHidden: Bool { loadMoreButton.isHidden }
    var debugTabLabels: [String] {
        (0..<tabControl.segmentCount).map { tabControl.label(forSegment: $0) ?? "" }
    }
    var debugTabIndex: Int { currentTab.rawValue }

    func debugSelectTab(favorites: Bool) {
        selectTab(favorites ? .favorites : .recent)
    }

    /// Simulates a real click on the header segmented control (sets the
    /// selected segment and fires its target/action).
    func debugClickTabSegment(_ segment: Int) {
        guard segment >= 0, segment < tabControl.segmentCount else { return }
        tabControl.selectedSegment = segment
        tabControl.sendAction(tabControl.action, to: tabControl.target)
    }

    func debugMakeSettingsMenu() -> NSMenu {
        makeSettingsMenu()
    }

    func debugTriggerStatusPrimary() {
        statusPrimaryClicked()
    }


    func debugTileState(at index: Int) -> String {
        guard let tile = gridView.tile(at: index) else { return "none" }
        switch tile.state {
        case .loading: return "loading"
        case .ready: return "ready"
        case .failed: return "failed"
        }
    }

    func debugDragInfoForFirstReadyTile() -> (rendered: RenderedSticker, sticker: Sticker, dragURL: URL)? {
        guard let tile = gridView.tile(at: 0), case .ready(let rendered) = tile.state else { return nil }
        let dragURL = currentRenderer?.dragFileURL(for: rendered, sticker: tile.sticker) ?? rendered.fileURL
        return (rendered, tile.sticker, dragURL)
    }

    // MARK: - StickerTileViewDelegate

    func tile(_ tile: StickerTileView, didHover hovering: Bool) {
        if hovering {
            hoveredStickerID = tile.sticker.id
        } else if hoveredStickerID == tile.sticker.id {
            hoveredStickerID = nil
        }
        updateFooterText()
    }

    func tile(_ tile: StickerTileView, dragURLFor rendered: RenderedSticker) -> URL? {
        if let renderer = currentRenderer {
            let url = renderer.dragFileURL(for: rendered, sticker: tile.sticker)
            if url != rendered.fileURL { return url }
        }
        return rendered.fileURL
    }

    func tile(_ tile: StickerTileView, didRequestReveal rendered: RenderedSticker) {
        let url: URL
        if let renderer = currentRenderer {
            url = renderer.dragFileURL(for: rendered, sticker: tile.sticker)
        } else {
            url = rendered.fileURL
        }
        onRequestClose?()
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func tile(_ tile: StickerTileView, didRequestRetryAt index: Int) {
        retrySticker(at: index)
    }
}
