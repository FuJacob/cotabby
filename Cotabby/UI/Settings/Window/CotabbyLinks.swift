import AppKit

/// File overview:
/// The web pages Settings opens.
enum CotabbyLinks {
    static let support = "https://ko-fi.com/cotabby"
    static let repository = "https://github.com/FuJacob/cotabby"

    static func openSupport() { open(support) }

    static func open(_ address: String) {
        guard let url = URL(string: address) else { return }
        NSWorkspace.shared.open(url)
    }
}
