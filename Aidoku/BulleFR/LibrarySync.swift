//
//  LibrarySync.swift
//  Yomibulle
//
//  Séries de la bibliothèque et leurs catégories, communes à tous les appareils.
//

import AidokuRunner
import CoreData
import Foundation

@MainActor
final class LibrarySync: ObservableObject {
    static let shared = LibrarySync()

    struct Entry: Codable, Equatable {
        var source: String
        var manga: String
        var title: String
        var cover: String?
        var url: String?
        var viewer: Int
        var nsfw: Int
        var categories: [String]
        /// Dernier changement : ajout, retrait ou catégories.
        var date: Date
        var isRemoved = false

        var key: String { source + "\u{1}" + manga }
        var identifier: MangaIdentifier { .init(sourceKey: source, mangaKey: manga) }
    }

    private struct File: Codable {
        var version = 1
        var entries: [Entry]
    }

    /// Séries d'un autre appareil dont la source n'est pas installée ici.
    @Published private(set) var missing: [String] = []
    /// Une source muette ne doit pas bloquer la bibliothèque pour de bon : au bout de deux minutes, on n'attend plus.
    private var applyingSince: Date?
    private var isApplying: Bool { applyingSince.map { $0.timeIntervalSinceNow > -120 } ?? false }

    /// État connu à la dernière synchronisation : ce qui a changé depuis vient de cet appareil.
    private static let journal = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("bibliotheque-synchro.json")

    private init() {}

    private static func loadJournal() -> [String: Entry]? {
        guard let data = try? Data(contentsOf: journal), let file = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        return Dictionary(file.entries.map { ($0.key, $0) }) { first, _ in first }
    }

    private static func saveJournal(_ entries: [String: Entry]) {
        try? JSONEncoder().encode(File(entries: Array(entries.values))).write(to: journal, options: .atomic)
    }

    static func forget() { try? FileManager.default.removeItem(at: journal) }

    /// Bibliothèque actuelle de l'appareil. Rien si elle n'a pas pu être lue : une erreur ne doit pas passer pour une bibliothèque vide.
    private static func current() async -> [String: Entry]? {
        await CoreDataManager.shared.container.performBackgroundTask { context in
            let request = LibraryMangaObject.fetchRequest()
            request.predicate = NSPredicate(format: "manga != nil")
            guard let objects = try? context.fetch(request) else { return nil }
            var result: [String: Entry] = [:]
            for object in objects {
                guard let manga = object.manga else { continue }
                let categories = (object.categories?.allObjects as? [CategoryObject] ?? []).filter { !$0.group }.compactMap(\.title).sorted()
                let entry = Entry(
                    source: manga.sourceId, manga: manga.id, title: manga.title, cover: manga.cover, url: manga.url,
                    viewer: Int(manga.viewer), nsfw: Int(manga.nsfw), categories: categories, date: object.dateAdded
                )
                result[entry.key] = entry
            }
            return result
        }
    }

    /// Changements faits ici depuis la dernière fois, datés d'aujourd'hui.
    nonisolated static func changes(from journal: [String: Entry]?, to current: [String: Entry], now: Date = Date()) -> [String: Entry] {
        // premier passage : les séries des deux appareils s'ajoutent, aucune ne se retire
        guard let journal else { return current }
        var result = journal
        for (key, entry) in current {
            var entry = entry
            if let known = journal[key], !known.isRemoved, known.categories == entry.categories {
                entry.date = known.date
            } else {
                entry.date = now
            }
            result[key] = entry
        }
        let present = journal.values.filter { !$0.isRemoved }
        let gone = present.filter { current[$0.key] == nil }
        // bibliothèque vidée ou réinitialisée : ne rien retirer sur les autres appareils
        if gone.count > 5, gone.count * 2 > present.count {
            for entry in gone { result[entry.key] = nil }
            return result
        }
        for entry in gone {
            result[entry.key]?.isRemoved = true
            result[entry.key]?.date = now
        }
        return result
    }

    /// Le changement le plus récent gagne.
    nonisolated static func merge(_ own: [String: Entry], _ others: [Entry]) -> [String: Entry] {
        var result = own
        for entry in others {
            if let known = result[entry.key], known.date >= entry.date { continue }
            result[entry.key] = entry
        }
        return result
    }

