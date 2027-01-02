//
//  CloudFolder.swift
//  Yomibulle
//
//  Dossier choisi dans iCloud Drive. Il contient les CBZ, téléchargés seulement à la lecture, et l'avance de lecture.
//

import CoreData
import UIKit

/// Accès aux fichiers du dossier. Tout passe par un seul fil, loin de l'écran.
actor CloudFolder {
    static let shared = CloudFolder()

    /// Début du chemin gardé en base pour un chapitre resté dans le nuage.
    static let prefix = "Cloud/"
    private static let bookmarkKey = "Yomibulle.dossier"
    private static let progressFolder = "Yomibulle"
    private static let keptFiles = 6

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private var root: URL?
    /// Pages partagées déjà listées, par série. Voir SharedPages.swift.
    var sharedLists: [String: (names: [String], date: Date)] = [:]
    struct WaitingPage: Codable {
        /// Image gardée à côté de la liste. Rien : page sans dialogue.
        let image: String?
        let bubbles: String?
        let hash: String
        let series: String
        let signature: String
        let rank: Int
    }
    /// Pages à partager, et celles écrites mais pas encore envoyées.
    var waitingPages: [WaitingPage] = []
    var hasLoadedWaiting = false
    var sentPages: [URL] = []
    var sending: Task<Void, Never>?
    /// iCloud ne répond pas : inutile de réessayer avant cette date.
    var pausedUntil = Date.distantPast

    nonisolated static var isChosen: Bool { UserDefaults.standard.data(forKey: bookmarkKey) != nil }

    nonisolated static var name: String? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var isStale = false
        return (try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &isStale))?.lastPathComponent
    }

    /// Où se trouve le dossier, pour comparer d'un appareil à l'autre.
    nonisolated static var place: (path: String, isCloud: Bool)? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &isStale) else { return nil }
        let parts = url.pathComponents
        if let index = parts.firstIndex(of: "Mobile Documents"), index + 1 < parts.count {
            return ((["iCloud Drive"] + parts[(index + 2)...]).joined(separator: " › "), true)
        }
        return (url.lastPathComponent, false)
    }

    func choose(_ url: URL) throws {
        let isGranted = url.startAccessingSecurityScopedResource()
        defer { if isGranted { url.stopAccessingSecurityScopedResource() } }
        // le sous-dossier de l'app, pris à la place du dossier principal : les deux appareils ne se verraient pas
        if url.lastPathComponent == Self.progressFolder, let names = try? names(in: url), names.contains(where: { $0.hasPrefix("avance-") }) {
            throw Failure(message: "C'est le dossier que l'app a créé. Choisis plutôt celui qui le contient.")
        }
        UserDefaults.standard.set(try url.bookmarkData(), forKey: Self.bookmarkKey)
        close()
    }

    func forget() {
        UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
        close()
    }

    /// À appeler sur les deux instances quand le dossier change.
    func close() {
        sharedLists = [:]
        pausedUntil = .distantPast
        root?.stopAccessingSecurityScopedResource()
        root = nil
    }

    private func folder() throws -> URL {
        if let root { return root }
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else {
            throw Failure(message: "Aucun dossier iCloud n'est choisi.")
        }
        var isStale = false
        guard
            let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &isStale),
            // un dossier de l'app elle-même n'a pas besoin d'autorisation
            url.startAccessingSecurityScopedResource() || FileManager.default.isWritableFile(atPath: url.path)
        else { throw Failure(message: "Le dossier iCloud n'est plus accessible. Choisis-le à nouveau.") }
        if isStale, let fresh = try? url.bookmarkData() { UserDefaults.standard.set(fresh, forKey: Self.bookmarkKey) }
        root = url
        return url
    }

    // MARK: Lecture et écriture

    /// Un fichier resté dans le nuage peut apparaître sous la forme « .nom.icloud ».
    private static func realName(_ name: String) -> String {
        guard name.hasPrefix("."), name.hasSuffix(".icloud") else { return name }
        return String(name.dropFirst().dropLast(7))
    }

    func names(in url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).map(Self.realName).filter { !$0.hasPrefix(".") }
    }

    /// Attend que le fichier soit téléchargé, puis donne accès à sa dernière version.
    func read<Value>(_ url: URL, timeout: Double = 30, _ body: (URL) throws -> Value) throws -> Value {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        var coordination: NSError?
        var result: Result<Value, Error>?
        let coordinator = NSFileCoordinator()
        // sans réseau, l'attente n'aurait pas de fin
        let limit = DispatchWorkItem { coordinator.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: limit)
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordination) { url in
            limit.cancel()
            result = Result { try body(url) }
        }
        limit.cancel()
        if let coordination { throw coordination }
        guard let result else { throw Failure(message: "Le fichier n'a pas pu être lu dans iCloud.") }
        return try result.get()
    }

    func write(_ url: URL, timeout: Double = 30, _ body: (URL) throws -> Void) throws {
        var coordination: NSError?
        var result: Result<Void, Error>?
        let coordinator = NSFileCoordinator()
        // iCloud peut garder le fichier sans jamais répondre : tout ce qui suit attendrait derrière
        let limit = DispatchWorkItem { coordinator.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: limit)
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordination) { url in
            limit.cancel()
            result = Result { try body(url) }
        }
        limit.cancel()
        if let coordination { throw coordination }
        guard let result else { throw Failure(message: "Le fichier n'a pas pu être écrit dans iCloud.") }
        try result.get()
    }

    // MARK: Fichiers de chaque appareil

    func progressFolderURL() throws -> URL {
        try folder().appendingPathComponent(Self.progressFolder, isDirectory: true)
    }

    /// Contenu du dossier, en demandant à iCloud sa dernière version. Sans réseau, celle déjà connue.
    private func freshNames(in folder: URL) throws -> [String] {
        if let fresh = try? read(folder, timeout: 5, { try names(in: $0) }) { return fresh }
        return try names(in: folder)
    }

    /// Nom, date et taille des fichiers des autres appareils : change dès que l'un d'eux arrive.
    func othersStamp() -> String {
        guard let folder = try? progressFolderURL(), let names = try? names(in: folder) else { return "" }
        return names.filter { Self.isFromOther($0) }.sorted().map { name in
            let url = folder.appendingPathComponent(name)
            // un fichier signalé mais pas encore descendu
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            let values = try? FileManager.default.attributesOfItem(atPath: url.path)
            let date = (values?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(name) \(date) \(values?[.size] as? Int ?? 0)"
        }.joined(separator: "|")
    }

    nonisolated static func isFromOther(_ name: String) -> Bool {
        let name = realName(name)
        return ["avance-", "bibliotheque-"].contains { name.hasPrefix($0) } && name.hasSuffix(".json") && !name.contains(CloudSync.device)
    }

    private func ownURLs() -> [URL] {
        guard let folder = try? progressFolderURL() else { return [] }
        return ["avance", "bibliotheque"].map { folder.appendingPathComponent("\($0)-\(CloudSync.device).json") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    var ownFilesAreUploaded: Bool { ownURLs().allSatisfy(Self.isUploaded) }

    /// Où en est l'envoi réel vers iCloud. Écrire dans le dossier ne suffit pas : iOS envoie quand il veut.
    func transfer() -> CloudSync.Transfer {
        for url in ownURLs() {
            let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.ubiquitousItemUploadingErrorKey])
            guard let error = values?.ubiquitousItemUploadingError else { continue }
            if error.code == CocoaError.Code.ubiquitousFileNotUploadedDueToQuota.rawValue { return .blocked("Ton iCloud est plein : rien ne part de cet appareil.") }
            return .blocked("iCloud n'arrive pas à envoyer : \(error.localizedDescription)")
        }
        sentPages.removeAll { Self.isUploaded($0) }
        return ownFilesAreUploaded ? .sent(pagesLeft: waitingPages.count + sentPages.count) : .waiting
    }

    /// Autres appareils qui utilisent ce dossier, et leur dernier envoi.
    func otherDevices() -> [CloudSync.Device] {
        struct Header: Decodable { let device: String; let name: String? }
        guard let folder = try? progressFolderURL(), let names = try? names(in: folder) else { return [] }
        return names.filter { $0.hasPrefix("avance-") && Self.isFromOther($0) }.compactMap { name in
            let url = folder.appendingPathComponent(name)
            guard let data = try? read(url, timeout: 5, { try Data(contentsOf: $0) }) else { return nil }
            let header = try? JSONDecoder().decode(Header.self, from: data)
            let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            let state = (try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus
            return .init(id: name, name: header?.name ?? "Autre appareil", date: date, isLate: state != nil && state != .current)
        }
    }

    /// Fichiers des autres appareils : « avance » ou « bibliotheque ».
    /// Nom, date et taille des fichiers d'un genre, sans les ouvrir.
    func deviceFileStamps(_ kind: String) throws -> [String] {
        let folder = try progressFolderURL()
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try names(in: folder)
            .filter { $0.hasPrefix(kind + "-") && $0.hasSuffix(".json") && $0 != "\(kind)-\(CloudSync.device).json" }
            .map { name in
                let values = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
                return "\(name) \((values?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) \(values?[.size] as? Int ?? 0)"
            }
    }

    /// Ceux d'iCloud, et ceux que le PC de la maison a déjà passés.
    func deviceFiles(_ kind: String) async throws -> [Data] {
        let relayed = await HomeRelay.shared.files(kind)
        do {
            return try cloudFiles(kind) + relayed
        } catch where !relayed.isEmpty {
            LogManager.logger.info("iCloud absent, le PC prend le relais : \(error)")
            return relayed
        }
    }

    private func cloudFiles(_ kind: String) throws -> [Data] {
        let folder = try progressFolderURL()
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try freshNames(in: folder)
            .filter { $0.hasPrefix(kind + "-") && $0.hasSuffix(".json") && $0 != "\(kind)-\(CloudSync.device).json" }
            .map { try read(folder.appendingPathComponent($0)) { try Data(contentsOf: $0) } }
    }

    /// Dernier fichier écrit par cet appareil.
    func ownFile(_ kind: String) -> Data? {
        guard let url = try? progressFolderURL().appendingPathComponent("\(kind)-\(CloudSync.device).json") else { return nil }
        return try? read(url) { try Data(contentsOf: $0) }
    }

    func saveDeviceFile(_ kind: String, _ data: Data) throws {
        Task { await HomeRelay.shared.save(kind, data) }
        let folder = try progressFolderURL()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(kind)-\(CloudSync.device).json")
        if (try? Data(contentsOf: url)) == data { return }
        try write(url) { try data.write(to: $0, options: .atomic) }
    }

    // MARK: CBZ

    /// Fichiers CBZ de chaque série. Rien si le dossier n'est pas accessible : la bibliothèque ne doit alors pas changer.
    func series() -> [String: Set<String>]? {
        guard Self.isChosen, let folder = try? folder(), let names = try? names(in: folder) else { return nil }
        var result: [String: Set<String>] = [:]
        for name in names where name != Self.progressFolder {
            let url = folder.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            guard let files = try? self.names(in: url) else { return nil }
            let comics = files.filter { LocalFileManager.importExtensions.contains($0.pathExtension().lowercased()) }
            if !comics.isEmpty { result[name] = Set(comics) }
        }
        return result
    }

    /// CBZ d'une série en ce moment. Rien si le dossier n'est pas accessible.
    func archives(in series: String) -> Set<String>? {
        guard let folder = try? folder() else { return nil }
        let url = folder.appendingPathComponent(series, isDirectory: true)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return (try? names(in: url)).map { Set($0.filter { LocalFileManager.importExtensions.contains($0.pathExtension().lowercased()) }) }
    }

    /// Couverture rangée à côté des CBZ, s'il y en a une.
    func cover(of series: String) -> Data? {
        guard let folder = try? folder().appendingPathComponent(series, isDirectory: true), let names = try? names(in: folder) else { return nil }
        let cover = names.first {
            $0.lowercased().hasPrefix("cover.") && LocalFileManager.allowedImageExtensions.contains($0.pathExtension().lowercased())
        }
        guard let cover else { return nil }
        return try? read(folder.appendingPathComponent(cover)) { try Data(contentsOf: $0) }
    }

    private static let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Nuage", isDirectory: true)

    /// Télécharge un CBZ et le garde le temps de la lecture. `path` : « Cloud/Série/fichier.cbz ».
    func file(_ path: String) throws -> URL {
        let relative = String(path.dropFirst(Self.prefix.count))
        let original = Self.cache.appendingPathComponent(relative)
        // un CBR ou un EPUB est gardé sous la forme du CBZ lu
        let kept = ComicConverter.handles(original) ? original.appendingPathExtension("cbz") : original
        if FileManager.default.fileExists(atPath: kept.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: kept.path)
            return kept
        }
        let source = try folder().appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = kept.appendingPathExtension("partiel")
        try? FileManager.default.removeItem(at: partial)
        try read(source, timeout: 600) { try FileManager.default.copyItem(at: $0, to: partial) }
        if kept == original {
            try FileManager.default.moveItem(at: partial, to: kept)
        } else {
            // « tome.cbr » donne « tome.cbz » : le nom gardé rappelle son origine
            try? FileManager.default.removeItem(at: original)
            try FileManager.default.moveItem(at: partial, to: original)
            defer { try? FileManager.default.removeItem(at: original) }
            do {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Nuage-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                try FileManager.default.moveItem(at: ComicConverter.convert(original, to: folder), to: kept)
            } catch let problem as ComicConverter.Problem {
                throw Failure(message: problem.message)
            }
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: kept.path)
        // iCloud Drive n'a plus besoin de garder sa propre copie sur l'appareil
        try? FileManager.default.evictUbiquitousItem(at: source)
        trim()
        return kept
    }

    /// Seuls les derniers chapitres lus restent sur l'appareil.
    private func trim() {
        let files = Self.cache.contents.flatMap(\.contents).map { url in
            (url: url, date: (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
        }
        for file in files.sorted(by: { $0.date > $1.date }).dropFirst(Self.keptFiles) {
            try? FileManager.default.removeItem(at: file.url)
        }
    }

    /// Copie un CBZ de l'appareil dans le dossier, et vérifie la copie. Renvoie le nom du fichier dans le nuage.
    func upload(_ file: URL, series: String) throws -> String {
        let folder = try folder().appendingPathComponent(series, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int
        let existing = Set(try names(in: folder))
        let name = file.lastPathComponent
        let target = folder.appendingPathComponent(name)
        if existing.contains(name) {
            // déjà envoyé depuis un autre appareil : il doit être identique
            let isSame = try read(target, timeout: 600) { FileManager.default.contentsEqual(atPath: file.path, andPath: $0.path) }
            guard isSame else { throw Failure(message: "Un autre fichier « \(name) » existe déjà dans iCloud.") }
            return name
        }
        try write(target) { try FileManager.default.copyItem(at: file, to: $0) }
        guard try FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int == size else {
            throw Failure(message: "La copie de « \(name) » dans iCloud est incomplète.")
        }
        return name
    }
}

// MARK: - Avance de lecture
/// Chaque appareil écrit son propre fichier et lit ceux des autres : iCloud n'a jamais de conflit à régler.
@MainActor
final class CloudSync: ObservableObject {
    static let shared = CloudSync()

    enum Status: Equatable {
        /// Aucun dossier choisi.
        case off
        /// Des lectures n'ont pas encore été envoyées.
        case pending
        case running
        case done
        case failed(String)
    }

    struct Record: Codable, Equatable {
        var source: String
        var manga: String
        /// Identifiant du chapitre, ou nom du CBZ pour un fichier local : son identifiant change d'un appareil à l'autre.
        var chapter: String
        var page: Int
        var total: Int
        var date: Date
        var completed: Bool
        /// Marqué comme non lu.
        var removed: Bool?

        var key: String { [source, manga, chapter].joined(separator: "\u{1}") }
    }

    struct Device: Identifiable {
        let id: String
        let name: String
        let date: Date?
        /// Une version plus récente existe dans iCloud, pas encore descendue.
        var isLate = false
    }

    enum Transfer: Equatable {
        case sent(pagesLeft: Int)
        case waiting
        case blocked(String)
    }

    private struct File: Codable {
        var version = 1
        var device: String
        /// iPhone ou iPad. Absent des anciennes versions.
        var name: String?
        /// Dernière synchro demandée à la main : même sans lecture nouvelle, l'autre appareil voit que l'envoi passe.
        var asked: Date?
        var records: [Record]
    }

    @Published private(set) var status: Status = CloudFolder.isChosen ? .pending : .off {
        didSet { if status != oldValue { NotificationCenter.default.post(name: .cloudStatusDidChange, object: nil) } }
    }
    @Published private(set) var lastDate = UserDefaults.standard.object(forKey: "Yomibulle.synchro") as? Date
    @Published private(set) var upload: (done: Int, total: Int)?
    @Published private(set) var uploadMessage: String?

    @Published private(set) var devices: [Device] = []
    @Published private(set) var transfer: Transfer?
    /// Dernier échange par le PC de la maison. Rien : il ne répond pas.
    @Published private(set) var relayDate: Date?
    private var isDirty = false
    private var needsAgain = false
    private var asked: Date?
    private var watch: Task<Void, Never>?
    private var presenter: Presenter?
    private var lastStamp = ""
    private var delayed: Task<Void, Never>?
    private static let removedKey = "Yomibulle.nonLus"

    nonisolated static let device: String = {
        #if targetEnvironment(simulator)
        if let test = ProcessInfo.processInfo.environment["AIDOKU_FR_APPAREIL"] { return test }
        #endif
        let key = "Yomibulle.appareil"
        if let known = UserDefaults.standard.string(forKey: key) { return known }
        let new = String(UUID().uuidString.prefix(8))
        UserDefaults.standard.set(new, forKey: key)
        return new
    }()

    private init() {
        // une série ajoutée ou retirée, ou rangée dans une autre catégorie
        for name in [Notification.Name.historySet, .historyAdded, .addToLibrary, .removeFromLibrary, .updateMangaCategories, .chapterBookmarksDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in CloudSync.shared.historyDidChange() }
            }
        }
        NotificationCenter.default.addObserver(forName: .historyRemoved, object: nil, queue: .main) { notification in
            let chapters = notification.object as? [ChapterIdentifier]
            let manga = notification.object as? MangaIdentifier
            Task { @MainActor in
                await CloudSync.shared.historyWasRemoved(chapters: chapters ?? [], manga: manga)
            }
        }
    }

    private func historyDidChange() {
        guard CloudFolder.isChosen else { return }
        isDirty = true
        if status != .running { status = .pending }
        // peu après la dernière page tournée, donc aussi en quittant un chapitre
        delayed?.cancel()
        delayed = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await sync()
        }
    }

    private func historyWasRemoved(chapters: [ChapterIdentifier], manga: MangaIdentifier?) async {
        guard CloudFolder.isChosen else { return }
        let files = await Self.localFiles()
        var removed = Self.removed
        for chapter in chapters {
            let isLocal = chapter.sourceKey == LocalSourceRunner.sourceKey
            guard let name = isLocal ? files[chapter.mangaKey]?[chapter.chapterKey] : chapter.chapterKey else { continue }
            removed.append(.init(
                source: chapter.sourceKey, manga: chapter.mangaKey, chapter: name,
                page: 0, total: 0, date: Date(), completed: false, removed: true
            ))
        }
        if let manga {
            removed.append(.init(
                source: manga.sourceKey, manga: manga.mangaKey, chapter: "*",
                page: 0, total: 0, date: Date(), completed: false, removed: true
            ))
        }
        Self.removed = removed
        historyDidChange()
    }

    /// Historique entièrement effacé dans les réglages.
    func historyWasCleared() {
        guard CloudFolder.isChosen else { return }
        Self.removed = [.init(source: "*", manga: "*", chapter: "*", page: 0, total: 0, date: Date(), completed: false, removed: true)]
        historyDidChange()
    }

    private static var removed: [Record] {
        get {
            UserDefaults.standard.data(forKey: removedKey).flatMap { try? JSONDecoder().decode([Record].self, from: $0) } ?? []
        }
        set {
            // un an suffit pour que tous les appareils l'aient vu
            let oldest = Date().addingTimeInterval(-365 * 86400)
            var latest: [String: Record] = [:]
            for record in newValue where record.date > oldest {
                if let known = latest[record.key], known.date > record.date { continue }
                latest[record.key] = record
            }
            let recent: [Record] = latest.values.sorted { $0.key < $1.key }
            UserDefaults.standard.set(try? JSONEncoder().encode(recent), forKey: removedKey)
        }
    }

    func choose(_ url: URL) async {
        do {
            try await CloudFolder.shared.choose(url)
            await CloudFolder.pages.close()
            Task { await CloudFolder.closeLookup() }
            LibrarySync.forget()
            status = .pending
            await LocalFileManager.shared.scanLocalFiles()
            await sync()
            startWatching()
        } catch {
            status = .failed((error as? CloudFolder.Failure)?.message ?? "Ce dossier n'a pas pu être ouvert.")
        }
    }

    func forget() async {
        await CloudFolder.shared.forget()
        await CloudFolder.pages.close()
        Task { await CloudFolder.closeLookup() }
        LibrarySync.forget()
        delayed?.cancel()
        stopWatching()
        devices = []
        status = .off
    }

    /// Chapitre quitté : l'avance part tout de suite.
    func readerDidClose() {
        guard CloudFolder.isChosen else { return }
        Task {
            // la dernière page est enregistrée juste après la fermeture
            try? await Task.sleep(nanoseconds: 400_000_000)
            if isDirty { await sync() }
        }
    }

    // MARK: Arrivées

    /// iOS prévient quand un fichier du dossier change. Il l'oublie parfois : un coup d'œil régulier complète.
    private func startWatching() {
        guard CloudFolder.isChosen, watch == nil else { return }
        watch = Task {
            if let folder = try? await CloudFolder.pages.progressFolderURL(), !Task.isCancelled {
                let presenter = Presenter(folder) { Task { @MainActor in await CloudSync.shared.checkArrivals() } }
                self.presenter = presenter
                NSFileCoordinator.addFilePresenter(presenter)
            }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { return }
                PageExchange.shared.tick()
                if await HomeRelay.shared.refresh() {
                    relayDate = await HomeRelay.shared.lastContact
                    await sync()
                } else {
                    let date = await HomeRelay.shared.isReachable ? await HomeRelay.shared.lastContact : nil
                    if (date == nil) != (relayDate == nil) { relayDate = date }
                    await checkArrivals()
                }
            }
        }
    }

    /// À retirer avant l'arrière-plan : iOS arrête une app qui surveille un dossier en dormant.
    private func stopWatching() {
        watch?.cancel()
        watch = nil
        if let presenter { NSFileCoordinator.removeFilePresenter(presenter) }
        presenter = nil
    }

    private func checkArrivals() async {
        guard CloudFolder.isChosen, watch != nil, status != .running else { return }
        let stamp = await CloudFolder.pages.othersStamp()
        guard stamp != lastStamp else { return }
        await sync()
    }

    private final class Presenter: NSObject, NSFilePresenter {
        let presentedItemURL: URL?
        let presentedItemOperationQueue = OperationQueue()
        private let onChange: () -> Void

        init(_ url: URL, onChange: @escaping () -> Void) {
            presentedItemURL = url
            self.onChange = onChange
            presentedItemOperationQueue.maxConcurrentOperationCount = 1
        }

        func presentedSubitemDidChange(at url: URL) {
            if CloudFolder.isFromOther(url.lastPathComponent) { onChange() }
        }

        func presentedSubitemDidAppear(at url: URL) {
            if CloudFolder.isFromOther(url.lastPathComponent) { onChange() }
        }
    }

    /// À l'ouverture de l'app.
    func appDidOpen() {
        guard CloudFolder.isChosen else { return }
        startWatching()
        Task { await CloudFolder.pages.resumeSharing() }
        Task {
            await HomeRelay.shared.wake()
            if await HomeRelay.shared.refresh() { await sync() }
        }
        if let lastDate, lastDate.timeIntervalSinceNow > -20, status == .done { return }
        Task {
            await sync()
            await LocalFileManager.shared.scanLocalFiles()
        }
    }

    /// Quand l'app passe en arrière-plan : iOS laisse quelques secondes pour finir.
    func appDidClose() {
        stopWatching()
        guard CloudFolder.isChosen, isDirty else { return }
        var id = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
        id = UIApplication.shared.beginBackgroundTask { end() }
        Task {
            await sync()
            end()
        }
    }

    /// Suit l'envoi réel tant que la page de synchronisation est ouverte.
    func followTransfer() async {
        while !Task.isCancelled {
            transfer = CloudFolder.isChosen ? await CloudFolder.pages.transfer() : nil
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    /// `isAsked` : demandée à la main. Une synchro automatique ne change jamais cette date, sinon les appareils se répondraient sans fin.
    func sync(isAsked: Bool = false) async {
        guard CloudFolder.isChosen else { return status = .off }
        if isAsked { asked = Date() }
        guard status != .running else { return needsAgain = true }
        delayed?.cancel()
        status = .running
        isDirty = false
        needsAgain = false
        let stamp = await CloudFolder.pages.othersStamp()
        do {
            let others = try await CloudFolder.pages.deviceFiles("avance")
            let decoder = JSONDecoder()
            // un fichier abîmé ou d'une version future est ignoré
            var records = others.compactMap { try? decoder.decode(File.self, from: $0) }.flatMap(\.records)
            // un CBZ retiré puis remis change d'identifiant : son avance se retrouve par son nom
            if let data = await CloudFolder.pages.ownFile("avance"), let own = try? decoder.decode(File.self, from: data) {
                asked = [asked, own.asked].compactMap { $0 }.max()
                records += own.records.filter { $0.source == LocalSourceRunner.sourceKey && $0.removed != true }
            }
            let removed = Self.removed
            let files = await Self.localFiles()
            let result = await CoreDataManager.shared.container.performBackgroundTask { context in
                Self.merge(records, removed: removed, files: files, context: context)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let own = File(device: Self.device, name: UIDevice.current.model, asked: asked, records: result.own + removed)
            try await CloudFolder.pages.saveDeviceFile("avance", encoder.encode(own))
            try await TachimangaImport.receive()
            try await LibrarySync.shared.sync()
            try await ChapterBookmarks.shared.sync(files: files)
            Task { await CloudFolder.pages.pruneSharedPages() }
            if result.changes > 0 { NotificationCenter.default.post(name: .updateHistory, object: nil) }
            lastStamp = stamp
            devices = await CloudFolder.pages.otherDevices()
            lastDate = Date()
            UserDefaults.standard.set(lastDate, forKey: "Yomibulle.synchro")
            // une page a pu être tournée pendant ce temps
            status = isDirty ? .pending : .done
        } catch {
            LogManager.logger.error("Synchronisation : \(error)")
            isDirty = true
            status = .failed((error as? CloudFolder.Failure)?.message ?? "iCloud n'a pas répondu. Vérifie la connexion.")
        }
        // une demande arrivée pendant ce temps
        if needsAgain, status != .off {
            needsAgain = false
            await sync()
        }
    }

    /// Série → identifiant du chapitre → nom du CBZ.
    private static func localFiles() async -> [String: [String: String]] {
        await CoreDataManager.shared.container.performBackgroundTask { context in
            let request = ChapterObject.fetchRequest()
            request.predicate = NSPredicate(format: "sourceId == %@", LocalSourceRunner.sourceKey)
            var result: [String: [String: String]] = [:]
            for chapter in (try? context.fetch(request)) ?? [] {
                guard let path = chapter.fileInfo?.path else { continue }
                result[chapter.mangaId, default: [:]][chapter.id] = path.lastPathComponent()
            }
            return result
        }
    }

    /// La lecture la plus récente gagne. Un chapitre terminé quelque part le reste, sauf s'il est marqué non lu ensuite.
    nonisolated private static func merge(
        _ others: [Record],
        removed: [Record],
        files: [String: [String: String]],
        context: NSManagedObjectContext
    ) -> (own: [Record], changes: Int) {
        let local = LocalSourceRunner.sourceKey
        let ids = files.mapValues { Dictionary($0.map { ($0.value, $0.key) }) { first, _ in first } }

        var removals: [String: Date] = [:]
        for record in others + removed where record.removed == true {
            removals[record.key] = max(removals[record.key] ?? .distantPast, record.date)
        }
        func removal(of record: Record) -> Date {
            [record.key, [record.source, record.manga, "*"].joined(separator: "\u{1}"), "*\u{1}*\u{1}*"]
                .compactMap { removals[$0] }.max() ?? .distantPast
        }

        var mine: [String: (record: Record, object: HistoryObject)] = [:]
        var changes = 0
        for object in CoreDataManager.shared.getHistory(context: context) {
            // titre importé qui attend sa source : son avancement voyage avec l'import, une seule fois
            if object.sourceId.hasPrefix(TachimangaBackup.prefix) { continue }
            let isLocal = object.sourceId == local
            guard let chapter = isLocal ? files[object.mangaId]?[object.chapterId] : object.chapterId else { continue }
            let record = Record(
                source: object.sourceId, manga: object.mangaId, chapter: chapter,
                page: Int(object.progress), total: Int(object.total),
                date: object.dateRead ?? .distantPast, completed: object.completed
            )
            // marqué non lu après cette lecture, ici ou ailleurs
            if removal(of: record) > record.date {
                context.delete(object)
                changes += 1
                continue
            }
            if let known = mine[record.key], known.record.date >= record.date { continue }
            mine[record.key] = (record, object)
        }

        var latest: [String: Record] = [:]
        for record in others where record.removed != true && removal(of: record) < record.date {
            guard var known = latest[record.key] else {
                latest[record.key] = record
                continue
            }
            let completed = known.completed || record.completed
            if record.date > known.date { known = record }
            known.completed = completed
            latest[record.key] = known
        }

        for (key, record) in latest {
            let known = mine[key]?.record
            let isNewer = record.date.timeIntervalSince(known?.date ?? .distantPast) > 1
            let isFinished = record.completed && known?.completed != true
            guard isNewer || isFinished else { continue }
            // le CBZ n'est pas encore connu ici : ce sera pour une prochaine fois
            guard let chapter = record.source == local ? ids[record.manga]?[record.chapter] : record.chapter else { continue }
            let newest = isNewer ? record : known ?? record
            CoreDataManager.shared.setProgress(
                newest.page,
                chapterId: .init(sourceKey: record.source, mangaKey: record.manga, chapterKey: chapter),
                totalPages: newest.total,
                dateRead: newest.date,
                completed: record.completed || known?.completed == true,
                context: context
            )
            changes += 1
        }
        if changes > 0 {
            do {
                try context.save()
            } catch {
                LogManager.logger.error("Synchronisation, enregistrement : \(error)")
                context.rollback()
            }
        }
        return (mine.values.map(\.record).sorted { $0.key < $1.key }, changes)
    }

    // MARK: Envoi des fichiers de l'appareil

    /// Déplace les CBZ de l'appareil vers le dossier. Un fichier n'est retiré de l'appareil qu'une fois sa copie vérifiée.
    /// `only` : seulement ces fichiers, sans rien annoncer s'il n'y en a pas.
    func uploadLocalFiles(only paths: Set<String>? = nil) async {
        guard CloudFolder.isChosen, upload == nil else { return }
        let files = await LocalFileDataManager.shared.localArchives().filter { paths?.contains($0.path) ?? true }
        if paths != nil, files.isEmpty { return }
        uploadMessage = nil
        guard !files.isEmpty else { return uploadMessage = "Aucun CBZ à envoyer." }
        upload = (0, files.count)
        UIApplication.shared.isIdleTimerDisabled = true
        var problems: [String] = []
        for (index, file) in files.enumerated() {
            let url = FileManager.default.documentDirectory.appendingPathComponent(file.path)
            do {
                let name = try await CloudFolder.shared.upload(url, series: file.mangaId)
                await LocalFileManager.shared.replaceWithCloudFile(url, path: file.path, by: CloudFolder.prefix + "\(file.mangaId)/\(name)")
            } catch {
                LogManager.logger.error("Envoi vers iCloud : \(error)")
                problems.append((error as? CloudFolder.Failure)?.message ?? "« \(url.lastPathComponent) » n'a pas pu être envoyé.")
            }
            upload = (index + 1, files.count)
        }
        await LocalFileManager.shared.scanLocalFiles()
        ReaderComfort.updateScreen()
        upload = nil
        uploadMessage = problems.first ?? "Tout est dans iCloud. L'envoi se termine en arrière-plan."
    }
}

extension Notification.Name {
    static let cloudStatusDidChange = Notification.Name("Yomibulle.cloudStatusDidChange")
}
