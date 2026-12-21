import SwiftUI
import AppKit
import Observation

@Observable
final class TranscriptScrollState {
    var atBottom = true
    var revealed = false
    var jumpToBottomTick = 0
}

struct TranscriptView: View {
    @Bindable var session: LiveSession
    @State private var scrollState = TranscriptScrollState()

    var body: some View {
        let fontSize = ThemeSettings.shared.baseSize
        let appearance = ThemeSettings.shared.appearance
        ZStack(alignment: .top) {
            TranscriptTableView(
                session: session,
                items: session.items,
                isRunning: session.isRunning,
                pendingPermission: session.pendingPermission,
                loadingHistory: session.loadingHistory,
                fontSize: fontSize,
                appearance: appearance,
                scrollState: scrollState
            )
            if session.items.isEmpty && !session.isRunning && session.pendingPermission == nil {
                EmptyState(cwd: session.cwd)
                    .padding(.top, 98)
                    .padding(.horizontal, 28)
                    .frame(maxWidth: 920)
                    .frame(maxWidth: .infinity)
                    .allowsHitTesting(false)
            }
        }
        .opacity(scrollState.revealed ? 1 : 0)
        .overlay(alignment: .bottomTrailing) {
            ScrollToBottomButton(state: scrollState)
        }
    }
}

private struct ScrollToBottomButton: View {
    let state: TranscriptScrollState

    var body: some View {
        Group {
            if !state.atBottom {
                Button { state.jumpToBottomTick += 1 } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Theme.surface2))
                        .overlay(Circle().stroke(Theme.border))
                }
                .buttonStyle(.plain)
                .padding(18)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: state.atBottom)
    }
}

// MARK: - Virtualized AppKit Transcript

private enum TranscriptRowKind {
    case item(ChatItem)
    case live
    case permission(PermissionRequest)

    var rowID: String {
        switch self {
        case .item(let it): return "item:\(it.id)"
        case .live: return "live"
        case .permission(let p): return "perm:\(p.id)"
        }
    }

    var cellIdentifier: NSUserInterfaceItemIdentifier {
        switch self {
        case .item(let it):
            switch it.kind {
            case .tool: return NSUserInterfaceItemIdentifier("tool")
            case .text: return NSUserInterfaceItemIdentifier("text")
            case .thinking: return NSUserInterfaceItemIdentifier("thinking")
            case .user: return NSUserInterfaceItemIdentifier("user")
            case .notice: return NSUserInterfaceItemIdentifier("notice")
            }
        case .live: return NSUserInterfaceItemIdentifier("live")
        case .permission: return NSUserInterfaceItemIdentifier("permission")
        }
    }
}

private struct TranscriptCellWrapper<Content: View>: View {
    let indented: Bool
    let content: Content
    var trackHeightChanges: Bool = false
    var onHeightChanged: ((CGFloat) -> Void)? = nil

    var body: some View {
        let base = content
            .padding(.leading, indented ? 28 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 28)
            .frame(maxWidth: 920)
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
        // Pin content to the top of the cell: while a growing row and its hosting view briefly disagree
        // on height, SwiftUI would otherwise center the overflow and the text would bob up and down.
        if trackHeightChanges {
            base.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { oldH, newH in
                if oldH > 0, abs(oldH - newH) > 0.5 {
                    onHeightChanged?(newH)
                }
            }
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        } else {
            base.frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        }
    }
}

private final class MeasuringHostingView<Content: View>: NSHostingView<Content> {
    var onSizeMaybeChanged: (() -> Void)?

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onSizeMaybeChanged?()
    }

    override func layout() {
        super.layout()
        onSizeMaybeChanged?()
    }
}

private final class HostingTableCell<Content: View>: NSTableCellView {
    let hostingView: MeasuringHostingView<Content>
    var isConfiguring = false
    var rowID: String = ""

    // Top-origin coordinates: if the row grows before the hosting view re-lays out, the content
    // stays anchored to the top instead of sliding down for a frame.
    override var isFlipped: Bool { true }

    init(identifier: NSUserInterfaceItemIdentifier, rootView: Content) {
        self.hostingView = MeasuringHostingView(rootView: rootView)
        super.init(frame: .zero)
        self.identifier = identifier
        hostingView.sizingOptions = [.intrinsicContentSize]
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hostingView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hostingView.setContentCompressionResistancePriority(.required, for: .vertical)
        hostingView.setContentHuggingPriority(.required, for: .vertical)
        addSubview(hostingView)
        let bottom = hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            bottom,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(rowID: String, rootView: Content, onSizeMaybeChanged: @escaping () -> Void) {
        isConfiguring = true
        self.rowID = rowID
        hostingView.onSizeMaybeChanged = onSizeMaybeChanged
        hostingView.rootView = rootView
        isConfiguring = false
    }

    var knownSwiftUIHeight: CGFloat = 0

    func measuredHeight() -> CGFloat {
        if knownSwiftUIHeight > 0 { return ceil(knownSwiftUIHeight) }
        let ih = hostingView.intrinsicContentSize.height
        if ih > 0 && ih.isFinite { return ceil(ih) }
        return ceil(hostingView.fittingSize.height)
    }
}

// MARK: - Lightweight AppKit Cells for Tool Cards & Thinking

private final class ClickableHeaderView: NSView {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) { onClick?() }
    }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

@MainActor
private final class ToolCardCellView: NSTableCellView {
    private let columnBox = NSView()
    private let cardView = NSView()
    private let headerView = ClickableHeaderView()
    private let circleView = NSView()
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let diffStatLabel = NSTextField(labelWithString: "")
    private let chevronView = NSImageView()

    private var indentConstraint: NSLayoutConstraint!
    private var headerBottomConstraint: NSLayoutConstraint!
    private var summaryToSpinnerConstraint: NSLayoutConstraint!
    private var summaryToDiffConstraint: NSLayoutConstraint!
    private var summaryToChevronConstraint: NSLayoutConstraint!
    private var detailHost: MeasuringHostingView<ToolCardDetailView>?
    private var detailConstraints: [NSLayoutConstraint] = []

    var rowID: String = ""
    private var boundTool: ToolCall?
    private var bindGeneration: Int = 0
    private var isOpen = false
    private var showAllResult = false
    private var showAllDiff = false
    private var lastFontSize: CGFloat = 0
    private var onToggleOpen: (() -> Void)?
    private var onShowAllResult: (() -> Void)?
    private var onShowAllDiff: (() -> Void)?
    private var onDetailHeightInvalidated: (() -> Void)?

