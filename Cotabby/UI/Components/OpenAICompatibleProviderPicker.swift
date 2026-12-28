import SwiftUI

/// File overview:
/// The "Server or API" views that Settings and onboarding share: the provider tiles, the status
/// line beside Connect, and the privacy note. They live in `UI/Components` because two unrelated
/// surfaces (the Engine & Model pane and the welcome flow's engine step) render them; keeping one
/// copy means a provider looks, reads, and discloses the same everywhere.
///
/// All three are stateless renderers. The caller owns the selection and the action; the words and
/// tones come from the pure values in `OpenAICompatibleConnectionPresentation.swift`. Fonts are left
/// to the caller (`.font(...)` on the outside) because Settings uses system text styles while
/// onboarding uses its own fixed sizes.

/// Every provider as tiles, grouped by where it runs (`OpenAICompatibleProviderGroup`).
///
/// Leading with local servers matches Cotabby's local-first default; the grouping itself tells the
/// user, before any copy does, which choices send text off the Mac.
struct OpenAICompatibleProviderPicker: View {
    let selection: OpenAICompatibleProvider
    let onSelect: (OpenAICompatibleProvider) -> Void
    /// The narrowest a tile may get before the grid wraps. Onboarding passes a smaller value to fit
    /// more tiles on a row in its narrower card.
    var minimumTileWidth: CGFloat = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(OpenAICompatibleProviderGroup.all, id: \.title) { section in
                group(section.title, providers: section.providers)
            }
        }
    }

    private func group(_ title: String, providers: [OpenAICompatibleProvider]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            // `LazyVGrid` with an adaptive column fits as many tiles per row as the width allows,
            // so the same picker works in the wide Settings form and the narrower onboarding card.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumTileWidth), spacing: 8)], spacing: 8) {
                ForEach(providers) { provider in
                    OpenAICompatibleProviderTile(
                        provider: provider,
                        isSelected: provider == selection,
                        action: { onSelect(provider) }
                    )
                }
            }
        }
    }
}

/// One selectable provider: an icon that says where it runs, and its name.
///
/// Its own type so the grid stays readable and the selected look is defined once. It owns no state;
/// the picker passes whether it is selected and what tapping it does.
struct OpenAICompatibleProviderTile: View {
    let provider: OpenAICompatibleProvider
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 18)
                Text(provider.profile.displayName)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : Color(nsColor: .separatorColor),
                        lineWidth: isSelected ? 1.5 : 0.5
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var symbol: String {
        switch provider.profile.location {
        case .thisMac: return "desktopcomputer"
        case .cloud: return "cloud"
        case .userDefined: return "slider.horizontal.3"
        }
    }
}

/// The status beside Connect: a spinner while listing models or testing, otherwise the status
/// symbol, then the summary (for example "Working · gpt-6-luna · 240 ms").
///
/// It renders an `OpenAICompatibleConnectionStatus` and nothing else, so what counts as working,
/// failing, or busy is decided once, in that pure value.
struct OpenAICompatibleConnectionStatusLabel: View {
    let status: OpenAICompatibleConnectionStatus
    /// Extra words for VoiceOver after the summary, such as the server address in Settings.
    var accessibilityDetail: String?

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if status.isBusy {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: status.symbolName)
                        .foregroundStyle(color)
                }
            }
            .frame(width: 14)

            Text(status.summary)
                .foregroundStyle(color)
                // No line limit: a server's error and what to do about it are only shown here. Server
                // messages are already capped (`OpenAICompatibleServerError.maximumMessageLength`).
                .fixedSize(horizontal: false, vertical: true)
        }
        // One VoiceOver element: "Server status, Working · gpt-6-luna · 240 ms". The explicit label
        // replaces what `.combine` gathered from the children, so the summary has to come back as the
        // value; without it VoiceOver would read only "Server status".
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Server status")
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        guard let accessibilityDetail else { return status.summary }
        return "\(status.summary), \(accessibilityDetail)"
    }

    private var color: Color {
        switch status.tone {
        case .neutral: return .secondary
        case .success: return .green
        case .warning: return .orange
        }
    }
}

/// Says where typed text goes for the address Connect would use: a lock for this Mac, a globe for
/// anything else. Shown before Connect, so the user reads the destination before approving it.
struct OpenAICompatiblePrivacyLabel: View {
    let note: OpenAICompatiblePrivacyNote

    var body: some View {
        Label {
            Text(note.text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: note.isLocal ? "lock" : "globe")
        }
        .foregroundStyle(.secondary)
    }
}
