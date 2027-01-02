import Foundation

/// File overview:
/// The app's version as shipped. The raw Info.plist reads live here so no call site spells the dictionary
/// keys by hand.
extension Bundle {
    /// `CFBundleShortVersionString` exactly as shipped (e.g. "0.4.2-beta"), or nil when absent.
    var cotabbyShortVersion: String? {
        object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    /// `CFBundleVersion` exactly as shipped, or nil when absent.
    var cotabbyBuildNumber: String? {
        object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }
}
