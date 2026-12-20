//
//  InspectorHostViewController.swift
//  MyWallpaperX
//

import AppKit

final class InspectorHostViewController: NSViewController, TrailingPanelHeaderProviding {
    static let cardVerticalInset: CGFloat = 36
    private let store: InspectorHostStore
    private let cardView = InspectorHostCardView()
    let header = TrailingPanelHeaderView()
    var panelHeaderView: NSView? { header }
    /// The main window docks this host to the trailing edge. Standalone hosts
    /// (property windows and native fixtures) keep the original floating card.
    var presentsAsDockedPanel = false {
        didSet {
            guard oldValue != presentsAsDockedPanel, isViewLoaded else { return }
            applyPanelMode()
            applyStoreState()
        }
    }
    private var dockedConstraints: [NSLayoutConstraint] = []
    private var floatingConstraints: [NSLayoutConstraint] = []
    private var cardWidthConstraint: NSLayoutConstraint?

    init(store: InspectorHostStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
        store.onChange = { [weak self] in
            self?.applyStoreState()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        cardView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(cardView)
        header.configure(title: String(localized: "Details"),
                         closeHelp: String(localized: "Close Details"))
        header.onClose = { [weak self] in
            guard let self, let request = store.currentRequest else { return }
            InspectorHostActions.postClose(module: request.token.module, cardID: request.token.cardID)
        }

        let safeArea = view.safeAreaLayoutGuide
        let width = cardView.widthAnchor.constraint(equalToConstant: InspectorHostRequest.defaultPreferredWidth)
        // Content must wrap inside the floating card; it must not resize the
        // panel and invalidate preview targets on metadata updates.
        width.priority = NSLayoutConstraint.Priority(999)
        cardWidthConstraint = width
        let height = cardView.heightAnchor.constraint(equalTo: safeArea.heightAnchor, constant: -Self.cardVerticalInset)
        height.priority = .defaultHigh
        let centerY = cardView.centerYAnchor.constraint(equalTo: safeArea.centerYAnchor)
        centerY.priority = .defaultHigh
        floatingConstraints = [
            width,
            height,
            centerY,
            cardView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            cardView.topAnchor.constraint(greaterThanOrEqualTo: safeArea.topAnchor),
            cardView.bottomAnchor.constraint(lessThanOrEqualTo: safeArea.bottomAnchor, constant: -18)
        ]
        dockedConstraints = [
            cardView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            cardView.topAnchor.constraint(equalTo: view.topAnchor),
            cardView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ]
        applyPanelMode()
        applyStoreState()
    }

    private func applyPanelMode() {
        NSLayoutConstraint.deactivate(presentsAsDockedPanel ? floatingConstraints : dockedConstraints)
        NSLayoutConstraint.activate(presentsAsDockedPanel ? dockedConstraints : floatingConstraints)
        cardView.dockedPanel = presentsAsDockedPanel
    }

    private func applyStoreState() {
        guard isViewLoaded else { return }
        guard let request = store.currentRequest else {
            cardView.isHidden = true
            cardView.configure(request: nil, hostedContentView: nil)
            return
        }

        cardView.isHidden = false
        cardWidthConstraint?.constant = request.preferredWidth
        let infoPanel = request.chromeStyle == .infoPanel
        header.configure(title: infoPanel ? String(localized: "Details") : request.title,
                         closeHelp: String(localized: "Close Details"))
        cardView.configure(request: request, hostedContentView: store.hostedContentView)
    }
}

final class InspectorHostCardView: NSView {
    var stretchesHostedContent = false {
        didSet { stackView.distribution = stretchesHostedContent ? .fill : .gravityAreas }
    }
    var onClose: (() -> Void)?
    var headerTitleOverride: String?
    /// Standalone windows use AppKit's shadow; embedded cards draw their own.
    var drawsShadow = true
    /// The main window docks this card to the right edge as a parallel panel.
    /// That mode drops the floating-card chrome and lets the titlebar carry
    /// the header.
    var dockedPanel = false {
        didSet { applyDockedChrome() }
    }
    var panelCornerRadius: CGFloat = 22 {
        didSet { applyPanelCornerRadius() }
    }
    private let clippedContent = WallpaperPanelSurface(cornerRadius: 22)
    private let edge = NSBox()
    var compactHeader = false
    private var centeredHeaderConstraint: NSLayoutConstraint?
    private var iconWidthConstraint: NSLayoutConstraint?
    private let headerSpacer = NSView()
    private let stackView = NSStackView()
    private let headerRow = NSStackView()
    private let titleContainer = NSStackView()
    private let iconView = NSImageView()
    private let infoTitleLabel = NSTextField(labelWithString: String(localized: "Details"))
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let closeButton = WallpaperPanelCloseButton()
    private let contentContainer = InspectorHostedContentContainerView()
    private let progressIndicator = NSProgressIndicator()
    private var contentWidthConstraint: NSLayoutConstraint?
    private var request: InspectorHostRequest?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func configure(request: InspectorHostRequest?, hostedContentView: NSView?) {
        self.request = request
        guard let request else {
            contentContainer.hostedContentView = nil
            progressIndicator.stopAnimation(nil)
            return
        }

        let isInfoPanel = request.chromeStyle == .infoPanel
        stackView.spacing = dockedPanel ? 0 : (compactHeader ? 8 : 14)
        infoTitleLabel.stringValue = headerTitleOverride ?? String(localized: "Details")
        centeredHeaderConstraint?.isActive = headerTitleOverride != nil
        iconWidthConstraint?.constant = headerTitleOverride == nil ? 18 : 32
        headerSpacer.isHidden = headerTitleOverride != nil
        infoTitleLabel.alignment = headerTitleOverride == nil ? .left : .center
        titleLabel.stringValue = request.title
        subtitleLabel.stringValue = request.subtitle ?? ""
        subtitleLabel.isHidden = subtitleLabel.stringValue.isEmpty
        iconView.isHidden = !isInfoPanel
        infoTitleLabel.isHidden = !isInfoPanel
        titleContainer.isHidden = isInfoPanel

        let closeSymbolName = isInfoPanel ? "xmark" : "xmark.circle.fill"
        closeButton.image = NSImage(systemSymbolName: closeSymbolName, accessibilityDescription: String(localized: "Close Details"))
        closeButton.toolTip = String(localized: "Close Details")

        contentContainer.hostedContentView = hostedContentView
        progressIndicator.isHidden = hostedContentView != nil
        hostedContentView == nil ? progressIndicator.startAnimation(nil) : progressIndicator.stopAnimation(nil)
        refreshAppearance()
        // New source children enter the already visible card at its actual
        // width, rather than painting once with their zero-size initial frame.
        superview?.layoutSubtreeIfNeeded()
        layoutSubtreeIfNeeded()
    }

