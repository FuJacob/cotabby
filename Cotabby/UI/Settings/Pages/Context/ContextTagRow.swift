import SwiftUI

// File overview:
// A setting that is a short list of words, such as the languages or what pauses suggestions: each is a tag that can be removed, and
// a menu adds more. Trimming, duplicates and the limit are the settings model's job.

struct ContextTagRow: View {
    let item: SettingsItem
    let tags: [String]
    let limit: Int
    var canRemove = true
    /// Offered in the menu until they are added.
    let ideas: [ContextTagIdea]
    /// What VoiceOver calls the menu, and what the field for anything else asks for.
    let prompt: String
    /// Turned off where a comma can be part of an entry.
    var commaEndsEntry = true
    let add: (String) -> Void
    let remove: (String) -> Void

    @State private var isTyping = false

    private var isFull: Bool { tags.count >= limit }

    var body: some View {
        if isTyping {
            // One layout for as long as the field is there. Each layout has a field of its own, so resizing the
            // window from one to the other would leave the field and save half a word.
            stacked
        } else {
            // On the line while there is room, which there is for most people's one or two.
            ViewThatFits(in: .horizontal) {
                row {
                    HStack(spacing: 6) {
                        chips
                        adder.padding(.leading, 6)
                    }
                }
                stacked
            }
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 0) {
            row { adder }
            TagFlowLayout(spacing: 6) { chips }.padding(.bottom, DesignSpacing.small)
        }
    }

    private func row<Control: View>(@ViewBuilder _ control: @escaping () -> Control) -> some View {
        SettingsRow(item: item, note: isFull ? "That's the most you can add" : nil, control: control)
    }

    private var chips: some View {
        ForEach(tags, id: \.self) { tag in
            if canRemove {
                Button { remove(tag) } label: {
                    HStack(spacing: 6) {
                        Text(tag)
                        Image(systemName: "xmark").font(DesignFont.footnote).foregroundStyle(DesignColor.textSecondary)
                    }
                    .contextChip()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(tag)")
            } else {
                Text(tag).contextChip()
            }
        }
    }

    @ViewBuilder
    private var adder: some View {
        if isFull {
            EmptyView()
        } else if isTyping {
            ContextTagField(prompt: prompt, commaEndsEntry: commaEndsEntry, add: add) { isTyping = false }
        } else {
            let remaining = ContextTagIdea.remaining(ideas, without: tags)
            DesignDropdown(accessibilityName: prompt, value: "Add…") {
                ForEach(remaining) { idea in
                    Button(idea.label) { add(idea.value) }
                }
                if !remaining.isEmpty { Divider() }
                Button("Other…") { isTyping = true }
            }
        }
    }
}

/// Which ideas are still worth offering, ignoring upper and lower case as the settings model does.
struct ContextTagIdea: Identifiable, Equatable {
    let value: String
    let label: String

    var id: String { value }

    static func remaining(_ ideas: [ContextTagIdea], without items: [String]) -> [ContextTagIdea] {
        let used = Set(items.map { $0.lowercased() })
        return ideas.filter { !used.contains($0.value.lowercased()) }
    }
}

/// Takes the place of the menu to type something it does not offer. Whatever is typed is added however
/// the field is left: Return, a comma (unless it can be part of an entry), a click elsewhere, another page, closing the window or quitting.
/// Only Escape throws it away.
struct ContextTagField: View {
    let prompt: String
    var commaEndsEntry = true
    let add: (String) -> Void
    let close: () -> Void

    @State private var text = ""
    @State private var host = HostWindow()
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .foregroundStyle(DesignColor.text)
            .focused($isFocused)
            .designPrompt(prompt, isShown: text.isEmpty)
            .padding(.horizontal, DesignSpacing.small)
            .padding(.vertical, 5)
            .background(
                DesignColor.selection, in: RoundedRectangle(cornerRadius: DesignRadius.control, style: .continuous)
            )
            .frame(width: 170)
            .accessibilityLabel(prompt)
            .background(HostWindowReader(host: host))
            // Not in `onAppear`, when there is no field to focus yet.
            .task { isFocused = true }
            .onSubmit(finish)
            .onChange(of: text) { _, new in if commaEndsEntry, new.hasSuffix(",") { finish() } }
            // An empty field stays, because focus can come and go once while the menu closes.
            .onChange(of: isFocused) { _, isFocused in if !isFocused, !text.isEmpty { finish() } }
            .onExitCommand {
                text = ""
                close()
            }
            .onDisappear(perform: save)
            // SwiftUI does not promise `onDisappear` for a window that closes or an app that quits.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { closing in
                // Any window of Cotabby's is announced here, and another one says nothing about this field.
                if let window = host.window, closing.object as? NSWindow === window { save() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in save() }
    }

    private func finish() {
        save()
        close()
    }

    private func save() {
        let entry = TagListEditor.entry(from: text, commaEndsEntry: commaEndsEntry)
        text = ""
        if !entry.isEmpty { add(entry) }
    }
}

/// The window a view is in, which SwiftUI does not tell. Held weakly: the window owns the view.
private final class HostWindow {
    weak var window: NSWindow?
}

private struct HostWindowReader: NSViewRepresentable {
    let host: HostWindow

    func makeNSView(context: Context) -> TrackingView { TrackingView(host: host) }
    func updateNSView(_ view: TrackingView, context: Context) {}

    final class TrackingView: NSView {
        private let host: HostWindow

        init(host: HostWindow) {
            self.host = host
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Not used from a nib") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Leaving the window comes before `onDisappear`, and the field may still have to save by then.
            if let window { host.window = window }
        }
    }
}

extension View {
    fileprivate func contextChip() -> some View {
        font(DesignFont.body)
            .foregroundStyle(DesignColor.text)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                DesignColor.selection, in: RoundedRectangle(cornerRadius: DesignRadius.control, style: .continuous)
            )
            .contentShape(Rectangle())
    }
}
