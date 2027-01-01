import SwiftUI
import XCTest
@testable import Cotabby

/// The window around the pages, driven through its real text fields: what search does to the page under
/// it, and which page opens next time.
@MainActor
final class SettingsWindowViewTests: XCTestCase {
    private let navigation = TestLifetime.retain(SettingsNavigationModel())

    func test_clearingTheSearchBringsBackAnUnfinishedEndpointChange() throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        let settings = services.settings
        settings.selectEngine(.openAICompatible)
        try settings.approveOpenAICompatibleEndpoint(baseURLString: "http://127.0.0.1:11434/v1", provider: .ollama)
        let window = open(services, on: .endpointBaseURL)
        let address = "http://localhost:9999/v1"
        try type(address, into: XCTUnwrap(field(showing: settings.openAICompatibleBaseURL, in: window)))
        let search = try XCTUnwrap(textFields(in: window).first)

        type("color", into: search)
        // Covered, so neither the keyboard nor a click can change it.
        XCTAssertNotEqual(field(showing: address, in: window)?.isEnabled, true)
        type("", into: search)
        XCTAssertEqual(field(showing: address, in: window)?.isEnabled, true)
        XCTAssertEqual(settings.openAICompatibleBaseURL, "http://127.0.0.1:11434/v1")
    }

    /// SwiftUI keeps its own controls away from a disabled page. Text views it only hosts have to be told.
    func test_theKeyboardOnlyReachesTheSearchWhileResultsShow() throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        services.settings.selectEngine(.openAICompatible)
        let window = open(services, on: .contextLivePreview)
        let search = try XCTUnwrap(textFields(in: window).first)
        for page in SettingsPage.allCases {
            navigation.show(page)
            settle(window)
            let before = typingTargets(in: window).count
            type("color", into: search)
            XCTAssertEqual(typingTargets(in: window), [search], "\(page)")
            type("", into: search)
            // Counted, because the box for reference notes is made again.
            XCTAssertEqual(typingTargets(in: window).count, before, "\(page)")
        }
    }

    func test_clearingTheSearchKeepsThePageScrolledWhereItWas() throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        let window = open(services, on: .length)
        let search = try XCTUnwrap(textFields(in: window).first)
        // Opening on a setting scrolls to it for a moment.
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        let scroll = try XCTUnwrap(views(in: window).compactMap { $0 as? NSScrollView }.max { height($0) < height($1) })
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 120))
        scroll.reflectScrolledClipView(scroll.contentView)
        settle(window)
        let place = scroll.documentVisibleRect.origin
        XCTAssertGreaterThan(place.y, 0)

        type("color", into: search)
        type("", into: search)
        XCTAssertEqual(scroll.documentVisibleRect.origin, place)
        XCTAssertNotNil(scroll.window)
    }

    func test_theResultsDraw() throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        services.settings.selectEngine(.appleIntelligence)
        let visibility = SettingsRowVisibility(services.settings)
        for query in ["API key", "model"] {
            let view = SettingsSearchResults(
                query: query, results: SettingsRowSearch.results(for: query, visibility: visibility), open: { _ in }
            )
            .frame(width: 674, height: 400).background(DesignColor.background)
            for dark in [true, false] {
                let name = "settings-search-\(query.replacingOccurrences(of: " ", with: "-"))"
                XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(try ViewSnapshot.capture(view, dark: dark, name: name)), 5)
            }
        }
    }

    func test_openingOnASettingRemembersItsPageForNextTime() throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        let defaults = IsolatedUserDefaults.make()
        _ = open(services, on: .suggestInGhostty, defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: "cotabbySettingsPage"), SettingsPage.keys.rawValue)
    }

    // MARK: - Driving the window

    private func open(
        _ services: SettingsServices, on item: SettingsItem, defaults: UserDefaults = IsolatedUserDefaults.make()
    ) -> NSWindow {
        navigation.reveal(item)
        let size = SettingsWindowView.defaultSize
        let view = SettingsWindowView(services: services, navigation: navigation)
            .frame(width: size.width, height: size.height)
            .defaultAppStorage(defaults)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        settle(window)
        return TestLifetime.retain(window)
    }

    private func settle(_ window: NSWindow) {
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    /// Goes through the field's own editor, as typing does, so SwiftUI hears about it.
    private func type(_ text: String, into field: NSTextField) {
        guard let window = field.window else { return XCTFail("The field is not on screen") }
        window.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        field.currentEditor()?.insertText(text)
        settle(window)
    }

    private func views(in window: NSWindow) -> [NSView] {
        func below(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + below($0) } }
        return window.contentView.map(below) ?? []
    }

    /// In the order they were added, so the sidebar's search field comes first.
    private func textFields(in window: NSWindow) -> [NSTextField] {
        views(in: window).compactMap { $0 as? NSTextField }
    }

    /// Everything that takes typed text, apart from the editor a field being typed in borrows.
    private func typingTargets(in window: NSWindow) -> [NSView] {
        views(in: window).filter { view in
            guard view is NSTextField || (view as? NSTextView)?.isFieldEditor == false else { return false }
            return view.acceptsFirstResponder
        }
    }

    private func height(_ scroll: NSScrollView) -> CGFloat { scroll.documentView?.frame.height ?? 0 }

    private func field(showing text: String, in window: NSWindow) -> NSTextField? {
        textFields(in: window).first { $0.stringValue == text }
    }

    /// Everything in the sidebar has to fit when the window is as short as it can get.
    func test_sidebarFitsTheShortestWindow() throws {
        struct Host: View {
            @FocusState private var isFocused: Bool
            var body: some View {
                SettingsWindowSidebar(
                    page: .home, needsAttention: [], searchText: .constant(""), isSearchFocused: $isFocused,
                    open: { _ in }, openFirstResult: {}, checkForUpdates: {}
                )
            }
        }
        let needed = NSHostingView(rootView: Host().fixedSize()).fittingSize.height
        XCTAssertLessThanOrEqual(needed, SettingsWindowView.minimumSize.height)
        for dark in [true, false] {
            let image = try ViewSnapshot.capture(
                Host().frame(height: SettingsWindowView.minimumSize.height), dark: dark, name: "settings-sidebar"
            )
            XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(image), 5)
        }
    }
}