    func refreshAppearance() {
        guard isViewLoadedInWindow || window != nil || superview != nil else { return }
        layer?.shadowColor = NSColor.black.cgColor
        // Embedded inspectors cannot receive a WindowServer shadow. Approximate
        // its neutral, compact falloff without changing density between themes.
        layer?.shadowOpacity = dockedPanel ? 0 : (drawsShadow ? 0.24 : 0)
        layer?.shadowRadius = 18
        layer?.shadowOffset = CGSize(width: 0, height: -9)

        infoTitleLabel.textColor = .labelColor
        titleLabel.textColor = .labelColor
        subtitleLabel.textColor = .secondaryLabelColor
        iconView.contentTintColor = .labelColor

        let infoPanel = request?.chromeStyle == .infoPanel
        closeButton.showsBackground = infoPanel
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    private var isViewLoadedInWindow: Bool {
        window != nil
    }

    private func setup() {
        wantsLayer = true
        // The outer layer casts the shadow; only the glass/background layers clip.
        clipsToBounds = false
        layer?.cornerRadius = panelCornerRadius
        layer?.masksToBounds = false

        clippedContent.translatesAutoresizingMaskIntoConstraints = false
        addSubview(clippedContent)
        edge.boxType = .separator
        edge.setAccessibilityElement(false)
        edge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(edge)
        NSLayoutConstraint.activate([
            clippedContent.leadingAnchor.constraint(equalTo: leadingAnchor),
            clippedContent.trailingAnchor.constraint(equalTo: trailingAnchor),
            clippedContent.topAnchor.constraint(equalTo: topAnchor),
            clippedContent.bottomAnchor.constraint(equalTo: bottomAnchor),
            edge.leadingAnchor.constraint(equalTo: leadingAnchor),
            edge.topAnchor.constraint(equalTo: topAnchor),
            edge.bottomAnchor.constraint(equalTo: bottomAnchor),
            edge.widthAnchor.constraint(equalToConstant: 1)
        ])

        setupHeader()
        setupContent()
        applyDockedChrome()
        refreshAppearance()
    }

    override func layout() {
        super.layout()
        let radius: CGFloat = dockedPanel ? 0 : panelCornerRadius
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private func applyDockedChrome() {
        clippedContent.cornerRadius = dockedPanel ? 0 : panelCornerRadius
        edge.isHidden = !dockedPanel
        let inset: CGFloat = dockedPanel ? 16 : 18
        stackView.detachesHiddenViews = dockedPanel
        headerRow.isHidden = dockedPanel
        stackView.spacing = dockedPanel ? 0 : (compactHeader ? 8 : 14)
        stackView.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        contentWidthConstraint?.constant = -2 * inset
        layer?.cornerRadius = dockedPanel ? 0 : panelCornerRadius
        layer?.shadowOpacity = dockedPanel ? 0 : (drawsShadow ? 0.24 : 0)
    }

    private func applyPanelCornerRadius() {
        clippedContent.cornerRadius = dockedPanel ? 0 : panelCornerRadius
        layer?.cornerRadius = dockedPanel ? 0 : panelCornerRadius
        needsLayout = true
    }

    private func setupHeader() {
        stackView.orientation = .vertical
        stackView.alignment = .leading
        stackView.spacing = 14
        stackView.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        stackView.translatesAutoresizingMaskIntoConstraints = false

        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 12
        headerRow.detachesHiddenViews = true
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        // Keep the header compact so the body receives spare height. Packing
        // remains optional so mixed-height controls and text stay centered.
        let headerHugging = NSLayoutConstraint.Priority(
            rawValue: NSLayoutConstraint.Priority.defaultLow.rawValue + 1
        )
        headerRow.setHuggingPriority(headerHugging, for: .vertical)

        iconView.image = NSImage(systemSymbolName: "info.circle.fill", accessibilityDescription: String(localized: "Details"))
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconWidthConstraint = iconView.widthAnchor.constraint(equalToConstant: 18)
        NSLayoutConstraint.activate([
            iconWidthConstraint!,
            iconView.heightAnchor.constraint(equalToConstant: 18)
        ])

        infoTitleLabel.font = .systemFont(ofSize: 18, weight: .semibold)
        infoTitleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.font = .systemFont(ofSize: 18, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.lineBreakMode = .byTruncatingTail

        titleContainer.orientation = .vertical
        titleContainer.alignment = .leading
        titleContainer.spacing = 4
        titleContainer.detachesHiddenViews = true
        titleContainer.addArrangedSubview(titleLabel)
        titleContainer.addArrangedSubview(subtitleLabel)

        closeButton.target = self
        closeButton.action = #selector(closeInspector)

        let spacer = headerSpacer
        spacer.translatesAutoresizingMaskIntoConstraints = false

        headerRow.addArrangedSubview(iconView)
        headerRow.addArrangedSubview(infoTitleLabel)
        headerRow.addArrangedSubview(titleContainer)
        headerRow.addArrangedSubview(spacer)
        headerRow.addArrangedSubview(closeButton)
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let centered = infoTitleLabel.centerXAnchor.constraint(equalTo: headerRow.centerXAnchor)
        centered.priority = .defaultHigh
        centeredHeaderConstraint = centered

        stackView.addArrangedSubview(headerRow)
        clippedContent.bodyView.addSubview(stackView)

        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor),
            stackView.topAnchor.constraint(equalTo: topAnchor),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor),
            headerRow.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -36)
        ])
    }

    private func setupContent() {
        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        progressIndicator.translatesAutoresizingMaskIntoConstraints = false

        let contentHost = NSView()
        contentHost.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(contentContainer)
        contentHost.addSubview(progressIndicator)
        stackView.addArrangedSubview(contentHost)

        let contentWidth = contentHost.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -36)
        contentWidthConstraint = contentWidth
        NSLayoutConstraint.activate([
            contentWidth,
            contentContainer.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            contentContainer.topAnchor.constraint(equalTo: contentHost.topAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
            progressIndicator.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            progressIndicator.topAnchor.constraint(equalTo: contentHost.topAnchor, constant: 4),
            contentHost.heightAnchor.constraint(greaterThanOrEqualToConstant: 24)
        ])
    }

    @objc private func closeInspector() {
        if let onClose { onClose(); return }
        guard let request else { return }
        InspectorHostActions.postClose(module: request.token.module, cardID: request.token.cardID)
    }

    override func mouseDown(with event: NSEvent) {
        // Blank panel areas should not bubble to the transparent overlay and dismiss the inspector.
    }
}

private final class InspectorHostedContentContainerView: NSView {
    var hostedContentView: NSView? {
        didSet {
            guard hostedContentView !== oldValue else { return }
            oldValue?.removeFromSuperview()
            guard let hostedContentView else { return }
            hostedContentView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(hostedContentView)
            NSLayoutConstraint.activate([
                hostedContentView.leadingAnchor.constraint(equalTo: leadingAnchor),
                hostedContentView.trailingAnchor.constraint(equalTo: trailingAnchor),
                hostedContentView.topAnchor.constraint(equalTo: topAnchor),
                hostedContentView.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }
    }
}
