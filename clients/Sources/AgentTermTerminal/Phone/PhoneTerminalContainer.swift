#if os(iOS)
import AgentTermProtocol
import UIKit

/// Lays the terminal out in the room above the key bar.
///
/// Normally the terminal fills it, and its size decides the grid. While
/// the Mac drives the session the grid is the Mac's, far larger than a phone
/// screen. Showing it at full size would leave only its top-left corner on
/// screen. Instead the whole grid is scaled down to fit, like a picture of
/// the Mac's terminal, until the user takes the session back.
public final class TerminalContainerView: UIView {
    private var controller: TerminalController?
    private var foreignSize: TermSize?
    private var leastRows = 0

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = TerminalStyle.background
        clipsToBounds = true
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("not used")
    }

    /// - Parameter leastRows: As many rows as the terminal has whatever room
    ///   is left for it, where the cursor is then in sight: while a question
    ///   is answered under it. In the seven or so that a keyboard leaves, the
    ///   agents show one choice at a time, or nothing of the question, and
    ///   the host cannot tell what its answer would be typed into (#382).
    public func show(_ controller: TerminalController, foreignSize: TermSize?, leastRows: Int = 0) {
        let terminal = controller.view
        if terminal.superview !== self {
            subviews.forEach { $0.removeFromSuperview() }
            terminal.autoresizingMask = []
            addSubview(terminal)
            self.controller = controller
            // Opening a session here means using it here, so take over its size.
            DispatchQueue.main.async { controller.claimSize() }
        }
        self.foreignSize = foreignSize
        self.leastRows = leastRows
        setNeedsLayout()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard let controller else { return }
        let terminal = controller.view
        // Geometry is set through bounds and center, which stay meaningful
        // under a transform. `frame` does not.
        terminal.transform = .identity

        guard foreignSize != nil else {
            let room = CGSize(width: bounds.width, height: max(bounds.height, controller.height(ofRows: leastRows)))
            guard controller.mayFill(room) else { return place(controller, size: PhoneTerminalView.size(ofGrid: controller.gridPixelSize)) }
            return place(controller, size: room)
        }

        controller.containerResized(to: bounds.size)
        let grid = controller.gridPixelSize
        guard grid.width > 0, grid.height > 0 else { return }
        let scale = min(1, bounds.width / grid.width, bounds.height / grid.height)
        terminal.bounds = CGRect(origin: terminal.bounds.origin, size: PhoneTerminalView.size(ofGrid: grid))
        // Centered across, against the top: a terminal reads from the top.
        terminal.center = CGPoint(x: bounds.midX, y: grid.height * scale / 2)
        terminal.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    /// Until the session has the size that fits here, the terminal keeps the
    /// session's; and it can be higher than the room there is. It is seen from
    /// the top, and moved up only as far as the cursor needs.
    private func place(_ controller: TerminalController, size: CGSize) {
        let terminal = controller.view
        terminal.bounds = CGRect(origin: terminal.bounds.origin, size: size)
        let above = max(0, min(size.height, terminal.cursorBottom ?? size.height) - bounds.height)
        terminal.center = CGPoint(x: size.width / 2, y: size.height / 2 - above)
    }
}
#endif
