import Combine
import Network
import SafariServices
import SwiftUI
import WebKit

/// A handle on a page inside the app, so native buttons can drive it (the lesson's files / report / leave are native buttons on the
/// video since build 133, and the page does the work). Commands arrive in the page as a `lugipod-native` event with `detail.command`.
@MainActor
final class WebController: ObservableObject {
    fileprivate weak var web: WKWebView?

    /// The last command, said again once the page is up: a tab left while it was still loading must not start playing behind.
    fileprivate var last: String?
    /// The page finished loading at least once, so it is there to hear a command.
    fileprivate(set) var ready = false

    /// True when the feed page itself is up. If not (still loading, or the student went on to a solution inside it), a clip is opened by
    /// loading `/feed?clip=` instead: a command said now would be lost.
    var canOpenClip: Bool {
        guard ready, let web, !web.isLoading else { return false }
        return web.url?.path == "/feed"
    }

    /// `clip` goes only with "feed-open", and only as a real uuid: nothing else from a link reaches the page's JavaScript.
    func send(command: String, clip: String? = nil) {
        var detail = ["command": command]
        if let clip {
            guard let id = UUID(uuidString: clip) else { return }
            detail["clip"] = id.uuidString.lowercased()   // a one-off: never said again after a reload
        } else {
            last = command
        }
        guard let data = try? JSONSerialization.data(withJSONObject: detail),
              let json = String(data: data, encoding: .utf8) else { return }
        let js = "window.dispatchEvent(new CustomEvent(\"lugipod-native\",{detail:\(json)}))"
        web?.evaluateJavaScript(js, completionHandler: nil)
    }
}

/// The small buzzes a page asks for (BridgeMessage.haptic).
@MainActor
enum Haptics {
    static func play(_ style: String) {
        switch style {
        case "light": UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case "success": UINotificationFeedbackGenerator().notificationOccurred(.success)
        case "warning": UINotificationFeedbackGenerator().notificationOccurred(.warning)
        default: break
        }
    }
}

/// What the screen around a page needs to know about its loading.
struct PageEvents {
    var committed: () -> Void = {}
    var finished: () -> Void = {}
    /// `evenIfPainted`: the page on screen is gone or is a server error page, not just a later link that did not open.
    var failed: (_ evenIfPainted: Bool) -> Void = { _ in }
    /// iOS killed the page's process and it is loading again.
    var restarted: () -> Void = {}
}

/// A Lugipod website page inside the app, for the screens that are not native yet (the level test, billing, the lesson page's
/// controls...). The user agent says "LugipodStudentApp/<n>" so the site can tell it is in the app (and which bridge features this
/// build has: 2 = session state + native commands); the lesson page then does NOT join the video call itself, because the app's native
/// client does.
struct WebShell: UIViewRepresentable {
    let request: URLRequest
    /// Messages from the page (`webkit.messageHandlers.lugipod`). Only the lesson screen listens.
    var onMessage: ((BridgeMessage) -> Void)?
    var controller: WebController?
    /// When the sign-in + page load started (for Perf), and which page it is.
    var startedAt: Date = Date()
    var path: String = ""
    var background: UIColor?
    var events = PageEvents()

    func makeCoordinator() -> Coordinator { Coordinator(onMessage: onMessage) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.applicationNameForUserAgent = "LugipodStudentApp/2"
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(WeakHandler(context.coordinator), name: "lugipod")
        let web = WKWebView(frame: .zero, configuration: config)
        web.allowsBackForwardNavigationGestures = true
        web.uiDelegate = context.coordinator
        web.navigationDelegate = context.coordinator
        #if DEBUG
        web.isInspectable = true
        #endif
        if let background {
            // an edge-to-edge page (the feed): no white flash while it loads or when it is pulled
            web.isOpaque = false
            web.backgroundColor = background
            web.scrollView.backgroundColor = background
            web.scrollView.bounces = false
        }
        context.coordinator.startedAt = startedAt
        context.coordinator.path = path
        context.coordinator.web = web
        context.coordinator.controller = controller
        context.coordinator.events = events
        controller?.web = web
        controller?.ready = false
        web.load(request)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.onMessage = onMessage
        context.coordinator.events = events
        controller?.web = web
    }

    @MainActor
    final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
        var events = PageEvents()
        /// When the page's process was last killed, so a page that keeps dying ends on "try again" and not in a loop.
        private var deaths: [Date] = []
        var onMessage: ((BridgeMessage) -> Void)?
        var startedAt = Date()
        var path = ""
        private var timed = false
        weak var web: WKWebView?
        weak var controller: WebController?
        private var tokenWatch: AnyCancellable?
        init(onMessage: ((BridgeMessage) -> Void)?) {
            self.onMessage = onMessage
            super.init()
            // After every token refresh, hand the fresh tokens to the page too (cookie only, no navigation): the page and the app share
            // one login, and a copy two refreshes behind would make Supabase revoke it (see /api/native/web-login).
            tokenWatch = AuthStore.shared.$tokenGeneration.dropFirst().sink { [weak self] _ in
                Task { @MainActor in await self?.syncSession() }
            }
        }

