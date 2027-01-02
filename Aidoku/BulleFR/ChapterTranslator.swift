//
//  ChapterTranslator.swift
//  Yomibulle
//
//  « Traduire à l'avance » : prépare des chapitres entiers avant de les lire.
//

import AidokuRunner
import Combine
import SwiftUI
import UIKit

@MainActor
final class ChapterTranslator: ObservableObject {
    static let shared = ChapterTranslator()

    enum Phase: Equatable {
        case waiting
        case running
        /// Confié au PC, qui finit seul.
        case away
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
        /// Ce qui se passe après la dernière page.
        var step: String?
        /// Fabrique un CBZ français quand tout est traduit.
        var exports = false
        /// Traducteur choisi pour ce chapitre. Rien : celui des réglages.
        var model: String?
        /// Le PC n'a pas pu tout faire : l'app finit elle-même.
        var staysHere = false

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
    /// Chapitre ouvert dans le lecteur : il passe avant tous les autres.
    private var reading: String?
    private var worker: Task<Void, Never>?
    /// CBZ prêts, proposés ensemble à la fin.
    private(set) var exported: [URL] = []
    /// Chapitres demandés et finis depuis le début de ce travail, pour la notification.
    private var delivered: [(series: String, chapter: String)] = []
    /// Pourquoi la relecture ou la mémoire n'ont pas marché. La traduction, elle, est bonne.
    @Published private(set) var notice: String?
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

    /// Le PC travaille seul : l'écran peut s'éteindre.
    var needsScreen: Bool { isRunning && items.contains { $0.phase == .waiting || $0.phase == .running } }

    /// Chapitres confiés au PC avant que l'app soit fermée.
    func resume() {
        for entry in PCQueue.shared.entries where item(entry.chapterID) == nil {
            var item = Item(manga: entry.manga, chapter: entry.chapter, exports: entry.exports, model: entry.asked)
            item.total = entry.total
            item.done = entry.pages.values.filter { $0.file != nil }.count
            if entry.isSent { item.phase = .away }
            items.append(item)
        }
        start()
    }

    /// Travail demandé par toi et pas encore fini, pour la tâche d'iOS.
    var requestedTitle: String? {
        let list = items.filter { item in
            if case .failed = item.phase { return false }
            return !item.isAutomatic
        }
        guard isRunning, let first = list.first else { return nil }
        return list.count == 1 ? first.manga.title : "\(list.count) chapitres"
    }

    /// Essai automatique : comme si l'app avait été fermée, sans rien dire au PC.
    func forgetItems() { items = [] }

    func item(_ id: String) -> Item? { items.first { $0.id == id } }

    func add(_ manga: AidokuRunner.Manga, _ chapters: [AidokuRunner.Chapter], exports: Bool = false, model: String? = nil) {
        let center = TranslationCenter.shared
        if center.blockingError != nil { center.retry(offline: center.isOffline) }
        for chapter in chapters {
            let id = Self.id(manga, chapter)
            if let index = items.firstIndex(where: { $0.id == id }) {
                if case .failed = items[index].phase { items[index].phase = .waiting }
                items[index].exports = items[index].exports || exports
                if exports { PCQueue.shared.setExports(id) }
                items[index].isAutomatic = false
                if items[index].phase == .waiting { items[index].model = model }
            } else {
                items.append(Item(manga: manga, chapter: chapter, exports: exports, model: model))
            }
        }
        makeWay()
        start()
        if isRunning { BackgroundTranslation.begin(chapters.count == 1 ? manga.title : "\(items.count) chapitres") }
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
        makeWay()
        start()
    }

    /// Chapitre ouvert dans le lecteur. Rien : le lecteur est fermé.
    func read(_ id: String?) {
        guard reading != id else { return }
        reading = id
        makeWay()
    }

    /// Le chapitre ouvert, puis ceux que tu demandes, puis ce que l'app prépare toute seule.
    private func rank(_ item: Item) -> Int { item.id == reading ? 0 : item.isAutomatic ? 2 : 1 }

    private var nextItem: Item? { items.filter { $0.phase == .waiting }.min { rank($0) < rank($1) } }

