import AppKit
import Combine
import XCTest
@testable import Cotabby

/// Covers which activations change the remembered app and which are ignored. Activations go straight
/// to the monitor, or through a private notification center, so the app in front on the machine
/// running the tests cannot affect the result.
@MainActor
final class ExternalApplicationMonitorTests: XCTestCase {
    private nonisolated static let ownBundleIdentifier = "com.example.cotabby"
    private let slack = ExternalApplicationIdentity(
        bundleIdentifier: "com.tinyspeck.slackmacgap",
        displayName: "Slack"
    )
    private let notes = ExternalApplicationIdentity(bundleIdentifier: "com.apple.Notes", displayName: "Notes")

    private func makeMonitor(
        ownBundleIdentifier: String = ownBundleIdentifier,
        initialApplication: NSRunningApplication? = nil,
        notificationCenter: NotificationCenter = NotificationCenter()
    ) -> ExternalApplicationMonitor {
        ExternalApplicationMonitor(
            ownBundleIdentifier: ownBundleIdentifier,
            initialApplication: initialApplication,
            notificationCenter: notificationCenter
        )
    }

    private func activate(_ application: ExternalApplicationIdentity, in monitor: ExternalApplicationMonitor) {
        monitor.applicationDidActivate(
            bundleIdentifier: application.bundleIdentifier,
            localizedName: application.displayName
        )
    }

    func test_switchingBetweenExternalApps_followsTheLatest() {
        let monitor = makeMonitor()
        XCTAssertNil(monitor.latestExternalApplication, "No app has been seen yet")

        activate(slack, in: monitor)
        XCTAssertEqual(monitor.latestExternalApplication, slack)

        activate(notes, in: monitor)
        XCTAssertEqual(monitor.latestExternalApplication, notes)
    }

    func test_cotabbyBecomingFrontmost_keepsThePreviousApp() {
        let monitor = makeMonitor()
        monitor.applicationDidActivate(bundleIdentifier: Self.ownBundleIdentifier, localizedName: "Cotabby")
        XCTAssertNil(monitor.latestExternalApplication, "Cotabby is never its own target")

        activate(slack, in: monitor)
        monitor.applicationDidActivate(bundleIdentifier: Self.ownBundleIdentifier, localizedName: "Cotabby")

        XCTAssertEqual(monitor.latestExternalApplication, slack)
    }

    func test_repeatedActivations_doNotPublishAgain() {
        let monitor = makeMonitor()
        var publishCount = 0
        let subscription = monitor.objectWillChange.sink { publishCount += 1 }
        defer { subscription.cancel() }

        activate(slack, in: monitor)
        activate(slack, in: monitor)
        // The usual menu round trip: Cotabby comes forward, then the same app returns.
        monitor.applicationDidActivate(bundleIdentifier: Self.ownBundleIdentifier, localizedName: "Cotabby")
        activate(slack, in: monitor)

        XCTAssertEqual(publishCount, 1)
    }

    func test_appWithoutBundleIdentifier_clearsThePreviousApp() {
        for missing in [nil, ""] as [String?] {
            let monitor = makeMonitor()
            activate(slack, in: monitor)

            monitor.applicationDidActivate(bundleIdentifier: missing, localizedName: "Unbundled Tool")

            XCTAssertNil(monitor.latestExternalApplication, "The user is no longer in Slack")
        }
    }

    func test_appWithoutName_fallsBackToItsBundleIdentifier() {
        let monitor = makeMonitor()

        monitor.applicationDidActivate(bundleIdentifier: slack.bundleIdentifier, localizedName: nil)

        XCTAssertEqual(monitor.latestExternalApplication?.displayName, slack.bundleIdentifier)
    }

    func test_initialApplication_seedsUnlessItIsCotabby() {
        let current = NSRunningApplication.current

        XCTAssertEqual(
            makeMonitor(initialApplication: current).latestExternalApplication?.bundleIdentifier,
            Bundle.main.bundleIdentifier
        )
        XCTAssertNil(
            makeMonitor(
                ownBundleIdentifier: Bundle.main.bundleIdentifier ?? "",
                initialApplication: current
            ).latestExternalApplication
        )
    }

    /// The test host stands in for an external app, since real notifications carry an
    /// `NSRunningApplication`. Its activation must arrive; its termination must change nothing.
    func test_workspaceNotifications_recordActivationAndKeepTheAppAfterItQuits() {
        let center = NotificationCenter()
        let monitor = makeMonitor(notificationCenter: center)
        let userInfo = [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current]

        center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil, userInfo: userInfo)
        let recorded = monitor.latestExternalApplication
        XCTAssertNotNil(recorded)
        XCTAssertEqual(recorded?.bundleIdentifier, Bundle.main.bundleIdentifier)

        center.post(name: NSWorkspace.didTerminateApplicationNotification, object: nil, userInfo: userInfo)
        XCTAssertEqual(monitor.latestExternalApplication, recorded)
    }
}
