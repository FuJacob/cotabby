import Foundation

/// Reads the "is the screen locked?" flag out of a `CGSessionCopyCurrentDictionary` snapshot.
///
/// The dictionary is the live session state; this helper is the pure interpretation of the
/// `CGSSessionScreenIsLocked` key so tests can pass a fixture without calling into CoreGraphics.
enum ScreenSessionProbe {
    /// The key `CGSessionCopyCurrentDictionary` uses for the lock-screen flag. Not in a public
    /// SDK header, but it is the documented-by-use value on every recent macOS.
    static let screenIsLockedKey = "CGSSessionScreenIsLocked"

    /// `true` or `false` when the key is present and boolean-like; `nil` when the snapshot itself
    /// is missing, so callers can keep a notification-driven value instead of guessing.
    ///
    /// macOS only publishes `CGSSessionScreenIsLocked` while the screen is locked and removes the
    /// key on unlock. So a real snapshot without the key (or with a non-boolean value) means
    /// "not locked". Treating that as "unknown" let a stale lock reading taken in the same instant
    /// as the unlock notification stick forever: nothing could ever read the lock as cleared.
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
        return false
    }

    static let onConsoleKey = "kCGSSessionOnConsoleKey"

    /// `true` when this session owns the console, `false` when another user's session does (Fast
    /// User Switching), `nil` when the snapshot or the key is missing.
    static func isOnConsole(in sessionInfo: [String: Any]?) -> Bool? {
        guard let value = sessionInfo?[onConsoleKey] as? NSNumber else {
            return nil
        }
        return value.boolValue
    }
}
