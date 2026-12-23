import Foundation

/// Turns a transcript into requests for the model and the model's answers into points. No model in here: only text in and out.
public enum ComponiRecap {
    /// The language to write the request in, from what was said.
    public static func lingua(di righe: [TestoRiunione.Riga]) -> LinguaRecap { .italiano }

    /// The spoken lines cut into chunks the model reads one at a time, with a few lines repeated between neighbours.
    public static func pezzi(_ righe: [TestoRiunione.Riga], caratteri: Int = 7000, sovrapposte: Int = 3) -> [[TestoRiunione.Riga]] { [] }

    /// The request that extracts the points of one chunk. `nomi` are the speakers of the whole meeting.
    public static func domanda(pezzo: [TestoRiunione.Riga], parte: Int, di totale: Int, nomi: [String], lingua: LinguaRecap) -> DomandaRecap {
        DomandaRecap(sistema: "", richiesta: "", massimo: 0)
    }

    /// The points in the model's answer to `domanda`, each tied to a line of the chunk and checked in code.
    public static func punti(dalla risposta: String, pezzo: [TestoRiunione.Riga], lingua: LinguaRecap) -> [PuntoRecap] { [] }

    /// The points of every chunk in time order, without the repeats the overlap brings.
    public static func unisci(_ punti: [PuntoRecap]) -> [PuntoRecap] { [] }

    /// The request for a few sentences on top, written from the points only. Free text, no schema.
    public static func domandaRiassunto(_ punti: [PuntoRecap], lingua: LinguaRecap) -> DomandaRecap {
        DomandaRecap(sistema: "", richiesta: "", massimo: 0)
    }
}
