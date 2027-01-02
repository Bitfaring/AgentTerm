import Combine
import SwiftUI
import UIKit

/// What is seen of the app while it is locked, and in the app switcher.
private struct LockScreen: View {
    @ObservedObject var lock: AppLock

    var body: some View {
        VStack(spacing: 16) {
            // Above the middle, where iOS's own Face ID comes up, and Unlock
            // under it.
            Spacer()
            Image(systemName: "faceid").font(.system(size: 54)).foregroundStyle(Palette.tint)
            Text(LockWords.locked).font(.title2.weight(.semibold))
            Spacer()
            Spacer()
            Spacer()
            if let problem = lock.problem {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("lock-problem")
            } else if lock.holdsSomething {
                Text(LockWords.waits).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Button(LockWords.unlock) { Task { await lock.unlock() } }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                // In the app switcher there is nothing to press.
                .opacity(lock.isLocked ? 1 : 0)
                .accessibilityIdentifier("unlock")
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.canvas.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(Palette.tint)
    }
}

/// Puts the lock's screen over everything the app shows: its sheets and
/// alerts too, which nothing of the app's own screen can be over. So it is a
/// window of its own.
@MainActor
final class LockWindow {
    static let shared = LockWindow()
    private let lock = PhoneModel.shared.lock
    private var window: UIWindow?
    /// Takes the keys of a keyboard again once the app is open.
    private weak var before: UIWindow?
    private var watches: Set<AnyCancellable> = []

    /// Called once, as the app's screen is made.
    func start() {
        guard watches.isEmpty else { return }
        let center = NotificationCenter.default
        let on = { (name: Notification.Name, act: @escaping (AppLock) -> Void) in
            center.publisher(for: name).sink { [lock = self.lock] _ in MainActor.assumeIsolated { act(lock) } }.store(in: &self.watches)
        }
        on(UIApplication.willResignActiveNotification) { $0.resigned() }
        on(UIApplication.didEnterBackgroundNotification) { $0.left() }
        on(UIApplication.didBecomeActiveNotification) { $0.cameBack() }
        // After the change, and before iOS takes the app's picture.
        lock.objectWillChange.sink { [weak self] in
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { self?.follow() } }
        }.store(in: &watches)
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification, UIScene.didActivateNotification] {
            center.publisher(for: name).sink { [weak self] _ in MainActor.assumeIsolated { self?.follow() } }.store(in: &watches)
        }
        follow()
        // It was in front before this was called, which nothing says again.
        if UIApplication.shared.applicationState == .active { lock.cameBack() }
    }

    private func follow() {
        guard lock.hides else {
            guard let window, !window.isHidden else { return }
            window.isHidden = true
            for other in others { other.accessibilityElementsHidden = false }
            before?.makeKey()
            return
        }
        guard let scene = UIApplication.shared.connectedScenes.lazy.compactMap({ $0 as? UIWindowScene }).first else { return }
        if window == nil {
            let made = UIWindow(windowScene: scene)
            made.windowLevel = .alert + 1
            made.rootViewController = UIHostingController(rootView: LockScreen(lock: lock))
            window = made
        }
        guard let window else { return }
        if window.isHidden { before = scene.keyWindow === window ? before : scene.keyWindow }
        window.isHidden = false
        for other in others { other.accessibilityElementsHidden = true }
        // Only once it is locked: a look at Control Center leaves the
        // keyboard and what is written as they were.
        guard lock.isLocked, !window.isKeyWindow else { return }
        before?.endEditing(true)
        window.makeKey()
    }

    private var others: [UIWindow] { window?.windowScene?.windows.filter { $0 !== window } ?? [] }
}

/// Settings > App Lock.
struct AppLockSettingsScreen: View {
    @ObservedObject var lock: AppLock

    var body: some View {
        Form {
            Section {
                Toggle(LockWords.require(AppLock.Means.method), isOn: Binding(get: { lock.isOn }, set: { on in Task { await lock.turn(on) } }))
                    // On, it can be turned off once the passcode is back.
                    .disabled(lock.missing != nil && !lock.isOn)
                    .accessibilityIdentifier("app-lock")
            } footer: {
                VStack(alignment: .leading, spacing: 10) {
                    if let problem = lock.missing ?? lock.problem {
                        Text(problem).foregroundStyle(.orange).accessibilityIdentifier("app-lock-problem")
                    }
                    Text(LockWords.detail)
                    Text(LockWords.outside)
                }
            }
        }
        .navigationTitle(LockWords.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
