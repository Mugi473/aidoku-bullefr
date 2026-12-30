//
//  TachimangaImport.swift
//  Yomibulle
//
//  Range une sauvegarde de Tachimanga dans la bibliothèque, puis la passe aux autres appareils.
//

import AidokuRunner
import CoreData
import SwiftUI

enum TachimangaImport {
    struct Result: Equatable {
        var added = 0
        /// Déjà là : seul leur avancement a été complété.
        var updated = 0
    }

    private static let batch = 20

    // MARK: Titres reliés

    private static let linksKey = "Yomibulle.tachimangaLiens"

    private static func text(_ id: MangaIdentifier) -> String { id.sourceKey + "\u{1}" + id.mangaKey }

    private static func link(of id: MangaIdentifier) -> MangaIdentifier? {
        let links = UserDefaults.standard.dictionary(forKey: linksKey) as? [String: String]
        guard let parts = links?[text(id)]?.components(separatedBy: "\u{1}"), parts.count == 2 else { return nil }
        return .init(sourceKey: parts[0], mangaKey: parts[1])
    }

    /// Un titre importé vient de trouver sa source : une prochaine sauvegarde ne doit pas le remettre en double.
    static func didMigrate(_ old: MangaIdentifier, to new: MangaIdentifier) {
        guard old.sourceKey.hasPrefix(TachimangaBackup.prefix) else { return }
        var links = UserDefaults.standard.dictionary(forKey: linksKey) as? [String: String] ?? [:]
        links[text(old)] = text(new)
        UserDefaults.standard.set(links, forKey: linksKey)
    }

    // MARK: Import

    static func run(_ backup: TachimangaBackup, progress: @escaping @MainActor (Double) -> Void) async throws -> Result {
        try await CoreDataManager.shared.container.performBackgroundTask { context in
            for category in backup.categories {
                // un groupe de filtres porte déjà ce nom : la catégorie serait invisible
                guard !CoreDataManager.shared.hasCategory(title: category.name, context: context) else { continue }
                CoreDataManager.shared.createCategory(title: category.name, context: context)
            }
            if context.hasChanges { try context.save() }
        }
        var result = Result()
        var marked: [ChapterIdentifier] = []
        for start in stride(from: 0, to: backup.titles.count, by: batch) {
            let titles = Array(backup.titles[start..<min(start + batch, backup.titles.count)])
            let part = try await CoreDataManager.shared.container.performBackgroundTask { context in
                var part = Result()
                for title in titles {
                    if store(title, context: context) { part.added += 1 } else { part.updated += 1 }
                }
                try context.save()
                return part
            }
            result.added += part.added
            result.updated += part.updated
            for title in titles {
                let id = link(of: title.identifier) ?? title.identifier
                if id == title.identifier {
                    marked += title.chapters.filter(\.isMarked).map { .init(sourceKey: id.sourceKey, mangaKey: id.mangaKey, chapterKey: $0.key) }
                    let key = "Reader.readingMode.\(id)"
                    if let mode = title.mode, UserDefaults.standard.string(forKey: key) ?? "default" == "default" { UserDefaults.standard.set(mode, forKey: key) }
                }
            }
            let done = Double(min(start + batch, backup.titles.count)) / Double(backup.titles.count)
            await progress(done)
        }
        let bookmarks = marked
        await MainActor.run {
            ChapterBookmarks.shared.set(bookmarks, true)
            for name in [Notification.Name.updateCategories, .updateHistory, .updateLibrary] {
                NotificationCenter.default.post(name: name, object: nil)
            }
        }
        return result
    }

    /// Vrai si le titre vient d'être ajouté.
    private static func store(_ title: TachimangaBackup.Title, context: NSManagedObjectContext) -> Bool {
        let manager = CoreDataManager.shared
        if let link = link(of: title.identifier), manager.hasLibraryManga(mangaId: link, context: context) {
            complete(link, with: title, context: context)
            return false
        }
        let id = title.identifier
        let library = manager.getLibraryManga(mangaId: id, context: context)
        let isNew = library == nil
        let manga = library?.manga ?? manager.getOrCreateManga(title.manga, context: context)

        let object = library ?? LibraryMangaObject(context: context)
        if isNew {
            object.manga = manga
            object.dateAdded = title.added
            object.lastChapter = title.chapters.compactMap(\.date).max()
            object.lastUpdated = title.added
            object.lastUpdatedChapters = title.added
        }
        let lastRead = title.chapters.filter { $0.isRead || $0.page != nil }.compactMap(\.readAt).max()
        if isNew {
            object.lastRead = lastRead
            object.lastOpened = lastRead ?? title.added
        } else if let lastRead, lastRead > object.lastRead ?? .distantPast {
            object.lastRead = lastRead
        }
        for name in title.categories {
            if let category = manager.getCategory(title: name, context: context), !category.group { object.addToCategories(category) }
        }

        let chapters = Dictionary(manager.getChapters(mangaId: id, context: context).map { ($0.id, $0) }) { first, _ in first }
        let request = HistoryObject.fetchRequest()
        request.predicate = NSPredicate(format: "sourceId == %@ AND mangaId == %@", id.sourceKey, id.mangaKey)
        let histories = Dictionary(((try? context.fetch(request)) ?? []).map { ($0.chapterId, $0) }) { first, _ in first }
        var seen = Set<String>()
        for (order, chapter) in title.chapters.enumerated() where seen.insert(chapter.key).inserted {
            let stored = chapters[chapter.key] ?? ChapterObject(context: context)
            stored.load(from: chapter.chapter, mangaId: id, sourceOrder: min(order, Int(Int16.max)))
            stored.manga = manga
            guard chapter.isRead || chapter.page != nil else { continue }
            let history = histories[chapter.key] ?? {
                let new = HistoryObject(context: context)
                new.sourceId = id.sourceKey
                new.mangaId = id.mangaKey
                new.chapterId = chapter.key
                new.dateRead = .distantPast
                return new
            }()
            apply(chapter, to: history, fallback: title.added)
            history.chapter = stored
        }
        return isNew
    }

