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
struct SharedName {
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

/// iCloud ne répond pas : inutile de faire attendre chaque page.
private final class CloudPause: @unchecked Sendable {
    private let lock = NSLock()
    private var until = Date.distantPast

    var isOver: Bool { lock.withLock { Date() > until } }
    func start(_ seconds: Double) { lock.withLock { until = Date().addingTimeInterval(seconds) } }
    func end() { lock.withLock { until = .distantPast } }
}

/// Répond une seule fois, au premier arrivé.
private final class FirstAnswer<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(value: Value?, isLate: Bool), Never>?

    init(_ continuation: CheckedContinuation<(value: Value?, isLate: Bool), Never>) { self.continuation = continuation }

    func give(_ value: Value?, isLate: Bool) {
        let waiting = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(returning: (value, isLate))
    }
}

/// Attend un travail, mais pas plus longtemps que prévu. En retard, il finit seul et sa réponse est ignorée.
private func limited<Value: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async -> Value?) async -> (value: Value?, isLate: Bool) {
    await withCheckedContinuation { continuation in
        let answer = FirstAnswer(continuation)
        let timer = Task.detached {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            answer.give(nil, isLate: true)
        }
        Task.detached {
            answer.give(await work(), isLate: false)
            timer.cancel()
        }
    }
}

extension CloudFolder {
    /// Le partage a son propre fil : télécharger un gros CBZ ne bloque pas la traduction.
    static let pages = CloudFolder()
    /// La recherche d'une page déjà traduite a le sien aussi : un envoi coincé ne doit pas arrêter la traduction.
    private static let lookup = CloudFolder()
    private static let cloudPause = CloudPause()
    private static let cloudLimit = 6.0
    /// Essai automatique : iCloud qui ne répond pas.
    nonisolated(unsafe) static var testDelay = 0.0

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
    /// Une page qui attend d'être traduite ne reste jamais bloquée ici : passé quelques secondes, elle se traduit sans iCloud.
    static func sharedPage(_ hash: String, series: String, signatures: [String], rank: Int, onlyCorrection: Bool) async -> SharedPage? {
        // déjà arrivée du PC, pendant que l'app ne faisait rien
        let ready = await PageReserve.shared.names(hash).compactMap(SharedName.init)
        if let found = pick(hash, among: ready, signatures, rank, onlyCorrection), let page = await PageReserve.shared.page(found.text) {
            return shared(found, page, signatures)
        }
        // le PC de la maison d'abord : il répond aussitôt, iCloud peut être en retard
        let relayed = await HomeRelay.shared.names(hash).compactMap(SharedName.init)
        if let found = pick(hash, among: relayed, signatures, rank, onlyCorrection), let page = await HomeRelay.shared.page(found.text) {
            return shared(found, page, signatures)
        }
        guard cloudPause.isOver else { return nil }
        let answer = await limited(cloudLimit) {
            await lookup.cloudPage(hash, series: series, signatures: signatures, rank: rank, onlyCorrection: onlyCorrection)
        }
        if answer.isLate {
            LogManager.logger.info("Page partagée : iCloud ne répond pas, la traduction continue sans lui")
            cloudPause.start(120)
        }
        return answer.value
    }

    private static func pick(_ hash: String, among names: [SharedName], _ signatures: [String], _ rank: Int, _ onlyCorrection: Bool) -> SharedName? {
        let candidates = names.filter { $0.hash == hash }
        if let correction = candidates.first(where: { $0.isCorrection && $0.device != CloudSync.device }) { return correction }
        guard !onlyCorrection else { return nil }
        for signature in signatures.map(SharedName.clean) {
            if let same = candidates.first(where: { $0.signature == signature }) { return same }
        }
        return candidates.filter { $0.device != CloudSync.device && $0.rank >= rank && !$0.isCorrection }.max { $0.rank < $1.rank }
    }

    private static func shared(_ found: SharedName, _ page: (image: Data, bubbles: String?), _ signatures: [String]) -> SharedPage {
        SharedPage(
            image: page.image.isEmpty ? nil : page.image,
            bubbles: page.bubbles,
            signature: signatures.first { SharedName.clean($0) == found.signature },
            isCorrection: found.isCorrection
        )
    }

    private func cloudPage(_ hash: String, series: String, signatures: [String], rank: Int, onlyCorrection: Bool) -> SharedPage? {
        if Self.testDelay > 0 { Thread.sleep(forTimeInterval: Self.testDelay) }
        guard
            Date() > pausedUntil,
            let found = Self.pick(hash, among: sharedNames(series), signatures, rank, onlyCorrection),
            let page = cloudPage(found.text, series: series)
        else { return nil }
        return Self.shared(found, page, signatures)
    }

