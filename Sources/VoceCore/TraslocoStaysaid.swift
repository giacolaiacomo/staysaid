import Foundation

/// The app's folders carried its previous name. On first launch they move to the new one,
/// and the absolute paths saved inside the app's own files follow them.
public enum TraslocoStaysaid {
    /// Written in the data folder once the saved paths are right: the check is not repeated.
    public static let segno = ".percorsi-staysaid"
    /// The files that get rewritten are copied here first, untouched.
    public static let copie = "prima-del-trasloco"

    public struct Cartelle: Sendable {
        public let vecchiDati: URL
        public let nuoviDati: URL
        public let vecchiTesti: URL
        public let nuoviTesti: URL
        /// Where the data lived under an even earlier name. That move left the saved paths behind:
        /// the files are in the data folder, the paths still name the folder of two names ago.
        public let datiDiPrima: [URL]
        public init(vecchiDati: URL, nuoviDati: URL, vecchiTesti: URL, nuoviTesti: URL, datiDiPrima: [URL] = []) {
            self.vecchiDati = vecchiDati; self.nuoviDati = nuoviDati; self.vecchiTesti = vecchiTesti; self.nuoviTesti = nuoviTesti
            self.datiDiPrima = datiDiPrima
        }

        /// The real ones: Application Support and the home folder.
        public static var vere: Cartelle {
            let fm = FileManager.default
            let supporto = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let casa = fm.homeDirectoryForCurrentUser
            return Cartelle(vecchiDati: supporto.appendingPathComponent("Vocely", isDirectory: true),
                            nuoviDati: supporto.appendingPathComponent("Staysaid", isDirectory: true),
                            vecchiTesti: casa.appendingPathComponent("Vocely", isDirectory: true),
                            nuoviTesti: casa.appendingPathComponent("Staysaid", isDirectory: true),
                            datiDiPrima: [supporto.appendingPathComponent("Voce", isDirectory: true)])
        }
    }

    public struct Esito: Equatable, Sendable {
        public var datiSpostati = false
        public var testiSpostati = false
    }

    /// Moves the data folder, and the transcripts folder if it is the default one, then fixes the saved paths.
    /// Throws only if the data folder cannot be moved: in that case nothing has changed.
    /// `testiScelti` is the folder the user picked in Settings, nil for the default.
    @discardableResult
    public static func esegui(_ c: Cartelle, testiScelti: String?) throws -> Esito {
        let fm = FileManager.default
        var esito = Esito()
        if fm.fileExists(atPath: c.vecchiDati.path), !fm.fileExists(atPath: c.nuoviDati.path) {
            // A rename on the same volume: either it happens whole or not at all.
            try fm.moveItem(at: c.vecchiDati, to: c.nuoviDati)
            esito.datiSpostati = true
        }
        guard fm.fileExists(atPath: c.nuoviDati.path) else { return esito }
        // Transcripts move only from the default folder: one the user picked stays where it is.
        let predefiniti = testiScelti == nil || testiScelti == c.vecchiTesti.path
        if predefiniti, fm.fileExists(atPath: c.vecchiTesti.path), !fm.fileExists(atPath: c.nuoviTesti.path),
           (try? fm.moveItem(at: c.vecchiTesti, to: c.nuoviTesti)) != nil {
            esito.testiSpostati = true
        }
        // Without the mark the paths get checked again: a launch interrupted halfway repairs itself on the next one.
        let segno = c.nuoviDati.appendingPathComponent(Self.segno)
        guard !fm.fileExists(atPath: segno.path) else { return esito }
        var cambi = ([c.vecchiDati] + c.datiDiPrima).map { ($0.path, c.nuoviDati.path) }
        if fm.fileExists(atPath: c.nuoviTesti.path), !fm.fileExists(atPath: c.vecchiTesti.path) {
            cambi.append((c.vecchiTesti.path, c.nuoviTesti.path))
        }
        var tutti = true
        for file in fileConPercorsi(in: c.nuoviDati) where !aggiusta(file, cambi: cambi, copie: c.nuoviDati.appendingPathComponent(copie, isDirectory: true), radice: c.nuoviDati) {
            tutti = false
        }
        if tutti { fm.createFile(atPath: segno.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        return esito
    }

    /// The files where the app saves an absolute path: the dictation history, and two files per meeting.
    static func fileConPercorsi(in dati: URL) -> [URL] {
        let fm = FileManager.default
        var file = [dati.appendingPathComponent("dettature.json")]
        let riunioni = dati.appendingPathComponent("riunioni", isDirectory: true)
        for cartella in (try? fm.contentsOfDirectory(at: riunioni, includingPropertiesForKeys: nil)) ?? [] {
            file.append(cartella.appendingPathComponent("riunione.json"))
            file.append(cartella.appendingPathComponent("trascrizione.json"))
        }
        return file.filter { fm.fileExists(atPath: $0.path) }
    }

    /// Replaces the old folder with the new one wherever a saved path starts with it. False if the file could not be written.
    static func aggiusta(_ file: URL, cambi: [(String, String)], copie: URL, radice: URL) -> Bool {
        guard let dati = try? Data(contentsOf: file), var testo = String(data: dati, encoding: .utf8) else { return false }
        let prima = testo
        for (vecchio, nuovo) in cambi {
            // The slash after the folder keeps a longer name that merely starts the same way out of it.
            // JSON written by Foundation escapes slashes; a file edited by hand may not.
            for scappa in [true, false] {
                let da = (scappa ? vecchio.replacingOccurrences(of: "/", with: "\\/") : vecchio) + (scappa ? "\\/" : "/")
                let a = (scappa ? nuovo.replacingOccurrences(of: "/", with: "\\/") : nuovo) + (scappa ? "\\/" : "/")
                testo = testo.replacingOccurrences(of: "\"" + da, with: "\"" + a)
            }
        }
        guard testo != prima else { return true }
        let fm = FileManager.default
        // The original, at the same relative place, before anything is overwritten.
        // Listing a folder can return the same path spelled through a link (/private/var for /var): compare the resolved ones.
        let intero = file.resolvingSymlinksInPath().path, base = radice.resolvingSymlinksInPath().path
        let relativo = intero.hasPrefix(base + "/") ? String(intero.dropFirst(base.count + 1))
            : file.deletingLastPathComponent().lastPathComponent + "/" + file.lastPathComponent
        let copia = copie.appendingPathComponent(relativo)
        do {
            try fm.createDirectory(at: copia.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if !fm.fileExists(atPath: copia.path) { try dati.write(to: copia, options: .atomic) }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copia.path)
            let modificato = (try? fm.attributesOfItem(atPath: file.path))?[.modificationDate]
            try Data(testo.utf8).write(to: file, options: .atomic)
            var attributi: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
            // The date stays: nothing the user wrote has changed.
            if let modificato { attributi[.modificationDate] = modificato }
            try fm.setAttributes(attributi, ofItemAtPath: file.path)
            return true
        } catch {
            return false
        }
    }
}
