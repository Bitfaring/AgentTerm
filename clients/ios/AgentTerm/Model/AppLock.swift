import Foundation
import LocalAuthentication

/// Whether the app asks for Face ID before it shows anything, and whether it
/// has to now. Off until the user turns it on.
///
/// It is for the iPhone in someone else's hand while it is unlocked: what is
/// in the app is seen by, and typed from, nobody but who can unlock the
/// iPhone. It locks each time the app leaves the screen.
@MainActor
final class AppLock: ObservableObject {
    /// Why it did not open, in words; nil when the user chose not to.
    enum Outcome: Equatable {
        case opened
        case refused(String?)
    }

    /// How it asks and where the switch is kept: others in a test.
    struct Means {
        /// Why this device cannot ask, in words.
        var missing: () -> String?
        /// Face ID or Touch ID, and the passcode when that does not do.
        var ask: (_ why: String) async -> Outcome
        var isOn: () -> Bool
        /// False when it could not be kept.
        var keep: (Bool) -> Bool
    }

    @Published private(set) var isOn: Bool
    /// Nothing is shown until the user opens it.
    @Published private(set) var isLocked: Bool
    /// The app is not in front: iOS takes its picture for the app switcher.
    @Published private(set) var isAway = false
    /// Why it did not open, or the switch did not change.
    @Published private(set) var problem: String?
    private var isAsking = false
    /// Face ID is asked for once by itself each time the app comes back;
    /// after that by the button, or a refusal would bring it up forever.
    private var asksByItself = true
    /// Counts the times the app was left: what was asked for before counts
    /// for nothing after.
    private var timesLeft = 0
    private var waiting: [() -> Void] = []
    private let means: Means

    init(_ means: Means) {
        self.means = means
        let isOn = means.isOn()
        self.isOn = isOn
        isLocked = isOn
    }

    /// Nothing of the app is to be seen.
    var hides: Bool { isLocked || (isOn && isAway && !isAsking) }

    var missing: String? { means.missing() }

    /// The app is not in front, its screen still seen: behind Control
    /// Center, in the app switcher, under iOS's own question.
    func resigned() { isAway = true }

    /// The app left the screen.
    func left() {
        isAway = true
        timesLeft += 1
        asksByItself = true
        problem = nil
        if isOn { isLocked = true }
    }

    /// The app is in front.
    func cameBack() {
        isAway = false
        // Started before the iPhone was first unlocked, it could not tell.
        if isLocked, !means.isOn() { (isOn, isLocked) = (false, false) }
        guard isLocked, asksByItself, !isAsking else { return }
        Task { await unlock() }
    }

    func unlock() async {
        guard isLocked, !isAsking else { return }
        asksByItself = false
        guard await opens(LockWords.why) else { return }
        isLocked = false
        let actions = waiting
        waiting = []
        for action in actions { action() }
    }

    /// Turned on or off by who can unlock the iPhone, and nobody else.
    func turn(_ on: Bool) async {
        guard on != isOn, !isAsking, await opens(on ? LockWords.whyOn : LockWords.whyOff) else { return }
        guard means.keep(on) else { return problem = LockWords.notKept }
        isOn = on
    }

    private func opens(_ why: String) async -> Bool {
        if let missing = means.missing() {
            problem = missing
            return false
        }
        problem = nil
        isAsking = true
        let asked = timesLeft
        let outcome = await means.ask(why)
        isAsking = false
        // The app was left meanwhile: it is asked anew.
        guard asked == timesLeft else { return false }
        if case .refused(let words) = outcome { problem = words }
        return outcome == .opened
    }

    /// Does what reaches a computer once the app is open: at once, or when
    /// the user has opened it.
    func whenOpen(_ action: @escaping () -> Void) {
        if isLocked { waiting.append(action) } else { action() }
    }

    /// Something waits for the app to be opened.
    var holdsSomething: Bool { !waiting.isEmpty }
}

extension AppLock.Means {
    /// The device's own, the switch in the Keychain (`AppLockSwitch`).
    static let device = AppLock.Means(
        missing: {
            var error: NSError?
            guard !LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return nil }
            return error?.code == LAError.passcodeNotSet.rawValue ? LockWords.noPasscode(on: ThisDevice.name) : error?.localizedDescription ?? LockWords.noPasscode(on: ThisDevice.name)
        },
        ask: { why in
            do {
                return try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: why) ? .opened : .refused(nil)
            } catch {
                let chosen: [LAError.Code] = [.userCancel, .systemCancel, .appCancel]
                return .refused((error as? LAError).map { chosen.contains($0.code) } == true ? nil : error.localizedDescription)
            }
        }, isOn: AppLockSwitch.isOn, keep: AppLockSwitch.keep)

    /// What the device asks with first: "Face ID".
    static var method: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        default: return "Passcode"
        }
    }
}

/// The words of the lock.
enum LockWords {
    static let title = "App Lock"
    static func require(_ method: String) -> String { "Require \(method)" }
    static let locked = "AgentTerm is locked"
    static let unlock = "Unlock"
    static let why = "Open AgentTerm."
    static let whyOn = "Turn on App Lock."
    static let whyOff = "Turn off App Lock."
    static let notKept = "App Lock could not be changed: the Keychain did not take it. Try again."
    static func noPasscode(on device: String) -> String { "This \(device) has no passcode. Set one in the \(device)'s Settings to use App Lock." }
    static let detail = "AgentTerm asks each time you open it, and shows nothing in the app switcher. Your passcode works when Face ID or Touch ID does not."
    static let outside =
        "Allow, Deny and a reply in a notification open AgentTerm first, and are sent once you unlock it. Siri and Shortcuts do not send to an agent while it is locked. Notifications, widgets and the Live Activity show what they did before. Your Apple Watch has a lock of its own, and answers as before."
    static let siri = "AgentTerm is locked. Open it on your iPhone and unlock it, then send again."
    static let waits = "Your answer is sent once you unlock it."
    static let heldTitle = "Not sent yet"
    static let held = "AgentTerm is locked. Open it and unlock it to send your answer."
}
