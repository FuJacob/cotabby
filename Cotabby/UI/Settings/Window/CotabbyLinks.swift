import AppKit

/// File overview:
/// The web pages Settings opens.
enum CotabbyLinks {
    static let support = "https://ko-fi.com/cotabby"
    static let repository = "https://github.com/FuJacob/cotabby"
    static let contributors = "https://github.com/FuJacob/cotabby/graphs/contributors"
    static let contributorGuide = "https://github.com/FuJacob/cotabby/blob/main/CONTRIBUTING.md"
    static let license = "https://github.com/FuJacob/cotabby/blob/main/LICENSE"

    static func openSupport() { open(support) }

    static func open(_ address: String) {
        guard let url = URL(string: address) else { return }
        NSWorkspace.shared.open(url)
    }
}
