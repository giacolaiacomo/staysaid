import Testing
import VoceCore

@Suite struct NumeriDettiTests {
    @Test func formaTogliePunteggiaturaEAccenti() {
        #expect(NumeriDetti.forma("Perché, l'ha DETTO?") == "perche l ha detto")
        #expect(NumeriDetti.forma("  ") == "")
    }

    @Test func cifreColSeparatoreDelleMigliaia() {
        #expect(NumeriDetti.numeri(in: "Costa 3.200 euro").contains(3200))
    }

    @Test func parolaComposta() {
        #expect(NumeriDetti.numeri(in: "tremiladuecento") == [3200])
    }

    @Test func paroleStaccate() {
        #expect(NumeriDetti.numeri(in: "tre mila duecento").contains(3200))
    }

    @Test func numeriDentroUnaFrase() {
        let trovati = NumeriDetti.numeri(in: "duemilaseicento euro entro il ventidue gennaio")
        #expect(trovati.contains(2600))
        #expect(trovati.contains(22))
    }

    @Test func numeriInInglese() {
        #expect(NumeriDetti.numeri(in: "three thousand two hundred").contains(3200))
        #expect(NumeriDetti.numeri(in: "January twenty-sixth").contains(20))
        #expect(NumeriDetti.numeri(in: "twenty-six stores").contains(26))
    }

    @Test func formeTroncheDentroUnComposto() {
        #expect(NumeriDetti.numeri(in: "ventuno") == [21])
        #expect(NumeriDetti.numeri(in: "centotto") == [108])
    }

    @Test func formeTroncheDaSoleNonSonoNumeri() {
        #expect(NumeriDetti.numeri(in: "a vent in the wall").isEmpty)
        #expect(NumeriDetti.numeri(in: "one cent", soloCerti: true).isEmpty)
    }

    @Test func unaDaSolaContaSoloSenzaSoloCerti() {
        #expect(NumeriDetti.numeri(in: "Fare una telefonata", soloCerti: true).isEmpty)
        #expect(NumeriDetti.numeri(in: "Fare una telefonata", soloCerti: false) == [1])
    }

    @Test func seiContaSoloDentroUnaCorsa() {
        #expect(NumeriDetti.numeri(in: "tu sei d'accordo", soloCerti: true).isEmpty)
        #expect(NumeriDetti.numeri(in: "sei mila euro", soloCerti: true).contains(6000))
    }

    @Test func testoSenzaNumeri() {
        #expect(NumeriDetti.numeri(in: "nessun numero qui").isEmpty)
        #expect(NumeriDetti.numeri(in: "").isEmpty)
    }

    @Test func paroleECifreInsieme() {
        #expect(NumeriDetti.numeri(in: "trecento copie, anzi 300").contains(300))
    }
}
