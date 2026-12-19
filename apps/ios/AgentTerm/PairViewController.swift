import UIKit
import VisionKit

/// Pairing with a computer, as v1's pair screen: what is needed, three steps, then scanning the
/// code the computer shows, or a pairing link instead.
@MainActor
final class PairViewController: UIViewController, DataScannerViewControllerDelegate {
    private let addingAnother: Bool
    private let onPaired: (PairedComputer) -> Void
    private let messageLabel = UILabel()
    private let progress = UIStackView()
    private let scanButton = UIButton(configuration: .filled())
    private var pairing: RemoteConnection?
    private weak var scanner: DataScannerViewController?
    private static let tailscaleAppStore = URL(string: "https://apps.apple.com/app/tailscale/id1470499037")

    private var canScan: Bool { DataScannerViewController.isSupported }

    init(addingAnother: Bool, onPaired: @escaping (PairedComputer) -> Void) {
        self.addingAnother = addingAnother
        self.onPaired = onPaired
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Palette.canvas
        if addingAnother {
            navigationItem.leftBarButtonItem = UIBarButtonItem(
                systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.cancel() })
        }
        build()
    }

    private func build() {
        let icon = UIImageView(image: UIImage(systemName: "terminal"))
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 54, weight: .light)
        icon.tintColor = Palette.tint
        let title = UILabel()
        title.text =
            addingAnother ? String(localized: "Pair another computer") : String(localized: "Pair with your computer")
        title.font = .systemFont(ofSize: 28, weight: .bold)
        title.textAlignment = .center
        title.numberOfLines = 0
        let lead = UILabel()
        lead.text = String(
            localized: "AgentTerm on this device shows and types into the terminals of AgentTerm on your computer.")
        lead.font = .preferredFont(forTextStyle: .body)
        lead.textColor = .secondaryLabel
        lead.textAlignment = .center
        lead.numberOfLines = 0

        let needs = UILabel()
        needs.text = String(localized: "You need AgentTerm on a Mac, Windows or Linux computer, and Tailscale on both.")
        needs.font = .preferredFont(forTextStyle: .footnote)
        needs.textColor = .secondaryLabel
        needs.numberOfLines = 0
        let info = UIImageView(image: UIImage(systemName: "info.circle"))
        info.tintColor = .secondaryLabel
        info.setContentHuggingPriority(.required, for: .horizontal)
        let needsRow = UIStackView(arrangedSubviews: [info, needs])
        needsRow.spacing = 8
        needsRow.alignment = .top
        needsRow.isLayoutMarginsRelativeArrangement = true
        needsRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
        needsRow.backgroundColor = Palette.raised
        needsRow.layer.cornerRadius = 10

        var tailscale = UIButton.Configuration.bordered()
        tailscale.title = String(localized: "Get Tailscale")
        tailscale.image = UIImage(systemName: "arrow.up.forward.app")
        tailscale.imagePadding = 6
        tailscale.buttonSize = .small
        let getTailscale = UIButton(
            configuration: tailscale,
            primaryAction: UIAction { _ in
                if let url = Self.tailscaleAppStore { UIApplication.shared.open(url) }
            })
        let steps = UIStackView(arrangedSubviews: [
            step(1, String(localized: "Install AgentTerm on the computer."), action: nil),
            step(
                2,
                String(
                    localized: "Install Tailscale on this device and on the computer, signed in to the same account."),
                action: getTailscale),
            step(
                3,
                String(localized: "In AgentTerm on the computer, choose Pair a Device, then scan the code it shows."),
                action: nil),
        ])
        steps.axis = .vertical
        steps.spacing = 22

        messageLabel.font = .preferredFont(forTextStyle: .footnote)
        messageLabel.textColor = Palette.danger
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        messageLabel.isHidden = true

        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        let pairingText = UILabel()
        pairingText.text = String(localized: "Pairing with your computer…")
        pairingText.font = .preferredFont(forTextStyle: .subheadline)
        progress.addArrangedSubview(spinner)
        progress.addArrangedSubview(pairingText)
        progress.spacing = 10
        progress.isHidden = true

        var scan = UIButton.Configuration.filled()
        scan.title = String(localized: "Scan Code")
        scan.image = UIImage(systemName: "qrcode.viewfinder")
        scan.imagePadding = 8
        scan.buttonSize = .large
        scan.baseBackgroundColor = Palette.tint
        scanButton.configuration = scan
        scanButton.addAction(UIAction { [weak self] _ in self?.scan() }, for: .primaryActionTriggered)
        scanButton.isEnabled = canScan
        let linkButton = UIButton(
            configuration: .plain(),
            primaryAction: UIAction(
                title: canScan
                    ? String(localized: "Enter a pairing link instead") : String(localized: "Enter a pairing link")
            ) { [weak self] _ in self?.enterLink() })
        linkButton.tintColor = Palette.tint

        var views: [UIView] = [icon, title, lead, needsRow, steps, messageLabel, progress, scanButton, linkButton]
        if !canScan {
            let noCamera = UILabel()
            noCamera.text = String(localized: "This device has no camera for scanning.")
            noCamera.font = .preferredFont(forTextStyle: .caption1)
            noCamera.textColor = .secondaryLabel
            views.append(noCamera)
        }
        let column = UIStackView(arrangedSubviews: views)
        column.axis = .vertical
        column.alignment = .center
        column.spacing = 8
        column.setCustomSpacing(22, after: icon)
        column.setCustomSpacing(20, after: lead)
        column.setCustomSpacing(28, after: needsRow)
        column.setCustomSpacing(36, after: steps)
        column.setCustomSpacing(14, after: scanButton)
        for wide in [needsRow, steps, scanButton] {
            wide.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }

        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        column.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(column)
        let frame = scroll.frameLayoutGuide
        let content = scroll.contentLayoutGuide
        let width = column.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -56)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            column.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            column.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
            column.centerXAnchor.constraint(equalTo: frame.centerXAnchor),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
            column.widthAnchor.constraint(lessThanOrEqualTo: frame.widthAnchor, constant: -56),
            width,
        ])
    }

    private func step(_ number: Int, _ text: String, action: UIButton?) -> UIView {
        let badge = UILabel()
        badge.text = "\(number)"
        badge.font = .systemFont(ofSize: 15, weight: .bold)
        badge.textColor = Palette.tint
        badge.textAlignment = .center
        badge.backgroundColor = Palette.tint.withAlphaComponent(0.18)
        badge.layer.cornerRadius = 13
        badge.clipsToBounds = true
        badge.widthAnchor.constraint(equalToConstant: 26).isActive = true
        badge.heightAnchor.constraint(equalToConstant: 26).isActive = true
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .body)
        label.numberOfLines = 0
        let texts = UIStackView(arrangedSubviews: [label] + (action.map { [$0] } ?? []))
        texts.axis = .vertical
        texts.alignment = .leading
        texts.spacing = 10
        let row = UIStackView(arrangedSubviews: [badge, texts])
        row.spacing = 14
        row.alignment = .top
        return row
    }

    private func cancel() {
        pairing?.close()
        pairing = nil
        dismiss(animated: true)
    }

    // MARK: - Scanning and links

    private func scan() {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
            isHighlightingEnabled: true)
        scanner.delegate = self
        scanner.navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak scanner] _ in scanner?.dismiss(animated: true) })
        scanner.title = String(localized: "Scan the Pairing Code")
        self.scanner = scanner
        let navigation = UINavigationController(rootViewController: scanner)
        navigation.overrideUserInterfaceStyle = .dark
        present(navigation, animated: true) {
            do {
                try scanner.startScanning()
            } catch {
                scanner.dismiss(animated: true)
                self.show(message: String(localized: "The camera could not be used: \(error.localizedDescription)"))
            }
        }
    }

    nonisolated func dataScanner(
        _ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]
    ) {
        let texts = addedItems.compactMap { item -> String? in
            if case .barcode(let code) = item { return code.payloadStringValue }
            return nil
        }
        MainActor.assumeIsolated { self.scanned(texts) }
    }

    private func scanned(_ texts: [String]) {
        guard let request = texts.lazy.compactMap({ PairingRequest(link: $0) }).first else { return }
        scanner?.stopScanning()
        scanner?.dismiss(animated: true) { self.pair(request) }
    }

    private func enterLink() {
        let alert = UIAlertController(
            title: String(localized: "Pairing Link"),
            message: String(localized: "Paste the link from AgentTerm on your computer (Copy Pairing Link)."),
            preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "agentterm://pair?…"
            field.keyboardType = .URL
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            // A link already copied is there to start with.
            if let copied = UIPasteboard.general.hasStrings ? UIPasteboard.general.string : nil,
                PairingRequest(link: copied) != nil
            {
                field.text = copied
            }
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(
            UIAlertAction(title: String(localized: "Pair"), style: .default) { [weak self, weak alert] _ in
                guard let self else { return }
                guard let request = PairingRequest(link: alert?.textFields?.first?.text ?? "") else {
                    self.show(message: String(localized: "That is not an AgentTerm pairing link."))
                    return
                }
                self.pair(request)
            })
        present(alert, animated: true)
    }

    // MARK: - Pairing

    /// Pairs with the computer a link names; once it signs in, the computer is saved.
    func pair(_ request: PairingRequest) {
        pairing?.close()
        show(message: nil)
        guard let connection = RemoteConnection.pair(address: request.address, code: request.code) else {
            show(message: String(localized: "That address cannot be used."))
            return
        }
        pairing = connection
        setPairing(true)
        connection.onPaired = { [weak self] result in
            guard let self else { return }
            self.pairing = nil
            self.setPairing(false)
            switch result {
            case .success(let computer):
                PairedComputers.shared.adopt(connection)
                self.onPaired(computer)
            case .failure(let error):
                connection.close()
                self.show(message: String(localized: "Pairing failed: \(error.reason)"))
            }
        }
    }

    private func setPairing(_ isPairing: Bool) {
        progress.isHidden = !isPairing
        scanButton.isEnabled = canScan && !isPairing
    }

    private func show(message: String?) {
        messageLabel.text = message
        messageLabel.isHidden = message == nil
    }
}
