import SwiftUI

/// The bell, as a shared object: the alerts sheet shows it, the home header and the app icon show its count.
@MainActor
final class InboxModel: ObservableObject {
    @Published private(set) var alerts: [AlertItem] = []
    @Published private(set) var unread = 0
    @Published private(set) var loaded = false
    @Published var error: String?

    init() {
        #if DEBUG
        if PreviewMode.isOn { return }
        #endif
        // the bell from the last visit at once (its count on the home header too), then the fresh one
        if let raw = LocalCache.read("alerts"), let r = try? API.decoder.decode(AlertsResponse.self, from: raw) {
            alerts = r.alerts
            unread = r.unread
            loaded = true
        }
    }

    func load() async {
        do {
            let raw = try await API.request("GET", "/api/native/alerts")
            let r = try API.decoder.decode(AlertsResponse.self, from: raw)
            LocalCache.write("alerts", raw)
            alerts = r.alerts
            unread = r.unread
            error = nil
            loaded = true
            PushNotifications.shared.setBadge(r.unread)
        } catch APIError.notSignedIn {
            await AuthStore.shared.sessionLost("MainTabView")
        } catch {
            self.error = "לא הצלחנו לטעון את ההתראות"
        }
    }

    func markRead(_ ids: [String]) async {
        let set = Set(ids)
        let now = Date()
        alerts = alerts.map { a in
            set.contains(a.id) && a.isUnread
                ? AlertItem(id: a.id, type: a.type, title: a.title, body: a.body, emoji: a.emoji, createdAt: a.createdAt, readAt: now, path: a.path)
                : a
        }
        unread = alerts.filter(\.isUnread).count
        PushNotifications.shared.setBadge(unread)
        _ = try? await API.post("/api/native/alerts", json: ["ids": ids])
    }

    func markAllRead() async {
        await markRead(alerts.filter(\.isUnread).map(\.id))
        _ = try? await API.post("/api/native/alerts", json: ["all": true])
    }
}

/// The student's home data, shared by the tabs. It starts from the copy kept on disk, so the screen is never empty on launch.
@MainActor
final class HomeModel: ObservableObject {
    @Published private(set) var data: StudentHome?
    @Published private(set) var loading = false
    @Published var error: String?
    /// An open "same time next week?" offer, if there is one for this student.
    @Published private(set) var encore: ActiveRebook?

    init() {
        #if DEBUG
        if PreviewMode.isOn { return }
        #endif
        if let raw = LocalCache.read("home"), let cached = try? API.decoder.decode(StudentHome.self, from: raw) { data = cached }
    }

    func load() async {
        loading = true
        defer { loading = false }
        // the "same time next week?" offer is independent of the home: asked at the same time, not after it
        async let offer = Rebook.active()
        do {
            let raw = try await API.request("GET", "/api/native/student/home")
            data = try API.decoder.decode(StudentHome.self, from: raw)
            LocalCache.write("home", raw)
            error = nil
            encore = await offer
            DebugLog.write("home.load ok: \(data?.groups.count ?? -1) groups")
        } catch APIError.notAStudent {
            await AuthStore.shared.signOut(notice: APIError.notAStudentNotice, reason: "not_a_student")
        } catch APIError.notSignedIn {
            await AuthStore.shared.sessionLost("MainTabView")
        } catch {
            DebugLog.write("home.load failed: \(error)")
            // Keep showing what we have; only say something when there is nothing to show.
            if data == nil { self.error = "לא הצלחנו לטעון את הנתונים. בדקו חיבור ונסו שוב." }
        }
    }
}

/// The bottom bar: one colour per place, so the app is easy to read at a glance.
struct AppTabBar: View {
    @Binding var selection: AppRouter.Tab

