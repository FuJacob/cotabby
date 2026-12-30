import SwiftUI

/// File overview:
/// The redesigned first-run setup window. It shows one page at a time, always at the same size so the
/// buttons never move, and passes changes in the download and the models on to `SetupModel`.
struct SetupWindowView: View {
    static let size = CGSize(width: 640, height: 440)

    @ObservedObject var model: SetupModel
    @ObservedObject private var downloads: ModelDownloadManager
    @ObservedObject private var runtime: RuntimeBootstrapModel

    init(model: SetupModel) {
        self.model = model
        downloads = model.services.downloads
        runtime = model.services.runtime
    }

    var body: some View {
        page
            // Each step is its own page: without this, a field or button could carry over its state.
            .id(model.step)
            .frame(width: Self.size.width, height: Self.size.height)
            .background(DesignColor.background)
            // The title bar is see-through, so the page draws under it and leaves room itself.
            .ignoresSafeArea()
            .onAppear { model.windowAppeared() }
            .onChange(of: model.downloadState, initial: true) { _, state in model.downloadStateChanged(to: state) }
            .onChange(of: runtime.availableModels) { _, _ in model.useChosenModelIfAvailable() }
    }

    @ViewBuilder
    private var page: some View {
        switch model.step {
        case .hello: SetupHelloPage(model: model)
        case .permissions: SetupPermissionsPage(model: model)
        case .engine: SetupEnginePage(model: model)
        case .engineDetails:
            if model.engine == .openAICompatible {
                SetupEndpointPage(model: model)
            } else {
                SetupModelPage(model: model)
            }
        case .tryIt: SetupTryItPage(model: model)
        case .done: SetupDonePage(model: model)
        }
    }
}

// MARK: - Shared page layout

/// What every page after Hello shares: a title, one line under it, the content, and the buttons at the bottom.
struct SetupPageLayout<Content: View, Footer: View>: View {
    let title: String
    let message: Text
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SetupPageHeader(title: title, message: message)
            content()
            Spacer(minLength: 0)
            footer()
        }
        .setupPagePadding()
    }
}

struct SetupPageHeader: View {
    let title: String
    let message: Text

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(DesignFont.setupTitle)
                .foregroundStyle(DesignColor.text)
                .accessibilityAddTraits(.isHeader)
            message
                .font(DesignFont.setupMessage)
                .foregroundStyle(DesignColor.textSecondary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 22)
    }
}

extension View {
    /// The top leaves room for the window's own buttons, which sit over the page.
    func setupPagePadding() -> some View {
        padding(.top, 54).padding(.horizontal, 40).padding(.bottom, 22)
    }
}

/// A group of rows under a line.
struct SetupSection<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HairlineDivider()
            VStack(alignment: .leading, spacing: 0, content: content)
                .padding(.top, 14)
                .padding(.bottom, 10)
        }
    }
}

/// One line of a page: a name, sometimes a note under it, and a value or control on the right.
struct SetupRow<Control: View>: View {
    let title: String
    var tag: String?
    var note: String?
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: DesignSpacing.medium) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: DesignSpacing.tight) {
                    Text(title).foregroundStyle(DesignColor.text)
                    if let tag { Text(tag).foregroundStyle(DesignColor.textSecondary) }
                }
                if let note {
                    Text(note).font(DesignFont.caption).foregroundStyle(DesignColor.textSecondary)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: DesignSpacing.medium)
            control()
        }
        .font(DesignFont.body)
        .frame(minHeight: note == nil ? 40 : 48)
    }
}

/// Back, the dots, and the way on. Pages say only whether Continue is available and what it does.
struct SetupFooter: View {
    @ObservedObject var model: SetupModel
    var canContinue = true
    /// Shown next to Continue where a step can be left for Settings.
    var setUpLater: (() -> Void)?
    /// `nil` just goes to the next step.
    var onContinue: (() -> Void)?

    var body: some View {
        VStack(spacing: 16) {
            HairlineDivider()
            ZStack {
                if let index = model.step.progressIndex { SetupProgressDots(current: index) }
                HStack(spacing: 16) {
                    Button("Back") { model.goBack() }.buttonStyle(.designQuiet)
                    Spacer()
                    if let setUpLater {
                        Button("Set up later", action: setUpLater).buttonStyle(.designQuiet)
                    }
                    Button("Continue") { (onContinue ?? model.goForward)() }
                        .buttonStyle(.setupPrimary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canContinue)
                }
            }
        }
    }
}

private struct SetupProgressDots: View {
    let current: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(1...SetupStep.progressCount, id: \.self) { index in
                Capsule()
                    .fill(index <= current ? DesignColor.controlOn : DesignColor.controlDisabled)
                    .frame(width: index == current ? 16 : 6, height: 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(current) of \(SetupStep.progressCount)")
    }
}

/// The filled button at the size setup uses, a little larger than in the menu and Settings.
struct SetupPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DesignFont.bodyEmphasized)
            .foregroundStyle(isEnabled ? DesignColor.onControl : DesignColor.textSecondary)
            .padding(.horizontal, 15)
            .padding(.vertical, 8)
            .background(
                isEnabled ? DesignColor.controlOn : DesignColor.controlDisabled,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == SetupPrimaryButtonStyle {
    static var setupPrimary: Self { Self() }
}