    private static var titleColor: NSColor { Theme.nsTextStrong.withAlphaComponent(0.9) }
    private static var iconCache: [String: NSImage] = [:]
    private static let chevronRightImage = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
    private static let chevronDownImage = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))

    private static func cachedIcon(_ name: String) -> NSImage? {
        if let img = iconCache[name] { return img }
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        if let img { iconCache[name] = img }
        return img
    }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setupViews() {
        columnBox.translatesAutoresizingMaskIntoConstraints = false
        addSubview(columnBox)

        let prefWidth = columnBox.widthAnchor.constraint(equalToConstant: 920)
        prefWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            columnBox.centerXAnchor.constraint(equalTo: centerXAnchor),
            columnBox.widthAnchor.constraint(lessThanOrEqualToConstant: 920),
            columnBox.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            columnBox.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            prefWidth,
            columnBox.topAnchor.constraint(equalTo: topAnchor),
            columnBox.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.wantsLayer = true
        cardView.layer?.cornerRadius = 10
        cardView.layer?.borderWidth = 1
        columnBox.addSubview(cardView)

        indentConstraint = cardView.leadingAnchor.constraint(equalTo: columnBox.leadingAnchor, constant: 28)
        NSLayoutConstraint.activate([
            indentConstraint,
            cardView.trailingAnchor.constraint(equalTo: columnBox.trailingAnchor, constant: -28),
            cardView.topAnchor.constraint(equalTo: columnBox.topAnchor),
            cardView.bottomAnchor.constraint(equalTo: columnBox.bottomAnchor),
        ])

        headerView.translatesAutoresizingMaskIntoConstraints = false
        headerView.onClick = { [weak self] in self?.onToggleOpen?() }
        cardView.addSubview(headerView)

        headerBottomConstraint = headerView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor)
        headerBottomConstraint.priority = .init(999)
        NSLayoutConstraint.activate([
            headerView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            headerView.topAnchor.constraint(equalTo: cardView.topAnchor),
            headerBottomConstraint,
        ])

        circleView.translatesAutoresizingMaskIntoConstraints = false
        circleView.wantsLayer = true
        circleView.layer?.cornerRadius = 12
        headerView.addSubview(circleView)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        circleView.addSubview(iconView)

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.textColor = Self.titleColor
        nameLabel.maximumNumberOfLines = 1
        nameLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        nameLabel.setContentHuggingPriority(.required, for: .horizontal)
        headerView.addSubview(nameLabel)

        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.textColor = Theme.nsDim
        summaryLabel.lineBreakMode = .byTruncatingMiddle
        summaryLabel.maximumNumberOfLines = 1
        summaryLabel.cell?.usesSingleLineMode = true
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summaryLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        headerView.addSubview(summaryLabel)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.style = .spinning
        spinner.controlSize = .mini
        spinner.isDisplayedWhenStopped = false
        headerView.addSubview(spinner)

        diffStatLabel.translatesAutoresizingMaskIntoConstraints = false
        diffStatLabel.textColor = Theme.nsDim
        diffStatLabel.maximumNumberOfLines = 1
        diffStatLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        diffStatLabel.setContentHuggingPriority(.required, for: .horizontal)
        headerView.addSubview(diffStatLabel)

        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.image = Self.chevronRightImage
        chevronView.contentTintColor = Theme.nsFaint
        chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)
        headerView.addSubview(chevronView)
        applyLayerColors()

        summaryToSpinnerConstraint = summaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: spinner.leadingAnchor, constant: -8)
        summaryToDiffConstraint = summaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: diffStatLabel.leadingAnchor, constant: -8)
        summaryToChevronConstraint = summaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: chevronView.leadingAnchor, constant: -8)

        NSLayoutConstraint.activate([
            circleView.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 10),
            circleView.topAnchor.constraint(equalTo: headerView.topAnchor, constant: 7),
            circleView.bottomAnchor.constraint(equalTo: headerView.bottomAnchor, constant: -7),
            circleView.widthAnchor.constraint(equalToConstant: 24),
            circleView.heightAnchor.constraint(equalToConstant: 24),

            iconView.centerXAnchor.constraint(equalTo: circleView.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: circleView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),

            nameLabel.leadingAnchor.constraint(equalTo: circleView.trailingAnchor, constant: 10),
            nameLabel.centerYAnchor.constraint(equalTo: circleView.centerYAnchor),

            summaryLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 10),
            summaryLabel.centerYAnchor.constraint(equalTo: circleView.centerYAnchor),
            summaryToChevronConstraint,

            chevronView.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -10),
            chevronView.centerYAnchor.constraint(equalTo: circleView.centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 10),
            chevronView.heightAnchor.constraint(equalToConstant: 10),

            spinner.trailingAnchor.constraint(equalTo: chevronView.leadingAnchor, constant: -10),
            spinner.centerYAnchor.constraint(equalTo: circleView.centerYAnchor),

            diffStatLabel.trailingAnchor.constraint(equalTo: chevronView.leadingAnchor, constant: -10),
            diffStatLabel.centerYAnchor.constraint(equalTo: circleView.centerYAnchor),
        ])
    }

    func configure(
        rowID: String,
        tool: ToolCall,
        indented: Bool,
        isOpen: Bool,
        showAllResult: Bool,
        showAllDiff: Bool,
        fontSize: CGFloat,
        onToggleOpen: @escaping () -> Void,
        onShowAllResult: @escaping () -> Void,
        onShowAllDiff: @escaping () -> Void,
        onDetailHeightInvalidated: @escaping () -> Void
    ) {
        self.rowID = rowID
        self.boundTool = tool
        // Lets the demo autopilot find and click a specific tool card.
        if Demo.isActive { headerView.identifier = NSUserInterfaceItemIdentifier("tool-header:\(tool.name):\(tool.id)") }
        self.bindGeneration &+= 1
        self.isOpen = isOpen
        self.showAllResult = showAllResult
        self.showAllDiff = showAllDiff
        self.onToggleOpen = onToggleOpen
        self.onShowAllResult = onShowAllResult
        self.onShowAllDiff = onShowAllDiff
        self.onDetailHeightInvalidated = onDetailHeightInvalidated

        indentConstraint.constant = indented ? 56 : 28

        if abs(fontSize - lastFontSize) > 0.1 {
            lastFontSize = fontSize
            nameLabel.font = Theme.nsFont(fontSize - 2, weight: .semibold)
            summaryLabel.font = Theme.nsMono(fontSize - 2)
            diffStatLabel.font = Theme.nsMono(fontSize - 3)
        }

        nameLabel.stringValue = tool.displayName
        summaryLabel.stringValue = tool.summary
        updateStatus(tool)
        updateChevron()
        updateDetail(tool: tool)

        if tool.result == nil {
            observeToolCompletion(tool, generation: bindGeneration)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLayerColors()
    }

    private func applyLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cardView.layer?.backgroundColor = Theme.nsSurface.cgColor
            cardView.layer?.borderColor = Theme.nsBorder.cgColor
            if let tool = boundTool {
                let running = tool.result == nil
                let statusNSColor: NSColor = running ? Theme.nsAccent2 : (tool.isError ? Theme.nsRed : Theme.nsGreen)
                circleView.layer?.backgroundColor = statusNSColor.withAlphaComponent(0.15).cgColor
            }
        }
    }

    private func updateStatus(_ tool: ToolCall) {
        let running = tool.result == nil
        let statusNSColor: NSColor = running ? Theme.nsAccent2 : (tool.isError ? Theme.nsRed : Theme.nsGreen)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            circleView.layer?.backgroundColor = statusNSColor.withAlphaComponent(0.15).cgColor
        }
        iconView.image = Self.cachedIcon(tool.icon)
        iconView.contentTintColor = statusNSColor

        if running {
            spinner.isHidden = false
            spinner.startAnimation(nil)
            diffStatLabel.isHidden = true
            summaryToDiffConstraint.isActive = false
            summaryToChevronConstraint.isActive = false
            summaryToSpinnerConstraint.isActive = true
        } else {
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            summaryToSpinnerConstraint.isActive = false
            if let diff = tool.diffStat {
                diffStatLabel.stringValue = diff
                diffStatLabel.isHidden = false
                summaryToChevronConstraint.isActive = false
                summaryToDiffConstraint.isActive = true
            } else {
                diffStatLabel.isHidden = true
                summaryToDiffConstraint.isActive = false
                summaryToChevronConstraint.isActive = true
            }
        }
    }

    private func updateChevron() {
        chevronView.image = isOpen ? Self.chevronDownImage : Self.chevronRightImage
    }

    private func updateDetail(tool: ToolCall) {
        guard isOpen else {
            if let detailHost {
                NSLayoutConstraint.deactivate(detailConstraints)
                detailConstraints.removeAll()
                detailHost.removeFromSuperview()
                self.detailHost = nil
            }
            headerBottomConstraint.isActive = true
            return
        }

        headerBottomConstraint.isActive = false
        let detailView = ToolCardDetailView(
            tool: tool,
            externalShowAllResult: showAllResult,
            externalShowAllDiff: showAllDiff,
            onShowAllResult: onShowAllResult,
            onShowAllDiff: onShowAllDiff
        )
        let host: MeasuringHostingView<ToolCardDetailView>
        if let existing = detailHost {
            host = existing
            host.rootView = detailView
            host.layoutSubtreeIfNeeded()
        } else {
            host = MeasuringHostingView(rootView: detailView)
            host.sizingOptions = [.intrinsicContentSize]
            host.translatesAutoresizingMaskIntoConstraints = false
            host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            host.setContentHuggingPriority(.defaultLow, for: .horizontal)
            host.setContentCompressionResistancePriority(.required, for: .vertical)
            host.setContentHuggingPriority(.required, for: .vertical)
            cardView.addSubview(host)
            let bottom = host.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -12)
            bottom.priority = .init(999)
            detailConstraints = [
                host.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 12),
                host.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -12),
                host.topAnchor.constraint(equalTo: headerView.bottomAnchor),
                bottom,
            ]
            NSLayoutConstraint.activate(detailConstraints)
            self.detailHost = host
        }
        host.onSizeMaybeChanged = { [weak self] in
            self?.onDetailHeightInvalidated?()
        }
    }

    private func observeToolCompletion(_ tool: ToolCall, generation: Int) {
        withObservationTracking {
            _ = tool.result
            _ = tool.isError
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.bindGeneration == generation, self.boundTool === tool else { return }
                self.updateStatus(tool)
                if self.isOpen {
                    self.updateDetail(tool: tool)
                    self.onDetailHeightInvalidated?()
                }
                if tool.result == nil {
                    self.observeToolCompletion(tool, generation: generation)
                }
            }
        }
    }
}

