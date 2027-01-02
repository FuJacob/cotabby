import Foundation

/// File overview:
/// Turns what the app's services report into the plain inputs of `MenuBarStatusResolver`. Each rule is
/// pure, so the menu view only reads services and never decides what their states mean.

extension MenuBarStatusInput.AccessibilityAccess {
    init(_ grant: AccessibilityGrant) {
        switch grant {
        case .full: self = .granted
        case .chosenAppsOnly: self = .limitedToSomeApps
        case .notGranted: self = .missing
        }
    }
}

extension MenuBarStatusInput.Endpoint {
    /// - Parameters:
    ///   - configurationError: `SuggestionSettingsModel.openAICompatibleConfigurationError`, which is set
    ///     while there is no approved server with a chosen model.
    ///   - listingFailure: why the model list failed, which says whether the server was reached.
    ///   - isListingFailureOver: whether a failed list says nothing about suggestions, because the server
    ///     offers none or writes text all the same. Settings goes by the same rule
    ///     (`EndpointConnectionSummary`), so the two never disagree.
    init(
        configurationError: String?,
        connection: OpenAICompatibleConnectionState,
        listingFailure: OpenAICompatibleEndpointFailure.Kind?,
        isListingFailureOver: Bool,
        health: OpenAICompatibleEndpointHealth
    ) {
        // Only a failure can be over. A list being asked for right now still shows as connecting.
        let connection = isListingFailureOver && connection.failureDetail != nil ? .idle : connection
        // Health first: it comes from real suggestions, so an endpoint that is writing them works even
        // if it refuses to list its models, or is listing them again right now.
        if configurationError == nil {
            switch health {
            case .working where connection.failureDetail != nil:
                // It worked before the list failed, so the server may have gone down since.
                break
            case .working:
                self = .available
                return
            case .testing:
                self = .connecting
                return
            case .failing(let failure):
                self = Self.failed(failure)
                return
            case .unknown:
                break
            }
        }
        switch connection {
        case .connecting:
            self = .connecting
        case .failed(let message) where configurationError == nil:
            self = Self.failed(.init(kind: listingFailure ?? .unavailable, message: message))
        case .idle, .ready, .failed:
            self = configurationError.map(Self.notSetUp) ?? .available
        }
    }

    private static func failed(_ failure: OpenAICompatibleEndpointFailure) -> Self {
        switch failure.kind {
        case .unavailable: .unreachable(failure.message)
        case .errored: .returnedError(failure.message)
        case .rejected: .refused(failure.message)
        case .noVisibleText: .returnedNoText(failure.message)
        case .keyUnreadable: .keyUnreadable(failure.message)
        case .paused: .pausedAfterRefusals(failure.message)
        }
    }
}

/// What the menu needs to know about the last text field used in another app.
///
/// A summary rather than the `FocusSnapshot` itself: the snapshot holds the user's text and changes on
/// every keystroke, and the menu needs neither.
struct ExternalFieldSummary: Equatable {
    let bundleIdentifier: String
    let field: MenuBarStatusInput.Field
    let isIntegratedTerminal: Bool
    /// The page's host, in a browser.
    let siteHost: String?

    /// Nil for Cotabby's own fields and for a snapshot that names no app.
    init?(_ snapshot: FocusSnapshot, ownBundleIdentifier: String?) {
        guard let bundleIdentifier = snapshot.bundleIdentifier, bundleIdentifier != ownBundleIdentifier else {
            return nil
        }
        self.bundleIdentifier = bundleIdentifier
        field = Self.field(for: snapshot)
        isIntegratedTerminal = snapshot.context?.isIntegratedTerminal == true
        siteHost = snapshot.context?.focusedURLString.flatMap(BrowserDomain.host(fromURLString:))
    }

    private static func field(for snapshot: FocusSnapshot) -> MenuBarStatusInput.Field {
        if snapshot.context?.isSecure == true { return .password }
        switch snapshot.capability {
        case .supported:
            return .available
        case .blocked(SystemAuthenticationDialogDetector.blockedReason):
            // macOS's own password window, which is never read, so it has no context to call secure.
            return .password
        case .blocked(let reason):
            // The detectors publish these constants verbatim. Any other block passes by itself, such as
            // selected text, which the next keystroke replaces.
            let lasting = [
                CredentialFieldDetector.blockedReason,
                MailHeaderFieldDetector.blockedReason,
                SearchFieldDetector.blockedReason,
                ReadOnlyFieldDetector.blockedReason
            ]
            return lasting.contains(reason) ? .unsupported : .available
        case .unsupported:
            // With neither, no text field has focus, so there is no field to complain about.
            return snapshot.context != nil || snapshot.isFieldUnreadable ? .unsupported : .available
        }
    }
}
