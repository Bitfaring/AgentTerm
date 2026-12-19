import UIKit

/// The computers this device is paired with, as v1's Macs screen: one card each, then pairing
/// another. Picking one goes into its tabs.
@MainActor
final class ComputersViewController: CardListViewController {
    private var observer: NSObjectProtocol?
    private static let lastComputerKey = "lastComputer"

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Computers")
        navigationItem.largeTitleDisplayMode = .always
        observer = NotificationCenter.default.addObserver(
            forName: RemoteConnection.didChange, object: nil, queue: .main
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

    func reload() {
        let computers = PairedComputers.shared.all.sorted(by: {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        })
        let now = computers.map { "\($0.id) \($0.name) \(detail(for: $0))" }
        guard now != shown else { return }
        shown = now
        for view in stack.arrangedSubviews { view.removeFromSuperview() }
        for computer in computers {
            stack.addArrangedSubview(card(for: computer))
        }
        let pair = UIButton.outlined(
            String(localized: "Pair Another Computer…"), symbol: "plus",
            action: UIAction { [weak self] _ in self?.showPairing() })
        stack.addArrangedSubview(pair)
        stack.setCustomSpacing(18, after: pair)
        stack.addArrangedSubview(versionLabel())
    }

    private func detail(for computer: PairedComputer) -> String {
        let connection = PairedComputers.shared.existingConnection(to: computer)
        switch connection?.status {
        case .connected?:
            switch connection?.tabs.count ?? 0 {
            case 0: return String(localized: "Connected")
            case 1: return String(localized: "Connected · 1 tab")
            case let count: return String(localized: "Connected · \(count) tabs")
            }
        case .connecting?: return String(localized: "Connecting…")
        case .disconnected?: return String(localized: "Not reachable right now")
        case .failed(let reason)?: return reason
        case nil: return computer.address
        }
    }

    private func card(for computer: PairedComputer) -> UIView {
        let connection = PairedComputers.shared.existingConnection(to: computer)
        let detail = detail(for: computer)
        let card = CardControl.row(
            symbol: "desktopcomputer", title: computer.name, detail: detail,
            isActive: connection?.status == .connected)
        card.addAction(UIAction { [weak self] _ in self?.open(computer, animated: true) }, for: .primaryActionTriggered)
        card.addInteraction(UIContextMenuInteraction(delegate: ForgetMenu.shared))
        card.accessibilityIdentifier = computer.id
        return card
    }

    func open(_ computer: PairedComputer, animated: Bool) {
        guard let connection = PairedComputers.shared.connection(to: computer) else {
            let alert = UIAlertController(
                title: String(localized: "Pair Again"),
                message: String(localized: "This device no longer has the key for \(computer.name)."),
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
            present(alert, animated: true)
            return
        }
        UserDefaults.standard.set(computer.id, forKey: Self.lastComputerKey)
        navigationController?.pushViewController(
            TabsViewController(computer: computer, connection: connection), animated: animated)
    }

    /// Opens straight into the computer used last, as v1 opens into its Mac; Back leads here.
    func openLastComputer() {
        guard let id = UserDefaults.standard.string(forKey: Self.lastComputerKey),
            let computer = PairedComputers.shared.all.first(where: { $0.id == id })
        else { return }
        open(computer, animated: false)
    }

    // MARK: - Pairing

    func showPairing() {
        let isFirst = PairedComputers.shared.all.isEmpty
        let pairing = PairViewController(addingAnother: !isFirst) { [weak self] computer in
            guard let self else { return }
            self.dismiss(animated: true) {
                self.reload()
                self.navigationController?.popToRootViewController(animated: false)
                self.open(computer, animated: true)
            }
        }
        let navigation = UINavigationController(rootViewController: pairing)
        navigation.overrideUserInterfaceStyle = .dark
        // The first time there is nothing behind it: the whole screen, as v1's first screen.
        if isFirst {
            navigation.modalPresentationStyle = .fullScreen
        }
        present(navigation, animated: !isFirst)
    }

    /// A pairing link opened from elsewhere (the camera, Messages, a browser).
    func pair(with request: PairingRequest) {
        if let navigation = presentedViewController as? UINavigationController,
            let pairing = navigation.viewControllers.first as? PairViewController
        {
            pairing.pair(request)
            return
        }
        showPairing()
        if let navigation = presentedViewController as? UINavigationController,
            let pairing = navigation.viewControllers.first as? PairViewController
        {
            pairing.pair(request)
        }
    }

    fileprivate func confirmForget(_ id: String) {
        guard let computer = PairedComputers.shared.all.first(where: { $0.id == id }) else { return }
        let sheet = UIAlertController(
            title: String(localized: "Forget \(computer.name)?"),
            message: String(
                localized: "Its tabs keep running on \(computer.name). To connect again you pair with it once more."),
            preferredStyle: .actionSheet)
        sheet.addAction(
            UIAlertAction(title: String(localized: "Forget"), style: .destructive) { [weak self] _ in
                PairedComputers.shared.forget(computer)
                self?.reload()
            })
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        if let card = stack.arrangedSubviews.first(where: { $0.accessibilityIdentifier == id }) {
            sheet.popoverPresentationController?.sourceView = card
        }
        present(sheet, animated: true)
    }
}

/// "Forget This Computer", on a long press of its card.
@MainActor
private final class ForgetMenu: NSObject, UIContextMenuInteractionDelegate {
    static let shared = ForgetMenu()

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let id = interaction.view?.accessibilityIdentifier else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in
            UIMenu(children: [
                UIAction(
                    title: String(localized: "Forget This Computer"), image: UIImage(systemName: "xmark.circle"),
                    attributes: .destructive
                ) { _ in
                    var responder: UIResponder? = interaction.view
                    while let next = responder, !(next is ComputersViewController) { responder = next.next }
                    (responder as? ComputersViewController)?.confirmForget(id)
                }
            ])
        })
    }
}
