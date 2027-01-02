import AgentTermProtocol
import AgentTermReader
import SwiftUI
import WebKit

/// A file of a computer's whose path was touched in a session's terminal.
struct FileToRead: Hashable, Identifiable {
    let path: String
    let session: SessionID
    var id: Self { self }
}

/// Reads Markdown and pictures of a computer's, over the terminal their path
/// was touched in. Nothing there is changed, and nothing of them is kept here.
struct FileScreen: View {
    let link: MacLink
    let file: FileToRead
    /// The files their links led to.
    @State private var path: [FileToRead] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            page(file).navigationDestination(for: FileToRead.self) { page($0) }
        }
        .preferredColorScheme(.dark)
        .tint(Palette.tint)
    }

    private func page(_ file: FileToRead) -> some View {
        FilePage(link: link, file: file, follow: follow)
            .toolbar { ToolbarItem(placement: .topBarLeading) { if path.isEmpty { Button("Done") { dismiss() }.accessibilityIdentifier("file-done") } } }
    }

    private func follow(_ link: URL) {
        if let other = ComputerFileURL.path(of: link) {
            path.append(FileToRead(path: other, session: file.session))
        } else if ["http", "https"].contains(link.scheme?.lowercased()) {
            // One cover at a time: the page opens once this one is gone.
            guard LocalWebAddress(link.absoluteString) != nil else { return UIApplication.shared.open(link) }
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.link.touched(link) }
        }
    }
}

private struct FilePage: View {
    @ObservedObject var link: MacLink
    let file: FileToRead
    let follow: (URL) -> Void
    @State private var read: FileRead?
    @State private var problem: String?
    @State private var isReading = false

    private var name: String { ((read?.path ?? file.path).replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent }

    var body: some View {
        Group {
            if let read, read.data != nil {
                FileWebView(read: read, load: { try await link.files.read($0, of: file.session) }, follow: follow)
                    .ignoresSafeArea(edges: .bottom)
                    .overlay(alignment: .top) { if let problem { note(problem) } }
            } else if let problem {
                ContentUnavailableView {
                    Label(name, systemImage: "doc")
                } description: {
                    Text(problem).accessibilityIdentifier("file-problem")
                } actions: {
                    Button(StateWords.tryAgain) { Task { await load() } }.buttonStyle(.bordered)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Palette.canvas.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle(name)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(name).font(.headline).lineLimit(1).truncationMode(.middle)
                    if let changed = read?.modifiedAt {
                        Text("Changed \(changed.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("file-title")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await load() }
                } label: {
                    Label("Read Again", systemImage: "arrow.clockwise")
                }
                .disabled(isReading)
                .accessibilityIdentifier("file-reload")
            }
        }
        .task { if read == nil { await load() } }
    }

    private func note(_ words: String) -> some View {
        Text(words).font(.footnote).foregroundStyle(.orange).padding(.horizontal, 14).padding(.vertical, 9).frame(maxWidth: .infinity).background(Palette.panel)
            .accessibilityIdentifier("file-problem")
    }

    /// What is on screen stays there when it cannot be read again.
    private func load() async {
        isReading = true
        defer { isReading = false }
        do {
            let now = try await link.files.read(read?.path ?? file.path, of: file.session)
            problem = now.problem
            if now.data != nil || read == nil { read = now }
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// The page itself (`ReaderPage`), with JavaScript off.
private struct FileWebView: UIViewRepresentable {
    let read: FileRead
    let load: (String) async throws -> FileRead
    let follow: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.setURLSchemeHandler(context.coordinator, forURLScheme: ComputerFileURL.scheme)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.accessibilityIdentifier = "file-page"
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.load = load
        coordinator.follow = follow
        guard coordinator.shown != read else { return }
        // Read again, it goes on where the user was.
        if coordinator.shown != nil { coordinator.place = view.scrollView.contentOffset }
        coordinator.shown = read
        view.loadHTMLString(html, baseURL: ComputerFileURL.url(of: read.path))
    }

    private var html: String {
        guard ReadableFile(path: read.path) == .markdown else { return ReaderPage.picture(at: ComputerFileURL.url(of: read.path), named: read.path) }
        return ReaderPage.markdown(String(decoding: read.data ?? Data(), as: UTF8.self))
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKURLSchemeHandler {
        var load: (String) async throws -> FileRead = { FileRead(path: $0) }
        var follow: (URL) -> Void = { _ in }
        var shown: FileRead?
        var place: CGPoint?
        /// The pictures asked for and not given up by the page.
        private var asked: [ObjectIdentifier: Task<Void, Never>] = [:]

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            guard action.navigationType == .linkActivated else { return .allow }
            // Within the page.
            if url.fragment != nil, ComputerFileURL.path(of: url) == shown.flatMap({ ComputerFileURL.path(of: ComputerFileURL.url(of: $0.path)) }) { return .allow }
            follow(url)
            return .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let place else { return }
            self.place = nil
            webView.scrollView.contentOffset = place
        }

        /// A picture of the page's, asked of the computer.
        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
            let id = ObjectIdentifier(task)
            asked[id] = Task { [weak self] in
                guard let self, let url = task.request.url, let path = ComputerFileURL.path(of: url), ReadableFile(path: path) == .picture else {
                    return self?.end(task, id) { $0.didFailWithError(URLError(.unsupportedURL)) } ?? ()
                }
                let isShown = shown.map { ComputerFileURL.url(of: $0.path) == url } ?? false
                let data = isShown ? shown?.data : try? await load(path).data
                end(task, id) { task in
                    guard let data else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
                    task.didReceive(URLResponse(url: url, mimeType: ComputerFileURL.mimeType(of: path), expectedContentLength: data.count, textEncodingName: nil))
                    task.didReceive(data)
                    task.didFinish()
                }
            }
        }

        /// One the page gave up is not answered: WebKit ends the app for it.
        private func end(_ task: WKURLSchemeTask, _ id: ObjectIdentifier, _ answer: (WKURLSchemeTask) -> Void) {
            guard asked.removeValue(forKey: id) != nil else { return }
            answer(task)
        }

        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { asked.removeValue(forKey: ObjectIdentifier(task))?.cancel() }
    }
}
