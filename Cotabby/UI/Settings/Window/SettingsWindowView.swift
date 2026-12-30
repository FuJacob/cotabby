import SwiftUI

/// File overview:
/// The redesigned Settings window: the list of pages on the left and the chosen page, or search results,
/// on the right. It owns the search text and nothing else; which page is open lives in
/// `SettingsNavigationModel`, so the menu can open a particular setting.
struct SettingsWindowView: View {
    static let defaultSize = CGSize(width: 860, height: 640)
    static let minimumSize = CGSize(width: 780, height: 480)

    let services: SettingsServices
    @ObservedObject var navigation: SettingsNavigationModel
    @ObservedObject private var settings: SuggestionSettingsModel
    @ObservedObject private var permissions: PermissionManager
    @ObservedObject private var runtime: RuntimeBootstrapModel
    @ObservedObject private var connection: OpenAICompatibleConnectionModel
    @ObservedObject private var appleIntelligence: FoundationModelAvailabilityService

    @AppStorage("cotabbySettingsPage") private var storedPage = SettingsPage.home.rawValue
    @State private var query = SettingsSearchQuery()
    @FocusState private var isSearchFocused: Bool

    init(services: SettingsServices, navigation: SettingsNavigationModel) {
        self.services = services
        self.navigation = navigation
        settings = services.settings
        permissions = services.permissions
        runtime = services.runtime
        connection = services.connection
        appleIntelligence = services.appleIntelligence
    }

