import AgentTermProtocol
import AppKit

/// What stopped, or is not as it should be, over the middle of the window
/// and in its flow, until it is dismissed or right again.
final class BannerStack: Ground {
    private let model: AppModel
    private let questions: WindowQuestions
    private var banners: [Banner] = []

    init(model: AppModel, questions: WindowQuestions) {
        self.model = model
        self.questions = questions
        super.init()
        update()
    }

    var height: CGFloat { banners.reduce(0) { $0 + $1.height(in: bounds.width) } }

    func update() {
        let says = (aboutTheHost.map { [$0] } ?? []) + model.failures.map(failure)
        guard says != banners.map(\.says) else { return }
        banners.forEach { $0.removeFromSuperview() }
        banners = says.map(Banner.init)
        banners.forEach(addSubview)
        needsLayout = true
        superview?.needsLayout = true
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for banner in banners {
            let height = banner.height(in: bounds.width)
            banner.frame = NSRect(x: 0, y: y, width: bounds.width, height: height)
            y += height
        }
    }

    // MARK: The host that is running

    private var aboutTheHost: Banner.Says? {
        switch model.host.other {
        case .otherCopysHost(let path): return otherCopy(path)
        // The program on the app's port is not an AgentTerm host (#204):
        // said by its name, with nothing that would stop it.
        case .otherProgram(let name, let port):
            return .init(symbol: "exclamationmark.triangle.fill", color: .systemYellow, title: PortWords.inUse(port: port, by: name), detail: PortWords.inUseDetail, id: "port-in-use")
        default: break
        }
        // One that speaks another version of the protocol than this app: most
        // often the old host, still running after the app was updated. Or the
        // same protocol, another build of the host (#121).
        if model.hostMatch != .same { return version(model.hostMatch, nil) }
        return model.otherBuildOfHost.map { version($0.match, $0) }
    }

    private func version(_ match: ProtocolMatch, _ build: AppModel.OtherBuildOfHost?) -> Banner.Says {
        var says = Banner.Says(symbol: "exclamationmark.triangle.fill", color: .systemYellow, title: "", detail: "")
        if let remote = model.remote, build == nil {
            // Another Mac's: the words the iPhone says of it. Its host is
            // restarted on that Mac, by its own app.
            says.title = StateWords.versionTitle(match, mac: remote.name)
            says.detail = StateWords.versionDetail(match, mac: remote.name)
            return says
        }
        if let build {
            if let release = build.release, release != "dev", match != .same {
                says.title = "The host that is running is from AgentTerm \(release), \(match == .hostOlder ? "older" : "newer") than this app."
            } else {
                says.title = "The host that is running was built from other sources than this app's."
            }
        } else {
            says.title = "The host that is running is from \(match == .hostOlder ? "an older" : "a newer") version of AgentTerm."
        }
        switch (build != nil, match) {
        case (true, .same): says.detail = "Restart it to use the host this app comes with."
        case (true, .hostOlder): says.detail = "It kept running when the app was updated. Restart it to use this version's host."
        case (false, .hostOlder): says.detail = "It kept running when the app was updated. Some things will not work until it is restarted."
        default: says.detail = "Update this app, or restart the host to use this app's own. Some things will not work until then."
        }
        guard !model.isRemote else { return says }
        says.button = "Restart Host…"
        says.press = { [weak self] in
            self?.askToRestart("Restart the host?", "The running host is stopped and this app's own is started. Whatever runs in its sessions stops.") { $0.restartHost() }
        }
        return says
    }

    /// The host in use belongs to another copy of the app.
    private func otherCopy(_ path: String) -> Banner.Says {
        .init(
            symbol: "exclamationmark.triangle.fill", color: .systemYellow, title: "These sessions are held by the host of another copy of AgentTerm.",
            detail: (path as NSString).abbreviatingWithTildeInPath + ". It may be another version, and things may not work as they should.", button: "Use This App's Host…", isPath: true
        ) { [weak self] in
            self?.askToRestart("Restart the host with this app's own?", "The other host is stopped and this app's own is started. Whatever runs in its sessions stops.") {
                $0.replaceOtherHost()
            }
        }
    }

