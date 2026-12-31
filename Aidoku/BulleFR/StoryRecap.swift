//
//  StoryRecap.swift
//  Yomibulle
//
//  « Où j'en étais ? » : rappel de l'histoire, limité aux chapitres déjà lus.
//

import AidokuRunner
import SwiftUI

@MainActor
enum StoryRecap {
    typealias History = [String: (page: Int, date: Int)]
    /// Une pause plus courte n'a pas besoin de rappel.
    static let pause = 14

    /// Chapitres lus en entier, du plus ancien au plus récent. `chapters` va du plus récent au plus ancien.
    static func read(_ chapters: [AidokuRunner.Chapter], _ history: History) -> [AidokuRunner.Chapter] {
        chapters.filter { history[$0.key]?.page == -1 }.reversed()
    }

    static func days(since history: History) -> Int? {
        guard let last = history.values.map(\.date).max(), last > 0 else { return nil }
        return Calendar.current.dateComponents([.day], from: Date(timeIntervalSince1970: Double(last)), to: Date()).day
    }

    /// Derniers chapitres lus et traduits, sans résumé pour l'instant.
    static func missing(_ manga: AidokuRunner.Manga, _ read: [AidokuRunner.Chapter]) -> [AidokuRunner.Chapter] {
        // un résumé raconte aussi tout ce qui précède : seuls les chapitres lus depuis comptent
        var list: [AidokuRunner.Chapter] = []
        for chapter in read.suffix(3) {
            if StoryMemory.shared.entry(manga, chapter) != nil {
                list = []
            } else if ChapterTranslator.shared.finished[ChapterTranslator.id(manga, chapter)] != nil {
                list.append(chapter)
            }
        }
        return list
    }

    static func text(_ days: Int) -> String {
        switch days {
            case ..<14: "il y a \(days) jour\(days > 1 ? "s" : "")"
            case ..<60: "il y a \(days / 7) semaines"
            case ..<730: "il y a \(days / 30) mois"
            default: "il y a \(days / 365) ans"
        }
    }

    static func present(_ manga: AidokuRunner.Manga, _ chapters: [AidokuRunner.Chapter], _ history: History) {
        let view = StoryRecapView(manga: manga, read: read(chapters, history), days: days(since: history))
        UIApplication.shared.appDelegate?.topViewController?.present(UIHostingController(rootView: view), animated: true)
    }
}

/// Ligne de la fiche, après une longue pause.
struct StoryRecapRow: View {
    let manga: AidokuRunner.Manga
    let chapters: [AidokuRunner.Chapter]
    let history: StoryRecap.History
    @ObservedObject private var memory = StoryMemory.shared

