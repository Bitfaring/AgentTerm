import AgentTermHost
import AgentTermProtocol
import AgentTermTelemetry
import Combine
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Pairs an iPhone with this Mac and lists the devices already paired.
///
/// The code on show works once and for a few minutes. It stops working when
/// this sheet closes. The user chooses the way the devices reach each other;
/// while that way is not on or not ready on this Mac, the sheet shows what to
/// do about that instead of a code.
struct PairingView: View {
    @EnvironmentObject private var model: AppModel
    let port: UInt16
    @Environment(\.dismiss) private var dismiss
    /// The way last chosen here; empty until there was one.
    @AppStorage("pairingWay") private var chosenWay = ""
    @State private var counted = false
    /// The device whose removal waits to be confirmed (#308).
    @State private var removing: DeviceInfo?
    @State private var copied = false
    @State private var now = Date()
    /// Re-checks while the sheet is open, so the code appears by itself once
    /// the way chosen is ready.
    private let recheck = Timer.publish(every: 3, on: .main, in: .common).autoconnect()
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    /// The way on show: the one chosen, else one that is ready to be used
    /// from anywhere, else the one that needs nothing installed.
    private var way: RemoteWay {
        if let way = RemoteWay(rawValue: chosenWay) { return way }
        return model.remoteWays.first { $0.way != .local && $0.readiness == .ready }?.way ?? .local
    }

    private var state: RemoteWayState? { model.remoteWays.first { $0.way == way } }

    /// Where a device reaches this Mac: only when the way is on and ready.
    private var host: String? {
        guard let state, state.on, state.readiness == .ready else { return nil }
        return state.host
    }

    /// A host of an earlier release is not asked, and never answers.
    private var hostIsOlder: Bool { model.hostVersion > 0 && !ClientMessage.checkRemoteWays.isKnown(toHostAt: model.hostVersion) }

