import SwiftUI

/// File overview:
/// "Permissions" detail pane. Renders status rows for the permissions Cotabby uses
/// (Accessibility, plus the optional Screen Recording) and offers a shortcut into the relevant
/// System Settings pane when one of them is missing.
struct PermissionsPaneView: View {
    @ObservedObject var permissionManager: PermissionManager
    let permissionGuidanceController: PermissionGuidanceController
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        SettingsPaneScaffold(callout: callout) {
            Section("Permissions") {
                Text("Cotabby needs \(CotabbyPermissionKind.accessibility.title) for autocomplete. " +
                    "Screen Recording is optional and adds on-screen visual context.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                SettingsPermissionRow(
                    permission: .accessibility,
                    description: "Lets Cotabby see which text field has focus, read its contents " +
                        "so it knows what to continue, and notice your typing and accept keys.",
                    granted: permissionManager.accessibilityGranted,
                    limitedAccessNotice: permissionManager.limitedAccessNotice(for: .accessibility),
                    permissionGuidanceController: permissionGuidanceController
                )
                .settingsItem(.accessibility)

                SettingsPermissionRow(
                    permission: .screenRecording,
                    description: "Optional. Lets Cotabby screenshot the focused window for extra " +
                        "context. Without it, suggestions still work, but screen context is unavailable.",
                    granted: permissionManager.screenRecordingGranted,
                    limitedAccessNotice: nil,
                    permissionGuidanceController: permissionGuidanceController
                )
                .settingsItem(.screenRecording)
            }
        }
        .onAppear { permissionManager.refresh() }
        // Re-check on scene activation: .onAppear does not fire when returning from
        // System Settings, so permission status would otherwise stay stale.
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                permissionManager.refresh()
            }
        }
    }

    /// Top-of-pane callout when any required permission is still missing. The full picture stays
    /// in the rows below; this just surfaces the broken state without making the user read each row
    /// in turn.
    private var callout: SettingsPaneCallout? {
        guard !permissionManager.requiredPermissionsGranted else {
            return nil
        }
        return SettingsPaneCallout(
            tone: .warning,
            message: "Cotabby needs more access to run. Grant the permissions below to enable autocomplete."
        )
    }

}

/// One permission row in the Settings pane. Tracks its own button frame so the shared
/// `PermissionGuidanceController` can anchor its drag-helper overlay near the Enable button
/// (mirroring the onboarding flow) instead of dumping the user into System Settings cold.
private struct SettingsPermissionRow: View {
    let permission: CotabbyPermissionKind
    let description: String
    let granted: Bool
    /// Replaces the description when access was granted, but only to some apps.
    let limitedAccessNotice: String?
    let permissionGuidanceController: PermissionGuidanceController

    @State private var actionButtonFrame: CGRect = .zero

    private var statusText: String {
        if granted {
            return "Granted"
        }
        return limitedAccessNotice == nil ? "Needs Access" : "Some Apps Only"
    }

    var body: some View {
        HStack(spacing: 10) {
            // The glyph comes from the permission model (the same source onboarding and the
            // permission reminder render), so the permission looks like one object everywhere.
            SettingsRowLabel(
                title: permission.compactRowTitle,
                description: limitedAccessNotice ?? description,
                systemImage: permission.systemImageName
            )
            Spacer(minLength: 0)
            // Optional permissions reuse the required rows' styling and read as real permissions; the
            // "(Optional)" suffix in `compactRowTitle` is what marks them optional, not a separate
            // neutral "Off" state or "Enable" verb. The pane-level warning callout still fires for
            // required permissions only, so nothing here claims autocomplete is broken when just
            // Screen Recording is missing.
            HStack(spacing: 4) {
                Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .accessibilityHidden(true)
                Text(statusText)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(granted ? .green : .orange)

            if !granted {
                Button("Grant Access") {
                    permissionGuidanceController.requestAccess(
                        for: permission,
                        sourceFrameInScreen: actionButtonFrame
                    )
                }
                .controlSize(.small)
                .background(ScreenFrameReader(frameInScreen: $actionButtonFrame))
            }
        }
    }
}
