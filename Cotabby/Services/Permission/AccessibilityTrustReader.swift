import ApplicationServices
import Foundation

/// File overview:
/// Asks macOS how much Accessibility access Cotabby has. This is the only place that touches the
/// trust API; `PermissionManager` publishes the answer and everything else reads it from there.
///
/// It is a separate file from `PermissionManager` because the 27.3 check needs a symbol lookup and a
/// pointer read. Keeping that unsafe step behind one function leaves the manager as plain state.
enum AccessibilityTrustReader {
    /// The live grant. macOS answers from its current state, so a change the user makes in System
    /// Settings shows up on the next call without relaunching Cotabby.
    static func currentGrant() -> AccessibilityGrant {
        AccessibilityGrant.resolve(
            isTrusted: AXIsProcessTrusted(),
            isTrustedForAllApps: isTrustedForAllApps()
        )
    }

    /// Whether Cotabby may control every app, or `nil` when this macOS has no such question.
    private static func isTrustedForAllApps() -> Bool? {
        guard let targetKey, let allApplications else {
            return nil
        }
        return AXIsProcessTrustedWithOptions([targetKey: allApplications] as CFDictionary)
    }

    // Both constants are public in the macOS 27.3 SDK (`AXUIElement.h`). Cotabby still builds with
    // older SDKs that do not declare them, so they are looked up by name at run time. On an older
    // macOS the lookup finds nothing and the plain trust check stands on its own.
    private static let targetKey = constant(named: "kAXTrustedCheckOptionTargetBundleIdentifier")
    private static let allApplications = constant(named: "kAXTrustedCheckTargetAllApplications")

    /// Reads an exported `CFStringRef` global.
    ///
    /// `dlsym` returns the address of the global *variable*, not the string, so the pointer is read
    /// as a `CFString` slot and then dereferenced. The framework owns the string for the life of the
    /// process; Swift retains its own reference when copying it out, so nothing needs releasing.
    private static func constant(named name: String) -> CFString? {
        // RTLD_DEFAULT (search every loaded image) is a C macro Swift cannot import; its value is -2.
        let everyLoadedImage = UnsafeMutableRawPointer(bitPattern: -2)
        guard let address = dlsym(everyLoadedImage, name) else {
            return nil
        }
        return address.assumingMemoryBound(to: CFString.self).pointee
    }
}
