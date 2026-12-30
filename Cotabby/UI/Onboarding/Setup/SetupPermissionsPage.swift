import SwiftUI

/// Asks for the permissions. Accessibility is required, so Continue waits for it. macOS reports a change on its
/// own, which `PermissionManager` watches for, so the page updates while System Settings is in front.
struct SetupPermissionsPage: View {
    @ObservedObject var model: SetupModel
    @ObservedObject private var permissions: PermissionManager
    @ObservedObject private var settings: SuggestionSettingsModel

    init(model: SetupModel) {
        self.model = model
        settings = model.services.settings
        permissions = model.services.permissions
    }

    var body: some View {
        SetupPageLayout(title: title, message: message) {
            SetupPermissionRows(
                permissions: permissions, guidance: model.services.guidance, acceptKey: settings.setupTryItKeys.hintLabel
            )
        } footer: {
            SetupFooter(model: model, canContinue: permissions.requiredPermissionsGranted)
        }
        // The helper beside System Settings belongs to this page.
        .onDisappear { model.services.guidance.dismiss() }
    }

    private var title: String {
        permissions.accessibilityGrant == .chosenAppsOnly ? "Almost there" : "First, let Cotabby see what you type"
    }

    private var message: Text {
        guard let notice = permissions.limitedAccessNotice(for: .accessibility) else {
            // Someone running setup again may be using an endpoint already.
            return Text(!settings.sendsTextToEndpoint
                ? "Your text stays on this Mac, unless you pick an endpoint later."
                : "Suggestions come from your endpoint, so what you type is sent there.")
        }
        return Text(notice)
    }
}

/// Shown at launch when a permission Cotabby cannot work without was turned off after setup.
struct SetupPermissionReminder: View {
    @ObservedObject var permissions: PermissionManager
    let guidance: PermissionGuidanceController
    @ObservedObject var settings: SuggestionSettingsModel
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SetupPageHeader(
                title: permissions.requiredPermissionsGranted ? "You're all set" : "Cotabby can't see what you type",
                message: Text(message)
            )
            SetupPermissionRows(permissions: permissions, guidance: guidance, acceptKey: settings.setupTryItKeys.hintLabel)
            HStack {
                Spacer()
                if permissions.requiredPermissionsGranted {
                    Button("Done", action: onDismiss).buttonStyle(.setupPrimary).keyboardShortcut(.defaultAction)
                } else {
                    Button("Do this later", action: onDismiss).buttonStyle(.designQuiet)
                }
            }
            .frame(height: 34)
            .padding(.top, DesignSpacing.medium)
        }
        .setupPagePadding()
        .frame(width: SetupWindowView.size.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(DesignColor.background)
        .ignoresSafeArea()
    }

    private var message: String {
        if permissions.requiredPermissionsGranted { return "Cotabby can see what you type again." }
        return permissions.limitedAccessNotice(for: .accessibility) ?? "Turn Accessibility back on to get suggestions."
    }
}

/// The two permissions, in setup and in the reminder.
struct SetupPermissionRows: View {
    @ObservedObject var permissions: PermissionManager
    let guidance: PermissionGuidanceController
    /// Nil when no key accepts suggestions.
    let acceptKey: String?

    var body: some View {
        SetupSection {
            SetupPermissionRow(
                permission: .accessibility, note: "To see the text you're typing" + (acceptKey.map { " and notice \($0)" } ?? ""),
                grant: permissions.accessibilityGrant, guidance: guidance
            )
            SetupPermissionRow(
                permission: .screenRecording, note: "To fit suggestions to what you're replying to",
                grant: permissions.screenRecordingGranted ? .full : .notGranted, guidance: guidance
            )
        }
    }
}

private struct SetupPermissionRow: View {
    let permission: CotabbyPermissionKind
    let note: String
    let grant: AccessibilityGrant
    let guidance: PermissionGuidanceController

    /// Where the button is on screen: the helper that guides the user through System Settings starts there.
    @State private var buttonFrame = CGRect.zero

    var body: some View {
        SetupRow(title: permission.title, tag: permission.isOptionalEnhancement ? "Optional" : nil, note: note) {
            switch grant {
            case .full:
                Label("Allowed", systemImage: "checkmark").foregroundStyle(DesignColor.positive)
            case .chosenAppsOnly:
                Text("Some apps only").foregroundStyle(DesignColor.attentionText)
                button("Fix")
            case .notGranted:
                button("Allow")
            }
        }
    }

    @ViewBuilder
    private func button(_ title: String) -> some View {
        let button = Button(title) {
            guidance.requestAccess(for: permission, sourceFrameInScreen: buttonFrame.isEmpty ? nil : buttonFrame)
        }
        .background(ScreenFrameReader(frameInScreen: $buttonFrame))
        .accessibilityLabel("\(title) \(permission.title)")
        if permission.isRequiredForAutocomplete {
            button.buttonStyle(.setupPrimary)
        } else {
            button.buttonStyle(.designPlain)
        }
    }
}
