import SwiftUI

struct EnginePage: View {
    let services: SettingsServices

    var body: some View {
        SettingsPageLayout(page: .engine, sentence: []) { EmptyView() } groups: { EmptyView() }
    }
}