    private struct Item { let tab: AppRouter.Tab; let title: String; let icon: String; let color: Color }
    var feed = true
    private var items: [Item] { [
        // docs/FEED.md, website repo: the feed first; the daily practice moved to עוד. With the feed off, the bar is as it was.
        feed ? Item(tab: .feed, title: "לוגיפיד", icon: "play.square.stack.fill", color: Theme.brand600)
             : Item(tab: .practice, title: "תרגול", icon: "flame.fill", color: Theme.brand600),
        Item(tab: .home, title: "הקבוצות", icon: "house.fill", color: Theme.brand600),
        Item(tab: .lugichat, title: "לוגיצ׳אט", icon: "sparkles", color: Theme.orange500),
        Item(tab: .friends, title: "חברים", icon: "person.2.fill", color: Color(hex: 0xEC4899)),
        Item(tab: .more, title: "עוד", icon: "square.grid.2x2.fill", color: Theme.emerald600),
    ] }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.tab) { item in
                let on = selection == item.tab
                if item.tab == .lugichat {
                    // the centre: Lugichat, raised, always in our orange — the feature we want noticed
                    Button { selection = item.tab } label: {
                        VStack(spacing: 3) {
                            ZStack {
                                Circle().fill(LinearGradient(colors: [Color(hex: 0xFB923C), Color(hex: 0xEA580C)], startPoint: .top, endPoint: .bottom))
                                    .frame(width: 60, height: 60)
                                    .shadow(color: Color(hex: 0xEA580C).opacity(0.55), radius: 9, y: 5)
                                    .overlay(Circle().strokeBorder(Color.white, lineWidth: 3))
                                // Lugifox himself (the head), on a cream disc inside the orange ring
                                Image("Lugi-peek").resizable().scaledToFill()
                                    .frame(width: 66, height: 66)
                                    .offset(y: 9)
                                    .frame(width: 48, height: 48)
                                    .background(Color(hex: 0xFFF7ED))
                                    .clipShape(Circle())
                            }
                            .offset(y: -14)
                            .padding(.bottom, -14)
                            Text(item.title).font(.heebo(11, 900)).foregroundStyle(Theme.orange500)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.title)
                    .accessibilityAddTraits(on ? .isSelected : [])
                } else {
                Button { selection = item.tab } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.icon)
                            .font(.system(size: 19, weight: .heavy))
                            .foregroundStyle(on ? .white : item.color)
                            .frame(width: 60, height: 34)
                            .background { if on { Capsule().fill(item.color.gradient).shadow(color: item.color.opacity(0.45), radius: 6, y: 3) } }
                        Text(item.title).font(.heebo(11, on ? 900 : 700)).foregroundStyle(on ? item.color : Theme.slate600)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .frame(maxWidth: 560)
        .padding(.top, 8).padding(.bottom, 4)
        .frame(maxWidth: .infinity)
        .background(Color.white.shadow(.drop(color: Theme.shadowSoft2, radius: 8, y: -2)), ignoresSafeAreaEdges: .bottom)
    }
}

struct MainTabView: View {
    @EnvironmentObject private var router: AppRouter
    @StateObject private var inbox = InboxModel()
    @StateObject private var home = HomeModel()
    @StateObject private var daily = DailyModel()
    @StateObject private var chat = LugichatModel()
    @StateObject private var friends = FriendsModel()
    @EnvironmentObject private var celebration: CelebrationCenter
    @Environment(\.scenePhase) private var scenePhase
    /// Set once the welcome tour has been shown (finished or skipped). "עוד" can open it again.
    @AppStorage("lugipod.tour.v1") private var tourSeen = false
    /** a picture shared into Lugichat from another app: its conversation opens natively, over the tabs */
    @State private var sharedChat = false
    @StateObject private var feedPage = WebController()
    /// Lugichat's page stays alive behind the other tabs too: the conversation, a half-written question, and no waiting. It is made
    /// quietly after the first screen is up, so even the first press finds it there.
    @StateObject private var chatPage = WebController()
    @State private var chatOpened = false
    /// A number that rebuilds the page, and when the student last left it: after half an hour it is loaded again (behind the tabs, the
    /// conversation comes back by itself), so nobody talks to Lugi through a page older than the website.
    @State private var chatBuild = 0
    @State private var chatLeft = Date()
    @State private var lastRefresh = Date.distantPast

    /// The feed is on unless the server says otherwise (and never in the sample-data screenshots, which have no server).
    private var feedOn: Bool {
        #if DEBUG
        if PreviewMode.isOn { return false }
        #endif
        return home.data?.feedFirst != false
    }
    /// The feed's page is made on its first visit, so nothing plays behind the lessons screen.
    @State private var feedOpened = false
    /// What the feed's page was loaded with (a link to a clip changes it), and a number that rebuilds the page.
    @State private var feedPath = "/feed"
    @State private var feedBuild = 0
    /// The card on screen is light at its top: a dark clock, also inside the feed.
    @State private var feedLight = false
    /// The feed is what the student sees: its tab, with nothing lying over it.
    private var feedShowing: Bool { feedOn && router.tab == .feed && router.web == nil && !router.showAlerts && !router.showTour && !sharedChat }

