import CAtFFI
import UIKit

/// A tab's terminal, as v1's terminal screen: the terminal sized to the room it has, then the key
/// bar and the compose field above the keyboard. On a phone on its side, where the keyboard leaves
/// hardly any height, the bars share one row and the navigation bar goes.
@MainActor
final class TerminalViewController: UIViewController, UITextViewDelegate {
    let session: UInt64
    private let computer: PairedComputer
    private let connection: RemoteConnection
    private let terminal: RemoteTerminalView
    private let banner = UIStackView()
    private let keyBar = KeyBar()
    private let compose = UITextView()
    private let placeholder = UILabel()
    private let sendButton = UIButton(type: .system)
    private let composeRow = UIStackView()
    private let bars = UIStackView()
    private let backButton = UIButton(type: .system)
    private let menuButton = UIButton(type: .system)
    private var composeHeight: NSLayoutConstraint?
    /// The key bar's share of the one row a phone on its side has.
    private var keyBarWidth: NSLayoutConstraint?
    private var observers: [NSObjectProtocol] = []

    /// Lines of the compose field before it scrolls, as v1's.
    private static let composeLines = (regular: 5, onItsSide: 2)

    private var isOnItsSide: Bool { traitCollection.verticalSizeClass == .compact }
    private var draftKey: String { "draft.\(computer.id).\(session)" }

    init(computer: PairedComputer, connection: RemoteConnection, session: UInt64, title: String) {
        self.computer = computer
        self.connection = connection
        self.session = session
        terminal = RemoteTerminalView(connection: connection, session: session)
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Palette.canvas
        navigationItem.largeTitleDisplayMode = .never
        menuButton.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
        menuButton.menu = sessionMenu()
        menuButton.showsMenuAsPrimaryAction = true
        menuButton.accessibilityLabel = String(localized: "Tab Menu")
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"), menu: sessionMenu())

        buildBanner()
        buildCompose()
        keyBar.terminal = terminal
        backButton.setImage(
            UIImage(
                systemName: "chevron.left",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)),
            for: .normal)
        backButton.accessibilityLabel = String(localized: "Back")
        backButton.addAction(
            UIAction { [weak self] _ in self?.navigationController?.popViewController(animated: true) },
            for: .primaryActionTriggered)
        for button in [backButton, menuButton] {
            button.widthAnchor.constraint(equalToConstant: 40).isActive = true
        }

