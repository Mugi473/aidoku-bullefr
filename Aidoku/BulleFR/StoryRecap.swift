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
        read.suffix(3).filter { ChapterTranslator.shared.finished[ChapterTranslator.id(manga, $0)] != nil && StoryMemory.shared.entry(manga, $0) == nil }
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
    @State private var isWorking = false
    @State private var problem: String?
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
                        if isWorking {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("Résumé en cours…").foregroundStyle(.secondary)
                            }
                        } else if !missing.isEmpty {
                            Button(known.isEmpty ? "Faire le résumé" : "Compléter le résumé", systemImage: "text.append") { summarize(missing) }
                        } else {
                            Text("Aucun chapitre lu n'est encore traduit en entier.").foregroundStyle(.secondary)
                        }
                        if let problem { Text(problem).foregroundStyle(.orange) }
                    } footer: {
                        Text("Le rappel se base sur les chapitres lus et traduits par l'app. Il ne parle jamais de ceux que tu n'as pas finis.")
                    }
                }
            }
            .navigationTitle("Où j'en étais ?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
        }
        .interactiveDismissDisabled(isWorking)
    }

    private func summarize(_ chapters: [AidokuRunner.Chapter]) {
        isWorking = true
        problem = nil
        Task {
            defer { isWorking = false }
            let store = ReaderTemporaryPageStore()
            do {
                if TranslationEngine.shared.known.isEmpty { _ = try await TranslationEngine.shared.translators() }
                let model = QualityMode.model
                guard QualityMode.canThink(model) else { throw TranslationError(kind: "autre", message: QualityMode.need) }
                for chapter in chapters {
                    let jobs = await ChapterTranslator.jobs(manga, chapter, store: store)
                    var results: [Int: TranslationCenter.State] = [:]
                    for (index, job) in jobs.enumerated() { results[index] = await TranslationCenter.shared.prepare(job) }
                    _ = try await ChapterTranslator.shared.finish(manga, chapter, jobs, results, model: model, reviews: false, summarizes: true)
                }
            } catch {
                problem = (error as? TranslationError)?.message ?? "Le résumé n'a pas pu se faire. Réessaie."
            }
            await store.removeAll()
            if ReaderTranslationController.active == nil, !ChapterTranslator.shared.isRunning { TranslationCenter.shared.endSession() }
        }
    }
}
