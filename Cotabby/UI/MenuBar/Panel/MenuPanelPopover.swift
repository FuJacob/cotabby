import SwiftUI

/// Shows the redesigned menu inside the window `MenuBarExtra` creates. That window offers SwiftUI no way
/// to close it, so this borrows the current menu's dismisser.
struct MenuPanelPopover: View {
    let services: MenuPanelServices
    @StateObject private var dismisser = MenuBarPopoverDismisser()

    var body: some View {
        MenuPanelContainer(services: services, dismiss: dismisser.dismiss)
            .background(MenuBarPopoverDismisserBinder(dismisser: dismisser, onWindowBind: { _ in }))
    }
}
