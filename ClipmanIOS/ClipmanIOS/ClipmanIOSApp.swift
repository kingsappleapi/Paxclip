import SwiftUI

@main
struct PaxclipIOSApp: App {
    @UIApplicationDelegateAdaptor(PaxclipAppDelegate.self) private var appDelegate
    @StateObject private var appModel = ClipmanAppModel()

    init() {
        PaxclipAppShortcuts.updateAppShortcutParameters()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appModel)
        }
    }
}
