import AppKit
import Foundation
import Testing
@testable import VoceCore

// MARK: - Appunti

private func appuntiPrivati() -> NSPasteboard { NSPasteboard.withUniqueName() }

private let tipoProva = NSPasteboard.PasteboardType("com.voce.prova")

private func riempi(_ appunti: NSPasteboard) {
    appunti.clearContents()
    let a = NSPasteboardItem()
    a.setString("primo", forType: .string)
    a.setData(Data([1, 2, 3]), forType: tipoProva)
    let b = NSPasteboardItem()
    b.setString("secondo", forType: .string)
    appunti.writeObjects([a, b])
}

@Test func appuntiConPiuElementiETipiTornanoUguali() {
    let appunti = appuntiPrivati()
    defer { appunti.releaseGlobally() }
    riempi(appunti)
    let gestore = GestoreAppunti(appunti: appunti)
    let prima = gestore.salva()
    #expect(prima.count == 2)

    let nostro = gestore.scrivi("testo dettato")
    #expect(appunti.string(forType: .string) == "testo dettato")
    #expect(nostro == appunti.changeCount)

    #expect(gestore.ripristina(prima, seChangeCountE: nostro))
    #expect(gestore.salva() == prima)
    #expect(appunti.pasteboardItems?.count == 2)
    #expect(appunti.pasteboardItems?.first?.data(forType: tipoProva) == Data([1, 2, 3]))
}

@Test func nonRipristinaSeQualcunAltroHaCambiatoGliAppunti() {
    let appunti = appuntiPrivati()
    defer { appunti.releaseGlobally() }
    riempi(appunti)
    let gestore = GestoreAppunti(appunti: appunti)
    let prima = gestore.salva()
    let nostro = gestore.scrivi("testo dettato")

    appunti.clearContents()
    appunti.setString("copiato dall'utente", forType: .string)

    #expect(!gestore.ripristina(prima, seChangeCountE: nostro))
    #expect(appunti.string(forType: .string) == "copiato dall'utente")
}

@Test func testoVuotoNonTocchaGliAppunti() async {
    let appunti = appuntiPrivati()
    defer { appunti.releaseGlobally() }
    riempi(appunti)
    let conteggio = appunti.changeCount
    let esito = await InseritoreTesto(appunti: appunti).inserisci("")
    #expect(esito == .inserito)
    #expect(appunti.changeCount == conteggio)
    // `string(forType:)` unisce gli elementi con un a capo: si guarda il primo elemento.
    #expect(appunti.pasteboardItems?.count == 2)
    #expect(appunti.pasteboardItems?.first?.string(forType: .string) == "primo")
}

// MARK: - Dizionario

private func dizionario(_ coppie: (String, String)...) -> Dizionario {
    Dizionario(voci: coppie.map { VoceDizionario(sentito: $0.0, scritto: $0.1) })
}

@Test func dizionarioSostituisceParoleIntere() {
    let d = dizionario(("nya", "NYA"))
    #expect(d.applica(a: "ho parlato con nya ieri") == "ho parlato con NYA ieri")
    #expect(d.applica(a: "Nyana e' un'altra") == "Nyana e' un'altra")
    #expect(d.applica(a: "ananya") == "ananya")
}

@Test func dizionarioIgnoraMaiuscole() {
    let d = dizionario(("inaya", "INAYA"))
    #expect(d.applica(a: "Inaya, INAYA e iNaYa") == "INAYA, INAYA e INAYA")
}

@Test func dizionarioConfiniConAccentiEApostrofo() {
    let d = dizionario(("nya", "NYA"))
    #expect(d.applica(a: "l'nya") == "l'NYA")
    #expect(d.applica(a: "l\u{2019}nya") == "l\u{2019}NYA")
    #expect(d.applica(a: "nyà") == "nyà")
    #expect(d.applica(a: "ènya") == "ènya")
}

@Test func dizionarioTerminiPiuLunghiPrima() {
    let d = dizionario(("new york", "NY"), ("new york city", "NYC"), ("york", "Y"))
    #expect(d.applica(a: "a new york city e a new york") == "a NYC e a NY")
}

@Test func dizionarioUnaSolaPassata() {
    let d = dizionario(("a", "b"), ("b", "c"))
    #expect(d.applica(a: "a b") == "b c")
}

@Test func dizionarioIgnoraVociConSentitoVuoto() {
    let d = dizionario(("", "X"), ("   ", "Y"), ("ciao", "salve"))
    #expect(d.applica(a: "ciao mondo") == "salve mondo")
}

@Test func dizionarioScrittoELetterale() {
    let d = dizionario(("prezzo", "$1 \\0 $0 \\n"))
    #expect(d.applica(a: "il prezzo") == "il $1 \\0 $0 \\n")
}

@Test func dizionarioSenzaVociLasciaIlTestoCosiCom() {
    #expect(Dizionario(voci: []).applica(a: "niente da fare") == "niente da fare")
}

@Test func dizionarioPrendeLeVariantiDiUnNome() {
    let d = dizionario(("Inaya", "INAYA"))
    #expect(d.applica(a: "Ho provato in aia, poi Inaia e in a ya.") == "Ho provato INAYA, poi INAYA e INAYA.")
    #expect(d.applica(a: "in aiala, fin aia, in, aia") == "in aiala, fin aia, in, aia")
}

@Test func dizionarioParoleCorteSoloEsatte() {
    let d = dizionario(("mai", "MAI"))
    #expect(d.applica(a: "mai, maj, ma i") == "MAI, maj, ma i")
}