    /// Dossier changé : la recherche repart de zéro.
    static func closeLookup() async {
        cloudPause.end()
        await lookup.close()
    }

    /// Des pages partagées viennent de partir : la recherche ne doit plus les croire là.
    private static func forgetLists() { Task { await lookup.clearLists() } }

    private func clearLists() { sharedLists = [:] }

    private func cloudPage(_ name: String, series: String) -> (image: Data, bubbles: String?)? {
        guard let folder = try? sharedFolder(series) else { return nil }
        let base = folder.appendingPathComponent(name)
        do {
            let image = try read(base.appendingPathExtension("jpg"), timeout: 15) { try Data(contentsOf: $0) }
            let bubbles = image.isEmpty ? nil : try read(base.appendingPathExtension("json"), timeout: 15) { try String(contentsOf: $0, encoding: .utf8) }
            return (image, bubbles)
        } catch {
            // sans réseau, on traduit ici plutôt que d'attendre à chaque page
            LogManager.logger.info("Page partagée : \(error)")
            pausedUntil = Date().addingTimeInterval(120)
            return nil
        }
    }

    /// iCloud envoie tout par la même file. Des centaines de pages d'un coup y retarderaient l'avance et la bibliothèque :
    /// les pages attendent donc ici, et partent par petits lots, après elles.
    func share(_ image: Data?, bubbles: String?, hash: String, series: String, chapter: String, signature: String, rank: Int) {
        let shared = SharedName(hash: hash, signature: signature, rank: rank, device: CloudSync.device).text
        Task { await HomeRelay.shared.share(shared, image: image, bubbles: bubbles, series: series, chapter: chapter) }
        var name: String?
        if let image {
            let new = UUID().uuidString + ".jpg"
            try? FileManager.default.createDirectory(at: Self.waitingFolder, withIntermediateDirectories: true)
            guard (try? image.write(to: Self.waitingFolder.appendingPathComponent(new))) != nil else { return }
            name = new
        }
        loadWaiting()
        waitingPages.append(.init(image: name, bubbles: bubbles, hash: hash, series: series, signature: signature, rank: rank))
        saveWaiting()
        sendWaiting()
    }

    /// À l'ouverture : les pages qui n'avaient pas eu le temps de partir.
    func resumeSharing() {
        loadWaiting()
        sendWaiting()
    }

    private func loadWaiting() {
        guard !hasLoadedWaiting else { return }
        hasLoadedWaiting = true
        guard let data = try? Data(contentsOf: Self.waitingFolder.appendingPathComponent("liste.json")) else { return }
        waitingPages = ((try? JSONDecoder().decode([WaitingPage].self, from: data)) ?? []) + waitingPages
    }

    private func sendWaiting() {
        guard sending == nil, !waitingPages.isEmpty else { return }
        sending = Task {
            while !waitingPages.isEmpty, CloudOptions.sharesPages {
                sentPages.removeAll { Self.isUploaded($0) }
                if sentPages.count < Self.pagesAtOnce, ownFilesAreUploaded {
                    let page = waitingPages.removeFirst()
                    let file = page.image.map { Self.waitingFolder.appendingPathComponent($0) }
                    let image = file.flatMap { try? Data(contentsOf: $0) }
                    // l'image gardée a disparu : rien à envoyer
                    if file == nil || image != nil,
                       !send(image, bubbles: page.bubbles, hash: page.hash, series: page.series, signature: page.signature, rank: page.rank) {
                        // iCloud est coincé : la page attendra son tour, l'image reste gardée
                        waitingPages.append(page)
                        saveWaiting()
                        try? await Task.sleep(nanoseconds: 60_000_000_000)
                        continue
                    }
                    if let file { try? FileManager.default.removeItem(at: file) }
                    saveWaiting()
                } else {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
                await Task.yield()
            }
            sending = nil
        }
    }

    private static var pagesAtOnce: Int { 6 }
    private static let waitingFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Partage", isDirectory: true)

    private func saveWaiting() {
        try? FileManager.default.createDirectory(at: Self.waitingFolder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(waitingPages).write(to: Self.waitingFolder.appendingPathComponent("liste.json"), options: .atomic)
    }

    /// Retire de la file les pages qui conviennent, avec leur image.
    private func dropWaiting(_ isGone: (WaitingPage) -> Bool) {
        loadWaiting()
        for page in waitingPages where isGone(page) {
            if let image = page.image { try? FileManager.default.removeItem(at: Self.waitingFolder.appendingPathComponent(image)) }
        }
        waitingPages.removeAll(where: isGone)
        saveWaiting()
    }

    /// Un dossier qui n'est pas dans iCloud n'a rien à envoyer.
    static func isUploaded(_ url: URL) -> Bool {
        // une adresse neuve : l'ancienne garde en mémoire sa première réponse
        let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey])
        return values?.isUbiquitousItem != true || values?.ubiquitousItemIsUploaded != false
    }

