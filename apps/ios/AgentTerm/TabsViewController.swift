import UIKit

/// A computer's tabs, as v1's sessions screen: its name as the title, a card saying what is wrong
/// while it cannot be reached, a card for each tab, then a new tab.
@MainActor
final class TabsViewController: CardListViewController {
    private let computer: PairedComputer
    private let connection: RemoteConnection
    private var observer: NSObjectProtocol?
    /// A new tab asked for here opens once the host made it.
    private var isOpeningTab = false

    init(computer: PairedComputer, connection: RemoteConnection) {
        self.computer = computer
        self.connection = connection
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = computer.name
        navigationItem.largeTitleDisplayMode = .always
        observer = NotificationCenter.default.addObserver(
            forName: RemoteConnection.didChange, object: connection, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    /// What the list showed last: cards are made again only when it changes, since a card
    /// replaced under a finger loses the tap.
    private var shown: [String]?

    private func reload() {
        guard isViewLoaded else { return }
        let status = connection.status
        let now =
            ["\(status) \(isOpeningTab)"]
            + connection.tabs.map { "\($0.session) \($0.title) \($0.cols)x\($0.rows)" }
        guard now != shown else { return }
        shown = now
        for view in stack.arrangedSubviews { view.removeFromSuperview() }
        if status != .connected {
            stack.addArrangedSubview(statusCard(status))
        }
        let tabs = connection.tabs
        for tab in tabs {
            let title = tab.title.isEmpty ? String(localized: "Shell") : tab.title
            let card = CardControl.row(
                symbol: "terminal", title: title, detail: "\(tab.cols) × \(tab.rows)", isActive: status == .connected)
            card.addAction(
                UIAction { [weak self] _ in self?.open(tab.session, title: title) }, for: .primaryActionTriggered)
            card.addInteraction(UIContextMenuInteraction(delegate: self))
            card.tag = Int(truncatingIfNeeded: tab.session)
            stack.addArrangedSubview(card)
        }
        if status == .connected {
            let newTab = UIButton.outlined(
                String(localized: "New Tab"), symbol: "plus", action: UIAction { [weak self] _ in self?.openNewTab() })
            newTab.isEnabled = !isOpeningTab
            stack.addArrangedSubview(newTab)
            if tabs.isEmpty {
                stack.addArrangedSubview(noteLabel(String(localized: "No tabs are open on \(computer.name).")))
            }
        }
        let version = versionLabel()
        stack.addArrangedSubview(version)
        stack.setCustomSpacing(18, after: stack.arrangedSubviews[max(0, stack.arrangedSubviews.count - 2)])
    }

    /// What is wrong while the computer cannot be reached; the app keeps trying by itself.
    private func statusCard(_ status: RemoteConnection.Status) -> UIView {
        let text: String
        let symbol: String
        switch status {
        case .connecting:
            text = String(localized: "Connecting to \(computer.name)…")
            symbol = "antenna.radiowaves.left.and.right"
        case .disconnected:
            text = String(
                localized:
                    "\(computer.name) cannot be reached right now: trying again. Check that Tailscale is on here and that the computer is awake."
            )
            symbol = "wifi.exclamationmark"
        case .failed(let reason):
            text = reason
            symbol = "exclamationmark.triangle"
        case .connected:
            text = ""
            symbol = "checkmark"
        }
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.tintColor = status == .connecting ? .secondaryLabel : .systemOrange
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.numberOfLines = 0
        let row = UIStackView(arrangedSubviews: [icon, label])
        row.spacing = 12
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)
        row.backgroundColor = Palette.panel
        row.layer.cornerRadius = Palette.cardRadius
        row.layer.cornerCurve = .continuous
        if status == .connecting {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            row.addArrangedSubview(spinner)
        }
        return row
    }

    private func openNewTab() {
        isOpeningTab = true
        reload()
        // The phone's grid comes once the terminal is laid out; until then a common size.
        connection.openTab(cols: 80, rows: 24) { [weak self] session in
            guard let self else { return }
            self.isOpeningTab = false
            self.reload()
            self.open(session, title: String(localized: "Shell"))
        }
    }

    private func open(_ session: UInt64, title: String) {
        // One terminal at a time on a phone, as v1: another opened replaces it.
        if let top = navigationController?.topViewController as? TerminalViewController, top.session == session {
            return
        }
        navigationController?.pushViewController(
            TerminalViewController(computer: computer, connection: connection, session: session, title: title),
            animated: true)
    }

    fileprivate func confirmClose(_ session: UInt64, from view: UIView) {
        let tab = connection.tabs.first { $0.session == session }
        let name = tab.map { $0.title.isEmpty ? String(localized: "Shell") : $0.title } ?? String(localized: "this tab")
        let sheet = UIAlertController(
            title: String(localized: "Close \(name)?"),
            message: String(localized: "Its program ends on \(computer.name)."), preferredStyle: .actionSheet)
        sheet.addAction(
            UIAlertAction(title: String(localized: "Close Tab"), style: .destructive) { [weak self] _ in
                self?.connection.closeTab(session)
            })
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        sheet.popoverPresentationController?.sourceView = view
        present(sheet, animated: true)
    }
}

extension TabsViewController: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let view = interaction.view else { return nil }
        let session = UInt64(truncatingIfNeeded: view.tag)
        return UIContextMenuConfiguration(actionProvider: { [weak self, weak view] _ in
            UIMenu(children: [
                UIAction(
                    title: String(localized: "Close Tab…"), image: UIImage(systemName: "xmark.circle"),
                    attributes: .destructive
                ) { _ in
                    guard let self, let view else { return }
                    self.confirmClose(session, from: view)
                }
            ])
        })
    }
}
