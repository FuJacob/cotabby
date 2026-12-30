import SwiftUI

// File overview:
// The layout every settings page shares: its name, a gray box showing what the settings below do, one
// sentence about it, and groups of rows. Pages fill it in and never lay out their own margins.

/// One page. The top stays put while the groups scroll, so a change is always visible as it is made.
struct SettingsPageLayout<Summary: View, Groups: View>: View {
    let page: SettingsPage
    let sentence: [SettingsSentencePart]
    @ViewBuilder let summary: () -> Summary
    @ViewBuilder let groups: () -> Groups

    @Environment(\.settingsHighlightedItem) private var highlightedItem

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsPageTitle(text: page.title)
            VStack(alignment: .leading, spacing: 10) {
                SettingsSummaryBox(content: summary)
                SettingsSentence(parts: sentence)
            }
            .padding(.bottom, 14)
            .overlay(alignment: .bottom) { HairlineDivider() }
            .padding(.horizontal, DesignSpacing.page)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) { groups() }
                        .padding(.horizontal, DesignSpacing.page)
                        .padding(.bottom, 24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .task(id: highlightedItem) {
                    guard let highlightedItem else { return }
                    // Twice, because the first pass may run before a page that just opened is laid out.
                    for delay in [80, 350] {
                        try? await Task.sleep(for: .milliseconds(delay))
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(highlightedItem, anchor: .center) }
                    }
                }
            }
        }
    }
}

struct SettingsPageTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(DesignFont.pageTitle)
            .foregroundStyle(DesignColor.text)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, DesignSpacing.page)
            .padding(.top, 18)
            .padding(.bottom, 14)
    }
}

/// Rows that belong together, under a small name. Every group but the first draws a line above itself.
struct SettingsGroup<Content: View>: View {
    let title: String
    var isFirst = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !isFirst { HairlineDivider() }
            Text(title)
                .font(DesignFont.caption.weight(.medium))
                .foregroundStyle(DesignColor.textSecondary)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 14)
                .padding(.bottom, 4)
            content()
        }
        .padding(.bottom, 12)
    }
}

/// The gray box at the top of a page. It has room for a line of text and small things at its end.
struct SettingsSummaryBox<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: DesignSpacing.medium) { content() }
            .font(DesignFont.summary)
            .foregroundStyle(DesignColor.text)
            .padding(.leading, DesignSpacing.edge)
            .padding(.trailing, 10)
            .padding(.vertical, DesignSpacing.small)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(DesignColor.surface, in: RoundedRectangle(cornerRadius: DesignRadius.box, style: .continuous))
    }
}

/// An example inside the box: what the user typed, then what Cotabby would add.
struct SettingsExample: View {
    let typed: String
    let suggestion: String
    /// Nil for an example whose length is what it shows.
    var lineLimit: Int? = 2

    var body: some View {
        (Text(typed + " ") + Text(suggestion).fontWeight(.regular).foregroundColor(DesignColor.suggestion))
            .lineLimit(lineLimit)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("Example: \(typed) \(suggestion)")
    }
}

// MARK: - The sentence

/// A piece of the sentence under the box.
enum SettingsSentencePart: Equatable {
    case plain(String)
    /// A current value.
    case strong(String)
    /// A current value that opens the page where it is set.
    case link(String, SettingsPage)
    case misspelled(String)
    case corrected(String)

    var text: String {
        switch self {
        case .plain(let text), .strong(let text), .link(let text, _), .misspelled(let text), .corrected(let text):
            return text
        }
    }
}

struct SettingsSentence: View {
    let parts: [SettingsSentencePart]
    @Environment(\.showSettingsPage) private var showPage

    var body: some View {
        Text(Self.attributed(parts))
            .font(DesignFont.summaryLine)
            .lineSpacing(5)
            .tint(DesignColor.text)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 1)
            // The links are not real addresses; opening one only changes the page.
            .environment(\.openURL, OpenURLAction { url in
                guard let page = Self.page(for: url) else { return .systemAction }
                showPage(page)
                return .handled
            })
    }

    static func attributed(_ parts: [SettingsSentencePart]) -> AttributedString {
        parts.reduce(into: AttributedString()) { result, part in
            var piece = AttributedString(part.text)
            switch part {
            case .plain:
                piece.foregroundColor = DesignColor.textSecondary
            case .strong:
                piece.foregroundColor = DesignColor.text
            case .link(_, let page):
                piece.link = url(for: page)
                piece.underlineStyle = .single
            case .misspelled:
                piece.foregroundColor = DesignColor.text
                piece.underlineStyle = Text.LineStyle(pattern: .dot, color: DesignColor.misspelling)
            case .corrected:
                piece.foregroundColor = DesignColor.positive
            }
            result += piece
        }
    }

    private static let scheme = "cotabby-settings-page"

    static func url(for page: SettingsPage) -> URL? { URL(string: "\(scheme):\(page.rawValue)") }

    static func page(for url: URL) -> SettingsPage? {
        guard url.scheme == scheme else { return nil }
        return SettingsPage(rawValue: String(url.absoluteString.dropFirst(scheme.count + 1)))
    }
}
