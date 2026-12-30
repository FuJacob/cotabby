import SwiftUI

struct ContextPage: View {
    let services: SettingsServices

    var body: some View {
        SettingsPageLayout(page: .context, sentence: []) { EmptyView() } groups: { EmptyView() }
    }
}
