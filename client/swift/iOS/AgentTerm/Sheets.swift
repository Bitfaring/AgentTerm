@preconcurrency import AVFoundation
import AgentTermKit
import SwiftUI

/// Choosing the folder to work in, of those the computer has.
struct FoldersScreen: View {
    let model: PhoneModel

    var body: some View {
        let listing = model.state.listing
        List {
            Text(Words.folderWhy).foregroundStyle(Theme.dim).listRowBackground(Color.clear)
            if !model.recent.isEmpty {
                Section(Words.recent) {
                    ForEach(model.recent, id: \.self) { folder in
                        Button {
                            model.work(in: folder)
                        } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text(Folders.name(folder))
                                    Text(folder).font(.footnote).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.head)
                                }
                            } icon: {
                                Image(systemName: "clock")
                            }
                        }
                        .swipeActions { forget(folder) }
                        .contextMenu { forget(folder) }
                    }
                }
                .listRowBackground(Theme.panel)
            }
            Section {
                if let parent = listing?.parent {
                    Button {
                        model.act("listFolders", parent)
                    } label: {
                        Label(Words.enclosing, systemImage: "arrow.up")
                    }
                }
                if let listing {
                    if listing.folders.isEmpty { Text(Words.noFolders).foregroundStyle(Theme.dim) }
                    ForEach(listing.folders, id: \.self) { name in
                        Button {
                            model.act("lookInto", name)
                        } label: {
                            Label(name, systemImage: "folder")
                        }
                    }
                } else {
                    Text(Words.loadingFolders).foregroundStyle(Theme.dim)
                }
            } header: {
                Text(listing.map { $0.path.isEmpty ? Words.drives : $0.path } ?? Words.folders)
                    .textCase(nil).lineLimit(1).truncationMode(.head)
            }
            .listRowBackground(Theme.panel)
        }
        .canvas()
        .navigationTitle(Words.folder(on: model.state.computer?.name ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(Words.cancel) { model.sheet = nil } } }
        .safeAreaInset(edge: .bottom) {
            Button {
                if let path = listing?.path { model.work(in: path) }
            } label: {
                Text(Words.openThis).fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent).tint(Theme.main)
            .disabled(listing?.path.isEmpty ?? true)
            .padding(16)
            .background(Theme.chrome)
        }
    }

    private func forget(_ folder: String) -> some View {
        Button(Words.forgetFolder, systemImage: "xmark", role: .destructive) {
            if let computer = model.state.current { model.preferences.forget(folder: folder, on: computer) }
        }
    }
}

struct OptionsScreen: View {
    private static let page = "https://bitfaring.com/products/agentterm/"
    private static let source = "https://github.com/Bitfaring/AgentTerm"

    @Bindable var model: PhoneModel
    private var notices = Notices.shared
    @Environment(\.openURL) private var openURL

    init(model: PhoneModel) { self.model = model }

    var body: some View {
        Form {
            Section(Words.terminal) {
                Stepper(value: $model.preferences.fontSize, in: Preferences.fontSizes) {
                    LabeledContent(Words.fontSize, value: model.preferences.fontSize.formatted())
                }
                Picker(Words.cursor, selection: $model.preferences.cursor) {
                    Text(Words.cursorBlock).tag(CursorShape.block)
                    Text(Words.cursorLine).tag(CursorShape.underline)
                    Text(Words.cursorBar).tag(CursorShape.bar)
                }
                Toggle(Words.blinks, isOn: $model.preferences.blinks)
            }
            .listRowBackground(Theme.panel)
            Section {
                Toggle(
                    Words.notices,
                    isOn: Binding(get: { model.preferences.wantsNotices && notices.isAllowed == true }, set: want))
            } footer: {
                Text(Words.noticesReason)
            }
            .listRowBackground(Theme.panel)
            Section {
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                LabeledContent(Words.app, value: version ?? "")
                Button(Words.projectPage) { model.browse(Self.page) }.foregroundStyle(Theme.blue)
                Button(Words.source) { model.browse(Self.source) }.foregroundStyle(Theme.blue)
            }
            .listRowBackground(Theme.panel)
        }
        .canvas()
        .navigationTitle(Words.options)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(Words.done) { model.sheet = nil } } }
    }

    private func want(_ isWanted: Bool) {
        model.preferences.wantsNotices = isWanted
        guard isWanted, notices.isAllowed != true else { return }
        Task {
            // Refused before: only the system's settings help now.
            if await !notices.ask(), let settings = URL(string: UIApplication.openNotificationSettingsURLString) {
                openURL(settings)
            }
        }
    }
}

/// Reads the code on the computer's screen.
struct ScannerScreen: View {
    let found: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        Group {
            if AVCaptureDevice.default(for: .video) == nil {
                ContentUnavailableView(Words.cannotScan, systemImage: "camera")
            } else if access == .authorized {
                Camera(found: found).ignoresSafeArea(edges: .bottom)
                    .overlay(alignment: .bottom) {
                        Text(Words.scanHint).padding(12).background(.thinMaterial, in: .capsule).padding(32)
                    }
            } else if access != .notDetermined {
                ContentUnavailableView {
                    Label(Words.cameraRefused, systemImage: "camera")
                } actions: {
                    Button(Words.openSystemSettings) {
                        if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
        .navigationTitle(Words.scan)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(Words.cancel) { dismiss() } } }
        .task {
            if access == .notDetermined { access = await AVCaptureDevice.requestAccess(for: .video) ? .authorized : .denied }
        }
    }
}

private struct Camera: UIViewRepresentable {
    let found: (String) -> Void

    final class View: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer? { layer as? AVCaptureVideoPreviewLayer }
    }

    final class Reader: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        // Only the queue starts and stops it.
        nonisolated(unsafe) let session = AVCaptureSession()
        let queue = DispatchQueue(label: "camera")
        var found: ((String) -> Void)?

        func metadataOutput(
            _ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection
        ) {
            guard let text = objects.lazy.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first,
                text.hasPrefix("agentterm")
            else { return }
            // Once: the same code is seen many times a second.
            found?(text)
            found = nil
        }
    }

    func makeCoordinator() -> Reader { Reader() }

    func makeUIView(context: Context) -> View {
        let (view, reader) = (View(), context.coordinator)
        reader.found = found
        let output = AVCaptureMetadataOutput()
        guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
            reader.session.canAddInput(input), reader.session.canAddOutput(output)
        else { return view }
        reader.session.addInput(input)
        reader.session.addOutput(output)
        output.setMetadataObjectsDelegate(reader, queue: .main)
        output.metadataObjectTypes = [.qr]
        view.preview?.session = reader.session
        view.preview?.videoGravity = .resizeAspectFill
        reader.queue.async { [session = reader.session] in session.startRunning() }
        return view
    }

    func updateUIView(_ view: View, context: Context) {}

    static func dismantleUIView(_ view: View, coordinator: Reader) {
        coordinator.queue.async { [session = coordinator.session] in session.stopRunning() }
    }
}
