import CoreGraphics
import Foundation

/// File overview:
/// The few Ghostty settings the pixel cursor needs: the cursor's colour (to find it) and the window's
/// side padding (where column 0 starts and how many columns fit). Read from the user's own config
/// files, never written, and only when a cursor is about to be measured.
///
/// Ghostty's config is `key = value` lines, later lines winning, `#` comments. Colours that come from
/// somewhere else are not followed: a theme, an included file, a named colour, or the colour of the
/// cell under the cursor. The cursor's colour is then unknown and there is no caret, because looking
/// for a guessed colour could only find something that is not the cursor. Setting
/// `cursor-color = #rrggbb` in the config file makes any such setup work.
nonisolated struct GhosttyConfiguration: Equatable, Sendable {
    /// Nil when the config files do not say what colour the cursor is.
    var cursorColor: TerminalRGBColor?
    /// Padding in points (`window-padding-x`, one value for both sides or a `left,right` pair).
    var paddingLeft: CGFloat
    var paddingRight: CGFloat

    static let defaultPadding: CGFloat = 2
    /// Ghostty's default foreground, which the cursor takes when nothing sets a colour.
    static let defaultCursorColor = TerminalRGBColor(red: 0xFF, green: 0xFF, blue: 0xFF)

    /// An older setting that Ghostty now reads as "the cursor has the colour of the cell under it", from
    /// this line on. Only a line that turns it on counts: one that says `false` changes nothing, not even
    /// an earlier `true` (`compatCursorInvertFgBg` in its Config.zig). Without a value it is on.
    private static let invertKey = "cursor-invert-fg-bg"
    private static let enablingValues: Set<String> = ["1", "t", "T", "true"]
    private static let cellColor = "cell-foreground"

    static func parse(_ text: String) -> GhosttyConfiguration {
        var values: [String: String] = [:]
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#") else { continue }
            guard let equals = line.firstIndex(of: "=") else {
                if line == invertKey { values["cursor-color"] = cellColor }
                continue
            }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = unquoted(line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces))
            if key == invertKey {
                if enablingValues.contains(value) { values["cursor-color"] = cellColor }
            } else {
                values[key] = value
            }
        }
        // An empty value resets a setting to its default, which is the same as not setting it.
        values = values.filter { !$0.value.isEmpty }
        // Whole numbers, as in Ghostty. `Double` would also read `nan` and `1e300`, which trap when the
        // padding becomes a number of pixels.
        let padding = (values["window-padding-x"] ?? "")
            .split(separator: ",")
            .compactMap { UInt32($0.trimmingCharacters(in: .whitespaces)) }
            .map { CGFloat($0) }
        return GhosttyConfiguration(
            cursorColor: cursorColor(in: values),
            paddingLeft: padding.first ?? defaultPadding,
            paddingRight: padding.last ?? defaultPadding
        )
    }

    private static func cursorColor(in values: [String: String]) -> TerminalRGBColor? {
        if let configured = values["cursor-color"] { return TerminalRGBColor(hex: configured) }
        // Each of these can set the cursor's colour without `cursor-color` appearing here.
        guard values["theme"] == nil, values["config-file"] == nil else { return nil }
        if let foreground = values["foreground"] { return TerminalRGBColor(hex: foreground) }
        return defaultCursorColor
    }

    /// Ghostty accepts a value in double quotes (`cursor-color = "#00ff00"`) and drops them.
    private static func unquoted(_ value: String) -> String {
        guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") else { return value }
        return String(value.dropFirst().dropLast())
    }

    /// The user's config files in the order Ghostty loads them; later files win. Since 1.3 the file
    /// is called `config.ghostty`; the older `config` is still read, before it, in both places.
    static var configFileURLs: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".config")
        let applicationSupport = home.appendingPathComponent("Library/Application Support/com.mitchellh.ghostty")
        return [xdg.appendingPathComponent("ghostty"), applicationSupport].flatMap { folder in
            [folder.appendingPathComponent("config"), folder.appendingPathComponent("config.ghostty")]
        }
    }

    static func load() -> GhosttyConfiguration {
        let text = configFileURLs
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .joined(separator: "\n")
        return parse(text)
    }
}