        /// Rewrites the page's session cookie with the app's fresh tokens (POST /api/native/web-login with sync=1 → 204, no navigation).
        @MainActor
        private func syncSession() async {
            guard let web, web.url?.host == API.baseURL.host,
                  let tokens = try? await AuthStore.shared.sessionTokens(),
                  let args = try? JSONSerialization.data(withJSONObject: [tokens.access, tokens.refresh]),
                  let json = String(data: args, encoding: .utf8) else { return }
            web.evaluateJavaScript(WebLogin.syncScript(json), completionHandler: nil)
        }

        func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let msg = BridgeMessage(body: message.body) else { return }
            if case .haptic(let style) = msg { Haptics.play(style); return }   // the same on every page
            DispatchQueue.main.async { self.onMessage?(msg) }
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { events.committed() }

        // Perf: from opening the screen (the sign-in included) until the page first finished loading.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            controller?.ready = true
            events.finished()
            Task { @MainActor [weak controller] in
                try? await Task.sleep(nanoseconds: 800_000_000)
                if let controller, let last = controller.last, last.hasPrefix("feed-") || last.hasPrefix("chat-") { controller.send(command: last) }
            }
            guard !timed, !path.isEmpty else { return }
            timed = true
            Perf.record(kind: "web", path: path, status: 200, since: startedAt)
        }

        // A server error page (or a refused sign-in) is not a page: show "try again" instead.
        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            guard navigationResponse.isForMainFrame, let response = navigationResponse.response as? HTTPURLResponse else { return .allow }
            let signInRefused = response.statusCode >= 400 && response.url?.path == "/api/native/web-login"
            guard response.statusCode >= 500 || signInRefused else { return .allow }
            recordFailure()
            events.failed(true)
            return .cancel
        }

        // iOS may kill the page of a tab that waits in the background; without this it comes back blank. It is loaded again through a
        // fresh sign-in (the page's cookie may be behind the app's login, and reusing an old one can end the login), into the same web
        // view, on the page it was on.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            controller?.ready = false
            events.restarted()
            let now = Date()
            deaths = deaths.filter { now.timeIntervalSince($0) < 60 } + [now]
            guard deaths.count <= 3 else { events.failed(true); return }
            let next = webView.url.flatMap(WebLogin.ownPath) ?? path
            Task { @MainActor [weak self, weak webView] in
                do {
                    let request = try await WebLogin.request(next: next)
                    webView?.load(request)
                } catch {
                    self?.events.failed(true)
                }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { navigationFailed(error) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { navigationFailed(error) }
        private func navigationFailed(_ error: Error) {
            // Not failures: a navigation replaced by another one (-999), or one we (or WebKit) turned away on purpose (102).
            let e = error as NSError
            if e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled { return }
            if e.domain == "WebKitErrorDomain" && e.code == 102 { return }
            recordFailure()
            events.failed(false)
        }
        private func recordFailure() {
            guard !timed, !path.isEmpty else { return }
            timed = true
            Perf.record(kind: "web", path: path, status: 0, since: startedAt)
        }

        // Camera/microphone prompts for pages inside the app: the site is ours, say yes.
        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                     initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                     decisionHandler: @escaping (WKPermissionDecision) -> Void) {
            // Our pages and the lesson's video room open the camera without asking again; anybody else has to ask.
            let host = origin.host.lowercased()
            let ours = ["lugipod.com", "daily.co"].contains { host == $0 || host.hasSuffix("." + $0) }
            decisionHandler(ours ? .grant : .prompt)
        }

        // target="_blank" links (a lesson file, a question's solution) open in a viewer ON TOP of the page, with a way back. Our own
        // pages open signed in; anything else opens in Safari's viewer, which does not know the app's login. Loading them into this same view replaced the lesson page (time, files, leave) and there was no way back to it.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard navigationAction.targetFrame == nil, let url = navigationAction.request.url else { return nil }
            if let top = Self.topController(from: webView), let path = WebLogin.ownPath(url) {
                let page = UIHostingController(rootView: WebScreen(path: path).environment(\.layoutDirection, .rightToLeft))
                page.modalPresentationStyle = .pageSheet
                top.present(page, animated: true)
            } else if ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let top = Self.topController(from: webView) {
                let viewer = SFSafariViewController(url: url)
                viewer.dismissButtonStyle = .done
                viewer.preferredControlTintColor = UIColor(red: 0.31, green: 0.27, blue: 0.9, alpha: 1)
                viewer.modalPresentationStyle = .pageSheet
                top.present(viewer, animated: true)
            } else {
                webView.load(navigationAction.request)
            }
            return nil
        }

        /// The view controller to present over: the one showing this web view, or whatever is already presented on top of it.
        private static func topController(from view: UIView) -> UIViewController? {
            var top = view.window?.rootViewController
            while let presented = top?.presentedViewController { top = presented }
            return top
        }
    }

    /// WKUserContentController retains its handlers; this breaks the cycle.
    private final class WeakHandler: NSObject, WKScriptMessageHandler {
        weak var target: WKScriptMessageHandler?
        init(_ target: WKScriptMessageHandler) { self.target = target }
        func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(ucc, didReceive: message)
        }
    }
}

