import XCTest
@testable import Cotabby

/// `TerminalSecretPrompt`: which text in front of the typed one asks for a secret. The labels are what
/// real tools print. Where a shell prompt and a question look alike, the question wins.
final class TerminalSecretPromptTests: XCTestCase {
    func test_promptsForASecretAreRecognized() {
        let prompts = [
            "root@host's password:", "[sudo] password for me:", "Enter passphrase for key '/x':", "PASSWORD:", "New Password: ",
            "Passwd:", "Password>", "Enter password", "Password for 'https://github.com': ", "Passwort:", "Neues Kennwort:",
            "Datenbankpasswort:", "Mot de passe :", "Contraseña:", "Contrasen\u{303}a:", "Senha:", "Hasło:", "Пароль:", "Lösenord:",
            "AWS Secret Access Key [None]:", "AWS Access Key ID [None]: ", "Token:", "? Paste your authentication token: ",
            "npm token>", "AuthToken: ", "API key", "Enter your API-Key: ", "OPENAI_API_KEY=", "Client secret:", "PIN:",
            "Enter PIN for 'YubiKey': ", "PUK:", "Verification code:", "Enter the 6-digit code", "One-time code (OTP): ",
            "Two-factor authentication code:", "Bestätigungscode:", "2FA:", "Seed phrase:", "Credentials:", "│ Token: ", "API-Key/Token: ", "api-key/token:", "Username/Token for 'https://github.com': ",
            // Not a question, but another window's secret right beside what is typed.
            "AWS_SECRET=abcd1234efgh5678ijk|"
        ]
        for prompt in prompts {
            XCTAssertTrue(TerminalSecretPrompt.asks(prompt, lineAbove: nil), prompt)
        }
    }

    func test_shellPromptsAndOrdinaryLinesAreNot() {
        let labels = [
            "$ ", "% ", "", "> ", "❯ ", "➜  ~ ", "me@mac ~ % ", "me@mac ~/code/cotabby % ", "➜  code git:(main) ✗ ", "[me@host keys]$ ",
            "/src/token (main) $ ", "~/secrets $ ", "➜  code git:(main) ", "me@mac ~/code> ", "me@host:~/keys> ", "./code> ", "../keys> ", "Name: ", "Continue? [y/N] ", "Encoder: ", "Pinned version: ", "Keyboard layout: ", "mysql> ",
            "Bob Miller 555-0117 private no|"
        ]
        for label in labels {
            XCTAssertFalse(TerminalSecretPrompt.asks(label, lineAbove: nil), label)
        }
    }

    /// A question on one line, the field on the next. A shell prompt is not a field.
    func test_theLineAboveCountsOnlyForAnEmptyField() {
        XCTAssertTrue(TerminalSecretPrompt.asks("> ", lineAbove: "Paste your token:"))
        XCTAssertTrue(TerminalSecretPrompt.asks("│ ", lineAbove: "│ API key?  │"))
        XCTAssertFalse(TerminalSecretPrompt.asks("$ ", lineAbove: "Paste your token:"))
        XCTAssertFalse(TerminalSecretPrompt.asks("> ", lineAbove: "The token parser is done."))
    }

    func test_aQuestionAboveNeedsNoPunctuationWhenTheFieldIsBare() {
        XCTAssertTrue(TerminalSecretPrompt.asks("> ", lineAbove: "Enter password"))
        XCTAssertTrue(TerminalSecretPrompt.asks("", lineAbove: "Enter password"))
        XCTAssertTrue(TerminalSecretPrompt.asks("│ ", lineAbove: "│ API key     │"))
        XCTAssertFalse(TerminalSecretPrompt.asks("$ ", lineAbove: "Enter password"))
    }

    /// `Value:` says nothing about what it wants; the line above does.
    func test_aFieldWithANeutralLabelTakesTheQuestionAbove() {
        XCTAssertTrue(TerminalSecretPrompt.asks("Value: ", lineAbove: "Enter your API token:"))
        XCTAssertFalse(TerminalSecretPrompt.asks("Value: ", lineAbove: "Enter your name:"))
        XCTAssertFalse(TerminalSecretPrompt.asks("me@mac ~/work> ", lineAbove: "Found 3 token files"))
        XCTAssertFalse(TerminalSecretPrompt.asks("me@mac ~ % ", lineAbove: "Enter your API token:"))
    }
}