@MainActor
private final class ThinkingCellView: NSTableCellView {
    private let columnBox = NSView()
    private let container = NSView()
    private let headerView = ClickableHeaderView()
    private let sparkleView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Thought")
    private let chevronView = NSImageView()

    private var indentConstraint: NSLayoutConstraint!
    private var headerBottomConstraint: NSLayoutConstraint!
    private var detailHost: NSHostingView<AnyView>?
    private var detailConstraints: [NSLayoutConstraint] = []

    var rowID: String = ""
    private var lastFontSize: CGFloat = 0
    private var onToggleOpen: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func setupViews() {
        columnBox.translatesAutoresizingMaskIntoConstraints = false
        addSubview(columnBox)

        let prefWidth = columnBox.widthAnchor.constraint(equalToConstant: 920)
        prefWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            columnBox.centerXAnchor.constraint(equalTo: centerXAnchor),
            columnBox.widthAnchor.constraint(lessThanOrEqualToConstant: 920),
            columnBox.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            columnBox.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            prefWidth,
            columnBox.topAnchor.constraint(equalTo: topAnchor),
            columnBox.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        container.translatesAutoresizingMaskIntoConstraints = false
        columnBox.addSubview(container)

        indentConstraint = container.leadingAnchor.constraint(equalTo: columnBox.leadingAnchor, constant: 28)
        NSLayoutConstraint.activate([
            indentConstraint,
            container.trailingAnchor.constraint(equalTo: columnBox.trailingAnchor, constant: -28),
            container.topAnchor.constraint(equalTo: columnBox.topAnchor),
            container.bottomAnchor.constraint(equalTo: columnBox.bottomAnchor),
        ])

        headerView.translatesAutoresizingMaskIntoConstraints = false
        headerView.onClick = { [weak self] in self?.onToggleOpen?() }
        container.addSubview(headerView)

        headerBottomConstraint = headerView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        headerBottomConstraint.priority = .init(999)
        NSLayoutConstraint.activate([
            headerView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            headerView.topAnchor.constraint(equalTo: container.topAnchor),
            headerBottomConstraint,
        ])

        sparkleView.translatesAutoresizingMaskIntoConstraints = false
        sparkleView.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        sparkleView.contentTintColor = Theme.nsPurple
        headerView.addSubview(sparkleView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.textColor = Theme.nsDim
        headerView.addSubview(titleLabel)

        chevronView.translatesAutoresizingMaskIntoConstraints = false
        chevronView.contentTintColor = Theme.nsFaint
        headerView.addSubview(chevronView)

        NSLayoutConstraint.activate([
            sparkleView.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            sparkleView.topAnchor.constraint(equalTo: headerView.topAnchor, constant: 1),
            sparkleView.bottomAnchor.constraint(equalTo: headerView.bottomAnchor, constant: -1),
            sparkleView.widthAnchor.constraint(equalToConstant: 14),
            sparkleView.heightAnchor.constraint(equalToConstant: 16),

            titleLabel.leadingAnchor.constraint(equalTo: sparkleView.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: sparkleView.centerYAnchor),

            chevronView.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            chevronView.centerYAnchor.constraint(equalTo: sparkleView.centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 10),
            chevronView.heightAnchor.constraint(equalToConstant: 10),
        ])
    }

    func configure(
        rowID: String,
        text: String,
        indented: Bool,
        isOpen: Bool,
        fontSize: CGFloat,
        onToggleOpen: @escaping () -> Void
    ) {
        self.rowID = rowID
        self.onToggleOpen = onToggleOpen
        indentConstraint.constant = indented ? 56 : 28

        if abs(fontSize - lastFontSize) > 0.1 {
            lastFontSize = fontSize
            titleLabel.font = Theme.nsFont(fontSize - 2)
        }

        chevronView.image = NSImage(systemSymbolName: isOpen ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))

        guard isOpen else {
            if let detailHost {
                NSLayoutConstraint.deactivate(detailConstraints)
                detailConstraints.removeAll()
                detailHost.removeFromSuperview()
                self.detailHost = nil
            }
            headerBottomConstraint.isActive = true
            return
        }

        headerBottomConstraint.isActive = false
        let bodyView = AnyView(
            Text(text)
                .font(Theme.font(fontSize - 2))
                .italic()
                .foregroundStyle(Theme.dim)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(Theme.purple.opacity(0.4)).frame(width: 2) }
                .fixedSize(horizontal: false, vertical: true)
        )
        let host: NSHostingView<AnyView>
        if let existing = detailHost {
            host = existing
            host.rootView = bodyView
        } else {
            host = NSHostingView(rootView: bodyView)
            host.sizingOptions = [.intrinsicContentSize]
            host.translatesAutoresizingMaskIntoConstraints = false
            host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            host.setContentHuggingPriority(.defaultLow, for: .horizontal)
            host.setContentCompressionResistancePriority(.required, for: .vertical)
            host.setContentHuggingPriority(.required, for: .vertical)
            container.addSubview(host)
            let bottom = host.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            bottom.priority = .init(999)
            detailConstraints = [
                host.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                host.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 6),
                bottom,
            ]
            NSLayoutConstraint.activate(detailConstraints)
            self.detailHost = host
        }
    }
}

