//
//  ChapterTranslator.swift
//  Yomibulle
//
//  « Traduire à l'avance » : prépare des chapitres entiers avant de les lire, tant que l'app reste ouverte.
//

import AidokuRunner
import SwiftUI
import UIKit

@MainActor
final class ChapterTranslator: ObservableObject {
    static let shared = ChapterTranslator()

    enum Phase: Equatable {
        case waiting
        case running
        case failed(String)
    }

    struct Item: Identifiable {
        let manga: AidokuRunner.Manga
        let chapter: AidokuRunner.Chapter
        var done = 0
        var total = 0
        var phase = Phase.waiting
        /// Demandé par l'app à la fin du chapitre d'avant : un échec ne dérange pas le lecteur.
        var isAutomatic = false
        /// Fabrique un CBZ français quand tout est traduit.
        var exports = false

        var id: String { ChapterTranslator.id(manga, chapter) }
        var progress: Double { total == 0 ? 0 : Double(done) / Double(total) }
    }

    @Published private(set) var items: [Item] = []
    /// Chapitres prêts, avec le nom des pages gardées.
    @Published private(set) var finished: [String: Set<String>] = [:]
    /// Chapitres finis avec les réglages actuels, depuis l'ouverture de l'app.
    private var checked: Set<String> = []
    /// Un chapitre préparé tout seul qui échoue n'est pas repris à chaque page tournée.
    private var failures: [String: Date] = [:]
    private var worker: Task<Void, Never>?
    /// CBZ prêts, proposés ensemble à la fin.
    private(set) var exported: [URL] = []
    private static let pagesAtOnce = 14
    /// Pas de feuille de partage pendant l'essai automatique.
    static var isTesting = false

    private static let file = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("chapitres-traduits.json")

    private init() {
        if let data = try? Data(contentsOf: Self.file) {
            finished = (try? JSONDecoder().decode([String: Set<String>].self, from: data)) ?? [:]
        }
    }

    nonisolated static func id(_ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter) -> String {
        id(source: manga.sourceKey, manga: manga.key, chapter: chapter.key)
    }

    nonisolated static func id(source: String, manga: String, chapter: String) -> String {
        ChapterIdentifier(sourceKey: source, mangaKey: manga, chapterKey: chapter).description
    }

    var isRunning: Bool { worker != nil }

    func item(_ id: String) -> Item? { items.first { $0.id == id } }

    func add(_ manga: AidokuRunner.Manga, _ chapters: [AidokuRunner.Chapter], exports: Bool = false) {
        let center = TranslationCenter.shared
        if center.blockingError != nil { center.retry(offline: center.isOffline) }
        for chapter in chapters {
            let id = Self.id(manga, chapter)
            if let index = items.firstIndex(where: { $0.id == id }) {
                if case .failed = items[index].phase { items[index].phase = .waiting }
                items[index].exports = items[index].exports || exports
                items[index].isAutomatic = false
            } else {
                items.append(Item(manga: manga, chapter: chapter, exports: exports))
            }
        }
        start()
    }

    /// Sans demande de sa part : le chapitre en cours de lecture en entier, puis le suivant.
    func prepare(_ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter, isCurrent: Bool = false) {
        let id = Self.id(manga, chapter)
        guard
            canPrepare, TranslationCenter.shared.blockingError == nil, item(id) == nil,
            // le chapitre lu est vérifié une fois, au cas où les réglages ont changé depuis
            isCurrent ? !checked.contains(id) : finished[id] == nil,
            (failures[id] ?? .distantPast).timeIntervalSinceNow < -60
        else { return }
        let new = Item(manga: manga, chapter: chapter, isAutomatic: true)
        if isCurrent, let index = items.firstIndex(where: { $0.phase == .waiting }) {
            items.insert(new, at: index)
        } else {
            items.append(new)
        }
        start()
    }

    /// Un service payant attend l'accord donné dans les réglages.
    var canPrepare: Bool {
        let engine = TranslationEngine.shared
        let model = TranslationRelay.ahead ?? engine.selected
        // l'offre gratuite de Gemini suffit pour préparer un chapitre
        let isPaid = !model.isEmpty && !model.hasPrefix("gemini") && engine.known.first { $0.id == model }?.isPaid ?? true
        return !isPaid || TranslationRelay.preparesNextWhenPaid
    }

    func isReady(_ id: String) -> Bool { checked.contains(id) }

    /// Changement de chapitre ou de série : ce qui était préparé tout seul et ne sert plus s'arrête.
    func keepAutomatic(_ ids: Set<String>) {
        for item in items where item.isAutomatic && !ids.contains(item.id) { remove(item.id) }
    }

