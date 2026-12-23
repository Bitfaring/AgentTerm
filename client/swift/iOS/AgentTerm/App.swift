import AgentTermKit
import SwiftUI

@main
struct AgentTermApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView(model: .shared)
                .onOpenURL { PhoneModel.shared.asked(toPair: $0.absoluteString) }
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .active: PhoneModel.shared.came()
            case .background: PhoneModel.shared.left()
            default: break
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // Before the app has a screen: iOS may start it only to hear an answer.
        PhoneModel.shared.start()
        Notices.shared.start()
        return true
    }
}

struct RootView: View {
    @Bindable var model: PhoneModel

    var body: some View {
        NavigationStack(path: Binding(get: { model.path }, set: { model.go(to: $0) })) {
            ComputersScreen(model: model)
                .navigationDestination(for: Spot.self) { spot in
                    switch spot {
                    case .computer: ComputerScreen(model: model)
                    case .terminal: TerminalScreen(model: model)
                    case .page(let view): PageScreen(model: model, view: view)
                    }
                }
        }
        .sheet(item: $model.sheet) { sheet in
            NavigationStack {
                switch sheet {
                case .options: OptionsScreen(model: model)
                case .folders: FoldersScreen(model: model)
                case .scanner: ScannerScreen { model.pair($0) }
                }
            }
            .modifier(Look())
        }
        .alert(
            model.linkToPair?.name ?? "", isPresented: isThere(\.linkToPair), presenting: model.linkToPair
        ) { asked in
            Button(Words.add) { model.pair(asked.link) }
            Button(Words.cancel, role: .cancel) {}
        } message: { _ in
            Text(Words.pairWarning)
        }
        .alert(
            Words.app, isPresented: Binding(get: { model.said != nil }, set: { if !$0 { model.wasRead() } }),
            presenting: model.said
        ) { _ in
            Button(Words.ok, action: model.wasRead)
        } message: {
            Text($0)
        }
        .modifier(Look())
    }

    private func isThere<T>(_ what: ReferenceWritableKeyPath<PhoneModel, T?>) -> Binding<Bool> {
        Binding(get: { model[keyPath: what] != nil }, set: { if !$0 { model[keyPath: what] = nil } })
    }
}

private struct Look: ViewModifier {
    func body(content: Content) -> some View {
        content.tint(Theme.blue).foregroundStyle(Theme.text).preferredColorScheme(.dark)
    }
}
