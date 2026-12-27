import AgentTermProtocol
import AgentTermTerminal
import SwiftUI

struct Banners: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if case .otherCopysHost(let path) = model.host.other {
            OtherHostBanner(path: path)
        } else if case .otherProgram(let name, let port) = model.host.other {
            PortInUseBanner(name: name, port: port)
        } else if model.hostMatch != .same {
            HostVersionBanner(match: model.hostMatch)
        } else if let other = model.otherBuildOfHost {
            HostVersionBanner(match: other.match, otherBuild: other)
        }
        // What stopped without being asked to, until it is dismissed.
        ForEach(model.failures) { failure in
            FailureBanner(failure: failure)
        }
    }
}

/// Shown when the host in use belongs to another copy of the app.
/// Shown when the host that is running speaks another version of the
/// protocol than this app: most often the old host, still running after the
/// app was updated.
private struct HostVersionBanner: View {
    @EnvironmentObject private var model: AppModel
    let match: ProtocolMatch
    /// The same protocol, another build of the host (#121).
    var otherBuild: AppModel.OtherBuildOfHost?
    @State private var confirming = false

    private var title: String {
        // Another Mac's: the words the iPhone says of it.
        if let remote = model.remote, otherBuild == nil { return StateWords.versionTitle(match, mac: remote.name) }
        guard let otherBuild else {
            return match == .hostOlder ? "The host that is running is from an older version of AgentTerm." : "The host that is running is from a newer version of AgentTerm."
        }
        guard let release = otherBuild.release, release != "dev", match != .same else {
            return "The host that is running was built from other sources than this app's."
        }
        return "The host that is running is from AgentTerm \(release), \(match == .hostOlder ? "older" : "newer") than this app."
    }

    private var detail: String {
        if let remote = model.remote, otherBuild == nil { return StateWords.versionDetail(match, mac: remote.name) }
        if otherBuild != nil, match == .same { return "Restart it to use the host this app comes with." }
        if otherBuild != nil, match == .hostOlder { return "It kept running when the app was updated. Restart it to use this version's host." }
        return match == .hostOlder
            ? "It kept running when the app was updated. Some things will not work until it is restarted."
            : "Update this app, or restart the host to use this app's own. Some things will not work until then."
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            // Another Mac's host is restarted on that Mac, by its own app.
            if !model.isRemote {
                Button("Restart Host…") { confirming = true }
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.yellow.opacity(0.12))
        .confirmationDialog(
            model.sessions.isEmpty ? "Restart the host?" : "Restart the host and end \(model.sessions.count) \(model.sessions.count == 1 ? "session" : "sessions")?",
            isPresented: $confirming, titleVisibility: .visible
        ) {
            Button("Restart Host", role: .destructive) { model.restartHost() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The running host is stopped and this app's own is started. Whatever runs in its sessions stops.")
        }
    }
}

/// A part of AgentTerm that stopped without being asked to: which part,
/// what ended with it, and whether it was started again.
private struct FailureBanner: View {
    @EnvironmentObject private var model: AppModel
    let failure: PartFailure

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(failure.headline(on: model.remote?.name))
                    .font(.system(size: 12, weight: .medium))
                Text(failure.details)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Button("Dismiss") { model.dismiss(failure) }
                .controlSize(.small)
                .help("Seen: no longer shown here or on the other devices")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }
}

/// The program on the app's port is not an AgentTerm host (#204): said by
/// its name, with nothing that would stop it.
private struct PortInUseBanner: View {
    let name: String
    let port: UInt16

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 2) {
                Text(PortWords.inUse(port: port, by: name))
                    .font(.system(size: 12, weight: .medium))
                Text(PortWords.inUseDetail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.yellow.opacity(0.12))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("port-in-use")
    }
}

private struct OtherHostBanner: View {
    @EnvironmentObject private var model: AppModel
    let path: String
    @State private var confirming = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 2) {
                Text("These sessions are held by the host of another copy of AgentTerm.")
                    .font(.system(size: 12, weight: .medium))
                Text((path as NSString).abbreviatingWithTildeInPath + ". It may be another version, and things may not work as they should.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button("Use This App's Host…") { confirming = true }
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.yellow.opacity(0.12))
        .confirmationDialog(
            model.sessions.isEmpty ? "Restart the host with this app's own?" : "Restart the host and end \(model.sessions.count) \(model.sessions.count == 1 ? "session" : "sessions")?",
            isPresented: $confirming, titleVisibility: .visible
        ) {
            Button("Restart Host", role: .destructive) { model.replaceOtherHost() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The other host is stopped and this app's own is started. Whatever runs in its sessions stops.")
        }
    }
}

/// Shown while another device decides the terminal size.
struct ForeignSizeBanner: View {
    @EnvironmentObject private var model: AppModel
    let size: TermSize
    /// The session it is about: with several panes, not always the one in front.
    let session: SessionID

    var body: some View {
        HStack(spacing: 8) {
            let driver = model.sizeDrivers[session]
            // The device's own icon; none for a Mac (#157).
            if let symbol = SizeDriver.symbol(for: driver) { Image(systemName: symbol).foregroundStyle(.secondary) }
            Text(SizeDriver.inUse(by: driver, size: size))
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            Button(StateWords.useThisSize) { model.controller(for: session)?.claimSize() }
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
    }
}
