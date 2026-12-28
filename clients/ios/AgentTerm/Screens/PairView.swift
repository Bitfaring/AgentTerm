import AgentTermProtocol
import AgentTermTelemetry
import SwiftUI
import VisionKit

/// First run: pair this iPhone with a Mac.
struct PairView: View {
    @EnvironmentObject private var model: PhoneModel
    @EnvironmentObject private var privacy: TelemetryPreferences
    /// True when this is the sheet for adding a Mac to the ones already paired.
    var addingAnother = false
    @State private var scanning = false
    @State private var enteringLink = false
    @State private var link = ""
    @State private var copied = false
    @Environment(\.openURL) private var openURL

    private var canScan: Bool { DataScannerViewController.isSupported }

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: 440)
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Palette.canvas.ignoresSafeArea())
        // Once the first launch's question is answered: nothing is sent
        // before, and that screen is over this one.
        .task(id: privacy.needsAsking) {
            if !privacy.needsAsking { Telemetry.shared.record(.pairingShown) }
        }
        .sheet(isPresented: $scanning) {
            ScannerSheet { url in
                scanning = false
                model.pair(with: url)
            }
        }
        .alert("Pairing Link", isPresented: $enteringLink) {
            TextField("\(AppChannel.current.linkScheme)://pair?…", text: $link)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Pair") { model.pair(withText: link) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Paste the link from AgentTerm on your computer.")
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            Image(systemName: "terminal")
                .font(.system(size: 54, weight: .light))
                .foregroundStyle(Palette.tint)
                .padding(.bottom, 22)
            Text(addingAnother ? "Pair another computer" : "Pair with your computer")
                .font(.system(size: 28, weight: .bold))
            Text("AgentTerm on this \(ThisDevice.name) steers the coding agents that run in AgentTerm on your computer.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)

            Label(
                "You need a computer with AgentTerm, such as a Mac with macOS 14 or later. On the same network nothing else is needed; from anywhere else, Tailscale on both.",
                systemImage: "info.circle"
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Palette.raised))
            .padding(.top, 20)
            .accessibilityIdentifier("pair-needs")

            VStack(alignment: .leading, spacing: 22) {
                Step(number: 1, text: addingAnother ? "Install AgentTerm on that computer." : "Install AgentTerm on the computer.") {
                    HStack(spacing: 10) {
                        ShareLink(item: ProjectLinks.page, subject: Text("AgentTerm"), message: Text("Install AgentTerm on this computer: \(ProjectLinks.page.absoluteString)")) {
                            Label("Send Link", systemImage: "square.and.arrow.up")
                        }
                        .simultaneousGesture(TapGesture().onEnded { Telemetry.shared.record(.macLinkShared) })
                        .accessibilityIdentifier("send-mac-link")
                        Button {
                            UIPasteboard.general.url = ProjectLinks.page
                            Telemetry.shared.record(.macLinkShared)
                            copied = true
                        } label: {
                            Label(copied ? "Copied" : "Copy Link", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .accessibilityIdentifier("copy-mac-link")
                    }
                }
                Step(
                    number: 2,
                    text: "In AgentTerm on the computer, choose Pair Device. The way to it is found by itself. "
                        + "To reach it away from its network too, have Tailscale on both devices."
                ) {
                    Button {
                        Telemetry.shared.record(.tailscaleOpened)
                        openURL(ProjectLinks.tailscaleAppStore)
                    } label: {
                        Label("Get Tailscale", systemImage: "arrow.up.forward.app")
                    }
                    .accessibilityIdentifier("get-tailscale")
                }
                Step(number: 3, text: "Scan the code the computer shows.")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.top, 28)
            .padding(.bottom, 36)
            .frame(maxWidth: .infinity, alignment: .leading)

            if let message = model.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(Palette.danger)
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 12)
            }
            if model.isPairing {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Pairing with your computer…").font(.subheadline)
                }
                .padding(.bottom, 14)
            }
            Button {
                Telemetry.shared.record(.scannerOpened)
                scanning = true
            } label: {
                Label("Scan Code", systemImage: "qrcode.viewfinder")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canScan || model.isPairing)

            Button(canScan ? "Enter a pairing link instead" : "Enter a pairing link") {
                enteringLink = true
            }
            .font(.subheadline)
            .padding(.top, 14)
            if !canScan {
                Text("This device has no camera for scanning.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
            }
        }
    }
}

/// One numbered step of pairing, with what helps do it below its words.
private struct Step<Actions: View>: View {
    let number: Int
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("\(number)")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .frame(width: 24, height: 24)
                .background(Circle().fill(Palette.raised))
            VStack(alignment: .leading, spacing: 10) {
                Text(text)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                actions
            }
        }
    }
}

extension Step where Actions == EmptyView {
    init(number: Int, text: String) {
        self.init(number: number, text: text) { EmptyView() }
    }
}

private struct ScannerSheet: View {
    let onFound: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            QRScanner(onFound: onFound)
                .ignoresSafeArea()
                .navigationTitle("Scan the Code on Your Computer")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
        }
    }
}

/// Live camera view that reports the first AgentTerm pairing code it sees.
private struct QRScanner: UIViewControllerRepresentable {
    let onFound: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFound: onFound) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let onFound: (URL) -> Void
        private var done = false

        init(onFound: @escaping (URL) -> Void) {
            self.onFound = onFound
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for case .barcode(let code) in addedItems {
                guard let text = code.payloadStringValue, let url = URL(string: text), let scheme = url.scheme, AppChannel.linkSchemes.contains(scheme) else { continue }
                done = true
                onFound(url)
                return
            }
        }
    }
}
