import CoreGraphics

/// Reads what the keyboard is doing right now, which the event taps cannot tell.
///
/// A tap reports a key once its callback reaches the main thread. Code about to post synthetic keys
/// sometimes has to know about presses still on their way, or whether a key it was told about is still
/// down. `CGEventSource` answers both from the window server's state, without any permission.
///
/// It has no state and no owner. `SuggestionCoordinator` holds it as a closure so tests can supply a
/// keyboard, and `SuggestionInserter` reads the counter right before it posts.
enum KeyboardStateReader {
    static func current() -> AutomaticCorrectionUndo.Keyboard {
        AutomaticCorrectionUndo.Keyboard(
            isBackspaceHeld: CGEventSource.keyState(.combinedSessionState, key: 51), keyDownCount: keyDownCount
        )
    }

    /// Key presses in this login session, synthetic ones included. The repeats of a held key are not
    /// counted, and neither are Shift, Command, Option, or Control on their own.
    static var keyDownCount: UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
    }
}
