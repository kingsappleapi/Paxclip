import SwiftUI

@main
struct ClipVaultIOSApp: App {
    @UIApplicationDelegateAdaptor(ClipVaultAppDelegate.self) private var appDelegate
    @StateObject private var appModel = ClipmanAppModel()

    init() {
        ClipVaultAppShortcuts.updateAppShortcutParameters()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appModel)
        }
    }
}
