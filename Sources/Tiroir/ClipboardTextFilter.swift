import Foundation

enum ClipboardTextFilter {
    private static let secretLabel =
        #"(?:(?:user[_ -]?|db[_ -]?|database[_ -]?)?pass(?:word|phrase|wd)|pwd|mdp|mots?[ _-]?de[ _-]?passe|phrase secr[eè]te"#
        + #"|(?:api|access|client|private|secret|signing|ssh|aws[_ -]?access)[_ -]?(?:token|key|secret)"#
        + #"|(?:auth|refresh|reset|session|bearer)[_ -]?token|secret|token"#
        + #"|cl[eé] (?:priv[eé]e|secr[eè]te|d['’]api|api|d['’]acc[eè]s)"#
        + #"|jeton(?: d['’](?:acc[eè]s|authentification|actualisation))?"#
        + #"|(?:verification|security|authentication|recovery|backup|one[- ]time) (?:code|password)"#
        + #"|code (?:de (?:v[eé]rification|s[eé]curit[eé]|connexion|r[eé]cup[eé]ration|secours)"#
        + #"|d['’]authentification|pin|otp)|otp|totp|pin)"#

    private static let explicitSecret = NSRegularExpression(
        #"(?i)(?<![\p{L}\p{N}])"#
            + secretLabel
            + #"(?:["']?[\p{Zs}\t]*(?:[:=][\p{Zs}\t]*(?:\r?\n[\p{Zs}\t]*)?|\r?\n[\p{Zs}\t]*)"#
            + #"|[\p{Zs}\t]+(?:est(?:[ \t]+le suivant)?|is)(?:[\p{Zs}\t]*[:=][\p{Zs}\t]*|[\p{Zs}\t]+))"#
            + #"["'`]?[^\s"'\x60,;{}\[\]<>]"#
    )
    // Les étiquettes de formulaires et les codes reçus par SMS n’ont pas toujours de séparateur.
    private static let labeledValue = NSRegularExpression(
        #"(?im)^[\p{Zs}\t]*(?:mot de passe|mdp|password|passphrase|pwd|otp|code pin)[\p{Zs}\t]+[^\s]+[\p{Zs}\t]*$"#
            + #"|(?i:\b(?:code|otp|pin|passcode)(?: (?:de v[eé]rification|de s[eé]curit[eé]|de connexion))?[\p{Zs}\t]*(?:[:=][\p{Zs}\t]*)?[0-9]{4,10}\b)"#
    )
    private static let knownSecret = NSRegularExpression(
        #"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----"#
            + #"|(?<![A-Za-z0-9_-])(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}"#
            + #"|glpat-[A-Za-z0-9_-]{16,}|(?:AKIA|ASIA)[A-Z0-9]{16}|xox[baprs]-[A-Za-z0-9-]{10,}"#
            + #"|(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{12,}|sk-(?:proj-)?[A-Za-z0-9_-]{20,}"#
            + #"|AIza[A-Za-z0-9_-]{35}|eyJ[A-Za-z0-9_-]{5,}\.eyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{8,})"#
            + #"|(?i:\bauthorization[ \t]*:[ \t]*(?:bearer|basic)[ \t]+[A-Za-z0-9+/_.=-]{4,})"#
    )
    private static let urlCredentials = NSRegularExpression(
        #"(?i)\b[a-z][a-z0-9+.-]{0,31}://[^\s/?#@"'<>]+@"#
    )
    private static let urlSecret = NSRegularExpression(
        #"(?i)[?&](?:access_token|api[-_]?key|auth[-_]?token|client_secret|code|credentials?|id_token|key"#
            + #"|otp|pass(?:word|phrase|wd)?|refresh_token|secret|sig(?:nature)?|token"#
            + #"|x-amz-(?:credential|signature|security-token))=[^\s"'&#<>]+"#
    )
    private static let hexColor = NSRegularExpression(
        #"^#?(?:[0-9a-fA-F]{3,4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$"#
    )
    private static let numericCode = NSRegularExpression(
        #"^(?:[0-9]{4,10}|[0-9]{3}[- ][0-9]{3}|[0-9]{4}[- ][0-9]{4}|[0-9](?: [0-9]){3,7})$"#
    )
    private static let commonPassword = NSRegularExpression(
        #"(?i)^(?:p[a@]ssw[o0]rd|motdepasse|azerty|qwerty|abc123|123abc|letmein)[0-9!@#$%&*._-]*$"#
    )
    private static let generatedPassword = NSRegularExpression(
        #"^[A-Za-z0-9]{6}(?:-[A-Za-z0-9]{6}){2}$"#
    )
    private static let calendarDate = NSRegularExpression(
        #"^(?:[0-9]{4}-[0-9]{2}-[0-9]{2}|[0-9]{1,2}[/.][0-9]{1,2}[/.][0-9]{2,4})$"#
    )
    private static let emailAddress = NSRegularExpression(
        #"^(?i:mailto:)?[\p{L}\p{N}.+_-]+@[\p{L}\p{N}-]+(?:\.[\p{L}\p{N}-]+)+$"#
    )

