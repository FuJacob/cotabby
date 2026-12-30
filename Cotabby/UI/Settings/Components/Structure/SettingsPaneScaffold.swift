import SwiftUI

/// File overview:
/// Shared chrome for every settings detail pane. Pulls the form styling, scroll wrapping, and
/// optional top-of-pane callout into one place so individual panes stay focused on their rows
/// rather than repeating layout boilerplate.
///
/// Why a callout slot:
/// Attention is surfaced per pane: when a pane is in a degraded state (missing permission, runtime
/// unavailable) we render an inline callout above the form so the actionable surface lives next to
/// the controls that fix it.
///
/// Search arrival:
/// When search reveals a specific setting, the scaffold scrolls to the row carrying the matching
/// `.settingsItem(_:)` anchor. The row's own modifier renders the pulse; the scaffold only owns
/// the scroll, so panes stay declarative.
struct SettingsPaneScaffold<Content: View>: View {
    let callout: SettingsPaneCallout?
    @ViewBuilder let content: () -> Content

    @Environment(\.settingsHighlightedItem) private var highlightedItem

    init(
        callout: SettingsPaneCallout? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.callout = callout
        self.content = content
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    if let callout {
                        SettingsCalloutView(callout: callout)
                            .padding(.horizontal, 20)
                            .padding(.top, 16)
                    }
                    Form {
                        content()
                    }
                    .formStyle(.grouped)
                    // `.formStyle(.grouped)` only pads BEFORE a `Section` that has a header. Panes
                    // whose first section is header-less (General, About, Apps) would otherwise butt
                    // flush against the title bar. A fixed top inset gives every pane the same
                    // breathing room regardless of whether the first section carries a header.
                    .padding(.top, 12)
                }
            }
            // `.task(id:)` runs when the pane appears and again whenever the item changes, cancelling
            // the previous run. Both arrivals need the same wait: a new pane (rebuilt on every sidebar
            // switch by `.id(selection)`) has not laid out its rows yet, and an open pane may first
            // have to expand a group that holds the row. Two staggered attempts instead of one timed
            // guess: the first lands once typical layout has settled, the second repairs the slow case.
            // `scrollTo` to an already-centered anchor is a visual no-op, so the repair is invisible
            // whenever the first attempt worked.
            .task(id: highlightedItem) {
                guard let item = highlightedItem else { return }
                for delay in [80, 350] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: 0.35)) {
                        proxy.scrollTo(item, anchor: .center)
                    }
                }
            }
        }
    }
}

struct SettingsPaneCallout: Equatable {
    enum Tone {
        case warning
        case info
    }

    let tone: Tone
    let message: String
}

/// Renders a single callout (warning/info) with a tinted background and matching icon. Used both by
/// the scaffold's top-of-pane slot and inline inside a pane section when an attention message belongs
/// next to a specific control (e.g. the Extended Context cost warning in the Context pane).
struct SettingsCalloutView: View {
    let callout: SettingsPaneCallout

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: iconName)
                .foregroundStyle(tint)
                .imageScale(.medium)

            Text(callout.message)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(tint.opacity(0.4), lineWidth: 1)
        )
    }

    private var iconName: String {
        switch callout.tone {
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private var tint: Color {
        switch callout.tone {
        case .warning: return .orange
        case .info: return .accentColor
        }
    }
}