private final class TranscriptNSTableView: NSTableView {
    override var isOpaque: Bool { false }
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
    override func drawGrid(inClipRect clipRect: NSRect) {}
}

private struct TranscriptTableView: NSViewRepresentable {
    let session: LiveSession
    let items: [ChatItem]
    let isRunning: Bool
    let pendingPermission: PermissionRequest?
    let loadingHistory: Bool
    let fontSize: CGFloat
    let appearance: AppAppearance
    let scrollState: TranscriptScrollState

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session, scrollState: scrollState)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 11, left: 0, bottom: 1, right: 0)

        let tableView = TranscriptNSTableView()
        tableView.style = .plain
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.focusRingType = .none
        tableView.intercellSpacing = NSSize(width: 0, height: 14)
        tableView.rowHeight = 52
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)

        let coord = context.coordinator
        coord.scrollView = scrollView
        coord.tableView = tableView
        tableView.dataSource = coord
        tableView.delegate = coord

        scrollView.documentView = tableView
        scrollView.contentView.postsBoundsChangedNotifications = true
        tableView.postsFrameChangedNotifications = true
        coord.installObservers()

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coord = context.coordinator
        coord.sync(
            items: items,
            isRunning: isRunning,
            pendingPermission: pendingPermission,
            loadingHistory: loadingHistory,
            fontSize: fontSize,
            appearance: appearance,
            jumpToBottomTick: scrollState.jumpToBottomTick
        )
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let session: LiveSession
        let scrollState: TranscriptScrollState
        weak var scrollView: NSScrollView?
        weak var tableView: NSTableView?

        private var rows: [TranscriptRowKind] = []
        private var rowIDs: [String] = []
        private var lastFontSize: CGFloat = ThemeSettings.shared.baseSize
        private var lastAppearance: AppAppearance = ThemeSettings.shared.appearance
        private var lastJumpTick = 0
        private var lastPermissionID: String?
        private var lastTableWidth: CGFloat = 0
        private var lastTableHeight: CGFloat = 0
        private var lastOriginY: CGFloat = 0
        private var stickToBottom = true
        private var isProgrammaticScroll = false
        /// True while a trackpad/wheel gesture (including momentum and the rubber-band bounce) is in
        /// progress. Auto-pinning to the bottom then would fight the bounce and look like jitter.
        private var isUserScrolling = false
        private var pendingHeightRowIDs: Set<String> = []
        private var heightCheckScheduled = false
        private var observers: [NSObjectProtocol] = []
        private let sizer = NSHostingController(rootView: AnyView(EmptyView()))
        /// Lives on the session, so switching back to a session reuses its measured rows.
        private var heightCache: RowHeightCache { session.rowHeights }
        private let collapsedToolHeight: CGFloat = 38
        private var collapsedThinkingHeight: CGFloat = 18

        init(session: LiveSession, scrollState: TranscriptScrollState) {
            self.session = session
            self.scrollState = scrollState
            super.init()
            observeLiveBlock()
        }

        private func observeLiveBlock() {
            withObservationTracking {
                _ = session.liveText
                _ = session.liveThinking
                _ = session.liveToolName
                _ = session.outputTokensThisTurn
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.refreshLiveCellIfVisible()
                    self.observeLiveBlock()
                }
            }
        }

        private func refreshLiveCellIfVisible() {
            guard let tableView, let row = rowIDs.firstIndex(of: "live"),
                  let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? HostingTableCell<TranscriptCellWrapper<LiveBlock>> else { return }
            let view = TranscriptCellWrapper(indented: false, content: LiveBlock(session: session), trackHeightChanges: true) { [weak self] h in
                self?.reportSwiftUIHeight(h, forRowID: "live")
            }
            cell.configure(rowID: "live", rootView: view) { [weak self, weak cell] in
                guard let self, let cell, !cell.isConfiguring else { return }
                self.scheduleHeightCheck(forRowID: "live")
            }
            cell.hostingView.layoutSubtreeIfNeeded()
            scheduleHeightCheck(forRowID: "live")
        }

        deinit {
            for o in observers { NotificationCenter.default.removeObserver(o) }
            if let m = scrollMonitor { NSEvent.removeMonitor(m) }
        }

        private var scrollMonitor: Any?
        private var routeGestureToTranscript = false

        /// Nested horizontal scrollers (tables, code blocks, tool output) swallow vertical wheel events,
        /// so scrolling stalls whenever the cursor is over one. Route vertical-dominant gestures that land
        /// on a view that can't scroll vertically itself straight to the transcript scroll view.
        private func installScrollRouting() {
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.routeScroll(event) ?? event
            }
        }

        private func routeScroll(_ event: NSEvent) -> NSEvent? {
            guard let sv = scrollView, let window = sv.window, event.window === window else { return event }
            let continuing = !event.momentumPhase.isEmpty
                || event.phase.contains(.changed) || event.phase.contains(.ended) || event.phase.contains(.cancelled)
            if continuing {
                guard routeGestureToTranscript else { return event }
                sv.scrollWheel(with: event)
                return nil
            }
            routeGestureToTranscript = false
            guard let cv = window.contentView else { return event }
            let pt = cv.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
            guard let hit = cv.hitTest(pt), hit.isDescendant(of: sv) else { return event }
            // Fingers down without motion yet: let the transcript stop any momentum.
            if event.phase.contains(.mayBegin) { return event }
            guard abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else { return event }
            if let inner = hit.enclosingScrollView, inner !== sv, inner.isDescendant(of: sv),
               let doc = inner.documentView, doc.frame.height > inner.contentView.bounds.height + 1 {
                return event // inner view scrolls vertically on its own
            }
            routeGestureToTranscript = event.phase.contains(.began)
            sv.scrollWheel(with: event)
            return nil
        }

        func installObservers() {
            guard let scrollView, let tableView else { return }
            installScrollRouting()
            let nc = NotificationCenter.default
            observers.append(nc.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleBoundsChanged() }
            })
            observers.append(nc.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.isUserScrolling = true }
            })
            observers.append(nc.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isUserScrolling = false
                    self.handleBoundsChanged()
                    // Catch up on growth that arrived mid-gesture.
                    if self.stickToBottom {
                        self.isProgrammaticScroll = true
                        self.scrollToBottomImmediate()
                        self.isProgrammaticScroll = false
                    }
                }
            })
            observers.append(nc.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: tableView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleTableFrameChanged() }
            })
        }

        private func handleBoundsChanged() {
            guard let scrollView, let tableView else { return }
            let vis = scrollView.contentView.bounds
            // Track every move (programmatic ones too) so the next user scroll's direction is measured
            // from where the view really was.
            let dy = vis.origin.y - lastOriginY
            lastOriginY = vis.origin.y
            guard !isProgrammaticScroll else { return }
            let h = tableView.bounds.height
            // Ignore frame-growth notifications before handleTableFrameChanged has re-pinned bottom.
            if stickToBottom && abs(h - lastTableHeight) > 0.5 { return }
            let nearBottom = h <= vis.height || vis.maxY >= h - 60
            let atVeryBottom = h <= vis.height || vis.maxY >= h - 2
            var isBottom = stickToBottom
            if !nearBottom {
                isBottom = false
            } else if dy < -0.5 && !atVeryBottom {
                // Any upward scroll by the user, however small, stops following the stream; otherwise
                // each new token would yank the view back down while they're trying to read.
                isBottom = false
            } else if dy > 0.5 || atVeryBottom {
                isBottom = true
            }
            guard isBottom != stickToBottom || scrollState.atBottom != isBottom else { return }
            stickToBottom = isBottom
            if scrollState.atBottom != isBottom {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if self.scrollState.atBottom != isBottom {
                        self.scrollState.atBottom = isBottom
                    }
                }
            }
        }

        private func handleTableFrameChanged() {
            guard let tableView else { return }
            let w = tableView.bounds.width
            let h = tableView.bounds.height
            let widthChanged = w > 0 && abs(w - lastTableWidth) > 1
            let heightChanged = abs(h - lastTableHeight) > 0.5
            if widthChanged {
                lastTableWidth = w
                tableView.sizeLastColumnToFit()
                if !rows.isEmpty {
                    let wasAtBottom = stickToBottom
                    isProgrammaticScroll = true
                    NSAnimationContext.beginGrouping()
                    NSAnimationContext.current.duration = 0
                    tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rows.count))
                    NSAnimationContext.endGrouping()
                    if wasAtBottom { scrollToBottomImmediate() }
                    isProgrammaticScroll = false
                }
            }
            lastTableHeight = tableView.bounds.height
            if heightChanged && stickToBottom && !isProgrammaticScroll {
                isProgrammaticScroll = true
                scrollToBottomImmediate()
                isProgrammaticScroll = false
            }
        }

        func sync(
            items: [ChatItem],
            isRunning: Bool,
            pendingPermission: PermissionRequest?,
            loadingHistory: Bool,
            fontSize: CGFloat,
            appearance: AppAppearance,
            jumpToBottomTick: Int
        ) {
            guard let tableView else { return }

            var newRows: [TranscriptRowKind] = items.map { .item($0) }
            if isRunning { newRows.append(.live) }
            if let perm = pendingPermission { newRows.append(.permission(perm)) }
            let newIDs = newRows.map(\.rowID)

            let fontChanged = abs(fontSize - lastFontSize) > 0.1
            lastFontSize = fontSize
            let appearanceChanged = appearance != lastAppearance
            lastAppearance = appearance

            let userAppended = hasNewUserItem(oldIDs: rowIDs, newRows: newRows)
            let permArrived = pendingPermission?.id != nil && pendingPermission?.id != lastPermissionID
            lastPermissionID = pendingPermission?.id

            let forceBottom = userAppended || permArrived || (jumpToBottomTick != lastJumpTick)
            let animatedJump = jumpToBottomTick != lastJumpTick
            lastJumpTick = jumpToBottomTick

            if rowIDs.isEmpty || fontChanged || appearanceChanged {
                if appearanceChanged { heightCache.removeAllBuckets() }
                rows = newRows
                rowIDs = newIDs
                let tMeasure = CFAbsoluteTimeGetCurrent()
                tableView.reloadData()
                OpenTiming.measureMs = Int((CFAbsoluteTimeGetCurrent() - tMeasure) * 1000)
                OpenTiming.measuredRows = newRows.count
                if !loadingHistory && !scrollState.revealed {
                    revealInitial()
                } else if forceBottom || ((fontChanged || appearanceChanged) && stickToBottom) {
                    stickToBottom = true
                    scrollState.atBottom = true
                    if animatedJump { scrollToBottomAnimated() } else { scrollToBottomImmediate(force: true) }
                }
                return
            }

            if newIDs != rowIDs {
                applyDiff(oldIDs: rowIDs, newRows: newRows, newIDs: newIDs, forceBottom: forceBottom)
            } else if forceBottom {
                stickToBottom = true
                scrollState.atBottom = true
                if animatedJump {
                    scrollToBottomAnimated()
                } else {
                    DispatchQueue.main.async { [weak self] in self?.scrollToBottomImmediate(force: true) }
                }
            }

            if !loadingHistory && !scrollState.revealed {
                revealInitial()
            }
        }

        private func hasNewUserItem(oldIDs: [String], newRows: [TranscriptRowKind]) -> Bool {
            guard !oldIDs.isEmpty, newRows.count > oldIDs.count else { return false }
            let start = max(0, oldIDs.count - 2)
            for row in newRows[start...] {
                if case .item(let it) = row, case .user = it.kind {
                    if !oldIDs.suffix(4).contains(row.rowID) { return true }
                }
            }
            return false
        }

        private func applyDiff(oldIDs: [String], newRows: [TranscriptRowKind], newIDs: [String], forceBottom: Bool) {
            guard let tableView, let scrollView else { return }

            // Compute common prefix and common suffix to update only the changed span.
            var prefix = 0
            let minCount = min(oldIDs.count, newIDs.count)
            while prefix < minCount && oldIDs[prefix] == newIDs[prefix] { prefix += 1 }

            var suffix = 0
            while suffix < (minCount - prefix)
                    && oldIDs[oldIDs.count - 1 - suffix] == newIDs[newIDs.count - 1 - suffix] {
                suffix += 1
            }

            let removedRange = prefix..<(oldIDs.count - suffix)
            let insertedRange = prefix..<(newIDs.count - suffix)

            // If a massive prepended load occurred (background full-history load), reload and preserve scroll anchor.
            if prefix == 0 && removedRange.count < newIDs.count && insertedRange.count > 20 && !stickToBottom && !forceBottom {
                let visMinY = scrollView.contentView.bounds.minY
                let anchorRow = max(0, tableView.row(at: NSPoint(x: 0, y: max(0, visMinY))))
                let anchorID = anchorRow < oldIDs.count ? oldIDs[anchorRow] : nil
                let anchorDelta = anchorRow < oldIDs.count ? (tableView.rect(ofRow: anchorRow).minY - visMinY) : 0

                rows = newRows
                rowIDs = newIDs
                isProgrammaticScroll = true
                tableView.reloadData()
                tableView.layoutSubtreeIfNeeded()
                if let anchorID, let newIdx = newIDs.firstIndex(of: anchorID) {
                    let y = tableView.rect(ofRow: newIdx).minY - anchorDelta
                    scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(-scrollView.contentInsets.top, y)))
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                }
                isProgrammaticScroll = false
                return
            }

            let keepBottom = stickToBottom || forceBottom
            if forceBottom {
                stickToBottom = true
                if !scrollState.atBottom {
                    DispatchQueue.main.async { [weak self] in self?.scrollState.atBottom = true }
                }
            }

            rows = newRows
            rowIDs = newIDs

            isProgrammaticScroll = true
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0
            tableView.beginUpdates()
            if !removedRange.isEmpty {
                tableView.removeRows(at: IndexSet(integersIn: removedRange), withAnimation: [])
            }
            if !insertedRange.isEmpty {
                tableView.insertRows(at: IndexSet(integersIn: insertedRange), withAnimation: [])
            }
            tableView.endUpdates()
            NSAnimationContext.endGrouping()

            if keepBottom {
                scrollToBottomImmediate(force: forceBottom)
                // Run once more after any deferred SwiftUI hosting layout settles.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.stickToBottom else { return }
                    self.isProgrammaticScroll = true
                    self.scrollToBottomImmediate(force: forceBottom)
                    self.isProgrammaticScroll = false
                }
            }
            isProgrammaticScroll = false
        }

        private func revealInitial() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isProgrammaticScroll = true
                self.stickToBottom = true
                self.scrollToBottomImmediate()
                self.isProgrammaticScroll = false
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.isProgrammaticScroll = true
                    self.scrollToBottomImmediate()
                    self.isProgrammaticScroll = false
                    self.scrollState.atBottom = true
                    self.scrollState.revealed = true
                    self.refreshVisibleCells()
                    OpenTiming.revealedAt = CFAbsoluteTimeGetCurrent()
                }
            }
        }

        /// Make sure the rows in view are laid out and drawn after the initial jump to the bottom, so a
        /// freshly opened session never shows an empty viewport until the user scrolls.
        private func refreshVisibleCells() {
            guard let tableView else { return }
            let range = tableView.rows(in: tableView.visibleRect)
            guard range.length > 0 else { return }
            for r in range.location..<(range.location + range.length) {
                guard let cell = tableView.view(atColumn: 0, row: r, makeIfNecessary: true) else { continue }
                cell.needsLayout = true
                cell.layoutSubtreeIfNeeded()
                cell.needsDisplay = true
            }
            tableView.needsDisplay = true
        }

        private func scrollToBottomImmediate(force: Bool = false) {
            guard let scrollView, let tableView else { return }
            if isUserScrolling && !force { return }
            tableView.layoutSubtreeIfNeeded()
            let insets = scrollView.contentInsets
            let h = tableView.bounds.height
            lastTableHeight = h
            let maxY = max(-insets.top, h + insets.bottom - scrollView.contentView.bounds.height)
            if abs(scrollView.contentView.bounds.origin.y - maxY) < 0.5 { return }
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        private func scrollToBottomAnimated() {
            guard let scrollView, let tableView else { return }
            stickToBottom = true
            scrollState.atBottom = true
            tableView.layoutSubtreeIfNeeded()
            let insets = scrollView.contentInsets
            let maxY = max(-insets.top, tableView.bounds.height + insets.bottom - scrollView.contentView.bounds.height)
            isProgrammaticScroll = true
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                scrollView.contentView.animator().setBoundsOrigin(NSPoint(x: 0, y: maxY))
            } completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scrollView?.reflectScrolledClipView(scrollView.contentView)
                    self?.isProgrammaticScroll = false
                }
            }
        }

        // MARK: NSTableViewDataSource & NSTableViewDelegate

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            false
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard row >= 0, row < rows.count else { return 44 }
            let rawW = tableView.bounds.width > 0 ? tableView.bounds.width : (scrollView?.contentView.bounds.width ?? 800)
            // A freshly created table passes through tiny widths (100, 10...) before it gets its real
            // one. Measuring every row there is wasted work that gets redone at the real width, so use
            // a placeholder until then; the frame-change handler re-asks for every row's height.
            if rawW < 150 { return 44 }
            let w = max(200, rawW)
            heightCache.use(width: Int(w.rounded()), font: Int((lastFontSize * 2).rounded()), appearance: lastAppearance.rawValue)
            collapsedThinkingHeight = max(18, ceil(lastFontSize + 2))
            let entry = rows[row]
            switch entry {
            case .item(let item):
                let indented = item.parentToolID != nil
                switch item.kind {
                case .tool(let t):
                    if !session.expandedItemIDs.contains(item.id) {
                        return collapsedToolHeight
                    }
                    let showAllRes = session.showAllResultIDs.contains(item.id)
                    let showAllDiff = session.showAllDiffIDs.contains(item.id)
                    let key = "\(entry.rowID):open:\(showAllRes):\(showAllDiff):\(t.result != nil)"
                    if let cached = heightCache[key] { return cached }
                    let contentW = max(100, min(920, w) - 56 - (indented ? 28 : 0) - 24)
                    let detailView = ToolCardDetailView(
                        tool: t,
                        externalShowAllResult: showAllRes,
                        externalShowAllDiff: showAllDiff
                    )
                    sizer.rootView = AnyView(detailView.fixedSize(horizontal: false, vertical: true))
                    let detailH = ceil(sizer.sizeThatFits(in: CGSize(width: contentW, height: 100_000)).height)
                    let h = collapsedToolHeight + detailH + 12
                    heightCache[key] = h
                    return h
                case .thinking(let s):
                    if !session.expandedItemIDs.contains(item.id) {
                        return collapsedThinkingHeight
                    }
                    let key = "\(entry.rowID):open"
                    if let cached = heightCache[key] { return cached }
                    let contentW = max(100, min(920, w) - 56 - (indented ? 28 : 0))
                    sizer.rootView = AnyView(
                        Text(s)
                            .font(Theme.font(lastFontSize - 2))
                            .italic()
                            .padding(.leading, 12)
                            .frame(width: contentW, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    )
                    let bodyH = ceil(sizer.sizeThatFits(in: CGSize(width: contentW, height: 100_000)).height)
                    let h = collapsedThinkingHeight + 6 + bodyH
                    heightCache[key] = h
                    return h
                case .text(let s):
                    if let cached = heightCache[entry.rowID] { return cached }
                    let h = measureSwiftUIRow(MarkdownView(text: s, size: lastFontSize), tableWidth: w, indented: indented)
                    heightCache[entry.rowID] = h
                    return h
                case .user(let s, let imgs):
                    if let cached = heightCache[entry.rowID] { return cached }
                    let h = measureSwiftUIRow(UserBubble(text: s, images: imgs), tableWidth: w, indented: indented)
                    heightCache[entry.rowID] = h
                    return h
                case .notice(let msg, let isError):
                    if let cached = heightCache[entry.rowID] { return cached }
                    let h = measureSwiftUIRow(NoticeRow(msg: msg, isError: isError), tableWidth: w, indented: indented)
                    heightCache[entry.rowID] = h
                    return h
                }
            case .live:
                return measureSwiftUIRow(LiveBlock(session: session), tableWidth: w, indented: false)
            case .permission(let perm):
                return measureSwiftUIRow(PermissionCard(request: perm, session: session), tableWidth: w, indented: false)
            }
        }

        private func measureSwiftUIRow<V: View>(_ content: V, tableWidth: CGFloat, indented: Bool) -> CGFloat {
            let contentW = max(100, min(920, tableWidth) - 56)
            sizer.rootView = AnyView(
                content
                    .padding(.leading, indented ? 28 : 0)
                    .frame(width: contentW, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            )
            return max(18, ceil(sizer.sizeThatFits(in: CGSize(width: contentW, height: 100_000)).height))
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0, row < rows.count else { return nil }
            let entry = rows[row]
            let id = entry.cellIdentifier
            let rowID = entry.rowID

            switch entry {
            case .item(let item):
                let indented = item.parentToolID != nil
                switch item.kind {
                case .tool(let t):
                    let cell: ToolCardCellView
                    if let reused = tableView.makeView(withIdentifier: id, owner: self) as? ToolCardCellView {
                        cell = reused
                    } else {
                        cell = ToolCardCellView(identifier: id)
                    }
                    configureToolCell(cell, itemID: item.id, rowID: rowID, tool: t, indented: indented)
                    return cell
                case .text(let s):
                    let view = TranscriptCellWrapper(indented: indented, content: AssistantText(text: s))
                    return configureCell(tableView: tableView, identifier: id, rowID: rowID, rootView: view)
                case .thinking(let s):
                    let cell: ThinkingCellView
                    if let reused = tableView.makeView(withIdentifier: id, owner: self) as? ThinkingCellView {
                        cell = reused
                    } else {
                        cell = ThinkingCellView(identifier: id)
                    }
                    configureThinkingCell(cell, itemID: item.id, rowID: rowID, text: s, indented: indented)
                    return cell
                case .user(let s, let imgs):
                    let view = TranscriptCellWrapper(indented: indented, content: UserBubble(text: s, images: imgs))
                    return configureCell(tableView: tableView, identifier: id, rowID: rowID, rootView: view)
                case .notice(let msg, let isError):
                    let view = TranscriptCellWrapper(indented: indented, content: NoticeRow(msg: msg, isError: isError))
                    return configureCell(tableView: tableView, identifier: id, rowID: rowID, rootView: view)
                }
            case .live:
                let rid = rowID
                let view = TranscriptCellWrapper(indented: false, content: LiveBlock(session: session), trackHeightChanges: true) { [weak self] h in
                    self?.reportSwiftUIHeight(h, forRowID: rid)
                }
                return configureCell(tableView: tableView, identifier: id, rowID: rowID, rootView: view)
            case .permission(let perm):
                let view = TranscriptCellWrapper(indented: false, content: PermissionCard(request: perm, session: session))
                return configureCell(tableView: tableView, identifier: id, rowID: rowID, rootView: view)
            }
        }

        private func configureToolCell(_ cell: ToolCardCellView, itemID: String, rowID: String, tool: ToolCall, indented: Bool) {
            cell.configure(
                rowID: rowID,
                tool: tool,
                indented: indented,
                isOpen: session.expandedItemIDs.contains(itemID),
                showAllResult: session.showAllResultIDs.contains(itemID),
                showAllDiff: session.showAllDiffIDs.contains(itemID),
                fontSize: lastFontSize,
                onToggleOpen: { [weak self] in self?.toggleItemExpanded(itemID: itemID) },
                onShowAllResult: { [weak self] in self?.markShowAllResult(itemID: itemID) },
                onShowAllDiff: { [weak self] in self?.markShowAllDiff(itemID: itemID) },
                onDetailHeightInvalidated: { [weak self, weak cell] in
                    guard let self, let cell else { return }
                    self.scheduleHeightCheck(forRowID: cell.rowID)
                }
            )
        }

        private func configureThinkingCell(_ cell: ThinkingCellView, itemID: String, rowID: String, text: String, indented: Bool) {
            cell.configure(
                rowID: rowID,
                text: text,
                indented: indented,
                isOpen: session.expandedItemIDs.contains(itemID),
                fontSize: lastFontSize,
                onToggleOpen: { [weak self] in self?.toggleItemExpanded(itemID: itemID) }
            )
        }

        private func configureCell<V: View>(
            tableView: NSTableView,
            identifier: NSUserInterfaceItemIdentifier,
            rowID: String,
            rootView: V
        ) -> HostingTableCell<V> {
            let cell: HostingTableCell<V>
            if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? HostingTableCell<V> {
                cell = reused
            } else {
                cell = HostingTableCell(identifier: identifier, rootView: rootView)
            }
            cell.configure(rowID: rowID, rootView: rootView) { [weak self, weak cell] in
                guard let self, let cell, !cell.isConfiguring else { return }
                self.scheduleHeightCheck(forRowID: cell.rowID)
            }
            return cell
        }

        private func toggleItemExpanded(itemID: String) {
            if session.expandedItemIDs.contains(itemID) {
                session.expandedItemIDs.remove(itemID)
            } else {
                session.expandedItemIDs.insert(itemID)
            }
            refreshItemCell(itemID: itemID)
        }

        private func markShowAllResult(itemID: String) {
            session.showAllResultIDs.insert(itemID)
            refreshItemCell(itemID: itemID)
        }

        private func markShowAllDiff(itemID: String) {
            session.showAllDiffIDs.insert(itemID)
            refreshItemCell(itemID: itemID)
        }

        private func refreshItemCell(itemID: String) {
            let targetRowID = "item:\(itemID)"
            guard let tableView, let row = rowIDs.firstIndex(of: targetRowID) else { return }
            guard case .item(let item) = rows[row] else { return }
            let indented = item.parentToolID != nil
            if case .tool(let t) = item.kind,
               let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ToolCardCellView {
                configureToolCell(cell, itemID: itemID, rowID: targetRowID, tool: t, indented: indented)
            } else if case .thinking(let s) = item.kind,
                      let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ThinkingCellView {
                configureThinkingCell(cell, itemID: itemID, rowID: targetRowID, text: s, indented: indented)
            }
            let wasAtBottom = stickToBottom
            isProgrammaticScroll = true
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0
            tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
            NSAnimationContext.endGrouping()
            tableView.layoutSubtreeIfNeeded()
            if wasAtBottom { scrollToBottomImmediate() }
            isProgrammaticScroll = false
        }

        private func reportSwiftUIHeight(_ h: CGFloat, forRowID rowID: String) {
            guard let tableView, let row = rowIDs.firstIndex(of: rowID),
                  let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? HostingTableCell<TranscriptCellWrapper<LiveBlock>> else { return }
            cell.knownSwiftUIHeight = h
            guard !cell.isConfiguring else { return }
            scheduleHeightCheck(forRowID: rowID)
        }

        private func scheduleHeightCheck(forRowID rowID: String) {
            pendingHeightRowIDs.insert(rowID)
            guard !heightCheckScheduled else { return }
            heightCheckScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.heightCheckScheduled = false
                let ids = self.pendingHeightRowIDs
                self.pendingHeightRowIDs.removeAll()
                guard let tableView = self.tableView, !ids.isEmpty else { return }

                // Compare against what heightOfRow will actually return, so a correction always
                // converges. (Comparing against the hosting view's intrinsic size never did for text
                // rows: it's measured at the unconstrained width, so it re-fired every runloop tick and
                // kept re-pinning the scroll position, which made overscroll at the bottom jitter.)
                var changed = IndexSet()
                for rid in ids {
                    guard let row = self.rowIDs.firstIndex(of: rid), row < self.rows.count,
                          tableView.view(atColumn: 0, row: row, makeIfNecessary: false) != nil else { continue }
                    switch self.rows[row] {
                    case .live, .permission:
                        break // measured fresh on every heightOfRow call
                    case .item(let item):
                        guard case .tool = item.kind else { continue } // text/user/notice/thinking are immutable
                        let prefix = rid + ":"
                        self.heightCache.removeAll { $0.hasPrefix(prefix) }
                    }
                    let currentH = tableView.rect(ofRow: row).height - tableView.intercellSpacing.height
                    let newH = self.tableView(tableView, heightOfRow: row)
                    if abs(newH - currentH) > 0.5 {
                        changed.insert(row)
                    }
                }
                guard !changed.isEmpty else { return }
                let wasAtBottom = self.stickToBottom
                self.isProgrammaticScroll = true
                NSAnimationContext.beginGrouping()
                NSAnimationContext.current.duration = 0
                tableView.noteHeightOfRows(withIndexesChanged: changed)
                NSAnimationContext.endGrouping()
                // Re-lay out the resized cells now. Otherwise, when not pinned to the bottom (pinning
                // forces layout), the cells keep their old height for one frame and the text jitters.
                tableView.layoutSubtreeIfNeeded()
                if wasAtBottom { self.scrollToBottomImmediate() }
                self.isProgrammaticScroll = false
            }
        }
    }
}

