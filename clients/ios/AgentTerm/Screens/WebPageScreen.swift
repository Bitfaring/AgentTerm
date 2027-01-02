import AgentTermClient
import AgentTermProtocol
import SwiftUI
import WebKit

/// An address of a computer's own that was touched in a terminal.
struct PageToOpen: Hashable, Identifiable {
    let address: LocalWebAddress
    var id: Self { self }
}

/// A page of a web server that only its computer reaches, through the
/// connection to that computer (`ComputerPorts`).
struct WebPageScreen: View {
    @ObservedObject var link: MacLink
    @StateObject private var page: WebPage
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    init(link: MacLink, page: PageToOpen) {
        self.link = link
        _page = StateObject(wrappedValue: WebPage(page.address, on: link))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if link.status != .connected { note("Reconnecting to \(link.name)…") }
                if let problem = page.problem {
                    ContentUnavailableView {
                        Label(page.address, systemImage: "globe")
                    } description: {
                        Text(problem).accessibilityIdentifier("page-problem")
                    } actions: {
                        Button(StateWords.tryAgain) { page.start() }.buttonStyle(.bordered)
                    }
                } else {
                    PageView(view: page.view)
                        .ignoresSafeArea(edges: .bottom)
                        .overlay { if !page.hasShown { ProgressView() } }
                }
                if let left = page.triesLeft {
                    HStack {
                        Text(ProPlan.webPagesLeft(left)).accessibilityIdentifier("page-tries")
                        Spacer()
                        Button("Get Pro") {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { ProStore.shared.offer(from: .webPage) }
                        }
                        .fontWeight(.semibold)
                    }
                    .font(.footnote)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Palette.panel)
                }
            }
            .background(Palette.canvas.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle(page.address)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() }.accessibilityIdentifier("page-done") }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text(page.title.isEmpty ? page.address : page.title).font(.headline).lineLimit(1)
                        Text(page.title.isEmpty ? link.name : page.address).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("page-title")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if page.canGoBack { button("Back", "chevron.backward") { page.view.goBack() } }
                    button("Reload", "arrow.clockwise") { page.reload() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Palette.tint)
        .onAppear { page.start() }
        .onDisappear { page.close() }
        // iOS takes away what an app in the background listens on.
        .onChange(of: scenePhase) { _, now in
            if now == .background { page.pause() }
            if now == .active { page.goOn() }
        }
        .onChange(of: link.status) { _, now in if now == .connected { page.goOn() } else { page.pause() } }
    }

    private func button(_ name: String, _ symbol: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Label(name, systemImage: symbol) }.accessibilityIdentifier("page-\(name.lowercased())")
    }

    private func note(_ words: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(words).font(.footnote).lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Palette.panel)
    }
}

private struct PageView: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

@MainActor
private final class WebPage: NSObject, ObservableObject {
    let view: WKWebView
    private let wanted: LocalWebAddress
    private unowned let link: MacLink

    @Published private(set) var title = ""
    /// As it is on the computer, without "http://".
    @Published private(set) var address: String
    @Published private(set) var canGoBack = false
    @Published private(set) var problem: String?
    @Published private(set) var hasShown = false
    /// Without Pro, once the page has opened.
    @Published private(set) var triesLeft: Int?

    /// The port of this device that has the computer's.
    private var here: Int?
    /// Counts what begins and ends listening: an answer that comes after the
    /// page was closed, or left, opens nothing.
    private var attempt = 0
    private var isListening = false
    private var stopped: Date?
    private var watches: [NSKeyValueObservation] = []