    static func isSensitive(_ text: String) -> Bool {
        if explicitSecret.matches(in: text) || labeledValue.matches(in: text)
            || knownSecret.matches(in: text)
            || urlCredentials.matches(in: text) || urlSecret.matches(in: text) {
            return true
        }

        return text.split(whereSeparator: \.isNewline).contains { line in
            isStandaloneSecret(line.trimmingCharacters(in: .whitespaces))
        }
    }

    private static func isStandaloneSecret(_ candidate: String) -> Bool {
        guard candidate.utf8.count <= 256 else { return false }
        if numericCode.matches(in: candidate) || commonPassword.matches(in: candidate)
            || generatedPassword.matches(in: candidate) {
            return true
        }

        guard !candidate.contains(where: \.isWhitespace),
              !hexColor.matches(in: candidate),
              !candidate.contains("://"),
              !candidate.lowercased().hasPrefix("www."),
              !calendarDate.matches(in: candidate),
              !emailAddress.matches(in: candidate) else {
            return false
        }

        return resemblesPassword(candidate)
    }

    private static func resemblesPassword(_ candidate: String) -> Bool {
        guard candidate.count >= 5 else { return false }

        let letters = candidate.filter(\.isLetter)
        let digitCount = candidate.filter(\.isNumber).count
        let symbols = candidate.count - letters.count - digitCount
        let lowercase = letters.filter(\.isLowercase).count
        let uppercase = letters.filter(\.isUppercase).count

        if candidate.count == 5 {
            return digitCount > 0 && symbols > 0 && lowercase > 0 && uppercase > 0
        }
        if letters.isEmpty { return digitCount >= 4 && symbols > 0 }
        if digitCount > 0 && symbols > 0 { return true }
        if digitCount >= 2 && candidate.count >= 8 { return true }
        if uppercase > 0 && lowercase > 0 && digitCount > 0 && candidate.count >= 8,
           uppercase >= 2 || candidate.last?.isNumber == false {
            return true
        }
        if symbols > 0 && uppercase >= 2 && lowercase >= 2 && candidate.count >= 8,
           candidate.contains(where: { !$0.isLetter && !"-'’".contains($0) }) {
            return true
        }
        if symbols == 0 && uppercase >= 3 && lowercase >= 3 && candidate.count >= 10 { return true }

        // Long, compact runs with few vowels are common in generated passwords and tokens.
        let vowels = letters.lowercased().filter { "aeiouyàâäéèêëîïôöùûü".contains($0) }.count
        return candidate.count >= 12 && letters.count >= 8 && vowels * 5 < letters.count
    }
}

private extension NSRegularExpression {
    convenience init(_ pattern: String) {
        try! self.init(pattern: pattern)
    }

    func matches(in text: String) -> Bool {
        firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
