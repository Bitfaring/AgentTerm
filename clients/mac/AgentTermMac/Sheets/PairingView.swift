import AgentTermHost
import AgentTermProtocol
import AgentTermTelemetry
import Combine
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Pairs an iPhone with this Mac and lists the devices already paired.
///
/// The code on show works once and for a few minutes. It stops working when
/// this sheet closes. It holds every way this Mac is reached by now, and the
/// device takes the one that works where it is; which those are, and what the
/// others need, is under it.
struct PairingView: View {
    @EnvironmentObject private var model: AppModel
    let port: UInt16
    @State private var counted = false
    /// The device whose removal waits to be confirmed (#308).
    @State private var removing: DeviceInfo?
    @State private var copied = false
    @State private var now = Date()
    /// How tall what is between the title and Done is.
    @State private var contentHeight: CGFloat = 300
    /// Re-checks while the sheet is open, so the code appears by itself once
    /// there is a way.
    private let recheck = Timer.publish(every: 3, on: .main, in: .common).autoconnect()
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    /// Where a device reaches this Mac now, in the order it tries them.
    private var routes: [MacRoute] { MacRoute.inOrder(model.remoteWays.compactMap(\.route)) }

    /// A host of an earlier release is not asked, and never answers.
    private var hostIsOlder: Bool { model.hostVersion > 0 && !ClientMessage.checkRemoteWays.isKnown(toHostAt: model.hostVersion) }

    var body: some View {
        VStack(spacing: 18) {
            Text("Pair a Device")
                .font(.system(size: 18, weight: .semibold))

            // A code, the steps and the devices together are taller than some
            // screens: then they scroll, and the title and Done stay.
            ScrollView {
                content
                    .padding(.horizontal, Self.margin)
                    .background(GeometryReader { Color.clear.preference(key: ContentHeight.self, value: $0.size.height) })
            }
            .scrollBounceBehavior(.basedOnSize)
            .onPreferenceChange(ContentHeight.self) { contentHeight = $0 }
            .frame(height: min(contentHeight, Self.roomForContent()))
            .accessibilityIdentifier("pairing-content")

            Button("Done") { model.showPairing = false }
                .keyboardShortcut(.defaultAction)
        }
        .padding(.vertical, Self.margin)
        .frame(width: 620)
        .onAppear(perform: check)
        .onDisappear {
            model.cancelPairingCode()
            Self.drawn = nil
        }
        .onReceive(recheck) { _ in check() }
        .onReceive(clock) { now = $0 }
        .onChange(of: routes) { _, _ in renewCodeIfNeeded() }
        .onChange(of: now) { _, _ in renewCodeIfNeeded() }
        .onChange(of: model.remoteWays) { _, ways in count(ways) }
    }

    private static let margin: CGFloat = 28
    /// The title, Done and the room around them.
    private static let chromeHeight: CGFloat = 146

