//
//  UnreadTranslation.swift
//  Yomibulle
//
//  « Traduire les non lus » : une série ou plusieurs, en une fois.
//

import AidokuRunner
import UIKit

@MainActor
enum UnreadTranslation {
    /// Chapitres pas encore lus ni traduits, dans l'ordre de lecture.
    static func chapters(of manga: AidokuRunner.Manga) async -> [AidokuRunner.Chapter] {
        let history = await CoreDataManager.shared.getReadingHistory(mangaId: manga.identifier)
        var list = manga.chapters ?? []
        if list.isEmpty { list = await CoreDataManager.shared.getChapters(mangaId: manga.identifier).map { $0.toNew() } }
        let translator = ChapterTranslator.shared
        var seen: Set<Float> = []
        return list.reversed().filter { chapter in
            guard !chapter.locked, history[chapter.key]?.page != -1 else { return false }
            let id = ChapterTranslator.id(manga, chapter)
            guard translator.finished[id] == nil, translator.item(id) == nil else { return false }
            // un chapitre publié par plusieurs équipes n'est traduit qu'une fois
            return chapter.chapterNumber.map { $0 < 0 || seen.insert($0).inserted } ?? true
        }
    }

    static func ask(_ series: [AidokuRunner.Manga]) {
        Task {
            var work: [(manga: AidokuRunner.Manga, chapters: [AidokuRunner.Chapter])] = []
            for manga in series {
                let list = await chapters(of: manga)
                if !list.isEmpty { work.append((manga, list)) }
            }
            present(work)
        }
    }

    private static func present(_ work: [(manga: AidokuRunner.Manga, chapters: [AidokuRunner.Chapter])]) {
        guard let host = UIApplication.shared.appDelegate?.topViewController else { return }
        let count = work.map(\.chapters.count).reduce(0, +)
        guard count > 0 else {
            let alert = UIAlertController(title: "Rien à traduire", message: "Tous les chapitres non lus sont déjà traduits ou en attente.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            return host.present(alert, animated: true)
        }
        LaunchTranslationView.present(work)
    }
}