// MARK: - Row Views

struct EmptyState: View {
    let cwd: String
    var body: some View {
        VStack(spacing: 14) {
            LinnetSpinner(size: 44)
            Text("What are we building?")
                .font(Theme.bold(Theme.baseSize + 6))
                .foregroundStyle(Theme.textStrong)
            Text(Paths.display(cwd))
                .font(Theme.font(Theme.baseSize - 2))
                .foregroundStyle(Theme.dim)
            Text("Drop images anywhere · ⌘V to paste · / for commands")
                .font(Theme.font(Theme.baseSize - 3))
                .foregroundStyle(Theme.faint)
        }
        .frame(maxWidth: .infinity)
    }
}

struct LiveBlock: View {
    let session: LiveSession
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !session.liveThinking.isEmpty && session.liveText.isEmpty {
                Text(session.liveThinking.suffix(600))
                    .font(Theme.font(Theme.baseSize - 2))
                    .italic()
                    .foregroundStyle(Theme.dim)
                    .lineLimit(6)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Rectangle().fill(Theme.purple.opacity(0.5)).frame(width: 2) }
            }
            if !session.liveText.isEmpty {
                StreamingMarkdownView(text: session.liveText)
            }
            ThinkingIndicator(started: session.turnStarted,
                              tokens: session.outputTokensThisTurn,
                              toolName: session.liveToolName.map { ToolCall.formatDisplayName($0) },
                              hasThinking: !session.liveThinking.isEmpty)
        }
    }
}

