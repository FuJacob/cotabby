import SwiftUI

struct KeysPage: View {
    let services: SettingsServices

    var body: some View {
        SettingsPageLayout(page: .keys, sentence: []) { EmptyView() } groups: { EmptyView() }
    }
}
