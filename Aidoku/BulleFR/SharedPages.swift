//
//  SharedPages.swift
//  Yomibulle
//
//  Pages traduites mises en commun dans le dossier iCloud.
//

import Foundation

/// Réglages du dossier iCloud.
enum CloudOptions {
    static let pagesKey = "Yomibulle.partagePages"
    static let libraryKey = "Yomibulle.partageBibliotheque"
    static let convertedKey = "Yomibulle.envoiConvertis"

    private static func value(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    static var sharesPages: Bool { CloudFolder.isChosen && value(pagesKey) }
    static var sharesLibrary: Bool { CloudFolder.isChosen && value(libraryKey) }
    static var sendsConverted: Bool { CloudFolder.isChosen && value(convertedKey) }
}

/// Nom d'une page partagée : contenu, réglages, qualité, appareil. Par exemple « 9f…-1k2j3-3-A1B2C3D4 ».
private struct SharedName {
    let hash: String
    let signature: String
    let rank: Int
    let device: String

    init(hash: String, signature: String, rank: Int, device: String) {
        self.hash = hash
        self.signature = Self.clean(signature)
        self.rank = rank
        self.device = device
    }

    init?(_ name: String) {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, let rank = Int(parts[2]) else { return nil }
        hash = parts[0]
        signature = parts[1]
        self.rank = rank
        device = parts[3]
    }

    var text: String { "\(hash)-\(signature)-\(rank)-\(device)" }
    var isCorrection: Bool { signature == TranslationStore.correction }

    static func clean(_ text: String) -> String { text.filter { $0.isLetter || $0.isNumber } }
}

struct SharedPage {
    let image: Data?
    let bubbles: String?
    /// Réglages identiques à ceux d'ici. Rien si la page vient d'autres réglages.
    let signature: String?
    let isCorrection: Bool
}

extension CloudFolder {
    /// Le partage a son propre fil : télécharger un gros CBZ ne bloque pas la traduction.
    static let pages = CloudFolder()

    private static let sharedFolder = "Traductions"
    private static let keptDays = 30.0

    private func sharedFolder(_ series: String) throws -> URL {
        // un nom de série peut contenir des caractères interdits dans un nom de dossier
        let name = String(series.map { "/\\:?*\"<>|\n".contains($0) ? "_" : $0 }.prefix(80)).trimmingCharacters(in: .whitespaces)
        let safe = name.isEmpty || name.hasPrefix(".") ? "Série" + name : name
        return try progressFolderURL()
            .appendingPathComponent(Self.sharedFolder, isDirectory: true)
            .appendingPathComponent(safe, isDirectory: true)
    }

    private func sharedNames(_ series: String) -> [SharedName] {
        if let known = sharedLists[series], known.date.timeIntervalSinceNow > -30 { return known.names.compactMap(SharedName.init) }
        guard let folder = try? sharedFolder(series) else { return [] }
        // la page n'est complète qu'avec son image, écrite en dernier
        let names = ((try? names(in: folder)) ?? []).filter { $0.hasSuffix(".jpg") }.map { $0.removingExtension() }
        sharedLists[series] = (names, Date())
        return names.compactMap(SharedName.init)
    }