struct NoticeRow: View {
    let msg: String
    let isError: Bool
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle")
                .foregroundStyle(isError ? Theme.red : Theme.dim)
            Text(msg).font(Theme.font(Theme.baseSize - 1)).foregroundStyle(isError ? Theme.red : Theme.dim)
                .textSelection(.enabled)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill((isError ? Theme.red : Theme.dim).opacity(0.08)))
    }
}

struct ItemRow: View {
    let item: ChatItem
    var body: some View {
        switch item.kind {
        case .user(let text, let images): UserBubble(text: text, images: images)
        case .text(let t): AssistantText(text: t)
        case .thinking(let t): ThinkingBlock(text: t)
        case .tool(let t): ToolCard(tool: t)
        case .notice(let msg, let isError): NoticeRow(msg: msg, isError: isError)
        }
    }
}

struct UserBubble: View {
    let text: String
    let images: [NSImage]
    var body: some View {
        HStack {
            Spacer(minLength: 80)
            VStack(alignment: .trailing, spacing: 8) {
                if !images.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(Array(images.enumerated()), id: \.offset) { _, img in
                            Image(nsImage: img).resizable().scaledToFill()
                                .frame(width: 120, height: 90)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
                                .contentShape(Rectangle())
                                .onTapGesture { Lightbox.shared.show(img) }
                                .overlay { CursorArea(cursor: .pointingHand) }
                                .help("Click to enlarge")
                        }
                    }
                }
                if !text.isEmpty {
                    Text(text)
                        .font(Theme.font(Theme.baseSize))
                        .foregroundStyle(Theme.textStrong.opacity(0.92))
                        .textSelection(.enabled)
                        .lineSpacing(5)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(LinearGradient(colors: [Theme.userBubbleStart, Theme.userBubbleEnd],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                        )
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.userBubbleBorder))
                }
            }
        }
        .padding(.top, 6)
    }
}

