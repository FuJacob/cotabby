import SwiftUI

struct LookPage: View {
    let services: SettingsServices

    var body: some View {
        SettingsPageLayout(page: .look, sentence: []) { EmptyView() } groups: { EmptyView() }
    }
}
