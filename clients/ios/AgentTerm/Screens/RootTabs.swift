import AgentTermProtocol
import SwiftUI

/// The app's two places: the sessions of every paired computer, and the
/// phone's settings.
struct RootTabs: View {
    @EnvironmentObject private var model: PhoneModel

    var body: some View {
        // Above every tab and every screen of one, as the Mac shows them
        // above every place, in room of their own (#328).
        VStack(spacing: 0) {
            TopBanners()
            tabs
        }
        .background(Palette.canvas.ignoresSafeArea())
    }

    private var tabs: some View {
        TabView(selection: $model.tab) {
            SessionsView()
                .tabItem { Label("Sessions", systemImage: "terminal") }
                .tag("sessions")
            SettingsTab()
                .readableWidth()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag("settings")
        }
        // On the tabs, not on one of them: what the Mac answers to
        // something asked in Settings has to be shown there too,
        // and an alert attached to a tab that is not in front does not
        // appear. For the same reason not on a list inside a tab, which
        // another screen, such as a terminal, may be on top of.
        // A sheet tells it itself.
        .tellsMessages(unless: model.showPairSheet || model.showsNewSession)
        .sheet(isPresented: $model.showPairSheet, onDismiss: model.wasRead) {
            NavigationStack {
                PairView(addingAnother: true)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { model.showPairSheet = false }
                        }
                    }
            }
            .environmentObject(model)
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $model.showsNewSession) {
            NewSessionSheet().environmentObject(model).preferredColorScheme(.dark).tint(Palette.tint)
        }
    }
}

extension View {
    /// Shows what the app has to tell (`PhoneModel.say`) in an alert over this screen.
    func tellsMessages(unless isCovered: Bool = false) -> some View { modifier(MessageAlert(isCovered: isCovered)) }
}

private struct MessageAlert: ViewModifier {
    @EnvironmentObject private var model: PhoneModel
    let isCovered: Bool

    func body(content: Content) -> some View {
        content.alert(model.messageTitle, isPresented: Binding(get: { model.message != nil && !isCovered }, set: { if !$0 { model.wasRead() } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.message ?? "")
        }
    }
}

/// What a computer says has stopped or cannot be done, above every tab as
/// the Mac's app shows it above every place, in room of its own: nothing of a
/// tab is hidden under it (#328), as it was when it floated over them.
private struct TopBanners: View {
    @EnvironmentObject private var model: PhoneModel

    var body: some View {
        VStack(spacing: 8) {
            ForEach(model.links) { FailuresOfOne(link: $0) }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, model.links.allSatisfy(\.failures.isEmpty) ? 0 : 8)
    }
}

/// Watches its computer: the list of them is the same one after a banner was
/// dismissed, and is not drawn again for it.
private struct FailuresOfOne: View {
    @ObservedObject var link: MacLink

    var body: some View {
        // What stopped, until it is dismissed on some device (#66).
        ForEach(link.failures) { failure in
            FailureBanner(link: link, failure: failure)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

/// A part of AgentTerm on a computer that stopped (#66: a top banner on both
/// apps, principle 3): what and why, in the words the Mac uses, until it
/// is dismissed on some device.
private struct FailureBanner: View {
    let link: MacLink
    let failure: PartFailure

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(failure.headline(on: link.name))
                    .font(.subheadline.weight(.semibold))
                    // Squeezed by other cards, the details give way first:
                    // the headline says what and where (#274).
                    .layoutPriority(1)
                Text(failure.details)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("failure-card")
            Spacer(minLength: 0)
            Button("Dismiss") { link.dismiss(failure) }
                .font(.footnote.weight(.semibold))
                .accessibilityIdentifier("failure-dismiss")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.thinMaterial))
    }
}