    private struct ContentHeight: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }

    /// How tall the content may be for the sheet to end on the screen: it
    /// hangs from under the window's toolbar. Read with each tick of the
    /// clock, so it follows a window that is moved.
    private static func roomForContent() -> CGFloat {
        guard let window = NSApp.windows.first(where: { $0.attachedSheet != nil }) ?? NSApp.mainWindow, let screen = window.screen ?? NSScreen.main else { return 480 }
        let top = window.frame.minY + window.contentLayoutRect.maxY
        return max(200, top - screen.visibleFrame.minY - chromeHeight - 12)
    }

    private var content: some View {
        VStack(spacing: 18) {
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
                if routes.isEmpty {
                    noWay
                } else if let code = model.pairingCode, code.expiresAt > now, let link = link(code), let image = Self.qrCode(for: link) {
                    ready(link: link, code: code, image: image)
                } else {
                    ProgressView().controlSize(.small).frame(height: 248)
                }
                ways
            }

            if !model.devices.isEmpty {
                devices
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: The ways

    /// Each way with whether it is ready here, what it needs when it is not,
    /// and its switch.
    private var ways: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("WAYS TO THIS MAC")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(model.remoteWays, id: \.way) { state in
                    row(state)
                    if state.way != model.remoteWays.last?.way {
                        Theme.hairline.frame(height: 1).padding(.leading, 34)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.black.opacity(0.22)))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ state: RemoteWayState) -> some View {
        HStack(spacing: 9) {
            Image(systemName: state.way == .local ? "wifi" : "network")
                .foregroundStyle(state.route == nil ? .secondary : Theme.added)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(state.way.name).font(.system(size: 12.5))
                Text(detail(of: state))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pairing-way-\(state.way.rawValue)-state")
            }
            Spacer(minLength: 6)
            if state.way == .tailscale, state.on, state.readiness != .ready {
                Button(state.readiness == .notInstalled ? "Get" : "Open") { openTailscale() }
                    .controlSize(.small)
                    .accessibilityLabel("\(state.readiness == .notInstalled ? "Get" : "Open") \(state.way.name)")
            }
            Toggle(state.way.name, isOn: Binding(get: { state.on }, set: { model.setRemoteWay(state.way, on: $0) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .help("Whether devices reach this Mac over \(state.way.name). Only paired ones get an answer, and all of it is encrypted. Turned off, those connected that way are disconnected.")
                .accessibilityIdentifier("pairing-way-\(state.way.rawValue)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private func detail(of state: RemoteWayState) -> String {
        guard state.on else { return "Off" }
        let reach = state.way == .local ? "On the same Wi-Fi or wired network" : "From anywhere"
        switch (state.way, state.readiness) {
        case (_, .ready): return "\(reach) · \(state.host ?? "")"
        case (.local, _): return "This Mac is not on a local network"
        case (.tailscale, .notInstalled): return "\(reach). Install Tailscale on both devices and sign in to the same account."
        case (_, .needsLogin): return "Sign in to it on this Mac"
        default: return "Not connected on this Mac"
        }
    }

    private func openTailscale() {
        // Not installed, no app is found and its page opens.
        let app = ["io.tailscale.ipn.macos", "io.tailscale.ipn.macsys"].lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
        NSWorkspace.shared.open(app ?? Self.tailscaleDownload)
    }

    /// Nothing reaches this Mac now, so a code would pair nothing.
    private var noWay: some View {
        VStack(spacing: 10) {
            Image(systemName: "network.slash")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("No device can reach this Mac now")
                .font(.headline)
                .accessibilityIdentifier("pairing-no-way")
            Text("Connect this Mac to a network, or turn on a way below. The pairing code appears here by itself.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
    }

    private func link(_ code: PairingCode) -> String? {
        guard let first = routes.first else { return nil }
        return PairingInfo(host: first.host, port: port, code: code.code, name: Host.current().localizedName ?? "Mac", way: first.way, others: Array(routes.dropFirst())).url.absoluteString
    }

    /// Keeps a working code on show: asks for one when there is a way
    /// to this Mac, and for a new one when the old one runs out.
    private func renewCodeIfNeeded() {
        guard !routes.isEmpty, model.justPaired == nil else { return }
        if let code = model.pairingCode, code.expiresAt > now { return }
        guard !requesting else { return }
        requesting = true
        model.requestPairingCode()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { requesting = false }
    }

    @State private var requesting = false

    // MARK: Ready

    @ViewBuilder
    private func ready(link: String, code: PairingCode, image: NSImage) -> some View {
        // Beside each other: under each other they left no room for the
        // devices already paired.
        HStack(alignment: .top, spacing: 24) {
            VStack(spacing: 10) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 220, height: 220)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white))
                Text("This code works once and expires in \(remaining(until: code.expiresAt)).")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .fixedSize()
            }
            VStack(alignment: .leading, spacing: 12) {
                Step(number: 1, text: "On an iPhone, open AgentTerm and scan this code. On another computer, copy the link and paste it under Pair with Another Computer.")
                Step(number: 2, text: otherDeviceStep)
                HStack(spacing: 10) {
                    // The iPhone app can also take the link as text, for when
                    // scanning is not possible.
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                    } label: {
                        Label(copied ? "Copied" : "Copy Pairing Link", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .help("Copy the link to paste into \"Enter a pairing link\" on the iPhone, or into another computer's AgentTerm")
                    Button("New Code") { model.requestPairingCode() }
                        .help("Replace this code. The old one stops working at once.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.black.opacity(0.22)))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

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

    /// What the device to pair needs for the ways there are.
    private var otherDeviceStep: String {
        let ways = routes.map(\.way)
        guard ways.contains(.local) else { return "That device needs Tailscale, signed in to the same account." }
        return "On the same network nothing else is needed. The first time, let AgentTerm there use the local network. "
            + (ways.contains(.tailscale)
                ? "Anywhere else, that device needs Tailscale signed in to the same account; AgentTerm switches by itself." : "To connect from anywhere, see Tailscale below.")
    }

    private static let tailscaleDownload = URL(string: "https://tailscale.com/download/mac")!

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

    /// The code as it was last drawn: it is asked for each second, with the
    /// time it has left.
    private static var drawn: (text: String, image: NSImage)?

    private static func qrCode(for text: String) -> NSImage? {
        if let drawn, drawn.text == text { return drawn.image }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        // CoreImage keeps a surface of each picture it draws, for as long as
        // the app runs (#374). The filter's own picture, a pixel for each
        // square, is there without it; drawn only where a macOS has none.
        guard let code = output.cgImage ?? CIContext(options: [.useSoftwareRenderer: true]).createCGImage(output, from: output.extent) else { return nil }
        let side = code.width, scale = 10
        var squares = [UInt8](repeating: 255, count: side * side)
        let isRead = squares.withUnsafeMutableBytes { bytes in
            guard
                let context = CGContext(
                    data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.draw(code, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard isRead,
            let canvas = CGContext(
                data: nil, width: side * scale, height: side * scale, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: side * scale, height: side * scale))
        canvas.setFillColor(gray: 0, alpha: 1)
        for row in 0..<side {
            for column in 0..<side where squares[row * side + column] < 128 {
                // The first row is the top one.
                canvas.fill(CGRect(x: column * scale, y: (side - 1 - row) * scale, width: scale, height: scale))
            }
        }
        guard let picture = canvas.makeImage() else { return nil }
        let image = NSImage(cgImage: picture, size: NSSize(width: side * scale, height: side * scale))
        drawn = (text, image)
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