    /// Réglages modifiés : les chapitres sont à revoir.
    func recheck() { checked = [] }

    func remove(_ id: String) {
        guard let item = item(id) else { return }
        items.removeAll { $0.id == id }
        if item.phase == .running { TranslationCenter.shared.cancelAhead() }
    }

    func removeAll() {
        items = []
        TranslationCenter.shared.cancelAhead()
    }

    /// Des pages ont été effacées pour faire de la place : leurs chapitres ne sont plus prêts.
    func forget(_ files: Set<String>) {
        guard !files.isEmpty else { return }
        let kept = finished.filter { $0.value.isDisjoint(with: files) }
        guard kept.count != finished.count else { return }
        checked = checked.filter { kept[$0] != nil }
        finished = kept
        save()
    }

    func forgetAll() {
        checked = []
        finished = [:]
        save()
    }

    private func save() {
        try? JSONEncoder().encode(finished).write(to: Self.file, options: .atomic)
    }

    private func update(_ id: String, _ change: (inout Item) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }

    /// Un chapitre préparé tout seul disparaît de la liste au lieu d'afficher une erreur.
    private func dropAutomatic(_ id: String) {
        guard let item = item(id), item.isAutomatic, case .failed = item.phase else { return }
        failures[id] = Date()
        items.removeAll { $0.id == id }
    }

    private func start() {
        guard worker == nil, items.contains(where: { $0.phase == .waiting }) else { return }
        // un écran qui s'éteint mettrait l'app en pause
        UIApplication.shared.isIdleTimerDisabled = true
        worker = Task {
            while let item = items.first(where: { $0.phase == .waiting }) {
                await translate(item)
                dropAutomatic(item.id)
            }
            worker = nil
            ReaderComfort.updateScreen()
            shareExports()
            if ReaderTranslationController.active == nil { TranslationCenter.shared.endSession() }
        }
    }

    private func translate(_ item: Item) async {
        let id = item.id
        update(id) { $0.phase = .running }
        let store = ReaderTemporaryPageStore()
        defer { Task { await store.removeAll() } }
        let pages = await ReaderPagedViewModel(
            source: await SourceManager.shared.source(for: item.manga.sourceKey),
            manga: item.manga,
            temporaryPageStore: store
        )
        .preload(chapter: item.chapter)
        .filter { $0.type == .imagePage && !$0.isTextPage }
        guard !pages.isEmpty else {
            return update(id) { $0.phase = .failed("Aucune page trouvée. Vérifie la connexion ou télécharge le chapitre.") }
        }
        update(id) { $0.total = pages.count }

        let center = TranslationCenter.shared
        let mode = ReadingMode.expected(for: item.manga).translationMode
        let jobs = pages.indices.compactMap { index in
            TranslationCenter.Job.make(
                pages[index],
                in: pages,
                at: index + 1,
                series: item.manga.title,
                chapter: item.chapter.translationName,
                mode: mode,
                store: store
            )
        }
        var results: [Int: TranslationCenter.State] = [:]
        var attempts = 0
        while results.count < jobs.count {
            var hasChanged = false
            var failure: TranslationError?
            // plusieurs pages demandées en même temps : le traducteur les reçoit par groupes
            await withTaskGroup(of: (Int, TranslationCenter.State?).self) { group in
                var waiting = jobs.indices.filter { results[$0] == nil }[...]
                func ask() {
                    guard let index = waiting.popFirst() else { return }
                    let job = jobs[index]
                    group.addTask { @MainActor in
                        // en arrière-plan, iOS arrête le moteur : on attend le retour dans l'app
                        while UIApplication.shared.applicationState != .active {
                            try? await Task.sleep(nanoseconds: 1_000_000_000)
                        }
                        return (index, await center.prepare(job))
                    }
                }
                for _ in 0..<Self.pagesAtOnce { ask() }
                for await (index, state) in group {
                    switch state {
                        case .translated, .empty:
                            results[index] = state
                            attempts = 0
                        case .failed(let error) where error.kind == "page": results[index] = state
                        case .failed(let error): failure = error
                        case nil, .waiting, .running: hasChanged = true
                    }
                    update(id) { $0.done = results.count }
                    if self.item(id) != nil, failure == nil, !hasChanged { ask() }
                }
            }
            guard self.item(id) != nil else { return }
            if hasChanged {
                // réglages modifiés : le chapitre repart du début, les pages déjà bonnes sont reprises aussitôt
                results = [:]
                await Task.yield()
            } else if let failure {
                attempts += 1
                guard failure.kind == "moteur" || failure.kind == "occupe", attempts < 4 else {
                    return update(id) { $0.phase = .failed(failure.message) }
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if center.blockingError != nil { center.retry(offline: center.isOffline) }
            }
        }
        var files: Set<String> = []
        var missing = 0
        for state in results.values {
            switch state {
                case .translated(let url): files.insert(url.lastPathComponent)
                case .failed: missing += 1
                default: break
            }
        }
        guard missing == 0 else {
            return update(id) { $0.phase = .failed(missing == 1 ? "Une page n'a pas pu être chargée." : "\(missing) pages n'ont pas pu être chargées.") }
        }
        finished[id] = files
        checked.insert(id)
        save()
        if self.item(id)?.exports == true {
            do {
                exported.append(try await ChapterExport.write(
                    series: item.manga.title,
                    chapter: item.chapter,
                    pages: jobs.indices.map { index in
                        if case .translated(let url) = results[index] { return .translated(url) }
                        return .original(jobs[index].load)
                    }
                ))
            } catch {
                LogManager.logger.error("Export CBZ : \(error)")
                return update(id) { $0.phase = .failed("Le CBZ n'a pas pu être créé. Vérifie la place libre.") }
            }
        }
        items.removeAll { $0.id == id }
    }
}

extension ChapterTranslator {
    private func shareExports() {
        let files = exported.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !files.isEmpty, !Self.isTesting, let host = UIApplication.shared.appDelegate?.topViewController else { return }
        exported = []
        let sheet = UIActivityViewController(activityItems: files, applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = host.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.midY, width: 0, height: 0)
        sheet.popoverPresentationController?.permittedArrowDirections = []
        host.present(sheet, animated: true)
    }
}

/// Petit repère au bout de la ligne d'un chapitre.
struct ChapterTranslationBadge: View {
    let id: String
    @ObservedObject private var translator = ChapterTranslator.shared