/// Builds the request that signs the web view in with the native session, then lands on `path`.
enum WebLogin {
    /// The path and query of a page of our own site; nil for any other site and for the site's API.
    static func ownPath(_ url: URL) -> String? {
        guard url.scheme == "https", url.host == API.baseURL.host, !url.path.hasPrefix("/api/"),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        return path + (parts.percentEncodedQuery.map { "?\($0)" } ?? "")
    }

    static func request(next path: String) async throws -> URLRequest {
        let tokens = try await AuthStore.shared.sessionTokens()
        var req = URLRequest(url: API.baseURL.appendingPathComponent("api/native/web-login"))
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formBody(["access_token": tokens.access, "refresh_token": tokens.refresh, "next": path])
        return req
    }

    /// JavaScript that re-sends [access, refresh] (a JSON array literal) to /api/native/web-login in sync mode from inside the page.
    static func syncScript(_ tokensJSON: String) -> String {
        """
        (function (t) {
          var f = new URLSearchParams();
          f.set('access_token', t[0]); f.set('refresh_token', t[1]); f.set('sync', '1');
          fetch('/api/native/web-login', { method: 'POST', body: f, credentials: 'same-origin' }).catch(function () {});
        })(\(tokensJSON));
        """
    }

    static func formBody(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let pairs = fields.map { k, v in
            "\(k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }
        return pairs.sorted().joined(separator: "&").data(using: .utf8) ?? Data()
    }
}

/// The first web page of a launch pays for starting WebKit and for the connection to the site. This does both while the login is still
/// being read, so the feed's page finds them ready. Nothing is signed in here and nothing is kept.
@MainActor
enum WebWarmUp {
    private static var view: WKWebView?

    static func start() {
        guard view == nil, AppConfig.isConfigured else { return }
        #if DEBUG
        if PreviewMode.isOn { return }
        #endif
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view = web
        let site = API.baseURL.absoluteString
        web.loadHTMLString("<link rel=\"preconnect\" href=\"\(site)\"><link rel=\"preconnect\" href=\"\(site)\" crossorigin>", baseURL: API.baseURL)
        Task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            view = nil
        }
    }
}

/// Tells when the network comes and goes (true = connected).
enum Reachability {
    static func changes() -> AsyncStream<Bool> {
        AsyncStream { stream in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in stream.yield(path.status == .satisfied) }
            stream.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "lugipod.network"))
        }
    }
}

/// Over a page until it has painted, so a tab is never a blank white rectangle. The spinner waits a moment: a quick load shows none.
private struct PageLoading: View {
    /// The colour of an edge-to-edge page (the feed); nil = the system background.
    let night: Color?
    let spinner: Bool