    init(_ address: LocalWebAddress, on link: MacLink) {
        wanted = address
        self.link = link
        self.address = Self.short(address.url)
        let configuration = WKWebViewConfiguration()
        // Each computer's apart: "localhost:3000" is another site on each.
        // Kept, so that the user stays signed in to what they build.
        if let store = WebPagesKept.store(link.id) { configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: store) }
        configuration.allowsInlineMediaPlayback = true
        view = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        view.accessibilityIdentifier = "web-page"
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(pulled), for: .valueChanged)
        view.scrollView.refreshControl = refresh
        watches = [
            view.observe(\.title) { [weak self] view, _ in MainActor.assumeIsolated { self?.title = view.title ?? "" } },
            view.observe(\.canGoBack) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoBack = view.canGoBack } },
            view.observe(\.url) { [weak self] view, _ in MainActor.assumeIsolated { self?.moved(to: view.url) } },
        ]
    }

    private static func short(_ url: URL) -> String {
        var text = url.absoluteString
        for scheme in ["http://", "https://"] where text.lowercased().hasPrefix(scheme) { text.removeFirst(scheme.count) }
        return text.hasSuffix("/") ? String(text.dropLast()) : text
    }

    private func moved(to url: URL?) {
        guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        if parts.port == here, LocalWebAddress(url.absoluteString) != nil { parts.port = wanted.port }
        address = Self.short(parts.url ?? url)
    }

    // MARK: Its connection

    /// Opens the page, or opens it again after it could not be.
    func start() {
        problem = nil
        Task { await listen(loading: true) }
    }

    /// The app is in front again, or the computer is back.
    func goOn() {
        guard !isListening, problem == nil, link.status == .connected else { return }
        Task { await listen(loading: !hasShown) }
    }

    func pause() {
        attempt += 1
        isListening = false
        link.ports.use(nil)
    }

    func close() {
        pause()
        view.stopLoading()
    }

    private func listen(loading: Bool) async {
        pause()
        let mine = attempt
        isListening = true
        do {
            let others = try await link.files.web(port: wanted.port)
            guard mine == attempt else { return }
            guard let connection = link.connection?.direct else { throw ComputerFiles.Problem(FileWords.notConnected(link.name)) }
            let ports = ComputerPorts(through: connection)
            link.ports.use(ports)
            let port = await ports.open(wanted.port, before: here)
            // Closed with the pause that came meanwhile.
            guard mine == attempt else { return }
            guard let port else { throw ComputerFiles.Problem(WebWords.noPort) }
            // What the page calls beside its own server: only at the same port
            // is it found.
            for other in others { _ = await ports.open(other, onlyTheSame: true) }
            guard mine == attempt else { return }
            let moved = here != nil && here != port
            here = port
            if loading || moved { view.load(URLRequest(url: url(at: port), cachePolicy: .reloadIgnoringLocalCacheData)) }
        } catch {
            guard mine == attempt else { return }
            pause()
            // Connected again, it goes on by itself.
            if link.status == .connected { problem = error.localizedDescription }
        }
    }

    private func url(at port: Int) -> URL {
        var parts = URLComponents(url: wanted.url, resolvingAgainstBaseURL: false)
        parts?.port = port
        return parts?.url ?? wanted.url
    }

    // MARK: The page

    func reload() {
        if !isListening || view.url == nil { start() } else { view.reload() }
    }

    @objc private func pulled() {
        view.scrollView.refreshControl?.endRefreshing()
        reload()
    }

    private func failed(_ error: Error) {
        let code = (error as NSError).code
        // Another page was asked for meanwhile, or the connection is being mended.
        guard code != NSURLErrorCancelled, (error as NSError).domain == NSURLErrorDomain, link.status == .connected else { return }
        let isGone = [NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost].contains(code)
        problem = isGone ? WebWords.nothingListens(wanted.port, on: link.name) : error.localizedDescription
    }
}

extension WebPage: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !hasShown else { return }
        hasShown = true
        WebTries.opened()
        if !ProStore.shared.isPro { triesLeft = WebTries.left }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }

    /// iOS stopped the page. Once it is loaded again; a page that is stopped
    /// at once again would be so without end.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        defer { stopped = Date() }
        if let stopped, Date().timeIntervalSince(stopped) < 30 { problem = WebWords.pageStopped } else { reload() }
    }

    /// What a development server signs itself is taken from the computer's
    /// own ports alone, which nobody is in between of.
    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust,
            LocalWebAddress("https://\(space.host):\(space.port)") != nil
        else { return (.performDefaultHandling, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }

    /// A link to a window of its own opens in this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil { webView.load(action.request) }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await ask(message, cancels: false)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await ask(message, cancels: true) != nil
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        await ask(prompt, cancels: true, field: defaultText ?? "")
    }

    /// - Returns: What was written, or nothing of it; nil when it was cancelled.
    private func ask(_ message: String, cancels: Bool, field: String? = nil) async -> String? {
        var top = view.window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        guard let top, view.window != nil else { return nil }
        return await withCheckedContinuation { answered in
            let alert = UIAlertController(title: address, message: message, preferredStyle: .alert)
            if let field { alert.addTextField { $0.text = field } }
            if cancels { alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in answered.resume(returning: nil) }) }
            alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in answered.resume(returning: alert?.textFields?.first?.text ?? "") })
            top.present(alert, animated: true)
        }
    }
}

/// What the pages of a computer keep on this iPhone: who is signed in, and
/// what their servers store in a browser.
@MainActor
enum WebPagesKept {
    fileprivate static func store(_ mac: String) -> UUID? { UUID(uuidString: mac) }

    static func forget(_ mac: String) {
        guard let store = store(mac) else { return }
        // `remove` ends the app when nothing of WebKit ran before it
        // (iOS 27.3): a store of any kind starts it.
        _ = WKWebsiteDataStore.nonPersistent()
        WKWebsiteDataStore.remove(forIdentifier: store) { problem in
            if let problem { NSLog("AgentTerm: what a computer's web pages kept was not deleted: %@", problem.localizedDescription) }
        }
    }
}