    var body: some View {
        if let item = translator.item(id) {
            HStack(spacing: 4) {
                switch item.phase {
                    case .waiting:
                        Image(systemName: "character.bubble").foregroundStyle(.tertiary)
                    case .running:
                        if item.total > 0 {
                            Text("\(item.done)/\(item.total)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Image(systemName: "character.bubble").foregroundStyle(.tint)
                    case .failed:
                        Image(systemName: "exclamationmark.bubble").foregroundStyle(.orange)
                }
            }
            .imageScale(.small)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Traduction à l'avance, \(item.done) sur \(item.total)")
        } else if translator.finished[id] != nil {
            Image(systemName: "character.bubble.fill")
                .imageScale(.small)
                .foregroundStyle(.tertiary)
                .accessibilityLabel("Chapitre traduit à l'avance")
        }
    }
}

/// Entrée du menu d'un chapitre.
struct ChapterTranslationButton: View {
    let manga: AidokuRunner.Manga
    let chapter: AidokuRunner.Chapter
    private var translator: ChapterTranslator { .shared }

    var body: some View {
        let id = ChapterTranslator.id(manga, chapter)
        let item = translator.item(id)
        if let item, item.phase == .waiting || item.phase == .running {
            Button { translator.remove(id) } label: {
                Label("Arrêter la traduction", systemImage: "stop.circle")
            }
        } else {
            Button { translator.add(manga, [chapter]) } label: {
                Label(item == nil ? "Traduire à l'avance" : "Reprendre la traduction", systemImage: "character.bubble")
            }
            Button { translator.add(manga, [chapter], exports: true) } label: {
                Label("Exporter en français (CBZ)", systemImage: "square.and.arrow.up")
            }
        }
    }
}

/// Avancement de tous les chapitres, dans les réglages de traduction.
struct ChapterTranslationSection: View {
    @ObservedObject private var translator = ChapterTranslator.shared

    var body: some View {
        if !translator.items.isEmpty {
            Section {
                ForEach(translator.items) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.manga.title).lineLimit(1)
                        Text(item.chapter.formattedTitle()).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        switch item.phase {
                            case .waiting: Text("En attente").font(.footnote).foregroundStyle(.secondary)
                            case .running:
                                ProgressView(value: item.progress)
                                Text("\(item.done) sur \(item.total)").font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                            case .failed(let message):
                                Text(message).font(.footnote).foregroundStyle(.orange)
                                Button("Reprendre") { translator.add(item.manga, [item.chapter]) }.buttonStyle(.borderless)
                        }
                    }
                    .swipeActions {
                        Button("Arrêter", role: .destructive) { translator.remove(item.id) }
                    }
                }
                Button("Tout arrêter", role: .destructive) { translator.removeAll() }
            } header: {
                Text("Traduction à l'avance")
            } footer: {
                Text("Garde l'app ouverte à l'écran : iOS met la traduction en pause dès que tu la quittes, et elle reprend à ton retour.")
            }
        }
    }
}
