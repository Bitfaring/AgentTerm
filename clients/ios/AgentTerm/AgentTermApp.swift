import AgentTermFirebase
import AgentTermProtocol
import AgentTermTelemetry
import AgentTermTerminal
import StoreKit
import SwiftUI

/// The device token APNs gives the app (#66), for the Mac it is handed to.
final class PushToken: ObservableObject {
    static let shared = PushToken()
    @Published var token: String?
    /// Why iOS gave none, when it said.
    @Published var failure: String?
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// The notification center's delegate is made now, before launching is
    /// over, as iOS asks: a press on a notification that launched the app is
    /// told to it (#277).
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        _ = AgentNotifications.shared
        WatchLink.shared.start()
        OpenWaitingAgentIntent.inTheApp = { await PhoneModel.shared.openWaiting() }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushToken.shared.failure = nil
        PushToken.shared.token = deviceToken.map { String(format: "%02x", $0) }.joined()
    }

    /// A notification handled on another device, taken back (#66).
    func application(
        _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        completionHandler(AgentNotifications.takeBack(userInfo) ? .newData : .noData)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushToken.shared.token = nil
        PushToken.shared.failure = error.localizedDescription
    }
}

@main
struct AgentTermApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = PhoneModel.shared
    @StateObject private var switches = PhoneModel.shared.switches
    @StateObject private var pro = ProStore.shared
    @StateObject private var lock = PhoneModel.shared.lock
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var privacy: TelemetryPreferences

    init() {
        // Before anything is shown: the question about crash reports
        // depends on whether this build can report at all.
        #if DEBUG
        TouchLog.startIfAsked()
        #endif
        FingerWatch.start()
        FirebaseSink.start()
        InstallCheck.start()
        Telemetry.shared.record(.appOpen)
        _privacy = StateObject(wrappedValue: TelemetryPreferences())
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if model.links.isEmpty { PairView() } else { RootTabs() }
            }
            // Before there is a window to put the lock's own over this one.
            .overlay { if lock.hides { Palette.canvas.ignoresSafeArea() } }
            .onAppear { LockWindow.shared.start() }
            .environmentObject(model)
            .preferredColorScheme(.dark)
            .tint(Palette.tint)
            .environmentObject(privacy)
            // The first launch's one screen (the owner's decision,
            // 2026-11-21): what may be sent to the developer, in a build
            // that can send anything (#48), then whether the app may notify
            // (#180), one after the other in the same screen, never two
            // over each other. Until the first is answered nothing is sent.
            .fullScreenCover(isPresented: Binding(get: { privacy.needsAsking || switches.asksFirst }, set: { _ in })) {
                FirstLaunch(preferences: privacy)
                    .environmentObject(model)
                    .interactiveDismissDisabled()
                    .preferredColorScheme(.dark)
            }
            .sheet(isPresented: $pro.isOffered) { ProView(store: pro).preferredColorScheme(.dark).tint(Palette.tint) }
            // The widgets and the watch have it, or not, from now on.
            .onChange(of: pro.isPro) { _, _ in model.proChanged() }
            // The session on screen goes on in the Mac's app, and the Mac's here.
            .userActivity(SessionHandoff.activityType, element: lock.isLocked ? nil : model.handoff) { handoff, activity in
                activity.title = AppChannel.current.appName
                activity.userInfo = handoff.userInfo
            }
            .onContinueUserActivity(SessionHandoff.activityType) { activity in
                if let handoff = SessionHandoff(activity.userInfo) { model.open(handoff) }
            }
            // A pairing link from elsewhere is asked about first (#279); a
            // code scanned in the app is the user's own doing.
            .onOpenURL { url in if !model.openFromLink(url) { model.askToPair(with: url) } }
            .alert(
                model.pairingAsked.map(PairingWords.askTitle) ?? "", isPresented: Binding(get: { model.pairingAsked != nil }, set: { if !$0 { model.pairingAsked = nil } }),
                presenting: model.pairingAsked
            ) { _ in
                Button(PairingWords.pair) { model.pairAsked() }
                Button("Cancel", role: .cancel) {}
            } message: { info in
                Text(PairingWords.askMessage(info))
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { model.resume() }
                if phase == .background { model.enteredBackground() }
            }
        }
    }
}

