import Testing
@testable import VoceCore

@MainActor
private final class Finti {
    var suonando = true
    var domande = 0
    var tasti = 0

    lazy var musica: MusicaInPausa = MusicaInPausa(suona: { self.domande += 1; return self.suonando },
                                                   tasto: { self.tasti += 1 },
                                                   attesa: .milliseconds(20))

    /// Waits for the pending pause itself: a fixed sleep fails when the other tests keep the main actor busy.
    func aspetta() async {
        await musica.inAttesa?.value
    }
}

@MainActor
struct MusicaInPausaTests {
    @Test func pausesAfterTheWaitAndResumesAtTheEnd() async {
        let finti = Finti()
        finti.musica.dettatura(registra: true, permesso: true)
        #expect(finti.tasti == 0)
        await finti.aspetta()
        #expect(finti.tasti == 1)
        finti.musica.dettatura(registra: false, permesso: true)
        #expect(finti.tasti == 2)
    }

    @Test func nothingPlayingMeansNoKey() async {
        let finti = Finti()
        finti.suonando = false
        finti.musica.dettatura(registra: true, permesso: true)
        await finti.aspetta()
        #expect(finti.domande == 1)
        #expect(finti.tasti == 0)
        finti.musica.dettatura(registra: false, permesso: true)
        #expect(finti.tasti == 0)
    }

    @Test func aSoundThatStartsDuringTheWaitIsNotPaused() async {
        let finti = Finti()
        finti.suonando = false
        finti.musica.dettatura(registra: true, permesso: true)
        finti.suonando = true
        await finti.aspetta()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(finti.tasti == 0)
    }

    @Test func musicThatStopsDuringTheWaitIsNotPaused() async {
        let finti = Finti()
        finti.musica.dettatura(registra: true, permesso: true)
        finti.suonando = false
        await finti.aspetta()
        #expect(finti.domande == 2)
        #expect(finti.tasti == 0)
    }

    @Test func notAllowedMeansNoKey() async {
        let finti = Finti()
        finti.musica.dettatura(registra: true, permesso: false)
        await finti.aspetta()
        finti.musica.dettatura(registra: false, permesso: false)
        #expect(finti.tasti == 0)
    }

    @Test func dictationShorterThanTheWaitMeansNoKey() async {
        let finti = Finti()
        finti.musica.dettatura(registra: true, permesso: true)
        let annullata = finti.musica.inAttesa
        finti.musica.dettatura(registra: false, permesso: true)
        await annullata?.value
        #expect(finti.domande == 1)
        #expect(finti.tasti == 0)
    }

    @Test func repeatedCallsPauseAndResumeOnce() async {
        let finti = Finti()
        finti.musica.dettatura(registra: true, permesso: true)
        finti.musica.dettatura(registra: true, permesso: true)
        await finti.aspetta()
        finti.musica.dettatura(registra: true, permesso: true)
        await finti.aspetta()
        #expect(finti.tasti == 1)
        #expect(finti.domande == 2)
        finti.musica.dettatura(registra: false, permesso: true)
        finti.musica.dettatura(registra: false, permesso: true)
        #expect(finti.tasti == 2)
    }

    @Test func resumesEvenIfPermissionIsWithdrawnAfterThePause() async {
        let finti = Finti()
        finti.musica.dettatura(registra: true, permesso: true)
        await finti.aspetta()
        finti.musica.dettatura(registra: true, permesso: false)
        finti.musica.dettatura(registra: false, permesso: false)
        #expect(finti.tasti == 2)
    }

    @Test func twoDictationsInARowPressFourKeys() async {
        let finti = Finti()
        for _ in 0..<2 {
            finti.musica.dettatura(registra: true, permesso: true)
            await finti.aspetta()
            finti.musica.dettatura(registra: false, permesso: true)
        }
        #expect(finti.tasti == 4)
    }
}