    var body: some View {
        VStack(spacing: 0) {
            // Every tab keeps its own state (a half-finished chat, the question you are on) because the models live here, above the switch.
            ZStack {
                // the feed stays alive behind the other tabs (its place, its clip), and is told to hold still there
                if feedOn && feedOpened {
                    WebScreen(path: feedPath, showsClose: false, onMessage: { message in
                        switch message {
                        case .openTab(let tab): router.tab = tab == "lugichat" ? .lugichat : .home
                        case .pageTop(let light): feedLight = light
                        default: break
                        }
                    }, controller: feedPage, edgeToEdge: Color(hex: 0x15114A), active: router.tab == .feed)
                    .id(feedBuild)
                    .opacity(router.tab == .feed ? 1 : 0)
                    .allowsHitTesting(router.tab == .feed)
                    .accessibilityHidden(router.tab != .feed)
                }
                if chatOpened {
                    WebScreen(path: "/lugichat", showsClose: false, controller: chatPage, active: router.tab == .lugichat)
                        .id(chatBuild)
                        .opacity(router.tab == .lugichat ? 1 : 0)
                        .allowsHitTesting(router.tab == .lugichat)
                        .accessibilityHidden(router.tab != .lugichat)
                }
                switch router.tab {
                case .feed: if feedOn { EmptyView() } else { HomeView() }
                case .home: HomeView()
                case .lugichat: EmptyView()
                case .practice: DailyChallengeView()
                case .friends: FriendsView()
                case .more: MoreView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            AppTabBar(selection: $router.tab, feed: feedOn)
        }
        .background(ScreenBackground())
        .onChange(of: feedShowing) { _, showing in
            if showing { feedOpened = true }
            router.night = showing && !feedLight
            tellFeed()
        }
        .onChange(of: router.tab) { old, tab in
            // the pages stay alive when they are left, so the keyboard of the one that was left has to be closed here
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            if old == .lugichat { chatLeft = Date() }
            if tab == .lugichat {
                renewChatIfOld()
                chatOpened = true
            }
            if old == .lugichat || tab == .lugichat { tellChat() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            // the phone is short of memory: the page the student is not looking at goes first, and is made again when they come to it
            if router.tab != .lugichat { chatOpened = false }
        }
        .task { await prepareChat() }
        .onChange(of: feedLight) { _, light in router.night = feedShowing && !light }
        .onChange(of: feedBuild) { _, _ in feedLight = false }
        .onChange(of: router.feedClip) { _, _ in openFeedClip() }
        .onChange(of: router.feedChallenge) { _, _ in openFeedChallenge() }
        .onChange(of: home.data) { _, data in router.applyStart(home: data) }
        .onAppear {
            router.applyStart(home: home.data)
            openFeedClip()   // a link that came before the tabs were there
            openFeedChallenge()
            if feedShowing { feedOpened = true; router.night = !feedLight }
            if router.tab == .lugichat { chatOpened = true; tellChat() }
        }
        .onDisappear { router.night = false }
        .tint(Theme.brand600)
        .environmentObject(inbox)
        .environmentObject(home)
        .environmentObject(daily)
        .environmentObject(chat)
        .environmentObject(friends)
        .overlay { CelebrationHost(center: celebration) }
        // Lugis were spent (a lesson was charged): a few coins float up, so spending is felt, never silent.
        .onChange(of: home.data?.consumption.consumedLugis) { old, new in
            guard let old, let new, new > old + 0.01, scenePhase == .active else { return }
            let spent = new - old
            celebration.coins("−\(spent == spent.rounded() ? String(Int(spent)) : String(format: "%.1f", spent)) לוגי")
        }
        .fullScreenCover(isPresented: $router.showTour) {
            TourView(hasParent: home.data?.family.hasParent ?? false) { _ in
                tourSeen = true
                router.showTour = false
                Task { await home.load() }
            }
        }
        .task {
            await refresh()
            // First launch: the tour, once the home is known (so it knows whether a parent is already linked).
            #if DEBUG
            let skipTour = PreviewMode.isOn || AuthStore.autologin != nil
            #else
            let skipTour = false
            #endif
            if !tourSeen, !skipTour, home.data != nil { router.showTour = true }
            openSharedConversationIfAny()
            #if DEBUG
            if PreviewMode.screen == "celebrate" { celebration.fox("כל הכבוד!", subtitle: "שמרת על הרצף · +5 נקודות", pose: .cheer, big: true) }
            if PreviewMode.screen == "coins" { celebration.coins("−2 לוגי") }
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                // a glance at another app and back is not a new visit
                if Date().timeIntervalSince(lastRefresh) > 60 { Task { await refresh() } }
                Task { await ShareSync.renewIfNeeded() }
                openSharedConversationIfAny()
                if router.tab != .lugichat { renewChatIfOld() }
                // The page wakes itself when the app returns, even behind another tab: tell it again to hold still.
                if !feedShowing {
                    Task {
                        try? await Task.sleep(nanoseconds: 700_000_000)
                        if !feedShowing { tellFeed() }
                    }
                }
            } else if phase == .background {
                Task { await Perf.shared.flush() }
            }
        }
        .sheet(isPresented: $sharedChat) {
            LugichatView()
                .environmentObject(chat)
                .environmentObject(home)
                .environmentObject(router)
                .environmentObject(inbox)
                .environmentObject(daily)
                .environmentObject(friends)
                .environment(\.layoutDirection, .rightToLeft)
        }
        .sheet(isPresented: $router.showAlerts) {
            // A small sheet over the home, not a full screen: the bell is a glance, not a place.
            AlertsView()
                .environmentObject(inbox)
                .environmentObject(router)
                .environment(\.layoutDirection, .rightToLeft)
                .presentationDetents([.fraction(0.55), .large])
                .presentationDragIndicator(.visible)
        }
    }

    private func tellFeed() {
        feedPage.send(command: feedShowing ? "feed-resume" : "feed-pause")
    }

    /// Behind the other tabs the page rests (the live fox does not draw); on the way back it opens a conversation chosen elsewhere.
    private func tellChat() {
        chatPage.send(command: router.tab == .lugichat ? "chat-show" : "chat-hide")
    }

    private func renewChatIfOld() {
        guard chatOpened, Date().timeIntervalSince(chatLeft) > 30 * 60 else { return }
        chatLeft = Date()
        chatBuild += 1
    }

    /// Once per launch, when the first screen has what it needs. Not on a phone with little memory: there the page is made when asked for.
    private func prepareChat() async {
        #if DEBUG
        if PreviewMode.isOn { return }
        #endif
        guard ProcessInfo.processInfo.physicalMemory > 2_500_000_000 else { return }
        for _ in 0..<40 {
            if chatOpened || Task.isCancelled { return }
            if feedShowing ? feedPage.ready : home.data != nil { break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        guard !chatOpened, !Task.isCancelled else { return }
        chatLeft = Date()
        tellChat()
        chatOpened = true
    }

    /// A link to a clip: a page that is up is told, otherwise it is (re)loaded on that clip.
    private func openFeedClip() {
        guard let clip = router.feedClip else { return }
        router.feedClip = nil
        guard feedOn else { return }
        if feedOpened && feedPage.canOpenClip {
            feedPage.send(command: "feed-open", clip: clip)
        } else {
            feedPath = "/feed?clip=\(clip)"
            feedBuild += 1
        }
        if feedShowing { feedOpened = true }
        tellFeed()
    }

    /// A link to a friend's challenge: the feed is loaded on it.
    private func openFeedChallenge() {
        guard let code = router.feedChallenge else { return }
        router.feedChallenge = nil
        guard feedOn else { return }
        feedPath = "/feed?challenge=\(code)"
        feedBuild += 1
        if feedShowing { feedOpened = true }
        tellFeed()
    }

    /// The student shared a picture into a Lugichat conversation from another app (the Share extension): open that conversation now, and
    /// let Lugifox answer it.
    private func openSharedConversationIfAny() {
        guard let request = ShareBridge.takeOpenRequest(), request.kind == "lugichat" else { return }
        sharedChat = true
        Task { await chat.open(chatId: request.id, answerPending: true) }
    }

    /// Everything the first screens need, fetched at the same time (not one after another), then the other screens' data in the
    /// background, so opening any of them paints at once from the saved copy.
    /// The daily practice is not here: its own screen asks for it when it is opened.
    private func refresh() async {
        lastRefresh = Date()
        async let a: Void = inbox.load()
        async let h: Void = home.load()
        _ = await (a, h)
        if home.error != nil { lastRefresh = .distantPast }   // nothing came: coming back tries again at once
        await Prefetch.warm()
        await Perf.shared.flush()
    }
}
