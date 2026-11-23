import Foundation

/// Reads the "is the screen locked?" flag out of a `CGSessionCopyCurrentDictionary` snapshot.
///
/// The dictionary is the live session state; this helper is the pure interpretation of the
/// `CGSSessionScreenIsLocked` key so tests can pass a fixture without calling into CoreGraphics.
enum ScreenSessionProbe {
    /// The key `CGSessionCopyCurrentDictionary` uses for the lock-screen flag. Not in a public
    /// SDK header, but it is the documented-by-use value on every recent macOS.
    static let screenIsLockedKey = "CGSSessionScreenIsLocked"

    /// `true` or `false` when the key is present and boolean-like; `nil` when the snapshot is
    /// missing or the key is absent, so callers can keep a notification-driven value instead of
    /// guessing.
    static func isScreenLocked(in sessionInfo: [String: Any]?) -> Bool? {
        guard let sessionInfo else {
            return nil
        }

        if let locked = sessionInfo[screenIsLockedKey] as? Bool {
            return locked
        }
        if let locked = sessionInfo[screenIsLockedKey] as? NSNumber {
            return locked.boolValue
        }
        return nil
    }
}
