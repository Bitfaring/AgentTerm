import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication, configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        UISceneConfiguration(name: "Default", sessionRole: session.role)
    }
}

/// One window: the paired computers, then a computer's tabs, then a terminal. Dark, as v1.
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let computers = ComputersViewController()

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        window.tintColor = Palette.tint
        let navigation = UINavigationController(rootViewController: computers)
        navigation.navigationBar.prefersLargeTitles = true
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = Palette.canvas
        appearance.shadowColor = .clear
        appearance.titleTextAttributes = [.foregroundColor: UIColor.white]
        appearance.largeTitleTextAttributes = [.foregroundColor: UIColor.white]
        navigation.navigationBar.standardAppearance = appearance
        navigation.navigationBar.scrollEdgeAppearance = appearance
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        self.window = window
        _ = computers.view
        if let url = options.urlContexts.first?.url, let request = PairingRequest(link: url.absoluteString) {
            // Opened by a pairing link (the camera, Messages, a browser).
            computers.pair(with: request)
        } else if PairedComputers.shared.all.isEmpty {
            computers.showPairing()
        } else {
            computers.openLastComputer()
        }
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        guard let url = contexts.first?.url, let request = PairingRequest(link: url.absoluteString) else { return }
        computers.navigationController?.popToRootViewController(animated: false)
        computers.pair(with: request)
    }
}