    /// Une page d'un autre appareil convient si elle est corrigée à la main, faite avec les mêmes réglages, ou avec un traducteur au moins aussi bon.
    func sharedPage(_ hash: String, series: String, signatures: [String], rank: Int, onlyCorrection: Bool) -> SharedPage? {
        guard Date() > pausedUntil else { return nil }
        let candidates = sharedNames(series).filter { $0.hash == hash }
        let accepted = signatures.map(SharedName.clean)
        let found = candidates.first { $0.isCorrection && $0.device != CloudSync.device }
            ?? (onlyCorrection ? nil : accepted.lazy.compactMap { signature in candidates.first { $0.signature == signature } }.first
                ?? candidates.filter { $0.device != CloudSync.device && $0.rank >= rank && !$0.isCorrection }.max { $0.rank < $1.rank })
        guard let found, let folder = try? sharedFolder(series) else { return nil }
        let base = folder.appendingPathComponent(found.text)
        do {
            let image = try read(base.appendingPathExtension("jpg"), timeout: 15) { try Data(contentsOf: $0) }
            let bubbles = image.isEmpty ? nil : try read(base.appendingPathExtension("json"), timeout: 15) { try String(contentsOf: $0, encoding: .utf8) }
            let index = accepted.firstIndex(of: found.signature)
            return SharedPage(
                image: image.isEmpty ? nil : image,
                bubbles: bubbles,
                signature: index.map { signatures[$0] },
                isCorrection: found.isCorrection
            )
        } catch {
            // sans réseau, on traduit ici plutôt que d'attendre à chaque page
            LogManager.logger.info("Page partagée : \(error)")
            pausedUntil = Date().addingTimeInterval(120)
            return nil
        }
    }

    func share(_ image: Data?, bubbles: String?, hash: String, series: String, signature: String, rank: Int) {
        let name = SharedName(hash: hash, signature: signature, rank: rank, device: CloudSync.device)
        do {
            // la même page, déjà partagée avec les mêmes réglages
            if !name.isCorrection, sharedNames(series).contains(where: { $0.hash == hash && $0.signature == name.signature }) { return }
            let folder = try sharedFolder(series)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let base = folder.appendingPathComponent(name.text)
            if let bubbles { try write(base.appendingPathExtension("json")) { try Data(bubbles.utf8).write(to: $0, options: .atomic) } }
            try write(base.appendingPathExtension("jpg")) { try (image ?? Data()).write(to: $0, options: .atomic) }
            if sharedLists[series]?.names.contains(name.text) == false { sharedLists[series]?.names.append(name.text) }
        } catch {
            LogManager.logger.error("Partage d'une page : \(error)")
        }
    }

    /// « Refaire cette page » : la correction disparaît partout.
    func removeCorrection(_ hash: String, series: String) {
        guard let folder = try? sharedFolder(series) else { return }
        for name in sharedNames(series) where name.hash == hash && name.isCorrection { remove(name.text, in: folder) }
        sharedLists[series] = nil
    }

    private func remove(_ name: String, in folder: URL) {
        for type in ["jpg", "json"] {
            let url = folder.appendingPathComponent(name).appendingPathExtension(type)
            var coordination: NSError?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordination) { try? FileManager.default.removeItem(at: $0) }
        }
    }

    /// Efface toutes les pages partagées, de tous les appareils.
    func removeSharedPages() {
        sharedLists = [:]
        guard let folder = try? progressFolderURL().appendingPathComponent(Self.sharedFolder, isDirectory: true) else { return }
        var coordination: NSError?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: .forDeleting, error: &coordination) { try? FileManager.default.removeItem(at: $0) }
    }

    /// Une fois par jour : les pages partagées par cet appareil il y a plus d'un mois partent. Les corrections restent.
    func pruneSharedPages() {
        let key = "Yomibulle.menagePages"
        if let last = UserDefaults.standard.object(forKey: key) as? Date, last.timeIntervalSinceNow > -86400 { return }
        guard
            let folder = try? progressFolderURL().appendingPathComponent(Self.sharedFolder, isDirectory: true),
            let series = try? names(in: folder)
        else { return }
        UserDefaults.standard.set(Date(), forKey: key)
        for name in series {
            let folder = folder.appendingPathComponent(name, isDirectory: true)
            for file in (try? names(in: folder)) ?? [] where file.hasSuffix(".jpg") {
                guard let page = SharedName(file.removingExtension()), page.device == CloudSync.device, !page.isCorrection else { continue }
                let date = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(file).path))?[.modificationDate] as? Date
                if let date, date.timeIntervalSinceNow < -Self.keptDays * 86400 { remove(page.text, in: folder) }
            }
        }
    }
}
