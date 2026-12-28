import AgentTermProtocol
import SwiftUI

/// The app's places inside a Mac, as the Mac's bar of places has them: its
/// sessions and the settings.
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
        .alert("AgentTerm", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.message ?? "")
        }
    }
}

/// What the Mac says has stopped or cannot be done, above every tab as the
/// Mac shows it above every place, in room of its own: nothing of a tab is
/// hidden under it (#328), as it was when it floated over them.
private struct TopBanners: View {
    @EnvironmentObject private var model: PhoneModel

    var body: some View {
        VStack(spacing: 8) {
            // What stopped, until it is dismissed on some device (#66).
            ForEach(model.failures) { failure in
                FailureBanner(failure: failure)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, model.failures.isEmpty ? 0 : 8)
    }
}

/// A part of AgentTerm on the Mac that stopped (#66: a top banner on both
/// apps, principle 3): what and why, in the words the Mac uses, until it
/// is dismissed on some device.
private struct FailureBanner: View {
    @EnvironmentObject private var model: PhoneModel
    let failure: PartFailure

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(failure.headline(on: model.pairing?.name ?? "the computer"))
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
            Button("Dismiss") { model.dismiss(failure) }
                .font(.footnote.weight(.semibold))
                .accessibilityIdentifier("failure-dismiss")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.thinMaterial))
    }
}