        bars.axis = .vertical
        bars.backgroundColor = Palette.panel
        let hairline = UIView()
        hairline.backgroundColor = Palette.hairline
        let under = UIView()
        under.backgroundColor = Palette.panel
        let column = UIStackView(arrangedSubviews: [banner, terminal])
        column.axis = .vertical
        for view in [column, under, bars, hairline] {
            view.translatesAutoresizingMaskIntoConstraints = false
            self.view.addSubview(view)
        }
        let insets = (horizontal: CGFloat(6), vertical: CGFloat(4))
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: insets.vertical),
            column.leadingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: insets.horizontal),
            column.trailingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -insets.horizontal),
            column.bottomAnchor.constraint(equalTo: bars.topAnchor, constant: -insets.vertical),
            bars.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            bars.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            bars.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            hairline.topAnchor.constraint(equalTo: bars.topAnchor),
            hairline.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1),
            // The panel runs on under the bars to the screen's edges.
            under.topAnchor.constraint(equalTo: bars.topAnchor),
            under.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            under.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            under.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        view.bringSubviewToFront(hairline)
        arrangeBars()
        registerForTraitChanges([UITraitVerticalSizeClass.self]) { (controller: TerminalViewController, _) in
            controller.arrangeBars()
        }

        terminal.onTitleChange = { [weak self] title in
            if !title.isEmpty { self?.title = title }
        }
        terminal.onEnded = { [weak self] _ in
            guard let self else { return }
            self.navigationController?.popViewController(animated: true)
        }
        observers.append(
            NotificationCenter.default.addObserver(
                forName: RemoteConnection.didChange, object: connection, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.connectionChanged() } })
        observers.append(
            NotificationCenter.default.addObserver(
                forName: RemoteConnection.didClose, object: connection, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { _ = self?.navigationController?.popToRootViewController(animated: true) }
            })
        connectionChanged()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(isOnItsSide, animated: animated)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Opening a tab here means typing into it here.
        if compose.text.isEmpty { _ = terminal.becomeFirstResponder() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        terminal.close()
    }

    private func connectionChanged() {
        banner.isHidden = connection.status == .connected
        // The host's tab list, once the tab is gone from it: it ended there.
        if connection.status == .connected, !connection.tabs.isEmpty,
            !connection.tabs.contains(where: { $0.session == session })
        {
            navigationController?.popViewController(animated: true)
        }
    }

    /// "Reconnecting to …": the tab still runs on the computer, and the app gets back to it by
    /// itself.
    private func buildBanner() {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        let label = UILabel()
        label.text = String(localized: "Reconnecting to \(computer.name)…")
        label.font = .preferredFont(forTextStyle: .footnote)
        label.lineBreakMode = .byTruncatingTail
        banner.addArrangedSubview(spinner)
        banner.addArrangedSubview(label)
        banner.spacing = 10
        banner.isLayoutMarginsRelativeArrangement = true
        banner.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 14)
        banner.backgroundColor = Palette.panel
        banner.isHidden = true
    }

    private func buildCompose() {
        compose.delegate = self
        compose.font = .preferredFont(forTextStyle: .body)
        compose.backgroundColor = .clear
        compose.isScrollEnabled = false
        compose.textContainerInset = UIEdgeInsets(top: 9, left: 10, bottom: 9, right: 10)
        compose.keyboardAppearance = .dark
        compose.text = UserDefaults.standard.string(forKey: draftKey) ?? ""
        compose.accessibilityLabel = String(localized: "Message")
        placeholder.text = String(localized: "Message")
        placeholder.font = compose.font
        placeholder.textColor = .tertiaryLabel
        placeholder.isHidden = !compose.text.isEmpty
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        let field = UIView()
        field.backgroundColor = Palette.raised
        field.layer.cornerRadius = 19
        field.layer.cornerCurve = .continuous
        compose.translatesAutoresizingMaskIntoConstraints = false
        field.addSubview(compose)
        field.addSubview(placeholder)
        let height = compose.heightAnchor.constraint(equalToConstant: 38)
        composeHeight = height
        NSLayoutConstraint.activate([
            compose.topAnchor.constraint(equalTo: field.topAnchor),
            compose.bottomAnchor.constraint(equalTo: field.bottomAnchor),
            compose.leadingAnchor.constraint(equalTo: field.leadingAnchor, constant: 4),
            compose.trailingAnchor.constraint(equalTo: field.trailingAnchor, constant: -4),
            placeholder.leadingAnchor.constraint(equalTo: compose.leadingAnchor, constant: 15),
            placeholder.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            height,
        ])
        sendButton.setImage(UIImage(systemName: "arrow.up.circle.fill"), for: .normal)
        sendButton.setPreferredSymbolConfiguration(
            UIImage.SymbolConfiguration(pointSize: 34).applying(
                UIImage.SymbolConfiguration(hierarchicalColor: Palette.tint)),
            forImageIn: .normal)
        sendButton.accessibilityLabel = String(localized: "Send")
        sendButton.addAction(UIAction { [weak self] _ in self?.send() }, for: .primaryActionTriggered)
        sendButton.setContentHuggingPriority(.required, for: .horizontal)
        composeRow.addArrangedSubview(field)
        composeRow.addArrangedSubview(sendButton)
        composeRow.spacing = 8
        composeRow.alignment = .bottom
        composeRow.isLayoutMarginsRelativeArrangement = true
    }

    /// One row on a phone on its side; the key bar over the compose field otherwise.
    private func arrangeBars() {
        keyBarWidth?.isActive = false
        keyBarWidth = nil
        for view in bars.arrangedSubviews { view.removeFromSuperview() }
        let onItsSide = isOnItsSide
        if onItsSide {
            bars.axis = .horizontal
            bars.alignment = .center
            bars.addArrangedSubview(backButton)
            bars.addArrangedSubview(keyBar)
            bars.addArrangedSubview(composeRow)
            bars.addArrangedSubview(menuButton)
            let width = keyBar.widthAnchor.constraint(equalTo: bars.widthAnchor, multiplier: 0.36)
            width.isActive = true
            keyBarWidth = width
            composeRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)
        } else {
            bars.axis = .vertical
            bars.alignment = .fill
            bars.addArrangedSubview(keyBar)
            bars.addArrangedSubview(composeRow)
            composeRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 8, trailing: 10)
        }
        backButton.isHidden = !onItsSide
        menuButton.isHidden = !onItsSide
        navigationController?.setNavigationBarHidden(onItsSide, animated: true)
        fitCompose()
    }

    // MARK: - Compose

    func textViewDidChange(_ textView: UITextView) {
        placeholder.isHidden = !textView.text.isEmpty
        UserDefaults.standard.set(textView.text, forKey: draftKey)
        fitCompose()
    }

    /// The field grows with what is written, up to a few lines, then scrolls.
    private func fitCompose() {
        let lines = isOnItsSide ? Self.composeLines.onItsSide : Self.composeLines.regular
        let lineHeight = compose.font?.lineHeight ?? 20
        let insets = compose.textContainerInset.top + compose.textContainerInset.bottom
        let most = lineHeight * CGFloat(lines) + insets
        let width = max(compose.bounds.width, 100)
        let fitting = compose.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        composeHeight?.constant = min(max(fitting, lineHeight + insets), most)
        compose.isScrollEnabled = fitting > most
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        fitCompose()
    }

    private func send() {
        let text = compose.text ?? ""
        guard !text.isEmpty else {
            // An empty message is a Return, as v1's.
            terminal.send(key: "Enter")
            return
        }
        guard connection.status == .connected else { return }
        terminal.submit(text)
        compose.text = ""
        textViewDidChange(compose)
    }

    // MARK: - Menu

    private func sessionMenu() -> UIMenu {
        UIMenu(children: [
            UIAction(title: String(localized: "Larger Text"), image: UIImage(systemName: "textformat.size.larger")) {
                [weak self] _ in self?.changeFontSize(by: 1)
            },
            UIAction(title: String(localized: "Smaller Text"), image: UIImage(systemName: "textformat.size.smaller")) {
                [weak self] _ in self?.changeFontSize(by: -1)
            },
            UIMenu(
                options: .displayInline,
                children: [
                    UIAction(
                        title: String(localized: "Close Tab"), image: UIImage(systemName: "xmark.circle"),
                        attributes: .destructive
                    ) { [weak self] _ in self?.confirmClose() }
                ]),
        ])
    }

    private func changeFontSize(by step: CGFloat) {
        RemoteTerminalView.fontSize += step
        terminal.applyFont()
    }

    private func confirmClose() {
        let sheet = UIAlertController(
            title: String(localized: "Close this tab?"),
            message: String(localized: "Its program ends on \(computer.name)."), preferredStyle: .actionSheet)
        sheet.addAction(
            UIAlertAction(title: String(localized: "Close Tab"), style: .destructive) { [weak self] _ in
                guard let self else { return }
                self.connection.closeTab(self.session)
                self.navigationController?.popViewController(animated: true)
            })
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        sheet.popoverPresentationController?.sourceItem = navigationItem.rightBarButtonItem
        present(sheet, animated: true)
    }
}