    var body: some View {
        let read = StoryRecap.read(chapters, history)
        if let days = StoryRecap.days(since: history), days >= StoryRecap.pause,
           read.contains(where: { memory.entry(manga, $0) != nil }) || !StoryRecap.missing(manga, read).isEmpty {
            Button { StoryRecap.present(manga, chapters, history) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Où j'en étais ?").fontWeight(.medium)
                        Text("Dernière lecture \(StoryRecap.text(days))").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            .listRowInsets(.zero)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }
}

struct StoryRecapView: View {
    let manga: AidokuRunner.Manga
    /// Chapitres lus, du plus ancien au plus récent.
    let read: [AidokuRunner.Chapter]
    let days: Int?

    @ObservedObject private var memory = StoryMemory.shared
    @ObservedObject private var worker = StoryRecapWorker.shared
    @State private var model: String?
    @Environment(\.dismiss) private var dismiss

    private var known: [(chapter: AidokuRunner.Chapter, entry: StoryMemory.Entry)] {
        read.reversed().compactMap { chapter in memory.entry(manga, chapter).map { (chapter, $0) } }
    }

    var body: some View {
        let known = known, missing = StoryRecap.missing(manga, read)
        NavigationStack {
            List {
                if let latest = known.first {
                    Section {
                        Text(latest.entry.story).textSelection(.enabled)
                    } header: {
                        Text("L'histoire jusqu'ici")
                    } footer: {
                        Text("Jusqu'à : \(latest.chapter.formattedTitle())." + (days.map { " Dernière lecture \(StoryRecap.text($0))." } ?? ""))
                    }
                    Section("Derniers chapitres lus") {
                        ForEach(known.prefix(5), id: \.chapter.key) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.chapter.formattedTitle()).font(.subheadline.weight(.medium))
                                Text(item.entry.chapter).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if known.isEmpty || !missing.isEmpty {
                    Section {
                        if let step = worker.steps[manga.identifier.description] {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text(step).foregroundStyle(.secondary)
                            }
                            Text("Tu peux fermer cette fenêtre : le résumé continue.").font(.footnote).foregroundStyle(.secondary)
                        } else if !missing.isEmpty {
                            LaunchModelPicker(model: $model, needsThinking: true)
                            Button(known.isEmpty ? "Faire le résumé" : "Compléter le résumé", systemImage: "text.append") {
                                worker.start(manga, missing, model: model)
                            }
                        } else {
                            Text("Aucun chapitre lu n'est encore traduit en entier.").foregroundStyle(.secondary)
                        }
                        if let problem = worker.problems[manga.identifier.description] { Text(problem).foregroundStyle(.orange) }
                    } footer: {
                        Text("Le rappel se base sur les chapitres lus et traduits par l'app. Il ne parle jamais de ceux que tu n'as pas finis.")
                    }
                }
            }
            .navigationTitle("Où j'en étais ?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
        }
    }
}

/// Le résumé se fait en dehors de la fenêtre : la fermer ne l'arrête pas.
@MainActor
final class StoryRecapWorker: ObservableObject {
    static let shared = StoryRecapWorker()

    /// Travail en cours et dernier échec, par série.
    @Published private(set) var steps: [String: String] = [:]
    @Published private(set) var problems: [String: String] = [:]

    func start(_ manga: AidokuRunner.Manga, _ chapters: [AidokuRunner.Chapter], model: String?) {
        let id = manga.identifier.description
        guard steps[id] == nil, let last = chapters.last else { return }
        steps[id] = "Lecture des dialogues…"
        problems[id] = nil
        Task {
            defer { steps[id] = nil }
            let store = ReaderTemporaryPageStore()
            do {
                let engine = TranslationEngine.shared
                engine.keepAlive()
                if engine.known.isEmpty { _ = try await engine.translators() }
                let model = model ?? QualityMode.model
                guard QualityMode.canThink(model) else { throw TranslationError(kind: "autre", message: QualityMode.need) }
                // tous les chapitres en une seule demande
                var pages: [(index: Int, bubbles: String)] = []
                for chapter in chapters {
                    let new: [String]
                    if let kept = await kept(manga, chapter) { new = kept } else { new = await opened(manga, chapter, store, id) }
                    for bubbles in new { pages.append((pages.count + 1, bubbles)) }
                }
                guard !pages.isEmpty else { throw TranslationError(kind: "page", message: "Les dialogues de ces chapitres ne sont plus gardés.") }
                steps[id] = "Résumé par \(TranslationRelay.name(model))…"
                let result = try await engine.finish(
                    series: manga.title, chapter: last.translationName, pages: pages, model: model, reviews: false, summarizes: true
                )
                guard let story = result.story else { throw TranslationError(kind: "autre", message: "Ces chapitres n'ont pas de dialogue à résumer.") }
                StoryMemory.shared.save(story, manga, last)
            } catch {
                problems[id] = (error as? TranslationError)?.message ?? "Le résumé n'a pas pu se faire. Réessaie."
            }
            await store.removeAll()
            if ReaderTranslationController.active == nil, !ChapterTranslator.shared.isRunning { TranslationCenter.shared.endSession() }
        }
    }

    /// Dialogues déjà sur l'appareil : rien à télécharger.
    private func kept(_ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter) async -> [String]? {
        guard let files = ChapterVersions.shared.files(manga.title, chapter.translationName, best: [QualityMode.model]) else { return nil }
        let store = TranslationCenter.shared.store
        var list: [String] = []
        for item in files {
            if let bubbles = await store.bubbles(named: item.file) { list.append(bubbles) } else if await !store.isEmpty(named: item.file) { return nil }
        }
        return list
    }

    private func opened(
        _ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter, _ store: ReaderTemporaryPageStore, _ id: String
    ) async -> [String] {
        let jobs = await ChapterTranslator.jobs(manga, chapter, store: store), count = jobs.count
        let results = await ChapterTranslator.states(jobs) { [weak self] in self?.steps[id] = "Ouverture des pages, \($0) sur \(count)…" }
        var list: [String] = []
        for index in jobs.indices {
            guard case .translated(let url) = results[index], let bubbles = await TranslationCenter.shared.store.bubbles(beside: url) else { continue }
            list.append(bubbles)
        }
        return list
    }
}