    /// Un chapitre préparé tout seul laisse sa place, puis reprend plus tard avec ses pages déjà faites.
    private func makeWay() {
        guard
            let index = items.firstIndex(where: { $0.phase == .running && $0.isAutomatic }),
            let next = nextItem, rank(next) < rank(items[index])
        else { return }
        items[index].phase = .waiting
        TranslationCenter.shared.cancelAhead()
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

    /// Traducteur coupé pour une série : ce que l'app préparait toute seule s'arrête.
    func stopAutomatic(_ manga: AidokuRunner.Manga) {
        for item in items where item.isAutomatic && item.manga.identifier == manga.identifier { remove(item.id) }
    }

    /// Réglages modifiés : les chapitres sont à revoir.
    func recheck() { checked = [] }

    func remove(_ id: String) {
        guard let item = item(id) else { return }
        items.removeAll { $0.id == id }
        if item.phase == .running { TranslationCenter.shared.cancelAhead() }
        Task { await PCQueue.shared.drop(id) }
    }

    func removeAll() {
        let ids = PCQueue.shared.entries.map(\.chapterID)
        items = []
        Task { for id in ids { await PCQueue.shared.drop(id) } }
        TranslationCenter.shared.cancelAhead()
    }

    /// Des pages ont été effacées pour faire de la place : leurs chapitres ne sont plus prêts.
    func forget(_ files: Set<String>) {
        guard !files.isEmpty else { return }
        ChapterVersions.shared.forget(files)
        let kept = finished.filter { $0.value.isDisjoint(with: files) }
        guard kept.count != finished.count else { return }
        checked = checked.filter { kept[$0] != nil }
        finished = kept
        save()
    }

    /// Traductions supprimées à la main. Un chapitre reste prêt si un autre traducteur l'a fait en entier.
    func didErase(_ names: Set<String>, _ target: TranslationEraser.Target) {
        let whole = ChapterVersions.shared.files(target.series, target.chapter, best: [])
        for (id, files) in finished where id == target.id || !files.isDisjoint(with: names) {
            checked.remove(id)
            if id == target.id || target.id == nil { QualityMode.forgetReview(id) }
            finished[id] = whole.map { Set($0.map(\.file)) }
        }
        save()
    }

    func forgetAll() {
        checked = []
        finished = [:]
        QualityMode.forgetReviews()
        ChapterVersions.shared.forgetAll()
        save()
    }

    /// Traduit à l'avance ou pendant la lecture, par n'importe quel traducteur.
    func isTranslated(_ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter) -> Bool {
        finished[Self.id(manga, chapter)] != nil || !ChapterVersions.shared.list(manga.title, chapter.translationName).isEmpty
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
        guard worker == nil, items.contains(where: { $0.phase == .waiting || $0.phase == .away }) else { return }
        delivered = []
        notice = nil
        worker = Task {
            var silences = 0
            while true {
                if let item = nextItem {
                    // un écran qui s'éteint mettrait l'app en pause
                    UIApplication.shared.isIdleTimerDisabled = true
                    await translate(item)
                    if !item.isAutomatic, finished[item.id] != nil, self.item(item.id) == nil {
                        delivered.append((item.manga.title, item.chapter.formattedTitle()))
                    }
                    dropAutomatic(item.id)
                    continue
                }
                guard items.contains(where: { $0.phase == .away }) else { break }
                ReaderComfort.updateScreen()
                // le PC continue de son côté : l'app regardera de nouveau à sa prochaine ouverture
                silences = await followPC() ? 0 : silences + 1
                if silences > 4 { break }
                try? await Task.sleep(nanoseconds: silences == 0 ? 1_500_000_000 : 8_000_000_000)
            }
            worker = nil
            ReaderComfort.updateScreen()
            BackgroundTranslation.notify(delivered, failures: items.filter { if case .failed = $0.phase { !$0.isAutomatic } else { false } }.count)
            BackgroundTranslation.end()
            shareExports()
            if ReaderTranslationController.active == nil { TranslationCenter.shared.endSession() }
        }
    }

    /// Confie le chapitre au PC quand il sait le finir seul. Faux : l'app le fait elle-même.
    private func entrust(_ item: Item, _ jobs: [TranslationCenter.Job]) async -> Bool {
        let model = TranslationCenter.shared.aheadModel(item.model)
        guard !item.isAutomatic, !item.staysHere, model.hasPrefix("pc:"), await PCQueue.shared.isReady() else { return false }
        update(item.id) { $0.step = "Envoi au PC…" }
        do {
            let result = try await PCQueue.shared.send(
                item.manga, item.chapter, asked: item.model, model: model, exports: item.exports, jobs: jobs,
                isWanted: { self.item(item.id) != nil },
                progress: { sent in
                    self.update(item.id) { $0.step = "Envoi au PC, \(sent)/\(jobs.count)" }
                    self.reportProgress(item)
                }
            )
            update(item.id) { $0.step = nil }
            switch result {
                case .sent:
                    update(item.id) { $0.phase = .away }
                    return true
                case .notNeeded: return false
                case .stopped: return true
            }
        } catch {
            LogManager.logger.error("Envoi au PC : \(error)")
            update(item.id) { $0.step = nil }
            PCQueue.shared.forgetStatus()
            await PCQueue.shared.drop(item.id)
            return false
        }
    }

    /// Reprend ce que le PC a fini. Faux s'il ne répond pas.
    private func followPC() async -> Bool {
        let news: [PCQueue.News]
        do {
            news = try await PCQueue.shared.collect { BackgroundTranslation.pageDone() }
        } catch {
            for item in items where item.phase == .away { update(item.id) { $0.step = "Le PC continue. Les pages arriveront dès qu'il sera joignable." } }
            return false
        }
        for state in news {
            let id = state.entry.chapterID
            guard let item = item(id), item.phase == .away else { continue }
            let text = state.step?.isEmpty == false ? state.step! : "\(state.done) sur \(state.entry.total)"
            update(id) {
                $0.done = state.done
                $0.total = state.entry.total
                $0.step = "Sur ton PC, \(text)"
            }
            if state.isMissing {
                await PCQueue.shared.drop(id)
                update(id) {
                    $0.step = nil
                    $0.phase = .failed("Le PC n'a plus ce chapitre.")
                }
            } else if state.hasFailures {
                // les pages déjà faites sont gardées : l'app ne reprend que les autres
                await PCQueue.shared.drop(id)
                update(id) {
                    $0.step = nil
                    $0.staysHere = true
                    $0.phase = .waiting
                }
            } else if state.isFinished {
                await complete(item, state)
            }
        }
        reportAway()
        return true
    }

    private func complete(_ item: Item, _ state: PCQueue.News) async {
        let id = item.id, entry = state.entry
        finished[id] = Set(entry.pages.values.compactMap(\.file))
        checked.insert(id)
        save()
        if let notice = state.notice, !notice.isEmpty { self.notice = notice }
        // relecture par un autre traducteur que le PC, ou CBZ : il faut les pages d'origine
        let needsPolish = !entry.reviews && !entry.summarizes && state.notice?.isEmpty ?? true
        if needsPolish || item.exports {
            let store = ReaderTemporaryPageStore()
            defer { Task { await store.removeAll() } }
            let jobs = await Self.jobs(item.manga, item.chapter, store: store)
            var results: [Int: TranslationCenter.State] = [:]
            for index in jobs.indices {
                guard let file = entry.pages[jobs[index].index]?.file else { continue }
                results[index] = await TranslationCenter.shared.store.isEmpty(named: file)
                    ? .empty : .translated(await TranslationCenter.shared.store.url(named: file))
            }
            if needsPolish { await polish(item, jobs, results) }
            guard self.item(id) != nil, await export(id, jobs, results) else { return await PCQueue.shared.drop(id) }
        }
        await PCQueue.shared.drop(id)
        if self.item(id) != nil { delivered.append((item.manga.title, item.chapter.formattedTitle())) }
        items.removeAll { $0.id == id }
    }

    private func reportAway() {
        let list = items.filter { $0.phase == .away }
        let all = Double(list.count + delivered.count)
        guard let first = list.first, all > 0 else { return }
        let done = Double(delivered.count) + list.reduce(0) { $0 + $1.progress * 0.95 }
        BackgroundTranslation.update(
            done: done / all, step: 0.9 / Double(max(1, first.total)) / all,
            title: "\(first.manga.title), \(first.step ?? "sur ton PC")" + (list.count > 1 ? " · encore \(list.count - 1) après" : "")
        )
    }

    /// Fabrique le CBZ demandé. Faux en cas d'échec.
    private func export(_ id: String, _ jobs: [TranslationCenter.Job], _ results: [Int: TranslationCenter.State]) async -> Bool {
        guard let item = item(id), item.exports else { return true }
        do {
            exported.append(try await ChapterExport.write(
                series: item.manga.title,
                chapter: item.chapter,
                pages: jobs.indices.map { index in
                    if case .translated(let url) = results[index] { return .translated(url) }
                    return .original(jobs[index].load)
                }
            ))
            return true
        } catch {
            LogManager.logger.error("Export CBZ : \(error)")
            update(id) { $0.phase = .failed("Le CBZ n'a pas pu être créé. Vérifie la place libre.") }
            return false
        }
    }

    private func translate(_ item: Item) async {
        let id = item.id
        update(id) { $0.phase = .running }
        let store = ReaderTemporaryPageStore()
        defer { Task { await store.removeAll() } }
        let jobs = await Self.jobs(item.manga, item.chapter, store: store).map { job in
            var job = job
            job.isQuality = !item.isAutomatic
            job.model = item.model
            return job
        }
        guard !jobs.isEmpty else {
            return update(id) { $0.phase = .failed("Aucune page trouvée. Vérifie la connexion ou télécharge le chapitre.") }
        }
        update(id) { $0.total = jobs.count }
        if await entrust(item, jobs) { return }

        let center = TranslationCenter.shared
        var results: [Int: TranslationCenter.State] = [:]
        var attempts = 0
        while results.count < jobs.count {
            // retiré de la liste, ou place laissée à un autre chapitre
            guard self.item(id)?.phase == .running else { return }
            var hasChanged = false
            var failure: TranslationError?
            // plusieurs pages demandées en même temps : le traducteur les reçoit par groupes
            await withTaskGroup(of: (Int, TranslationCenter.State?).self) { group in
                var waiting = jobs.indices.filter { results[$0] == nil }[...]
                func ask() {
                    guard let index = waiting.popFirst() else { return }
                    let job = jobs[index]
                    group.addTask { @MainActor in
                        // en arrière-plan sans accord d'iOS, le moteur s'arrête : on attend le retour dans l'app
                        await BackgroundTranslation.waitUntilAllowed()
                        guard self.item(id)?.phase == .running else { return (index, nil) }
                        return (index, await center.prepare(job))
                    }
                }
                for _ in 0..<Self.pagesAtOnce { ask() }
                for await (index, state) in group {
                    switch state {
                        case .translated, .empty:
                            results[index] = state
                            attempts = 0
                            BackgroundTranslation.pageDone()
                        case .failed(let error) where error.kind == "page" && UIApplication.shared.applicationState == .active: results[index] = state
                        case .failed(let error): failure = error
                        case nil, .waiting, .running: hasChanged = true
                    }
                    update(id) { $0.done = results.count }
                    reportProgress(item)
                    if self.item(id)?.phase == .running, failure == nil, !hasChanged { ask() }
                }
            }
            guard self.item(id)?.phase == .running else { return }
            if hasChanged {
                // réglages modifiés : le chapitre repart du début, les pages déjà bonnes sont reprises aussitôt
                results = [:]
                await Task.yield()
            } else if let failure {
                attempts += 1
                if UIApplication.shared.applicationState != .active, attempts >= 2 {
                    // loin de l'écran, réseau et moteur peuvent manquer : rien n'est perdu, la suite attend le retour
                    await BackgroundTranslation.waitForReturn()
                    attempts = 0
                    if center.blockingError != nil { center.retry(offline: center.isOffline) }
                    continue
                }
                guard failure.kind == "moteur" || failure.kind == "occupe" || UIApplication.shared.applicationState != .active, attempts < 4 else {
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
        if self.item(id)?.isAutomatic == false { await polish(item, jobs, results) }
        guard await export(id, jobs, results) else { return }
        items.removeAll { $0.id == id }
    }
}

extension ChapterTranslator {
    /// Pages d'un chapitre, prêtes à être demandées.
    static func jobs(_ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter, store: ReaderTemporaryPageStore) async -> [TranslationCenter.Job] {
        let pages = await ReaderPagedViewModel(
            source: await SourceManager.shared.source(for: manga.sourceKey),
            manga: manga,
            temporaryPageStore: store
        )
        .preload(chapter: chapter)
        .filter { $0.type == .imagePage && !$0.isTextPage }
        let mode = ReadingMode.expected(for: manga).translationMode
        return pages.indices.compactMap { index in
            TranslationCenter.Job.make(
                pages[index], in: pages, at: index + 1,
                series: manga.title, chapter: chapter.translationName, mode: mode, store: store
            )
        }
    }

    private func reportProgress(_ item: Item) {
        guard let current = self.item(item.id), current.total > 0 else { return }
        let left = items.filter { $0.phase == .waiting && !$0.isAutomatic }.count
        let all = Double(delivered.count + 1 + left)
        // les pages comptent pour neuf dixièmes, la relecture et le résumé pour le reste
        let arePagesDone = current.done >= current.total
        BackgroundTranslation.update(
            done: (Double(delivered.count) + current.progress * 0.9) / all,
            step: (arePagesDone ? 0.1 : 0.9 / Double(current.total)) / all,
            title: "\(item.manga.title), " + (current.step ?? "\(current.done)/\(current.total)") + (left > 0 ? " · encore \(left) après" : "")
        )
    }

    /// Relecture et résumé. Un échec ici ne retire rien : le chapitre est déjà traduit.
    private func polish(_ item: Item, _ jobs: [TranslationCenter.Job], _ results: [Int: TranslationCenter.State]) async {
        let model = item.model.flatMap { QualityMode.canThink($0) ? $0 : nil } ?? QualityMode.model, id = item.id
        // un traducteur choisi exprès vient de refaire le chapitre : l'ancienne relecture ne compte plus
        let reviews = QualityMode.reviews && (item.model != nil || !QualityMode.isReviewed(id))
        let summarizes = QualityMode.remembersAway && StoryMemory.shared.entry(item.manga, item.chapter) == nil
        guard reviews || summarizes, QualityMode.allows(model) else { return }
        update(id) { $0.step = reviews ? "Relecture…" : "Résumé…" }
        reportProgress(item)
        defer { update(id) { $0.step = nil } }
        do {
            let fixes = try await finish(item.manga, item.chapter, jobs, results, model: model, reviews: reviews, summarizes: summarizes)
            for (index, list) in Dictionary(grouping: fixes, by: \.page) {
                guard let place = jobs.firstIndex(where: { $0.index == index }), case .translated(let url) = results[place] else { continue }
                await BackgroundTranslation.waitUntilAllowed()
                try await TranslationCenter.shared.apply(Dictionary(list.map { ($0.bubble, $0.after) }) { $1 }, to: jobs[place], at: url)
            }
            if reviews { QualityMode.didReview(id) }
        } catch {
            LogManager.logger.error("Relecture de \(id) : \(error)")
            notice = (error as? TranslationError)?.message ?? "La relecture n'a pas pu se faire."
        }
    }

    /// Pages d'un chapitre, reprises ou traduites, plusieurs à la fois.
    static func states(_ jobs: [TranslationCenter.Job], progress: @MainActor @escaping (Int) -> Void) async -> [Int: TranslationCenter.State] {
        var results: [Int: TranslationCenter.State] = [:]
        await withTaskGroup(of: (Int, TranslationCenter.State?).self) { group in
            var waiting = jobs.indices[...]
            func ask() {
                guard let index = waiting.popFirst() else { return }
                let job = jobs[index]
                group.addTask { @MainActor in (index, await TranslationCenter.shared.prepare(job)) }
            }
            for _ in 0..<8 { ask() }
            for await (index, state) in group {
                results[index] = state
                progress(results.count)
                ask()
            }
        }
        return results
    }

    func finish(
        _ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter,
        _ jobs: [TranslationCenter.Job], _ results: [Int: TranslationCenter.State],
        model: String, reviews: Bool, summarizes: Bool
    ) async throws -> [TranslationEngine.Fix] {
        var pages: [(index: Int, bubbles: String)] = []
        for index in jobs.indices {
            guard case .translated(let url) = results[index], let bubbles = await TranslationCenter.shared.store.bubbles(beside: url) else { continue }
            pages.append((jobs[index].index, bubbles))
        }
        guard !pages.isEmpty else { return [] }
        await BackgroundTranslation.waitUntilAllowed()
        let result = try await TranslationEngine.shared.finish(
            series: manga.title, chapter: chapter.translationName, pages: pages, model: model, reviews: reviews, summarizes: summarizes
        )
        if let story = result.story { StoryMemory.shared.save(story, manga, chapter) }
        return result.fixes
    }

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
                    case .away:
                        if item.total > 0 {
                            Text("\(item.done)/\(item.total)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Image(systemName: "desktopcomputer").foregroundStyle(.tint)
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
    /// Change quand le chapitre commence, finit ou est oublié. Suivre chaque page ferait bouger le menu ouvert.
    @State private var change = 0

    var body: some View {
        let id = ChapterTranslator.id(manga, chapter)
        let _ = change
        Group { buttons(id) }
            .onReceive(
                translator.$items.map { items in items.first { $0.id == id }?.phase }.removeDuplicates().dropFirst().map { _ in () }
                    .merge(with: translator.$finished.map { $0[id] != nil }.removeDuplicates().dropFirst().map { _ in () })
                    .receive(on: DispatchQueue.main)
            ) { change += 1 }
    }

    @ViewBuilder private func buttons(_ id: String) -> some View {
        let item = translator.item(id)
        if let item, item.phase == .waiting || item.phase == .running || item.phase == .away {
            Button { translator.remove(id) } label: {
                Label("Arrêter la traduction", systemImage: "stop.circle")
            }
        } else {
            Button { LaunchTranslationView.present([(manga, [chapter])]) } label: {
                Label(item == nil ? "Traduire à l'avance" : "Reprendre la traduction", systemImage: "character.bubble")
            }
            Button { LaunchTranslationView.present([(manga, [chapter])], exports: true) } label: {
                Label("Exporter en français (CBZ)", systemImage: "square.and.arrow.up")
            }
        }
        if translator.isTranslated(manga, chapter) {
            Button { ChapterReviewView.present(manga, chapter) } label: {
                Label("Relire la traduction", systemImage: "text.magnifyingglass")
            }
            EraseTranslationMenu(manga: manga, chapter: chapter)
        }
    }
}

/// Avancement de tous les chapitres, dans les réglages de traduction.
struct ChapterTranslationSection: View {
    @ObservedObject private var translator = ChapterTranslator.shared

    var body: some View {
        if let notice = translator.notice {
            Section {
                Label(notice, systemImage: "exclamationmark.bubble").foregroundStyle(.orange)
            } footer: {
                Text("Les chapitres sont bien traduits : seules la relecture ou la mémoire de l'histoire manquent.")
            }
        }
        if !translator.items.isEmpty {
            Section {
                ForEach(translator.items) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.manga.title).lineLimit(1)
                        Text(item.chapter.formattedTitle()).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        switch item.phase {
                            case .waiting: Text("En attente").font(.footnote).foregroundStyle(.secondary)
                            case .running, .away:
                                ProgressView(value: item.progress)
                                Text(item.step ?? "\(item.done) sur \(item.total)").font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                            case .failed(let message):
                                Text(message).font(.footnote).foregroundStyle(.orange)
                                Button("Reprendre") { translator.add(item.manga, [item.chapter], model: item.model) }.buttonStyle(.borderless)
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
                Text(translator.items.contains { $0.phase == .away }
                    ? "Ton PC finit seul, même si tu fermes l'app : laisse Yomibulle ouvert sur le PC. Les pages arrivent ici dès que l'app est ouverte sur le même Wi-Fi."
                    : BackgroundTranslation.isOn
                    ? "Tu peux quitter l'app : iOS affiche l'avancement. S'il arrête la tâche, la suite reprend à ton retour."
                    : "Garde l'app ouverte à l'écran : iOS met la traduction en pause dès que tu la quittes, et elle reprend à ton retour.")
            }
        }
    }
}