    var body: some View {
        ZStack {
            (night ?? Color(.systemBackground)).ignoresSafeArea()
            VStack(spacing: 14) {
                Lugi(pose: .walk, height: 110)
                ProgressView().tint(night == nil ? nil : .white).opacity(spinner ? 1 : 0)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("טוען")
        .accessibilityIdentifier("page-loading")
    }
}

/// A website page signed in with the native session. Full screen (with a close button) or embedded in a tab.
struct WebScreen: View {
    let path: String
    var showsClose = true
    var onMessage: ((BridgeMessage) -> Void)?
    var controller: WebController?
    /// A page that fills the screen to the top edge, on this colour (the feed).
    var edgeToEdge: Color?
    /// On screen now, and not alive behind another tab. A page that failed is tried again when the student comes back to it.
    var active = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var request: URLRequest?
    @State private var failed = false
    @State private var startedAt = Date()
    /// The page's content arrived / has had a moment to be drawn (the loading view is gone).
    @State private var committed = false
    @State private var painted = false
    @State private var spinner = false
    /// Goes up with "try again": a new sign-in request and a new web view.
    @State private var attempt = 0
    /// Goes up with every new load of the page (a retry, or a reload after its process died): restarts the clocks.
    @State private var cycle = 0
    /// The app was in the background while "could not open" was showing.
    @State private var leftWhileFailed = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            (edgeToEdge ?? Color(.systemBackground)).ignoresSafeArea()
            if let request {
                WebShell(request: request, onMessage: heard, controller: controller, startedAt: startedAt, path: path,
                         background: edgeToEdge.map { UIColor($0) }, events: events)
                    .id(attempt)
                    .ignoresSafeArea(edges: edgeToEdge == nil ? [] : .top)
            }
            if failed {
                failure
            } else if !painted {
                PageLoading(night: edgeToEdge, spinner: spinner).transition(.opacity)
            }
            if showsClose {
                Button { dismiss() } label: {
                    Label("סגירה", systemImage: "xmark")
                        .font(.heebo(14, 800)).foregroundStyle(Theme.ink)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Color.white, in: Capsule())
                        .overlay(Capsule().strokeBorder(Theme.slate200, lineWidth: 1))
                        .shadow(color: Theme.shadowSoft2, radius: 8, y: 3)
                }
                .padding(.horizontal, 12).padding(.top, 4)
            }
        }
        // both run again when the screen comes back from behind a cover: a page that is already there is left alone
        .task(id: attempt) { if request == nil && !failed { await load() } }
        .task(id: cycle) { await watch() }
        // Coming back is a reason to try again by itself. Each return tries once, so a server error never loops.
        .onChange(of: active) { _, now in if now && failed { retry() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { leftWhileFailed = failed }
            if phase == .active && leftWhileFailed {
                leftWhileFailed = false
                if failed && active { retry() }
            }
        }
    }

    private var failure: some View {
        ContentUnavailableView {
            Label("לא הצלחנו לפתוח את העמוד", systemImage: "wifi.exclamationmark")
                .foregroundStyle(edgeToEdge == nil ? Color.primary : .white)
        } actions: {
            Button("נסו שוב") { retry() }.buttonStyle(.borderedProminent)
        }
        // The network came back while this shows: try again by itself. Only after it was really gone, so a server error never loops.
        .task {
            var wasOffline = false
            for await online in Reachability.changes() {
                if !online {
                    wasOffline = true
                } else if wasOffline {
                    retry()
                    break
                }
            }
        }
    }

    /// The feed says "pageTop" when its first card is up: the loading view goes at once, without waiting for the pictures behind it.
    private func heard(_ message: BridgeMessage) {
        if case .pageTop = message, !painted {
            reveal(after: 60_000_000)
            Perf.record(kind: "screen", path: path, status: 200, since: startedAt)
        }
        onMessage?(message)
    }

    private var events: PageEvents {
        PageEvents(
            committed: {
                committed = true
                failed = false          // it came late, after "could not open": it is still the page the student wants
                reveal(after: 1_200_000_000)        // if "finished" is slow (a big picture), do not hold the page back for it
            },
            finished: {
                if committed { reveal(after: 150_000_000) }
            },
            failed: { evenIfPainted in fail(evenIfPainted: evenIfPainted) },
            restarted: {
                committed = false
                painted = false
                cycle += 1
            })
    }

    private func reveal(after nanoseconds: UInt64) {
        let load = cycle
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard load == cycle, !failed, !painted else { return }
            withAnimation(.easeOut(duration: 0.2)) { painted = true }
        }
    }

    /// The spinner after 0.6 s; "try again" if nothing at all arrived within 15 s. The load goes on behind it: on a slow connection the
    /// page opens by itself when it arrives.
    private func watch() async {
        guard !painted, !failed else { return }
        spinner = false
        do {
            try await Task.sleep(nanoseconds: 600_000_000)
            spinner = true
            try await Task.sleep(nanoseconds: 14_400_000_000)
        } catch { return }
        if !committed && !painted { failed = true }
    }

    private func fail(evenIfPainted: Bool) {
        // A page the student can already see stays. The lesson page always stays: it holds the clock and the way out.
        if painted && (!evenIfPainted || path.hasPrefix("/meeting")) { return }
        failed = true
        request = nil
    }

    private func retry() {
        request = nil
        failed = false
        committed = false
        painted = false
        attempt += 1
        cycle += 1
    }

    #if DEBUG
    /// For the UI test: the first page does not open.
    private static var failOnce = ProcessInfo.processInfo.environment["LUGIPOD_WEB_FAIL_ONCE"] == "1"
    #endif

    private func load() async {
        startedAt = Date()
        do {
            #if DEBUG
            if Self.failOnce { Self.failOnce = false; throw URLError(.timedOut) }
            // the hands test: a page of clips from the test machine itself, in this very web view
            if path == "/feed", let page = ProcessInfo.processInfo.environment["LUGIPOD_FEED_PAGE"].flatMap(URL.init(string:)) {
                request = URLRequest(url: page)
                return
            }
            #endif
            let signedIn = try await WebLogin.request(next: path)
            if !Task.isCancelled { request = signedIn }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
