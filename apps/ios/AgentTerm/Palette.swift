import UIKit

/// The app's colours, dark as v1's: the terminal's own background is the canvas, so the screens
/// around a terminal read as one with it.
enum Palette {
    static let canvas = UIColor(red: 0.075, green: 0.078, blue: 0.098, alpha: 1)
    static let panel = UIColor(red: 0.098, green: 0.102, blue: 0.125, alpha: 1)
    static let raised = UIColor.white.withAlphaComponent(0.07)
    static let hairline = UIColor.white.withAlphaComponent(0.09)
    static let tint = UIColor(red: 0.45, green: 0.62, blue: 0.98, alpha: 1)
    static let danger = UIColor(red: 0.96, green: 0.45, blue: 0.47, alpha: 1)

    /// The terminal's colours, as `at_remote_view_set_colors` takes them.
    static let terminalForeground: UInt32 = 0xDBDEE6
    static let terminalBackground: UInt32 = 0x131419
    static let terminalCursor: UInt32 = 0xA6A6A6

    static let cardRadius: CGFloat = 14
}

/// The app's version, shown under the lists as v1 shows it.
enum AppVersion {
    static var label: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        return "AgentTerm \(version)"
    }
}

/// A row of a list: a rounded panel that highlights while touched.
final class CardControl: UIControl {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Palette.panel
        layer.cornerRadius = Palette.cardRadius
        layer.cornerCurve = .continuous
        // A plain UIControl sends no primary action of its own (UIButton does): a tap on the card
        // is turned into one, which is what its owners listen for.
        addAction(UIAction { [weak self] _ in self?.sendActions(for: .primaryActionTriggered) }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// VoiceOver's double tap opens the card as a tap does.
    override func accessibilityActivate() -> Bool {
        sendActions(for: .primaryActionTriggered)
        return true
    }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? Palette.panel.withAlphaComponent(0.6) : Palette.panel }
    }

    /// An icon, a title and a detail line, with a chevron: a computer, a tab.
    static func row(symbol: String, title: String, detail: String, isActive: Bool) -> CardControl {
        let card = CardControl()
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)
        icon.tintColor = isActive ? Palette.tint : .secondaryLabel
        icon.contentMode = .center
        icon.widthAnchor.constraint(equalToConstant: 34).isActive = true
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textColor = .label
        let detailLabel = UILabel()
        detailLabel.text = detail
        detailLabel.font = .preferredFont(forTextStyle: .footnote)
        detailLabel.textColor = .secondaryLabel
        let texts = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        texts.axis = .vertical
        texts.spacing = 3
        let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
        chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        chevron.tintColor = .tertiaryLabel
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [icon, texts, chevron])
        row.spacing = 14
        row.alignment = .center
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
        ])
        card.accessibilityLabel = title
        card.accessibilityValue = detail
        card.accessibilityTraits = .button
        card.isAccessibilityElement = true
        return card
    }
}

extension UIButton {
    /// "Pair Another Computer…", "New Tab": an outlined button the width of the list.
    static func outlined(_ title: String, symbol: String, action: UIAction) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.image = UIImage(systemName: symbol)
        configuration.imagePadding = 8
        configuration.baseForegroundColor = Palette.tint
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.preferredFont(forTextStyle: .subheadline).withWeight(.medium)
            return attributes
        }
        let button = UIButton(configuration: configuration, primaryAction: action)
        button.layer.cornerRadius = Palette.cardRadius
        button.layer.cornerCurve = .continuous
        button.layer.borderWidth = 1
        button.layer.borderColor = Palette.hairline.cgColor
        return button
    }
}

extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}

/// A list of cards that scrolls, as v1's screens are: a stack inside a scroll view, on the canvas.
class CardListViewController: UIViewController {
    let stack = UIStackView()
    let scrollView = UIScrollView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Palette.canvas
        scrollView.alwaysBounceVertical = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        let content = scrollView.contentLayoutGuide
        let frame = scrollView.frameLayoutGuide
        // Readable on an iPad: the list keeps a phone's width in the middle.
        let width = stack.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -32)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
            stack.centerXAnchor.constraint(equalTo: frame.centerXAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
            stack.widthAnchor.constraint(lessThanOrEqualTo: frame.widthAnchor, constant: -32),
            width,
        ])
    }

    /// The version line at the end of a list.
    func versionLabel() -> UILabel {
        let label = UILabel()
        label.text = AppVersion.label
        label.font = .preferredFont(forTextStyle: .caption2)
        label.textColor = .tertiaryLabel
        label.textAlignment = .center
        return label
    }

    /// A short note under a list, in the secondary colour.
    func noteLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        return label
    }
}
