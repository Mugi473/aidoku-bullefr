//
//  ChapterReviewView.swift
//  Yomibulle
//
//  « Relire la traduction » : corrections proposées pour un chapitre, acceptées ou non une par une.
//

import AidokuRunner
import SwiftUI

@MainActor
final class ChapterReview: ObservableObject {
    enum Phase: Equatable {
        case choosing
        case working(String)
        case ready
        case message(String)
    }

    @Published var phase = Phase.choosing
    /// Rien : le traducteur des réglages.
    @Published var model: String?
    @Published var fixes: [TranslationEngine.Fix] = []
    @Published var refused: Set<String> = []

    let manga: AidokuRunner.Manga
    let chapter: AidokuRunner.Chapter
    private let store = ReaderTemporaryPageStore()
    private var jobs: [TranslationCenter.Job] = []
    private var results: [Int: TranslationCenter.State] = [:]

    init(_ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter) {
        self.manga = manga
        self.chapter = chapter
    }

    var accepted: [TranslationEngine.Fix] { fixes.filter { !refused.contains($0.id) } }

    func start() async {
        phase = .working("Ouverture du chapitre…")
        do {
            if TranslationEngine.shared.known.isEmpty { _ = try await TranslationEngine.shared.translators() }
            let model = model ?? QualityMode.model
            guard QualityMode.canThink(model) else { return phase = .message("\(QualityMode.need)") }
            jobs = await ChapterTranslator.jobs(manga, chapter, store: store)
            let count = jobs.count
            results = await ChapterTranslator.states(jobs) { [weak self] in self?.phase = .working("Ouverture du chapitre, \($0) sur \(count)…") }
            phase = .working("Relecture par \(TranslationRelay.name(model))…")
            fixes = try await ChapterTranslator.shared.finish(manga, chapter, jobs, results, model: model, reviews: true, summarizes: false)
            guard !Task.isCancelled else { return }
            phase = fixes.isEmpty ? .message("Rien à corriger dans ce chapitre.") : .ready
            if fixes.isEmpty { QualityMode.didReview(ChapterTranslator.id(manga, chapter)) }
        } catch {
            phase = .message((error as? TranslationError)?.message ?? "La relecture n'a pas pu se faire. Réessaie.")
        }
    }

    func apply() async -> Bool {
        let groups = Dictionary(grouping: accepted, by: \.page)
        phase = .working("Correction de \(groups.count) page\(groups.count > 1 ? "s" : "")…")
        do {
            for (index, list) in groups {
                guard let place = jobs.firstIndex(where: { $0.index == index }), case .translated(let url) = results[place] else { continue }
                try await TranslationCenter.shared.apply(Dictionary(list.map { ($0.bubble, $0.after) }) { $1 }, to: jobs[place], at: url)
            }
            QualityMode.didReview(ChapterTranslator.id(manga, chapter))
            return true
        } catch {
            phase = .message((error as? TranslationError)?.message ?? "Les corrections n'ont pas pu être posées. Réessaie.")
            return false
        }
    }

    func close() {
        Task { await store.removeAll() }
        if ReaderTranslationController.active == nil, !ChapterTranslator.shared.isRunning { TranslationCenter.shared.endSession() }
    }
}

struct ChapterReviewView: View {
    @StateObject private var review: ChapterReview
    @Environment(\.dismiss) private var dismiss

    init(manga: AidokuRunner.Manga, chapter: AidokuRunner.Chapter) {
        _review = StateObject(wrappedValue: ChapterReview(manga, chapter))
    }

    static func present(_ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter) {
        UIApplication.shared.appDelegate?.topViewController?
            .present(UIHostingController(rootView: ChapterReviewView(manga: manga, chapter: chapter)), animated: true)
    }

    var body: some View {
        NavigationStack {
            Group {
                switch review.phase {
                    case .choosing: chooser
                    case .working(let text):
                        VStack(spacing: 14) {
                            ProgressView()
                            Text(text).foregroundStyle(.secondary)
                        }
                    case .message(let text):
                        Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary).padding(30)
                    case .ready: list
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Relecture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } }
                if review.phase == .ready {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Corriger (\(review.accepted.count))") {
                            Task { if await review.apply() { dismiss() } }
                        }
                        .disabled(review.accepted.isEmpty)
                    }
                }
            }
        }
        .onDisappear { review.close() }
    }

    private var chooser: some View {
        Form {
            Section {
                LaunchModelPicker(model: $review.model, needsThinking: true)
            } header: {
                Text(review.chapter.formattedTitle())
            } footer: {
                Text("L'IA relit tout le chapitre et propose ses corrections. Rien ne change sans ton accord.")
            }
            Section {
                Button { Task { await review.start() } } label: {
                    Text("Lancer la relecture").fontWeight(.semibold).frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var list: some View {
        List {
            Section {
                ForEach(review.fixes) { FixRow(fix: $0, isOn: binding($0.id)) }
            } header: {
                Text(review.chapter.formattedTitle())
            } footer: {
                Text("Décoche ce que tu préfères garder.")
            }
        }
    }

    private func binding(_ id: String) -> Binding<Bool> {
        Binding {
            !review.refused.contains(id)
        } set: {
            if $0 { review.refused.remove(id) } else { review.refused.insert(id) }
        }
    }
}

private struct FixRow: View {
    let fix: TranslationEngine.Fix
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 4) {
                Text(fix.reason.isEmpty ? "Page \(fix.page)" : "Page \(fix.page) · \(fix.reason)").font(.caption).foregroundStyle(.tint)
                Text(fix.before).strikethrough().foregroundStyle(.secondary)
                Text(fix.after)
                Text(fix.english).font(.footnote).foregroundStyle(.tertiary)
            }
        }
    }
}
