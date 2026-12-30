import SwiftUI

/// File overview:
/// Declares the SwiftUI app entry point. Cotabby's windows and its menu are AppKit's, owned by
/// `AppDelegate`, so all SwiftUI contributes here is the app menu.
///
/// `@main` marks the single process entry point for a Swift app.
@main
struct CotabbyApp: App {
    /// Bridges old-style AppKit lifecycle callbacks into a SwiftUI app.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // An app must declare a scene, and this is the one kind that opens nothing at launch. Its window
        // is never shown: the command below replaces the only item that would open it.
        Settings { EmptyView() }
        // The app menu is only on screen while Settings makes Cotabby `.regular`
        // (`SettingsActivationPolicy`), and there users expect the standard "Settings…" ⌘, item.
        // SwiftUI's own version would open the empty scene above; `SettingsCoordinator` owns the one
        // real window and the activation-policy switch, so the item goes there instead.
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    appDelegate.settingsCoordinator.showSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            // Cotabby ships no Help Book, so the default "Cotabby Help" item only opens a
            // "Help isn't available" alert; the wiki is linked from Settings > About instead.
            CommandGroup(replacing: .help) {}
        }
    }
}
