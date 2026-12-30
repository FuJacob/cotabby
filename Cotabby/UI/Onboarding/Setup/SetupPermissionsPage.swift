import SwiftUI

/// Asks for the permissions. Accessibility is required, so Continue waits for it. macOS reports a change on its
/// own, which `PermissionManager` watches for, so the page updates while System Settings is in front.
struct SetupPermissionsPage: View {
    @ObservedObject var model: SetupModel
    @ObservedObject private var permissions: PermissionManager

    init(model: SetupModel) {
        self.model = model
        permissions = model.services.permissions
    }

    var body: some View {
        SetupPageLayout(title: title, message: message) {
            SetupPermissionRows(permissions: permissions, guidance: model.services.guidance)
        } footer: {
            SetupFooter(model: model, canContinue: permissions.requiredPermissionsGranted)
        }
    }

    private var title: String {
        permissions.accessibilityGrant == .chosenAppsOnly ? "Almost there" : "First, let Cotabby see what you type"
    }

    private var message: Text {
        guard let notice = permissions.limitedAccessNotice(for: .accessibility) else {
            return Text("Your text stays on this Mac, unless you pick an endpoint later.")
        }
        return Text(notice)
    }
}

/// Shown at launch when a permission Cotabby cannot work without was turned off after setup.
struct SetupPermissionReminder: View {
    @ObservedObject var permissions: PermissionManager
    let guidance: PermissionGuidanceController
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SetupPageHeader(
                title: permissions.requiredPermissionsGranted ? "You're all set" : "Cotabby can't see what you type",
                message: Text(message)
            )
            SetupPermissionRows(permissions: permissions, guidance: guidance)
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
        if permissions.requiredPermissionsGranted { return "Suggestions work again." }
        return permissions.limitedAccessNotice(for: .accessibility) ?? "Turn Accessibility back on to get suggestions."
    }
}

/// The two permissions, in setup and in the reminder.
struct SetupPermissionRows: View {
    @ObservedObject var permissions: PermissionManager
    let guidance: PermissionGuidanceController

    var body: some View {
        SetupSection {
            SetupPermissionRow(
                permission: .accessibility, note: "To see the text you're typing and notice Tab",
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
