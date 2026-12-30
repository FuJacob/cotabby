import SwiftUI

struct SuggestionsPage: View {
    let services: SettingsServices

    var body: some View {
        SettingsPageLayout(page: .suggestions, sentence: []) { EmptyView() } groups: { EmptyView() }
    }
}