    var body: some View {
        VStack(spacing: 18) {
            Text("Pair a Device")
                .font(.system(size: 18, weight: .semibold))

            // The host cannot be reached on its Tailscale address (#274):
            // a code shown now would pair nothing.
            if let failure = model.failures.first(where: { $0.part == .listener }) {
                Label(failure.headline() + " " + failure.details, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    // Whole: the reason and what to do are its point.
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("pairing-listener-failure")
            }

            if let device = model.justPaired {
                paired(device)
            } else if hostIsOlder {
                Text(HostErrorWords.olderHost)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.remoteWays.isEmpty {
                ProgressView().controlSize(.small).frame(height: 248)
            } else {
                wayPicker
                chosen
            }

            if !model.devices.isEmpty {
                devices
            }

            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(28)
        .frame(width: 440)
        .onAppear(perform: check)
        .onDisappear { model.cancelPairingCode() }
        .onReceive(recheck) { _ in check() }
        .onReceive(clock) { now = $0 }
        .onChange(of: host) { _, _ in renewCodeIfNeeded() }
        .onChange(of: now) { _, _ in renewCodeIfNeeded() }
        .onChange(of: model.remoteWays) { _, ways in count(ways) }
    }

    // MARK: The way

    private var wayPicker: some View {
        VStack(spacing: 8) {
            Picker("How the devices connect", selection: Binding(get: { way }, set: { chosenWay = $0.rawValue })) {
                ForEach(RemoteWay.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("pairing-way")
            Text(way.summary)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var chosen: some View {
        if let state {
            if state.readiness != .ready {
                setup(for: state)
            } else if !state.on {
                turnOn
            } else if let host {
                if let code = model.pairingCode, code.expiresAt > now,
                    let image = Self.qrCode(for: link(host: host, code: code))
                {
                    ready(host: host, code: code, image: image)
                } else {
                    ProgressView().controlSize(.small).frame(height: 248)
                }
                Button("Stop Using \(way.name)") { model.setRemoteWay(way, on: false) }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                    .help("Devices paired this way are disconnected, and cannot reach this Mac until it is turned on again.")
                    .accessibilityIdentifier("pairing-way-off")
            }
        }
    }

    /// This Mac answers a way only once the user said so.
    @ViewBuilder
    private var turnOn: some View {
        Image(systemName: way == .local ? "wifi" : "network")
            .font(.system(size: 34))
            .foregroundStyle(.secondary)
            .padding(.top, 4)
        Text("\(way.name) is off")
            .font(.headline)
        Text(
            way == .local
                ? "Turned on, this Mac can be reached by devices on the network it is on, at home or elsewhere. Only a paired device gets an answer, and everything is encrypted between it and this Mac."
                : "Turned on, this Mac can be reached by the devices of your \(way == .mesh ? "Cloudflare organization" : "Tailscale network"). Only a paired device gets an answer, and everything is encrypted between it and this Mac."
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        Button("Turn On \(way.name)") { model.setRemoteWay(way, on: true) }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("pairing-way-on")
    }

    private func link(host: String, code: PairingCode) -> String {
        PairingInfo(host: host, port: port, code: code.code, name: Host.current().localizedName ?? "Mac", way: way).url.absoluteString
    }

    /// Keeps a working code on show: asks for one when the way chosen
    /// becomes ready, and for a new one when the old one runs out.
    private func renewCodeIfNeeded() {
        guard host != nil, model.justPaired == nil else { return }
        if let code = model.pairingCode, code.expiresAt > now { return }
        guard !requesting else { return }
        requesting = true
        model.requestPairingCode()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { requesting = false }
    }

    @State private var requesting = false

    // MARK: Ready

    @ViewBuilder
    private func ready(host: String, code: PairingCode, image: NSImage) -> some View {
        Image(nsImage: image)
            .interpolation(.none)
            .resizable()
            .frame(width: 220, height: 220)
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white))

        Text("This code works once and expires in \(remaining(until: code.expiresAt)).")
            .font(.system(size: 12, weight: .medium))
            .monospacedDigit()

        VStack(alignment: .leading, spacing: 10) {
            Step(number: 1, text: otherDeviceStep)
            Step(number: 2, text: "On an iPhone, open AgentTerm and scan this code. On another Mac, copy the link below and paste it under Pair with Another Mac.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        Text("\(host):\(String(port))")
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundStyle(.secondary)
            .textSelection(.enabled)

        HStack(spacing: 10) {
            // The iPhone app can also take the link as text, for when
            // scanning is not possible.
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link(host: host, code: code), forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
            } label: {
                Label(copied ? "Copied" : "Copy Pairing Link", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .help("Copy the link to paste into \"Enter a pairing link\" on the iPhone, or \"Pair with Another Mac\" on a Mac")
            Button("New Code") { model.requestPairingCode() }
                .help("Replace this code. The old one stops working at once.")
        }

        Label("The code stops working when this window closes. Until then, whoever has it can pair a device with this Mac.", systemImage: "lock.fill")
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func remaining(until date: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(now).rounded(.up)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: Paired

    @ViewBuilder
    private func paired(_ device: DeviceInfo) -> some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 44))
            .foregroundStyle(Theme.added)
            .padding(.top, 8)
        Text("\(device.name) is paired")
            .font(.headline)
        Text("It can now open this Mac's sessions. The code it used no longer works.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        Button("Pair Another Device") { model.requestPairingCode() }
    }

    // MARK: Devices

    private var devices: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("PAIRED DEVICES (\(model.devices.count))")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
            // A long list scrolls in place, so the sheet never grows past the
            // screen and hides what is under it.
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.devices) { device in
                        HStack(spacing: 9) {
                            // Its own icon; a Mac's, and one not known, none,
                            // in the same room so that the names line up (#157).
                            Image(systemName: device.kind?.symbol ?? "iphone")
                                .foregroundStyle(device.isConnected ? Theme.added : .secondary)
                                .opacity(device.kind?.symbol == nil ? 0 : 1)
                                .accessibilityHidden(device.kind?.symbol == nil)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(device.name).font(.system(size: 12.5))
                                Text(subtitle(for: device))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 6)
                            Button("Remove…", role: .destructive) { removing = device }
                                .controlSize(.small)
                                .help("Take this device's access away. It has to be paired again to come back.")
                                .confirmationDialog(
                                    DeleteWords.deviceTitle(device.name),
                                    isPresented: Binding(get: { removing?.id == device.id }, set: { if !$0 { removing = nil } }), titleVisibility: .visible
                                ) {
                                    Button(DeleteWords.removeDevice, role: .destructive) { model.revoke(device) }
                                    Button("Cancel", role: .cancel) {}
                                } message: {
                                    Text(DeleteWords.deviceMessage)
                                }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        if device.id != model.devices.last?.id {
                            Theme.hairline.frame(height: 1).padding(.leading, 34)
                        }
                    }
                }
            }
            .defaultScrollAnchor(.top)
            .frame(height: min(CGFloat(model.devices.count) * Self.deviceRowHeight, Self.deviceRowHeight * 3.4))
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.black.opacity(0.22)))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Height of one device in the list, its separator included.
    private static let deviceRowHeight: CGFloat = 43

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    private func subtitle(for device: DeviceInfo) -> String {
        if device.isConnected { return "Connected now" }
        guard let seen = device.lastSeenAt else { return "Has not connected since it was paired" }
        return seen.timeIntervalSince(now) > -60 ? "Last connected just now" : "Last connected \(Self.relative.localizedString(for: seen, relativeTo: now))"
    }

    /// What the device to pair needs for this way.
    private var otherDeviceStep: String {
        switch way {
        case .local: return "Connect the iPhone or the other Mac to the same network as this Mac. The first time, let AgentTerm there use the local network."
        case .tailscale: return "Install Tailscale on the iPhone or the other Mac and sign in to the same account as this Mac."
        case .mesh: return "Install Cloudflare One Agent on the iPhone, or the Cloudflare One Client on the other Mac, and sign in to the same organization as this Mac."
        }
    }

    // MARK: Not ready

    @ViewBuilder
    private func setup(for state: RemoteWayState) -> some View {
        Image(systemName: state.readiness == .notInstalled ? "arrow.down.circle" : "network.slash")
            .font(.system(size: 34))
            .foregroundStyle(.secondary)
            .padding(.top, 4)

        Text(title(for: state))
            .font(.headline)
            .accessibilityIdentifier("pairing-way-missing")
        Text("The pairing code appears here once this Mac is ready.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(steps(for: state).enumerated()), id: \.offset) { index, text in
                Step(number: index + 1, text: text)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        HStack(spacing: 10) {
            switch (state.way, state.readiness) {
            case (.local, _):
                EmptyView()
            case (.tailscale, .notInstalled):
                Button("Get Tailscale") { NSWorkspace.shared.open(Self.tailscaleDownload) }
                    .buttonStyle(.borderedProminent)
            case (.tailscale, _):
                Button("Open Tailscale") { open(["io.tailscale.ipn.macos", "io.tailscale.ipn.macsys"], else: Self.tailscaleDownload) }
                    .buttonStyle(.borderedProminent)
            case (.mesh, .notInstalled):
                Button("Get Cloudflare One Client") { NSWorkspace.shared.open(CloudflareMesh.downloadPage) }
                    .buttonStyle(.borderedProminent)
            case (.mesh, _):
                Button("Open Cloudflare One Client") { open(["com.cloudflare.1dot1dot1dot1.macos"], else: CloudflareMesh.downloadPage) }
                    .buttonStyle(.borderedProminent)
            }
            Button("Check Again", action: check)
        }
    }

    private func title(for state: RemoteWayState) -> String {
        switch (state.way, state.readiness) {
        case (.local, _): return "This Mac is not on a local network"
        case (_, .notInstalled): return "\(state.way == .mesh ? "The Cloudflare One Client" : "Tailscale") is not installed on this Mac"
        case (_, .needsLogin): return "Sign in to \(state.way.name) on this Mac"
        default: return "\(state.way.name) is not connected on this Mac"
        }
    }

    private func steps(for state: RemoteWayState) -> [String] {
        switch (state.way, state.readiness) {
        case (.local, _):
            return ["Connect this Mac to Wi-Fi or a wired network.", otherDeviceStep]
        case (.tailscale, .notInstalled):
            return ["Install Tailscale on this Mac.", "Open it and sign in.", otherDeviceStep]
        case (.tailscale, .needsLogin):
            return ["Open Tailscale on this Mac and sign in.", otherDeviceStep]
        case (.tailscale, _):
            return ["Open Tailscale on this Mac and choose Connect.", otherDeviceStep]
        case (.mesh, .notInstalled):
            return ["In the Cloudflare dashboard, set up Mesh; the free plan is enough.", "Install the Cloudflare One Client on this Mac and sign in to your organization.", otherDeviceStep]
        case (.mesh, _):
            return ["Open the Cloudflare One Client on this Mac, sign in to your organization and connect.", otherDeviceStep]
        }
    }

    private static let tailscaleDownload = URL(string: "https://tailscale.com/download/mac")!

    private func open(_ identifiers: [String], else page: URL) {
        NSWorkspace.shared.open(identifiers.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first ?? page)
    }

    // MARK: Checking

    private func check() {
        model.checkRemoteWays()
        renewCodeIfNeeded()
    }

    /// Counted once each time the sheet opens. What the usage statistics say
    /// of it: never the Mac's name or address.
    private func count(_ ways: [RemoteWayState]) {
        guard !counted, let tailscale = ways.first(where: { $0.way == .tailscale }) else { return }
        counted = true
        let readiness: TelemetryEvent.TailscaleReadiness
        switch tailscale.readiness {
        case .ready: readiness = .ready
        case .notInstalled: readiness = .notInstalled
        case .needsLogin: readiness = .signedOut
        case .notConnected: readiness = .notConnected
        }
        Telemetry.shared.record(.pairDeviceOpened(tailscale: readiness))
    }

    static func qrCode(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) else { return nil }
        let representation = NSCIImageRep(ciImage: output)
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        return image
    }
}

private struct Step: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .frame(width: 20, height: 20)
                .background(Circle().fill(Theme.raised))
            Text(text)
                .font(.system(size: 12.5))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