    private func askToRestart(_ question: String, _ detail: String, _ restart: @escaping (AppModel) -> Void) {
        let count = model.sessions.count
        questions.ask(count == 0 ? question : "Restart the host and end \(count) \(count == 1 ? "session" : "sessions")?", detail, "Restart Host") { [model] in
            if $0 { restart(model) }
        }
    }

    /// A part of AgentTerm that stopped without being asked to: which part,
    /// what ended with it, and whether it was started again.
    private func failure(_ failure: PartFailure) -> Banner.Says {
        .init(
            symbol: "exclamationmark.octagon.fill", color: .systemOrange, title: failure.headline(on: model.remote?.name), detail: failure.details, button: "Dismiss",
            help: "Seen: no longer shown here or on the other devices"
        ) { [model] in model.dismiss(failure) }
    }
}

private final class Banner: Ground {
    struct Says: Equatable {
        var symbol: String
        var color: NSColor
        var title: String
        var detail: String
        var id = ""
        var button: String?
        var help: String?
        /// Its detail on one line, cut in the middle; else on two.
        var isPath = false
        var press: (() -> Void)?

        static func == (one: Says, other: Says) -> Bool {
            one.title == other.title && one.detail == other.detail && one.button == other.button && one.id == other.id && one.symbol == other.symbol
        }
    }

    let says: Says
    private let icon = NSImageView()
    private let title: NSTextField
    private let detail: NSTextField
    private let button = PushButton(title: "", target: nil, action: nil)

    init(_ says: Says) {
        self.says = says
        title = label(says.title, .systemFont(ofSize: 12, weight: .medium), lines: 0)
        detail = label(says.detail, .systemFont(ofSize: 11), .secondaryLabelColor, lines: says.isPath ? 1 : 2)
        super.init(says.color.withAlphaComponent(0.12))
        detail.cell?.truncatesLastVisibleLine = true
        if says.isPath { detail.lineBreakMode = .byTruncatingMiddle }
        icon.image = Symbols.image(says.symbol, 13, .regular, says.color)
        button.title = says.button ?? ""
        button.isHidden = says.button == nil
        button.controlSize = .small
        button.toolTip = says.help
        button.target = self
        button.action = #selector(pressed)
        for view in [icon, title, detail, button] { addSubview(view) }
        if !says.id.isEmpty {
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityIdentifier(says.id)
        }
    }

    @objc private func pressed() { says.press?() }

    private var textX: CGFloat { 12 + (icon.image?.size.width ?? 0) + 10 - labelInset }

    private func textWidth(in width: CGFloat) -> CGFloat { max(40, width - textX - 12 - (button.isHidden ? 0 : button.shownSize.width + 18)) }

    private func height(_ text: NSTextField, _ width: CGFloat) -> CGFloat {
        (text.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height ?? 0).rounded(.up)
    }

    func height(in width: CGFloat) -> CGFloat {
        let text = textWidth(in: width)
        return 16 + height(title, text) + 2 + min(height(detail, text), 28)
    }

    override func layout() {
        super.layout()
        let width = textWidth(in: bounds.width), upper = height(title, width)
        title.frame = NSRect(x: textX, y: 8, width: width, height: upper)
        detail.frame = NSRect(x: textX, y: 10 + upper, width: width, height: min(height(detail, width), 28))
        let image = icon.image?.size ?? .zero, size = button.shownSize
        icon.frame = NSRect(x: 12, y: (bounds.height - image.height) / 2, width: image.width, height: image.height)
        button.frame = button.frame(forAlignmentRect: NSRect(x: bounds.width - 12 - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height))
    }
}
