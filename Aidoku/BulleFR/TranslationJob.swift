//
//  TranslationJob.swift
//  Yomibulle
//
//  Prépare les demandes de traduction, de la même façon dans le lecteur et à l'avance.
//

import AidokuRunner
import Foundation

extension TranslationCenter.Job {
    /// `pages` : images du chapitre, pour trouver les voisines d'une image de webtoon.
    static func make(
        _ page: Page,
        in pages: [Page],
        at position: Int,
        series: String,
        chapter: String,
        mode: String,
        store: ReaderTemporaryPageStore,
        priority: Int = 0,
        again: Bool = false
    ) -> Self? {
        guard page.type == .imagePage, !page.isTextPage else { return nil }
        func neighbour(_ index: Int) -> TranslationCenter.Neighbour? {
            guard mode == "w", let page = pages[safe: index], page.type == .imagePage, !page.isTextPage else { return nil }
            return .init(id: page.translationID) { await page.originalData(store: store) }
        }
        return .init(
            id: page.translationID,
            series: series,
            chapter: chapter,
            index: position,
            total: pages.count,
            mode: mode,
            priority: priority,
            again: again,
            before: neighbour(position - 2),
            after: neighbour(position),
            load: { await page.originalData(store: store) }
        )
    }
}

extension AidokuRunner.Chapter {
    /// Numéros alignés : le moteur s'en sert pour retrouver le chapitre d'avant.
    var translationName: String {
        if let chapterNumber { return "Chapitre " + String(format: "%05.1f", chapterNumber) }
        if let volumeNumber { return "Tome " + String(format: "%05.1f", volumeNumber) }
        return title ?? key
    }
}

extension ReadingMode {
    /// Sens de lecture pour le moteur : manga, comics ou webtoon.
    var translationMode: String {
        switch self {
            case .ltr, .horizontalLtr: "c"
            case .webtoon: "w"
            case .rtl, .vertical, .continuous, .horizontalRtl: "m"
        }
    }

    /// Mode que le lecteur prendra pour cette série : même règle que `ReaderViewController.setReadingMode`.
    @MainActor
    static func expected(for manga: AidokuRunner.Manga) -> ReadingMode {
        func named(_ value: String?) -> ReadingMode? {
            value == "scroll" ? .webtoon : value.flatMap(ReadingMode.init)
        }
        let own = UserDefaults.standard.string(forKey: "Reader.readingMode.\(manga.identifier)")
        if let mode = named(own) { return mode }
        return automatic(for: manga)
    }

    /// Sans choix fait à la main pour cette série.
    @MainActor
    static func automatic(for manga: AidokuRunner.Manga) -> ReadingMode {
        func named(_ value: String?) -> ReadingMode? {
            value == "scroll" ? .webtoon : value.flatMap(ReadingMode.init)
        }
        let own = UserDefaults.standard.string(forKey: "Reader.readingMode.\(manga.identifier)")
        if let format = ReaderComfort.format(for: manga) { return format }
        if own == nil || own == "default", let mode = named(UserDefaults.standard.string(forKey: "Reader.readingMode")) {
            return mode
        }
        switch manga.viewer {
            case .rightToLeft: return .rtl
            case .leftToRight: return .ltr
            case .vertical: return .vertical
            case .webtoon: return .webtoon
            case .unknown: break
        }
        guard CoreDataManager.shared.hasManga(mangaId: manga.identifier) else { return .rtl }
        return ReadingMode(rawValue: CoreDataManager.shared.getMangaSourceReadingMode(mangaId: manga.identifier)) ?? .rtl
    }
}