/// Tells the usage statistics whether this copy came from the App Store or is
/// TestFlight's or App Review's, whose purchases are in Apple's sandbox.
private enum InstallCheck {
    static func start() {
        // Only a build that can report asks StoreKit, which may want an App
        // Store sign-in in a build made on a developer's machine.
        guard Telemetry.shared.isAvailable else { return }
        Task {
            // Unverified says the same here: it only sorts statistics. When
            // StoreKit cannot tell, nothing is said rather than a guess.
            guard let result = try? await AppTransaction.shared else { return }
            Telemetry.shared.setInstallSource(result.unsafePayloadValue.environment == .production ? .store : .testing)
        }
    }
}

enum Palette {
    static let canvas = Color(uiColor: TerminalStyle.background)
    static let panel = Color(red: 0.098, green: 0.102, blue: 0.125)
    static let raised = Color.white.opacity(0.07)
    static let hairline = Color.white.opacity(0.09)
    static let tint = Color(red: 0.45, green: 0.62, blue: 0.98)
    static let danger = Color(red: 0.96, green: 0.45, blue: 0.47)
    static let added = Color(red: 0.36, green: 0.80, blue: 0.52)
}

/// The first launch's screen: its steps, those still to be answered.
private struct FirstLaunch: View {
    @ObservedObject var preferences: TelemetryPreferences

    var body: some View {
        if preferences.needsAsking {
            ReportingChoices(preferences: preferences)
        } else {
            NotificationAsk()
        }
    }
}

/// What may be sent to the developer, a switch for each kind, and
/// Continue: the same words as on the Mac.
private struct ReportingChoices: View {
    @ObservedObject var preferences: TelemetryPreferences

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(TelemetryPreferences.Wording.screenIntro).font(.callout)
                }
                Section {
                    Toggle(TelemetryPreferences.Wording.crashTitle, isOn: $preferences.offersCrashReports)
                        .accessibilityIdentifier("reporting-crash")
                } footer: {
                    Text(TelemetryPreferences.Wording.questionDetail)
                }
                Section {
                    Toggle(TelemetryPreferences.Wording.usageTitle, isOn: $preferences.offersUsageStatistics)
                        .accessibilityIdentifier("reporting-usage")
                } footer: {
                    Text(TelemetryPreferences.Wording.usageDetail + "\n\n" + TelemetryPreferences.Wording.screenFooter)
                }
                Section {
                    Button(TelemetryPreferences.Wording.screenButton) { preferences.answer() }
                        .frame(maxWidth: .infinity)
                        .font(.headline)
                        .accessibilityIdentifier("reporting-continue")
                }
            }
            .navigationTitle("Reports")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// The first screen (#180): only whether the app may notify, in the words
/// the Mac uses for it.
private struct NotificationAsk: View {
    private let switches = PhoneModel.shared.switches

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "bell.badge.fill")
                .font(.system(size: 54))
                .foregroundStyle(Palette.tint)
            Text(NoticeWords.permissionTitle).font(.title2.weight(.semibold)).multilineTextAlignment(.center)
            Text(NoticeWords.permissionPurpose)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
            Button {
                switches.answerFirstAsk(allow: true)
            } label: {
                Text(NoticeWords.permissionAllow).font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("notifications-allow")
            Button(NoticeWords.permissionNotNow) { switches.answerFirstAsk(allow: false) }
                .accessibilityIdentifier("notifications-not-now")
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.canvas)
        // Contained, so that the buttons keep identifiers of their own.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notifications-ask")
    }
}
