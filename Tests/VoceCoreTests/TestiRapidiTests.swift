import Testing
@testable import VoceCore

private let firma = TestoRapido(frase: "firma", testo: "Cordiali saluti")

@Test func quickTextExactKeyPhrase() {
    #expect(TestiRapidi.espandi("firma", con: [firma]) == "Cordiali saluti")
}

@Test func quickTextIgnoresCasePunctuationAndSpaces() {
    #expect(TestiRapidi.espandi("Firma.", con: [firma]) == "Cordiali saluti")
    #expect(TestiRapidi.espandi("  firma ", con: [firma]) == "Cordiali saluti")
    let indirizzo = TestoRapido(frase: "indirizzo di casa", testo: "Via Esempio 1")
    #expect(TestiRapidi.espandi("Indirizzo,  di   casa!", con: [indirizzo]) == "Via Esempio 1")
}

@Test func quickTextNeverExpandsInsideASentence() {
    #expect(TestiRapidi.espandi("metti la firma qui", con: [firma]) == nil)
    #expect(TestiRapidi.espandi("firma qui", con: [firma]) == nil)
}

@Test func quickTextMultiWordKeyPhrase() {
    let indirizzo = TestoRapido(frase: "indirizzo di casa", testo: "Via Esempio 1")
    #expect(TestiRapidi.espandi("indirizzo di casa", con: [firma, indirizzo]) == "Via Esempio 1")
}

@Test func quickTextAccentsCount() {
    let congiunzione = TestoRapido(frase: "e", testo: "congiunzione")
    #expect(TestiRapidi.espandi("è", con: [congiunzione]) == nil)
}

@Test func quickTextEmptyCasesExpandNothing() {
    #expect(TestiRapidi.espandi("", con: [firma]) == nil)
    #expect(TestiRapidi.espandi(" ?! ... ", con: [firma]) == nil)
    let senzaFrase = TestoRapido(frase: "", testo: "mai")
    let solaPunteggiatura = TestoRapido(frase: "...", testo: "mai")
    #expect(TestiRapidi.espandi("...", con: [senzaFrase, solaPunteggiatura]) == nil)
    #expect(TestiRapidi.espandi("ciao", con: [senzaFrase, solaPunteggiatura]) == nil)
    let senzaTesto = TestoRapido(frase: "firma", testo: " \n ")
    #expect(TestiRapidi.espandi("firma", con: [senzaTesto]) == nil)
}

@Test func quickTextFirstMatchWins() {
    let seconda = TestoRapido(frase: "Firma!", testo: "altro")
    #expect(TestiRapidi.espandi("firma", con: [firma, seconda]) == "Cordiali saluti")
}

@Test func quickTextKeepsLineBreaks() {
    let lungo = TestoRapido(frase: "firma", testo: "Cordiali saluti,\n\nUfficio\n")
    #expect(TestiRapidi.espandi("firma", con: [lungo]) == "Cordiali saluti,\n\nUfficio\n")
}
