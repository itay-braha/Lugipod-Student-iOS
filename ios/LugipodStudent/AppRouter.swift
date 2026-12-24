import Foundation

struct WebTarget: Identifiable, Equatable {
    let id = UUID()
    let path: String
}

/// Where the app is: which tab, whether the bell is open, and which website page is open full screen.
/// Push taps and alert rows both go through `open(path:)` with the paths the server puts on each alert.
@MainActor
final class AppRouter: ObservableObject {
    enum Tab: Hashable { case feed, home, lugichat, practice, friends, more }

    @Published var tab: Tab = .feed {
        didSet { if oldValue != tab { moved = true } }
    }
    /// Someone (a tap, a push, an alert) already chose where to be: the launch rule below no longer moves them.
    private(set) var moved = false
    /// The feed's night page is on screen: the clock and the battery turn light (LugipodStudentApp reads it).
    @Published var night = false
    @Published var web: WebTarget?
    @Published var showAlerts = false
    /// The welcome tour (first launch, and "סיור היכרות" in עוד).
    @Published var showTour = false
    /// Asks the home to open the "link a parent" sheet (the reminder alert and its push point here).
    @Published var showParentLink = false
    /// A clip a link asked for; MainTabView opens it in the feed and clears this.
    @Published var feedClip: String?
    /// A friend's challenge a link asked for (`/feed?challenge=`); opened and cleared like a clip.
    @Published var feedChallenge: String?

    init() {
        #if DEBUG
        if let preview = PreviewMode.tab() { tab = preview }
        showAlerts = PreviewMode.opensAlerts
        // Store screenshots (see AuthStore.autologin): which tab to open, and the bell.
        let env = ProcessInfo.processInfo.environment
        switch env["LUGIPOD_TAB"] {
        case "home": tab = .home
        case "lugichat": tab = .lugichat
        case "practice": tab = .practice
        case "friends": tab = .friends
        case "more": tab = .more
        default: break
        }
        if env["LUGIPOD_TAB"] != nil || PreviewMode.isOn { moved = true }
        if env["LUGIPOD_ALERTS"] == "1" { showAlerts = true }
        if env["LUGIPOD_TOUR"] == "1" { showTour = true }
        #endif
    }

    /// Where the app opens (server docs/FEED.md §7): on the feed, except when a lesson can be joined now or starts within half an hour, or
    /// when the server turned the feed-first start off. `nil` home (nothing known yet) = the feed.
    static func startTab(home: StudentHome?, now: Date = Date()) -> Tab {
        guard let home else { return .feed }
        if home.feedFirst == false { return .home }
        let soon = home.groups.contains { g in
            g.upcoming.contains { $0.excused != true && $0.phase(now: now) != .ended && $0.scheduledAt.timeIntervalSince(now) <= 30 * 60 }
        }
        return soon ? .home : .feed
    }

    /// Applied from the saved copy at launch and again when the fresh home arrives; never after the student moved on their own.
    func applyStart(home: StudentHome?) {
        guard !moved, web == nil, !showAlerts else { return }
        let start = Self.startTab(home: home)
        guard start != tab else { return }
        tab = start
        moved = false
    }

    func open(path: String) {
        moved = true
        switch Self.destination(for: path) {
        case .tab(let t): showAlerts = false; tab = t
        case .feedClip(let id):
            showAlerts = false
            // a page lying over the tabs closes, but a lesson is never left because of a link
            if let cover = web, !cover.path.hasPrefix("/meeting") { web = nil }
            tab = .feed
            feedClip = id
        case .feedChallenge(let code):
            showAlerts = false
            if let cover = web, !cover.path.hasPrefix("/meeting") { web = nil }
            tab = .feed
            feedChallenge = code
        case .alerts: showAlerts = true
        case .linkParent:
            let wasOpen = showAlerts
            showAlerts = false
            tab = .home
            Task {
                if wasOpen { try? await Task.sleep(nanoseconds: 450_000_000) }
                showParentLink = true
            }
        case .web(let p):
            // A sheet and a full-screen cover cannot be presented together: close the bell first.
            if showAlerts {
                showAlerts = false
                Task {
                    try? await Task.sleep(nanoseconds: 450_000_000)
                    web = WebTarget(path: p)
                }
            } else {
                web = WebTarget(path: p)
            }
        }
    }

    /// Signed out: nothing of the previous person stays open or waiting.
    func reset() {
        web = nil
        showAlerts = false
        showTour = false
        showParentLink = false
        feedClip = nil
        feedChallenge = nil
        night = false
        tab = .feed
        moved = false
    }

    enum Destination: Equatable { case tab(Tab), feedClip(String), feedChallenge(String), alerts, linkParent, web(String) }

    /// The path for a link into the feed (`lugipod://feed?clip=` or `https://lugipod.com/feed?clip=`); nil for every other link.
    static func feedPath(from url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let scheme = parts.scheme?.lowercased()
        let host = parts.host?.lowercased()
        let ours = (scheme == "lugipod" && host == "feed")
            || (scheme == "https" && (host == "lugipod.com" || host == "www.lugipod.com") && parts.path == "/feed")
        guard ours else { return nil }
        return "/feed" + (parts.percentEncodedQuery.map { "?\($0)" } ?? "")
    }

    /// `/home`, `/feed` (and `/feed?clip=<uuid>`), `/alerts`, `/lugichat` (native), and website paths (the lesson room, the dashboard, ...).
    static func destination(for path: String) -> Destination {
        if path == "/home" || path == "/" { return .tab(.home) }
        if path == "/alerts" { return .alerts }
        if path == "/link-parent" { return .linkParent }
        if path == "/feed" { return .tab(.feed) }
        if path.hasPrefix("/feed?") {
            let query = URLComponents(string: path)?.queryItems
            let clip = query?.first { $0.name == "clip" }?.value
            if let clip, let id = UUID(uuidString: clip) { return .feedClip(id.uuidString.lowercased()) }
            if let code = query?.first(where: { $0.name == "challenge" })?.value?.lowercased(), code.range(of: "^[a-z2-9]{8}$", options: .regularExpression) != nil {
                return .feedChallenge(code)
            }
            return .tab(.feed)
        }
        if path.hasPrefix("/lugichat") { return .tab(.lugichat) }
        if path.hasPrefix("/") && !path.hasPrefix("//") { return .web(path) }
        return .tab(.home)
    }
}
