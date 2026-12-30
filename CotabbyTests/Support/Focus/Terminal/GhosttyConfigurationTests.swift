import XCTest
@testable import Cotabby

final class GhosttyConfigurationTests: XCTestCase {
    func testReadsCursorColourAndPadding() {
        // The measured user config.
        let config = GhosttyConfiguration.parse("""
        font-size = 14
        # --- Cursor ---
        cursor-color = #e6edf3
          window-padding-x = 10
          window-padding-y = 8
        """)
        XCTAssertEqual(config.cursorColor, TerminalRGBColor(hex: "#e6edf3"))
        XCTAssertEqual(config.paddingLeft, 10)
        XCTAssertEqual(config.paddingRight, 10)
    }

    func testFallsBackToForegroundThenDefaults() {
        XCTAssertEqual(GhosttyConfiguration.parse("foreground = #112233").cursorColor, TerminalRGBColor(hex: "#112233"))
        let empty = GhosttyConfiguration.parse("")
        XCTAssertEqual(empty.cursorColor, GhosttyConfiguration.defaultCursorColor)
        XCTAssertEqual(empty.paddingLeft, GhosttyConfiguration.defaultPadding)
        let pair = GhosttyConfiguration.parse("window-padding-x = 6, 12")
        XCTAssertEqual([pair.paddingLeft, pair.paddingRight], [6, 12])
        XCTAssertEqual(GhosttyConfiguration.parse("cursor-color =").cursorColor, GhosttyConfiguration.defaultCursorColor)
    }

    /// A guessed colour could only find something that is not the cursor.
    func testAColourSetSomewhereElseIsUnknown() {
        for elsewhere in [
            "theme = catppuccin-mocha", "config-file = colors.conf", "cursor-invert-fg-bg = true",
            "cursor-color = cell-foreground", "cursor-color = red", "foreground = white"
        ] {
            XCTAssertNil(GhosttyConfiguration.parse(elsewhere).cursorColor, elsewhere)
        }
        XCTAssertEqual(
            GhosttyConfiguration.parse("theme = catppuccin-mocha\ncursor-color = #f5e0dc").cursorColor,
            TerminalRGBColor(hex: "#f5e0dc"), "a colour in the config file wins over the theme's"
        )
    }

    /// Ghostty turns an enabling line into a cursor colour and ignores one that says no.
    func testOnlyAnEnabledInvertedCursorIsUnknown() {
        let known: [(config: String, color: String)] = [
            ("cursor-invert-fg-bg = false", "#ffffff"), ("cursor-invert-fg-bg = 0\nforeground = #112233", "#112233"),
            ("cursor-invert-fg-bg =", "#ffffff"), ("cursor-invert-fg-bg = true\ncursor-color = #010203", "#010203")
        ]
        for (config, color) in known {
            XCTAssertEqual(GhosttyConfiguration.parse(config).cursorColor, TerminalRGBColor(hex: color), config)
        }
        for config in [
            "cursor-invert-fg-bg", "cursor-invert-fg-bg = \"1\"", "cursor-invert-fg-bg = true\ncursor-invert-fg-bg = false",
            "cursor-color = #010203\ncursor-invert-fg-bg = true"
        ] {
            XCTAssertNil(GhosttyConfiguration.parse(config).cursorColor, config)
        }
    }

    /// Each of these would trap on the way to pixels.
    func testPaddingThatIsNoWholeNumberFallsBackToTheDefault() {
        for value in ["nan", "inf", "-inf", "1e300", "-4", "99999999999"] {
            XCTAssertEqual(GhosttyConfiguration.parse("window-padding-x = \(value)").paddingLeft, GhosttyConfiguration.defaultPadding, value)
        }
    }

    func testLaterLinesWinAndCommentsAreIgnored() {
        let config = GhosttyConfiguration.parse("cursor-color = #000000\n# cursor-color = #ff0000\ncursor-color = #010203")
        XCTAssertEqual(config.cursorColor, TerminalRGBColor(red: 1, green: 2, blue: 3))
    }

    func testQuotedValuesAreReadWithoutTheirQuotes() {
        let config = GhosttyConfiguration.parse("cursor-color = \"#00ff00\"\nwindow-padding-x = \"10\"")
        XCTAssertEqual(config.cursorColor, TerminalRGBColor(red: 0, green: 255, blue: 0))
        XCTAssertEqual(config.paddingLeft, 10)
        XCTAssertNil(GhosttyConfiguration.parse("cursor-color = \"").cursorColor)
    }

    /// Ghostty 1.3 renamed the file and loads both names, the new one last, in each folder.
    func testBothFileNamesAreReadInGhosttysOrder() {
        let names = GhosttyConfiguration.configFileURLs.map { url in
            url.pathComponents.suffix(2).joined(separator: "/")
        }
        XCTAssertEqual(names, [
            "ghostty/config", "ghostty/config.ghostty",
            "com.mitchellh.ghostty/config", "com.mitchellh.ghostty/config.ghostty"
        ])
    }
}