struct AssistantText: View {
    let text: String
    @State private var hover = false
    @State private var copied = false
    var body: some View {
        MarkdownView(text: text)
            .equatable()
            .overlay(alignment: .topTrailing) {
                if hover {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11))
                            .foregroundStyle(copied ? Theme.green : Theme.dim)
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.surface2))
                    }
                    .buttonStyle(.plain)
                    .offset(x: 8, y: -8)
                    .transition(.opacity)
                }
            }
            .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}

struct ThinkingBlock: View {
    let text: String
    var externalOpen: Bool? = nil
    var onToggleOpen: (() -> Void)? = nil
    @State private var localOpen = false

    private var open: Bool { externalOpen ?? localOpen }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if let onToggleOpen {
                    onToggleOpen()
                } else {
                    withAnimation(.spring(duration: 0.3)) { localOpen.toggle() }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkle").foregroundStyle(Theme.purple)
                    Text("Thought").foregroundStyle(Theme.dim)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.faint)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .font(Theme.font(Theme.baseSize - 2))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Text(text)
                    .font(Theme.font(Theme.baseSize - 2))
                    .italic()
                    .foregroundStyle(Theme.dim)
                    .textSelection(.enabled)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Rectangle().fill(Theme.purple.opacity(0.4)).frame(width: 2) }
            }
        }
    }
}

