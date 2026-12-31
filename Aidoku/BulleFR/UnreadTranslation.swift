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
        let isSingle = work.count == 1
        var message = isSingle ? work[0].manga.title : "Dans \(work.count) séries."
        if let model = TranslationEngine.shared.known.isEmpty ? nil : QualityMode.model {
            message += "\nTraducteur : \(TranslationRelay.name(model))."
            if QualityMode.isPaid(model) { message += " Ce service est payant : ton plafond de dépense s'applique." }
        }
        let alert = UIAlertController(title: "\(count) chapitre\(count > 1 ? "s" : "") à traduire", message: message, preferredStyle: .alert)
        for limit in [5, 10] where work.contains(where: { $0.chapters.count > limit }) {
            alert.addAction(UIAlertAction(title: isSingle ? "Les \(limit) prochains" : "Les \(limit) prochains de chaque série", style: .default) { _ in
                start(work, limit: limit)
            })
        }
        alert.addAction(UIAlertAction(title: count > 1 ? "Tout traduire" : "Traduire", style: .default) { _ in start(work, limit: .max) })
        alert.addAction(UIAlertAction(title: "Annuler", style: .cancel))
        host.present(alert, animated: true)
    }

    static func start(_ work: [(manga: AidokuRunner.Manga, chapters: [AidokuRunner.Chapter])], limit: Int) {
        BackgroundTranslation.askForNotifications()
        for item in work { ChapterTranslator.shared.add(item.manga, Array(item.chapters.prefix(limit))) }
    }
}
