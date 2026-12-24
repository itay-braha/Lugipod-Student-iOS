import SwiftUI

@main
struct LugipodStudentApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var auth = AuthStore.shared
    @StateObject private var router = AppRouter()
    @StateObject private var call = CallManager()
    @StateObject private var celebration = CelebrationCenter()

    init() { AppAppearance.configure() }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(auth)
                .environmentObject(router)
                .environmentObject(call)
                .environmentObject(celebration)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "he_IL"))
                .preferredColorScheme(router.night ? .dark : .light)
                .tint(Theme.brand600)
                .onAppear { PushNotifications.shared.router = router }
        }
    }
}