    private static func apply(_ chapter: TachimangaBackup.Chapter, to history: HistoryObject, fallback: Date) {
        let date = chapter.readAt ?? fallback
        let isNewer = date > history.dateRead ?? .distantPast
        if chapter.isRead { history.completed = true }
        if isNewer {
            history.dateRead = date
            if let page = chapter.page { history.progress = Int16(clamping: page) }
        }
        if chapter.pages > 0, history.total == 0 { history.total = Int16(clamping: chapter.pages) }
    }

    /// Titre déjà relié à une vraie source : ses chapitres se retrouvent par leur numéro.
    private static func complete(_ id: MangaIdentifier, with title: TachimangaBackup.Title, context: NSManagedObjectContext) {
        let numbers = Dictionary(title.chapters.compactMap { chapter in chapter.number.map { ($0, chapter) } }) { $0.isRead ? $0 : $1 }
        for stored in CoreDataManager.shared.getChapters(mangaId: id, context: context) {
            guard
                let number = stored.chapter?.floatValue, let chapter = numbers[number], chapter.isRead,
                stored.history?.completed != true
            else { continue }
            CoreDataManager.shared.setCompleted(
                chapterIds: [.init(sourceKey: id.sourceKey, mangaKey: id.mangaKey, chapterKey: stored.id)],
                date: chapter.readAt ?? title.added,
                context: context
            )
        }
    }

    /// Titres importés qui attendent encore une source.
    static func waiting() async -> [AidokuRunner.Manga] {
        await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.getLibraryManga(context: context)
                .compactMap { $0.manga }
                .filter { $0.sourceId.hasPrefix(TachimangaBackup.prefix) }
                .map { $0.toNewManga() }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    // MARK: Autres appareils

    private static let receivedKey = "Yomibulle.tachimangaRecus"

    static func share(_ backup: TachimangaBackup) async {
        guard CloudOptions.sharesLibrary else { return }
        do {
            let data = try (JSONEncoder().encode(backup) as NSData).compressed(using: .zlib) as Data
            try await CloudFolder.pages.saveDeviceFile("tachimanga", data)
            await CloudSync.shared.sync()
        } catch {
            LogManager.logger.error("Partage de l'import : \(error)")
        }
    }

    /// Un import fait sur un autre appareil arrive une seule fois.
    static func receive() async throws {
        guard CloudOptions.sharesLibrary else { return }
        var received = UserDefaults.standard.stringArray(forKey: receivedKey) ?? []
        let stamps = try await CloudFolder.pages.deviceFileStamps("tachimanga").filter { !received.contains($0) }
        guard !stamps.isEmpty else { return }
        for data in try await CloudFolder.pages.deviceFiles("tachimanga") {
            guard
                let json = try? (data as NSData).decompressed(using: .zlib) as Data,
                let backup = try? JSONDecoder().decode(TachimangaBackup.self, from: json),
                !received.contains(backup.id)
            else { continue }
            _ = try await run(backup) { _ in }
            received.append(backup.id)
            UserDefaults.standard.set(received, forKey: receivedKey)
        }
        UserDefaults.standard.set(received + stamps, forKey: receivedKey)
    }
}

private extension TachimangaBackup.Title {
    /// Mêmes numéros que dans Tachiyomi.
    private var publishing: AidokuRunner.PublishingStatus {
        switch status {
            case 1: .ongoing
            case 2, 4: .completed
            case 5: .cancelled
            case 6: .hiatus
            default: .unknown
        }
    }

    var manga: AidokuRunner.Manga {
        AidokuRunner.Manga(
            sourceKey: source,
            key: key,
            title: title,
            cover: cover,
            artists: artist.map { [$0] },
            authors: author.map { [$0] },
            description: details,
            url: url.flatMap { URL(string: $0) },
            tags: tags.isEmpty ? nil : tags,
            status: publishing,
            viewer: mode == "webtoon" ? .webtoon : mode == "ltr" ? .leftToRight : .unknown
        )
    }
}

private extension TachimangaBackup.Chapter {
    var chapter: AidokuRunner.Chapter {
        AidokuRunner.Chapter(
            key: key,
            title: name,
            chapterNumber: number,
            dateUploaded: date,
            scanlators: team.map { [$0] },
            url: url.flatMap { URL(string: $0) }
        )
    }
}