/// Measured transcript row heights, kept per (width, font size, appearance) for the last few sizes, so a session
/// reopened at the same width, or a window toggled between two widths, doesn't re-measure every row.
final class RowHeightCache {
    private struct BucketKey: Hashable { let width: Int; let font: Int; let appearance: String }
    private var buckets: [BucketKey: [String: CGFloat]] = [:]
    private var recent: [BucketKey] = []   // most recent last
    private var current = BucketKey(width: 0, font: 0, appearance: "")
    private let maxBuckets = 3

    func use(width: Int, font: Int, appearance: String) {
        let key = BucketKey(width: width, font: font, appearance: appearance)
        guard key != current else { return }
        current = key
        recent.removeAll { $0 == key }
        recent.append(key)
        if buckets[key] == nil { buckets[key] = [:] }
        while recent.count > maxBuckets { buckets[recent.removeFirst()] = nil }
    }

    subscript(key: String) -> CGFloat? {
        get { buckets[current]?[key] }
        set { buckets[current, default: [:]][key] = newValue }
    }

    /// Drops matching rows at every size (their content changed).
    func removeAll(where match: (String) -> Bool) {
        for k in buckets.keys { buckets[k] = buckets[k]?.filter { !match($0.key) } }
    }

    /// Appearance changed: nothing measured before is valid.
    func removeAllBuckets() {
        buckets.removeAll()
        recent.removeAll()
        current = BucketKey(width: 0, font: 0, appearance: "")
    }
}
