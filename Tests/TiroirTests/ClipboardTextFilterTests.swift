import Testing
@testable import Tiroir

struct ClipboardTextFilterTests {
    @Test(arguments: [
        "M0n!Exemple",
        "Exemple1!",
        "Abc1!",
        "abcdefgh42",
        "XqMvWjKnLsPr",
        "zrqkxnmplwvg",
        "Blue!River",
        "Password1",
        "P@ssw0rd",
        "motdepasse",
        "abc123",
        "123abc",
        "password",
        "azerty",
        "qwerty",
        "aaaaBB-ccccDD-eeeeFF",
        "7426",
        "483 297",
        "483-297",
        "4 8 3 2 9 7",
        "  483297\n",
    ])
    func standalonePasswordsAndAuthenticationCodes(_ text: String) {
        #expect(ClipboardTextFilter.isSensitive(text))
    }

    @Test(arguments: [
        "Mot de passe : exemple\nIdentifiant : visiteur",
        "Mot de passe\u{202F}:\u{00A0}exemple",
        "Identifiant : visiteur\nmdp : exemple\nCompte de test",
        "Identifiant : visiteur\nExemple1!\nCompte de test",
        "Les informations du compte\nLe mot de passe est: exemple",
        "Votre code de vérification est le suivant : 483297.",
        "Your verification code is 483297.",
        "Mot de passe\nexemple",
        "Mot de passe exemple",
        "Compte de test\nmdp exemple",
        "mot_de_passe=exemple",
        "Votre code 548902 est valable cinq minutes.",
        "PASSWORD=\nexemple\nACCOUNT=demo",
        #"{"access_token": "un-jeton-factice"}"#,
        "Exemple\nClé d’API = valeur-factice",
        "Headers\nAuthorization: Bearer fake-value\nAccept: application/json",
        "Example token ghp_AAAAAABBBBBBCCCCCCDDDDDD goes here.",
        "Example token sk-proj-AAAAAABBBBBBCCCCCCDDDDDD goes here.",
        "Example certificate\n-----BEGIN OPENSSH PRIVATE KEY-----\nexample",
        "Consultez https://visiteur:exemple@example.test/collections",
        "ssh://visiteur@example.test/dossier",
        "https://example.test/connexion?access_token=factice&lang=fr",
    ])
    func documentedCredentials(_ text: String) {
        #expect(ClipboardTextFilter.isSensitive(text))
    }

    @Test(arguments: [
        "",
        "Résumé de la réunion",
        "Pensez à mettre à jour votre mot de passe.",
        "Une note\navec plusieurs lignes.",
        "François",
        "Anne-Laure",
        "O’Connor",
        "Chapitre1",
        "42",
        "#483297",
        "#AbC",
        "#DEADBEEF",
        "FA8072",
        "2026-12-26",
        "26/12/2026",
        "Visiteur1@example.test",
        "mailto:Visiteur1@example.test",
        "https://example.test/collections?lang=fr&sort=title",
        "https://example.test/@visiteur",
        "https://example.test/connexion?token=",
        "www.example.test",
    ])
    func ordinaryClipboardText(_ text: String) {
        #expect(!ClipboardTextFilter.isSensitive(text))
    }
}
