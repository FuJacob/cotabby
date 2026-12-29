import AppKit
import SwiftUI

/// File overview:
/// The sentence that opens the menu, and later every settings page: a few words, Cotabby's cursor,
/// then the rest in ghost gray, as if Cotabby were finishing the sentence.
///
/// The cursor's color carries the status. It blinks only while Cotabby is working, because a blinking
/// warning would read as an alarm, and it stays still when the user asks macOS for less motion.
struct StatusSentence: View {
    enum Tone: CaseIterable {
        case working
        case resting
        case attention

        var color: Color {
            switch self {
            case .working: DesignColor.accent
            case .resting: DesignColor.resting
            case .attention: DesignColor.attention
            }
        }
    }

    let tone: Tone
    let lead: String
    var completion: String?
    /// False while the surface is off screen, so a hidden view never redraws.
    var isAnimating = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if tone == .working, isAnimating, !reduceMotion {
                // 20 frames a second is smooth for a slow fade and cheap enough to leave running.
                TimelineView(.animation(minimumInterval: 1 / 20)) { context in
                    sentence(cursorOpacity: Self.cursorOpacity(at: context.date.timeIntervalSinceReferenceDate))
                }
            } else {
                sentence(cursorOpacity: 1)
            }
        }
        .font(DesignFont.status)
        .fixedSize(horizontal: false, vertical: true)
        // The cursor makes its line taller; this keeps the rest of a menu still when it comes and goes.
        .frame(minHeight: 27)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([lead, completion].compactMap { $0 }.joined(separator: " "))
        .accessibilityAddTraits(.isHeader)
    }

    /// A sentence that is already complete ("Cotabby is off") has nothing for a cursor to lead into.
    /// Problems keep it, because its amber is the signal.
    var showsCursor: Bool { completion != nil || tone == .attention }

    /// One `Text`, not a row of views, so a long sentence wraps as a sentence and the cursor stays
    /// attached to the word before it.
    private func sentence(cursorOpacity: Double) -> Text {
        var parts = [Text(lead).foregroundStyle(DesignColor.text)]
        if showsCursor {
            // The cursor stands after the space, where typing would leave it. That space must not break,
            // or the cursor could start a line alone.
            parts.append(Text(verbatim: completion == nil ? "\u{2060}\u{2009}" : "\u{00A0}"))
            parts.append(
                Text(Image(nsImage: Self.cursorImage))
                    .foregroundStyle(tone.color.opacity(cursorOpacity))
                    // An image in text stands on the baseline; a text cursor also covers the descenders.
                    .baselineOffset(-4)
            )
            parts.append(Text(verbatim: "\u{200A}"))
        }
        if let completion {
            parts.append(Text(completion).fontWeight(.regular).foregroundStyle(DesignColor.textGhost))
        }
        return parts.reduce(Text(verbatim: ""), +)
    }

    /// A 1.1 second blink that holds at each end and fades between, like a text cursor.
    static func cursorOpacity(at time: TimeInterval) -> Double {
        let wave = cos(time / 1.1 * 2 * .pi)
        return min(1, max(0, 0.5 + wave * 1.4))
    }

    /// A template image, so it takes the color of the text it is part of.
    private static let cursorImage: NSImage = {
        let size = NSSize(width: 2, height: 19)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