    /// Premier passage : une série présente des deux côtés garde toutes ses catégories, et un ancien retrait ne l'efface pas.
    nonisolated static func firstMerge(_ own: [String: Entry], _ others: [Entry], now: Date = Date()) -> [String: Entry] {
        var result = own
        for other in others {
            guard var entry = result[other.key] else { continue }
            let categories = Set(entry.categories).union(other.isRemoved ? [] : other.categories).sorted()
            guard categories != entry.categories || other.isRemoved else { continue }
            entry.categories = categories
            entry.date = now
            result[other.key] = entry
        }
        return result
    }

    func sync() async throws {
        guard CloudOptions.sharesLibrary, !isApplying, let current = await Self.current() else { return }
        let files = try await CloudFolder.pages.deviceFiles("bibliotheque")
        let others = files.compactMap { try? JSONDecoder().decode(File.self, from: $0) }.flatMap(\.entries)
        let journal = Self.loadJournal()
        var own = Self.changes(from: journal, to: current)
        if journal == nil { own = Self.firstMerge(own, others) }
        let wanted = Self.merge(own, others)

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let file = File(entries: own.values.sorted { $0.key < $1.key })
        try await CloudFolder.pages.saveDeviceFile("bibliotheque", encoder.encode(file))
        // seul ce qui est vraiment appliqué entre dans le journal, sinon une série en attente passerait pour retirée
        Self.saveJournal(own)

        let changes = wanted.values.filter { entry in
            // une série inconnue ici et déjà retirée ailleurs ne demande rien
            if entry.isRemoved, current[entry.key] == nil { return false }
            return entry != own[entry.key] || (current[entry.key].map { $0.categories != entry.categories } ?? false)
        }.sorted { $0.date < $1.date }
        guard !changes.isEmpty else {
            missing = []
            return
        }
        let start = Date()
        applyingSince = start
        Task {
            await apply(changes, to: own, current: current)
            if applyingSince == start { applyingSince = nil }
        }
    }

    private func apply(_ changes: [Entry], to own: [String: Entry], current: [String: Entry]) async {
        var journal = own
        var waiting: [String] = []
        for entry in changes {
            guard CloudOptions.sharesLibrary else { return }
            let isHere = current[entry.key] != nil
            if entry.isRemoved {
                if isHere { await MangaManager.shared.removeFromLibrary(mangaId: entry.identifier) }
            } else {
                if !isHere {
                    guard await add(entry) else {
                        // un titre de Tachimanga arrive avec son import
                        if !entry.source.hasPrefix(TachimangaBackup.prefix) { waiting.append(entry.title) }
                        continue
                    }
                }
                if current[entry.key]?.categories != entry.categories { await setCategories(entry) }
            }
            journal[entry.key] = entry
            Self.saveJournal(journal)
        }
        missing = waiting.sorted()
        NotificationCenter.default.post(name: .updateLibrary, object: nil)
    }

    private func add(_ entry: Entry) async -> Bool {
        if entry.source == LocalSourceRunner.sourceKey {
            // CBZ : la série doit d'abord être trouvée dans le dossier iCloud
            guard let manga = await LocalFileDataManager.shared.fetchLocalSeries(id: entry.manga) else { return false }
            await MangaManager.shared.addToLibrary(manga: manga, chapters: await LocalFileDataManager.shared.fetchChapters(mangaId: entry.manga))
            return true
        }
        guard await SourceManager.shared.source(for: entry.source) != nil else { return false }
        let viewer: AidokuRunner.Viewer = switch entry.viewer {
            case 1: .rightToLeft
            case 2: .leftToRight
            case 3: .vertical
            case 4: .webtoon
            default: .unknown
        }
        let manga = AidokuRunner.Manga(
            sourceKey: entry.source,
            key: entry.manga,
            title: entry.title,
            cover: entry.cover,
            url: entry.url.flatMap { URL(string: $0) },
            viewer: viewer
        )
        await MangaManager.shared.addToLibrary(manga: manga, fetchMangaDetails: true)
        return true
    }

    private func setCategories(_ entry: Entry) async {
        let mangaId = entry.identifier
        let titles = entry.categories
        await CoreDataManager.shared.container.performBackgroundTask { context in
            let manager = CoreDataManager.shared
            guard let object = manager.getLibraryManga(mangaId: mangaId, context: context) else { return }
            let groups = (object.categories?.allObjects as? [CategoryObject] ?? []).filter(\.group)
            let wanted = titles.map { manager.getCategory(title: $0, context: context) ?? manager.createCategory(title: $0, context: context) }
            object.categories = NSSet(array: groups + wanted)
            do {
                try context.save()
            } catch {
                LogManager.logger.error("Synchronisation des catégories : \(error)")
            }
        }
        NotificationCenter.default.post(name: .updateCategories, object: nil)
    }
}