/// The keys a touch keyboard lacks, as v1's key bar: they scroll, and while the keyboard is up a
/// button at the end puts it away.
@MainActor
final class KeyBar: UIView {
    weak var terminal: RemoteTerminalView?
    private let hideButton = UIButton(type: .system)
    private var observers: [NSObjectProtocol] = []

    private struct Key {
        let label: String
        let spoken: String
        let name: String
        var mods: UInt16 = 0
    }

    private static let ctrl = UInt16(AT_MODS_CTRL)
    private static let keys: [Key] = [
        Key(label: "esc", spoken: "Escape", name: "Escape"),
        Key(label: "tab", spoken: "Tab", name: "Tab"),
        Key(label: "⇧tab", spoken: "Shift Tab", name: "Tab", mods: UInt16(AT_MODS_SHIFT)),
        Key(label: "^C", spoken: "Control C", name: "KeyC", mods: ctrl),
        Key(label: "↑", spoken: "Up", name: "ArrowUp"),
        Key(label: "↓", spoken: "Down", name: "ArrowDown"),
        Key(label: "←", spoken: "Left", name: "ArrowLeft"),
        Key(label: "→", spoken: "Right", name: "ArrowRight"),
        Key(label: "⏎", spoken: "Return", name: "Enter"),
        Key(label: "^D", spoken: "Control D", name: "KeyD", mods: ctrl),
        Key(label: "^L", spoken: "Control L", name: "KeyL", mods: ctrl),
        Key(label: "^R", spoken: "Control R", name: "KeyR", mods: ctrl),
        Key(label: "^Z", spoken: "Control Z", name: "KeyZ", mods: ctrl),
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        let row = UIStackView()
        row.spacing = 6
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10)
        for key in Self.keys {
            row.addArrangedSubview(button(for: key))
        }
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)
        var hide = UIButton.Configuration.plain()
        hide.image = UIImage(
            systemName: "keyboard.chevron.compact.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        hide.baseForegroundColor = .label
        hide.background.backgroundColor = Palette.raised
        hide.background.cornerRadius = 8
        hideButton.configuration = hide
        hideButton.accessibilityLabel = String(localized: "Hide Keyboard")
        hideButton.addAction(
            UIAction { _ in
                UIApplication.shared.sendAction(
                    #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }, for: .primaryActionTriggered)
        hideButton.isHidden = true
        let line = UIStackView(arrangedSubviews: [scroll, hideButton])
        line.alignment = .center
        line.isLayoutMarginsRelativeArrangement = true
        line.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 8)
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: topAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            hideButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            hideButton.heightAnchor.constraint(equalToConstant: 36),
        ])
        observers.append(
            NotificationCenter.default.addObserver(
                forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.hideButton.isHidden = false } })
        observers.append(
            NotificationCenter.default.addObserver(
                forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.hideButton.isHidden = true } })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private func button(for key: Key) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = key.label
        configuration.baseForegroundColor = .label
        configuration.background.backgroundColor = Palette.raised
        configuration.background.cornerRadius = 8
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.monospacedSystemFont(ofSize: 15, weight: .medium)
            return attributes
        }
        let button = UIButton(
            configuration: configuration,
            primaryAction: UIAction { [weak self] _ in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                self?.terminal?.send(key: key.name, mods: key.mods)
            })
        button.accessibilityLabel = key.spoken
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 40),
            button.heightAnchor.constraint(equalToConstant: 36),
        ])
        return button
    }
}
