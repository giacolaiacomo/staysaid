import Foundation
import Testing
@testable import VoceCore

@Suite struct ComandoEsternoTests {
    private func comando(_ indirizzo: String) -> ComandoEsterno? {
        URL(string: indirizzo).flatMap { ComandoEsterno(url: $0) }
    }

    @Test func dictationAndMeetingAddresses() {
        #expect(comando("staysaid://dictation/start") == .dettatura(.avvia))
        #expect(comando("staysaid://dictation/stop") == .dettatura(.ferma))
        #expect(comando("staysaid://dictation/toggle") == .dettatura(.alterna))
        #expect(comando("staysaid://meeting/start") == .riunione(.avvia))
        #expect(comando("staysaid://meeting/stop") == .riunione(.ferma))
        #expect(comando("staysaid://meeting/toggle") == .riunione(.alterna))
    }

    @Test func openAddresses() {
        #expect(comando("staysaid://open") == .apri(nil))
        #expect(comando("staysaid://open/dictations") == .apri("dettature"))
        #expect(comando("staysaid://open/meetings") == .apri("riunioni"))
        #expect(comando("staysaid://open/dictionary") == .apri("dizionario"))
        #expect(comando("staysaid://open/settings") == .apri("impostazioni"))
        #expect(comando("staysaid://open/help") == .apri("aiuto"))
    }

    @Test func caseTrailingSlashAndQueryAreTolerated() {
        #expect(comando("STAYSAID://Dictation/Start") == .dettatura(.avvia))
        #expect(comando("staysaid://dictation/start/") == .dettatura(.avvia))
        #expect(comando("staysaid://open/") == .apri(nil))
        #expect(comando("staysaid://meeting/stop?from=shortcut") == .riunione(.ferma))
    }

    @Test func anythingElseIsRejected() {
        #expect(comando("https://dictation/start") == nil)
        #expect(comando("staysaid://camera/start") == nil)
        #expect(comando("staysaid://dictation/pause") == nil)
        #expect(comando("staysaid://open/secrets") == nil)
        #expect(comando("staysaid://dictation/start/now") == nil)
    }

    @Test func onlyRecordingCommandsNeedThePermission() {
        #expect(ComandoEsterno.dettatura(.avvia).vuoleIlPermesso)
        #expect(ComandoEsterno.dettatura(.ferma).vuoleIlPermesso)
        #expect(ComandoEsterno.riunione(.alterna).vuoleIlPermesso)
        #expect(!ComandoEsterno.apri(nil).vuoleIlPermesso)
        #expect(!ComandoEsterno.apri("impostazioni").vuoleIlPermesso)
    }
}
