import Foundation

/// File overview:
/// Tells whether the text in front of what the user types asks for a secret.
///
/// Ghostty turns on secure input while a local program reads a password without showing it, and
/// `TerminalCursorTracker` stays out then. That leaves prompts on the far side of ssh, and the many
/// that show the secret while it is typed (`AWS Secret Access Key [None]:`, `Token:`, `Enter PIN`). What
/// is typed there must not become a request, for an endpoint engine off this Mac.
///
/// Only the text in front is judged, never what was typed: `git commit -m "add token parser"` after a
/// shell prompt is a commit. The words also occur in names of folders, which shells show in their
/// prompt (`➜  code git:(main)`). So a shell prompt is let through unless it ends the way a question
/// does, and everything else holding one of the words is refused. A question taken for a shell prompt
/// would leak a secret, a shell prompt taken for a question only costs a suggestion.
///
/// Used by `TerminalScreenTextMapper` once it knows where the typed text begins. Pure.
nonisolated enum TerminalSecretPrompt {
    /// `label` is the row up to the typed text. `lineAbove` counts too unless the row is a shell prompt,
    /// because a form can put its question on one line and the field on the next.
    static func asks(_ label: String, lineAbove: String?) -> Bool {
        if namesSecret(label) { return isQuestion(label) || !isShellPrompt(label) }
        guard let lineAbove, !isShellPrompt(label), namesSecret(lineAbove) else { return false }
        // `Enter password` above a bare `> ` needs no question mark; only a finished sentence is let
        // through there. A row with words of its own (`Value: `, `me@mac ~/code> `) stands under all
        // kinds of output, so there the line above has to end as a question.
        let hasOwnWords = label.contains { $0.isLetter || $0.isNumber }
        return isQuestion(lineAbove) || (!hasOwnWords && !isSentence(lineAbove))
    }

    /// Found anywhere in a word, because languages build words with them (`Datenbankpasswort`).
    private static let stems = [
        "password", "passwort", "passwd", "passphrase", "passcode", "kennwort", "contrasena", "wachtwoord", "losenord",
        "adgangskode", "salasana", "jelszo", "пароль", "apikey", "accesskey"
    ]
    /// The word itself or the end of a longer one (`AuthToken`, `Bestätigungscode`).
    private static let endings = ["code", "key", "token", "secret", "schlussel", "schluessel"]
    /// Whole words only, because they are part of many ordinary ones (`pinned`, `passed`).
    private static let words: Set<String> = [
        "pass", "passe", "pwd", "pw", "secrets", "tokens", "pin", "puk", "otp", "totp", "2fa", "mfa", "cvv", "cvc", "codes",
        "keys", "credential", "credentials", "mnemonic", "seed", "clave", "senha", "parola", "heslo", "hasło", "sifre",
        "codigo", "codice", "jeton", "cle"
    ]

    private static func namesSecret(_ line: String) -> Bool {
        // Without accents, so `contraseña` and `contrasena` are one spelling.
        let folded = line.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        if stems.contains(where: folded.contains) { return true }
        return folded.split(whereSeparator: \.isWhitespace)
            .filter { !isPath($0) }
            .flatMap { $0.split { !$0.isLetter && !$0.isNumber } }
            .contains { word in words.contains(String(word)) || endings.contains(where: word.hasSuffix) }
    }

    /// `~/secrets`, `/srv/keys`, `../keys`, `me@host:~/code`: where something is, not what is asked for.
    /// A slash inside a word is not enough, because prompts also join two names with one
    /// (`API-Key/Token:`). A prompt that shows `project/code>` therefore gets no suggestions.
    private static func isPath(_ token: Substring) -> Bool {
        let start: Substring = token.drop { "'\"([{<".contains($0) }
        return ["/", "~", "./", "../"].contains(where: start.hasPrefix) || token.contains(":/") || token.contains(":~")
    }

    private static func isQuestion(_ line: String) -> Bool {
        line.last { !$0.isWhitespace && !isBorder($0) }.map { ":?>]=›".contains($0) } ?? false
    }

    private static func isSentence(_ line: String) -> Bool {
        line.last { !$0.isWhitespace && !isBorder($0) }.map { ".!。".contains($0) } ?? false
    }

    private static func isShellPrompt(_ line: String) -> Bool {
        line.split(whereSeparator: \.isWhitespace).contains { word in
            word.last.map { "$%#❯➜✗λ»".contains($0) } ?? false
        }
    }

    /// The side of a box drawn around a form.
    private static func isBorder(_ character: Character) -> Bool {
        character == "|" || character.unicodeScalars.allSatisfy { (0x2500...0x259F).contains($0.value) }
    }
}