    /// Cette page est écrite dans le dossier, et iCloud l'a bien envoyée.
    func isShared(_ hash: String, _ signature: String, series: String) -> Bool {
        guard
            let name = sharedNames(series).first(where: { $0.hash == hash && $0.signature == SharedName.clean(signature) }),
            let folder = try? sharedFolder(series)
        else { return false }
        let base = folder.appendingPathComponent(name.text)
        return Self.isUploaded(base.appendingPathExtension("jpg")) && Self.isUploaded(base.appendingPathExtension("json"))
    }

    /// Faux si iCloud n'a pas répondu à temps : la page est à reprendre.
    private func send(_ image: Data?, bubbles: String?, hash: String, series: String, signature: String, rank: Int) -> Bool {
        let name = SharedName(hash: hash, signature: signature, rank: rank, device: CloudSync.device)
        do {
            // la même page, déjà partagée avec les mêmes réglages
            if !name.isCorrection, sharedNames(series).contains(where: { $0.hash == hash && $0.signature == name.signature }) { return true }
            let folder = try sharedFolder(series)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let base = folder.appendingPathComponent(name.text)
            if let bubbles { try write(base.appendingPathExtension("json")) { try Data(bubbles.utf8).write(to: $0, options: .atomic) } }
            try write(base.appendingPathExtension("jpg")) { try (image ?? Data()).write(to: $0, options: .atomic) }
            if sharedLists[series]?.names.contains(name.text) == false { sharedLists[series]?.names.append(name.text) }
            sentPages.append(base.appendingPathExtension("jpg"))
            return true
        } catch {
            LogManager.logger.error("Partage d'une page : \(error)")
            return (error as? CocoaError)?.code != .userCancelled
        }
    }

    /// « Refaire cette page » : la correction disparaît partout.
    func removeCorrection(_ hash: String, series: String) {
        Task {
            await PageReserve.shared.remove { SharedName($0).map { $0.hash == hash && $0.isCorrection } ?? false }
            await HomeRelay.shared.removePages { SharedName($0).map { $0.hash == hash && $0.isCorrection } ?? false }
        }
        guard let folder = try? sharedFolder(series) else { return }
        for name in sharedNames(series) where name.hash == hash && name.isCorrection { remove(name.text, in: folder) }
        sharedLists[series] = nil
        Self.forgetLists()
    }

    /// Traductions supprimées à la main. `hashes` : pages dont plus aucune version ne reste, toutes leurs copies partent.
    /// `corrections` : pages dont la version corrigée part, même si une autre version reste.
    func removeShared(_ files: Set<String>, hashes: Set<String>, corrections: Set<String>, series: String) {
        let names = Set(files.map { $0.removingExtension() })
        func isGone(_ hash: String, _ signature: String) -> Bool {
            hashes.contains(hash) || (signature == TranslationStore.correction && corrections.contains(hash)) || names.contains("\(hash)-\(SharedName.clean(signature))")
        }
        dropWaiting { isGone($0.hash, $0.signature) }
        Task {
            await PageReserve.shared.remove { SharedName($0).map { isGone($0.hash, $0.signature) } ?? false }
            await HomeRelay.shared.removePages { SharedName($0).map { isGone($0.hash, $0.signature) } ?? false }
        }
        sharedLists[series] = nil
        guard let folder = try? sharedFolder(series) else { return }
        for name in sharedNames(series) where isGone(name.hash, name.signature) { remove(name.text, in: folder) }
        sharedLists[series] = nil
        Self.forgetLists()
    }

    private func remove(_ name: String, in folder: URL) {
        for type in ["jpg", "json"] {
            let url = folder.appendingPathComponent(name).appendingPathExtension(type)
            var coordination: NSError?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordination) { try? FileManager.default.removeItem(at: $0) }
        }
    }

    /// Efface toutes les pages partagées dans iCloud, de tous les appareils. Celles du PC s'effacent sur le PC.
    func removeSharedPages() {
        dropWaiting { _ in true }
        sharedLists = [:]
        guard let folder = try? progressFolderURL().appendingPathComponent(Self.sharedFolder, isDirectory: true) else { return }
        var coordination: NSError?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: .forDeleting, error: &coordination) { try? FileManager.default.removeItem(at: $0) }
        Self.forgetLists()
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
