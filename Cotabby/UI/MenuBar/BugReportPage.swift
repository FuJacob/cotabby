import AppKit

/// Opens the page where users report problems, with this Mac's details attached so the form can fill in
/// its Environment block and the user only has to write the report.
@MainActor
enum BugReportPage {
    static func open() {
        // Reports belong with this fork's source and releases.
        guard let page = URL(string: "https://github.com/FuJacob/cotabby/issues") else { return }
        NSWorkspace.shared.open(DeviceInfo.snapshot().appending(to: page))
    }
}