    var body: some View {
        HStack(spacing: 0) {
            SettingsWindowSidebar(
                page: query.isBlank ? navigation.page : nil,
                needsAttention: pagesNeedingAttention,
                searchText: $query.text,
                isSearchFocused: $isSearchFocused,
                open: open,
                openFirstResult: { results.first.map(reveal) }
            )
            Group {
                if query.isBlank {
                    pageView.id(navigation.page)
                } else {
                    SettingsSearchResults(query: query.trimmed, results: results, open: reveal)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(DesignColor.background)
        // The sidebar runs under the window's buttons, so there is no bar across the top.
        .ignoresSafeArea()
        .environment(\.settingsHighlightedItem, navigation.highlightedItem?.visibleRow(visibility))
        .environment(\.showSettingsPage, navigation.show)
        .background(
            Button("Search settings") { isSearchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        )
        .onAppear {
            // Opened on a particular setting, so that page wins over the one left open last time.
            if navigation.highlightedItem == nil { navigation.show(.restored(from: storedPage)) }
            permissions.refresh()
        }
        .onChange(of: navigation.page) { _, page in storedPage = page.rawValue }
        // A link from the menu has to be visible even while search results are.
        .onChange(of: navigation.highlightedItem) { _, item in if item != nil { query.text = "" } }
    }

    private var visibility: SettingsRowVisibility { SettingsRowVisibility(settings) }

    private var results: [SettingsItem] { SettingsRowSearch.results(for: query.trimmed, visibility: visibility) }

    private func open(_ page: SettingsPage) {
        query.text = ""
        navigation.show(page)
    }

    private func reveal(_ item: SettingsItem) {
        query.text = ""
        navigation.reveal(item)
    }

    private var pagesNeedingAttention: Set<SettingsPage> {
        SettingsPage.needingAttention(SettingsAttentionEvaluator.categoriesNeedingAttention(.init(
            permissionsGranted: permissions.requiredPermissionsGranted,
            selectedEngine: settings.selectedEngine,
            foundationModelAvailable: appleIntelligence.isAvailable,
            llamaRuntimeFailedReason: runtime.state.failureDetail,
            endpointConfigurationError: settings.openAICompatibleConfigurationError,
            endpointConnectionFailedReason: connection.attentionDetail
        )))
    }

    @ViewBuilder
    private var pageView: some View {
        switch navigation.page {
        case .home: HomePage(services: services, navigation: navigation)
        case .suggestions: SuggestionsPage(services: services)
        case .look: LookPage(services: services)
        case .context: ContextPage(services: services)
        case .engine: EnginePage(services: services)
        case .keys: KeysPage(services: services)
        case .about: AboutPage(services: services)
        }
    }
}

// MARK: - Sidebar

struct SettingsWindowSidebar: View {
    static let width: CGFloat = 186

    /// Nil while search results are showing, when no page is the current one.
    let page: SettingsPage?
    let needsAttention: Set<SettingsPage>
    @Binding var searchText: String
    var isSearchFocused: FocusState<Bool>.Binding
    let open: (SettingsPage) -> Void
    let openFirstResult: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            searchField.padding(.bottom, 10)
            ForEach(SettingsPage.allCases) { page in
                SidebarPageButton(
                    page: page, isSelected: page == self.page, needsAttention: needsAttention.contains(page)
                ) { open(page) }
            }
            Spacer(minLength: DesignSpacing.medium)
            VStack(spacing: 6) {
                SidebarBlock(
                    title: "Support us", systemImage: "heart",
                    color: DesignColor.support, background: DesignColor.supportSurface,
                    action: CotabbyLinks.openSupport
                )
                SidebarBlock(
                    title: "Report a bug", systemImage: "ladybug",
                    color: DesignColor.text, background: DesignColor.selection,
                    action: BugReportPage.open
                )
            }
            .padding(.bottom, 14)
            brand
        }
        .padding(.horizontal, 10)
        // Room for the window's close, minimize and zoom buttons.
        .padding(.top, 46)
        .padding(.bottom, 14)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background(DesignColor.sidebar)
        .overlay(alignment: .trailing) { DesignColor.divider.frame(width: 1).accessibilityHidden(true) }
    }

    private var searchField: some View {
        TextField("", text: $searchText, prompt: Text("Search").foregroundColor(DesignColor.textSecondary))
            .textFieldStyle(.plain)
            .font(DesignFont.body)
            .foregroundStyle(DesignColor.text)
            .focused(isSearchFocused)
            .onSubmit(openFirstResult)
            .onExitCommand { searchText = "" }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(DesignColor.selection, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityLabel("Search settings")
    }

    private var brand: some View {
        HStack(spacing: DesignSpacing.small) {
            Image("CotabbyLogo")
                .resizable()
                .interpolation(.high)
                .scaleEffect(1.12)
                .frame(width: 22, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
            Text("Cotabby").font(DesignFont.brand).foregroundStyle(DesignColor.text)
            if let version = Bundle.main.cotabbyShortVersion {
                Text(version)
                    .font(DesignFont.footnote)
                    .foregroundStyle(DesignColor.textSecondary)
                    .accessibilityLabel("Version \(version)")
            }
        }
        .lineLimit(1)
        .padding(.horizontal, DesignSpacing.small)
    }
}

private struct SidebarPageButton: View {
    let page: SettingsPage
    let isSelected: Bool
    let needsAttention: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: page.systemImage).font(.system(size: 13)).frame(width: 16).accessibilityHidden(true)
                Text(page.title).font(isSelected ? DesignFont.bodyEmphasized : DesignFont.body)
                Spacer(minLength: 0)
                if needsAttention {
                    Circle().fill(DesignColor.attention).frame(width: 7, height: 7)
                }
            }
            .foregroundStyle(DesignColor.text)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                isSelected ? DesignColor.selection : isHovering ? DesignColor.hover : .clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel(needsAttention ? "\(page.title), needs attention" : page.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct SidebarBlock: View {
    let title: String
    let systemImage: String
    let color: Color
    let background: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: systemImage).font(.system(size: 13)).frame(width: 16).accessibilityHidden(true)
                Text(title).font(DesignFont.bodyEmphasized)
                Spacer(minLength: 0)
            }
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .frame(height: 33)
            .background(background, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens a web page")
    }
}

// MARK: - Search results

struct SettingsSearchResults: View {
    let query: String
    let results: [SettingsItem]
    let open: (SettingsItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsPageTitle(text: "Results for “\(query)”")
            if results.isEmpty {
                Text("Nothing matches that. Try “color”, “battery” or “privacy”.")
                    .font(DesignFont.body)
                    .foregroundStyle(DesignColor.textSecondary)
                    .padding(.horizontal, DesignSpacing.page)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(results) { item in SearchResultRow(item: item) { open(item) } }
                    }
                    // The rows' hover background reaches past their text, which lines up with the title.
                    .padding(.horizontal, DesignSpacing.page - 10)
                    .padding(.bottom, 24)
                }
            }
        }
    }
}

private struct SearchResultRow: View {
    let item: SettingsItem
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DesignSpacing.edge) {
                Text(item.row.title).foregroundStyle(DesignColor.text)
                Spacer(minLength: 0)
                Text(item.row.page.title).foregroundStyle(DesignColor.textSecondary)
            }
            .font(DesignFont.body)
            .padding(.horizontal, 10)
            .frame(minHeight: SettingsRowMetrics.height)
            .background(
                isHovering ? DesignColor.hover : .clear,
                in: RoundedRectangle(cornerRadius: DesignRadius.control, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
