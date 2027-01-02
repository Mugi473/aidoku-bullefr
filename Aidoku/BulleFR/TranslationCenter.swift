//
//  TranslationCenter.swift
//  Yomibulle
//
//  File d'attente des pages à traduire, et traductions gardées sur l'appareil.
//

import CryptoKit
import UIKit

extension Notification.Name {
    /// `object` : identifiant de la page (String), ou nil si toutes les pages sont concernées.
    static let translationDidChange = Notification.Name("BulleFR.translationDidChange")
    static let translationRelayDidChange = Notification.Name("Yomibulle.translationRelayDidChange")
}

@MainActor
final class TranslationCenter {
    static let shared = TranslationCenter()

    enum State {
        case waiting
        case running
        case translated(URL)
        /// Aucun dialogue sur la page.
        case empty
        case failed(TranslationError)
    }

    struct Job {
        let id: String
        let series: String
        let chapter: String
        let index: Int
        let total: Int
        let mode: String
        /// Plus petit, plus urgent.
        var priority: Int
        var again = false
        /// Demandée par « Traduire à l'avance » : elle passe après les pages en cours de lecture, et survit au lecteur.
        var isAhead = false
        /// Demandée par le lecteur pour plus tard : la qualité passe avant la vitesse, tant qu'il ne l'attend pas.
        var isQuality = false
        /// Traducteur choisi pour cette demande. Rien : celui des réglages.
        var model: String?
        /// Webtoon : images voisines dans le chapitre.
        var before: Neighbour?
        var after: Neighbour?
        let load: () async -> Data?
    }

    struct Neighbour {
        let id: String
        let load: () async -> Data?
    }

    /// Réglages avec lesquels une page gardée est encore bonne.
    private struct Signatures {
        /// Celle des nouvelles pages.
        let own: String
        let models: [String]
        /// Par traducteur, avec les réglages actuels.
        let lists: [String: [String]]

        func model(of signature: String) -> String? { models.first { lists[$0]?.contains(signature) == true } }
    }

    private struct ReadPage {
        var job: Job
        let hash: String
        let key: Int
        let reading: TranslationEngine.Reading
        /// Traducteur demandé à la lecture. Rien : celui des réglages.
        let model: String?
        let isQuality: Bool
        /// Faux si une image voisine manquait : la page est montrée, mais sera refaite la prochaine fois.
        let isWhole: Bool
    }

    private static let aheadPriority = 90
    /// Au-delà, lire plus vite ne sert plus à rien et occupe la mémoire.
    private static let maxReadPages = 16

    private(set) var states: [String: State] = [:]
    /// Augmente à chaque correction : l'image change alors que le fichier garde son nom.
    private(set) var revisions: [String: Int] = [:]
    private var hashes: [String: String] = [:]
    /// Traducteur de la version montrée, par page.
    private(set) var served: [String: String] = [:]
    /// Pages déjà traduites ailleurs, en train d'arriver du PC.
    private(set) var arriving: Set<String> = []
    /// Le travail se fait à la chaîne : une page est lue pendant que d'autres se traduisent.
    /// `queue` attend la lecture, `pages` attend le texte.
    private var queue: [Job] = []
    private var pages: [ReadPage] = []
    /// Loin de l'écran, iOS arrête une app qui occupe trop le processeur : mieux vaut aller moins vite et finir.
    private var readersAllowed: Int {
        guard UIApplication.shared.applicationState == .background else { return Self.maxReaders }
        return min(UIDevice.current.userInterfaceIdiom == .pad ? 2 : 1, Self.maxReaders)
    }
    private var readers = 0
    /// Deux pages sont lues en même temps : pendant que la puce cherche les bulles de l'une, l'autre se prépare.
    private static let maxReaders = 2
    private var translating: Task<Void, Never>?
    /// Pages dont le texte est demandé en ce moment.
    private var current: (ids: Set<String>, isAhead: Bool)?
    /// Pages voulues par le lecteur, même si elles ont d'abord été demandées à l'avance.
    private var wanted: [String: Int] = [:]
    /// Le traducteur de l'avance ne répond pas : celui de la lecture prend la suite jusque-là.
    private var aheadPauses: [String: Date] = [:]
    /// Limites de débit d'affilée.
    private var aheadLimits = 0
    private var losses = 0
    private var signatures: [String: Signatures] = [:]
    /// Webtoon : dernière demande de chaque image, pour reporter une correction dans les voisines.
    private var webtoonJobs: [String: Job] = [:]
    private var waiters: [String: [CheckedContinuation<State?, Never>]] = [:]
    /// Change à chaque nouveau réglage : un résultat commencé avant est ignoré.
    private var generation = 0
    /// Traducteur qui remplace celui des réglages quand il ne répond pas. Vide : le moteur hors ligne.
    private(set) var relay: String?
    private var relayDate = Date.distantPast
    /// Durée du relais. Courte après une limite de débit, qui passe vite.
    private var relayTime = 600.0
    /// Dernière demande, par traducteur.
    private var lastRequests: [String: Date] = [:]
    var isOffline: Bool { relay == "" }
    /// Un échec du traducteur arrête la file, pour ne pas répéter la même erreur à chaque page.
    private(set) var blockingError: TranslationError?
    private(set) var lastTexts: [[String]] = []

    let store = TranslationStore()

    private init() {}

    func state(of id: String) -> State? { states[id] }

    func enqueue(_ jobs: [Job]) {
        forgetOldRelay()
        defer { makeRoom(for: jobs) }
        for job in jobs {
            if !job.isAhead { wanted[job.id] = job.priority }
            if let index = queue.firstIndex(where: { $0.id == job.id }) {
                queue[index].priority = min(queue[index].priority, job.priority)
                queue[index].isAhead = queue[index].isAhead || job.isAhead
                continue
            }
            if let index = pages.firstIndex(where: { $0.job.id == job.id }) {
                pages[index].job.priority = min(pages[index].job.priority, job.priority)
                pages[index].job.isAhead = pages[index].job.isAhead || job.isAhead
                continue
            }
            switch states[job.id] {
                case .translated(let url) where !job.again && FileManager.default.fileExists(atPath: url.path): continue
                case .empty where !job.again, .running: continue
                default: break
            }
            queue.append(job)
            if let blockingError {
                set(.failed(blockingError), for: job.id)
            } else {
                set(.waiting, for: job.id)
            }
        }
        start()
    }

    /// Traduit une page demandée à l'avance et attend le résultat. Rien si les réglages ont changé entre-temps.
    func prepare(_ job: Job) async -> State? {
        var job = job
        job.isAhead = true
        job.priority = Self.aheadPriority
        // déjà faite, mais par un autre traducteur que celui demandé
        if let model = required(for: job), served[job.id] != model, wanted[job.id] == nil, !isWaiting(job.id) { states[job.id] = nil }
        switch states[job.id] {
            case .translated(let url) where FileManager.default.fileExists(atPath: url.path): return .translated(url)
            case .empty: return .empty
            default: break
        }
        if let blockingError { return .failed(blockingError) }
        return await withCheckedContinuation { continuation in
            waiters[job.id, default: []].append(continuation)
            enqueue([job])
        }
    }

    /// Rien : le traducteur des réglages.
    private func model(for job: Job) -> String? {
        guard job.isAhead, job.priority >= Self.aheadPriority else { return relay }
        return [job.model, isQuality(job) ? QualityMode.translator : nil, TranslationRelay.ahead].compactMap { $0 }
            .first { (aheadPauses[$0] ?? .distantPast) < Date() } ?? relay
    }

    /// Une page que l'on attend maintenant repasse en mode rapide.
    private func isQuality(_ job: Job) -> Bool { job.isQuality && job.isAhead && job.priority >= Self.aheadPriority }

    /// Un chapitre demandé avec une IA précise n'est pas « déjà fait » parce qu'une autre est passée avant. Rien : toute version convient.
    private func required(for job: Job) -> String? {
        guard isQuality(job) else { return nil }
        let model = model(for: job) ?? relay ?? TranslationEngine.shared.selected
        return job.model == model || (!model.isEmpty && QualityMode.canThink(model)) ? model : nil
    }

    /// Versions qui conviennent, la meilleure d'abord : la tienne, celle de l'avance, celle de la lecture, puis les autres.
    private func accepted(_ job: Job, _ known: Signatures) -> [String] {
        if let model = required(for: job) { return [model] }
        let selected = TranslationEngine.shared.selected
        let live = relay ?? selected
        // une page faite hors ligne pendant une panne est refaite dès que le bon traducteur revient
        let others = known.models.filter { TranslationRelay.rank($0) >= TranslationRelay.rank(live) }
            .sorted { TranslationRelay.rank($0) > TranslationRelay.rank($1) }
        var seen: Set<String> = []
        return (ChapterVersions.shared.picked(job.series, job.chapter, page: job.index)
            + [QualityMode.translator, TranslationRelay.ahead].compactMap { $0 } + [selected, live] + others)
            .filter { known.lists[$0] != nil && seen.insert($0).inserted }
    }

    /// Une page préparée à l'avance et maintenant affichée change de traducteur : elle n'attend pas le plus lent.
    private func reroute() {
        let moved = pages.filter {
            ($0.model != model(for: $0.job) || $0.isQuality != isQuality($0.job)) && $0.job.priority < Self.aheadPriority
        }
        guard !moved.isEmpty else { return }
        let keys = Set(moved.map(\.key))
        pages.removeAll { keys.contains($0.key) }
        TranslationEngine.shared.forget(Array(keys))
        queue.append(contentsOf: moved.map(\.job))
        start()
    }

    /// La page affichée passe devant une longue demande faite pour l'avance.
    private func makeRoom(for jobs: [Job]) {
        reroute()
        guard let current, current.isAhead, jobs.contains(where: { !$0.isAhead && $0.priority == 0 && isWaiting($0.id) }) else { return }
        TranslationEngine.shared.interrupt()
    }

    private func isWaiting(_ id: String) -> Bool {
        switch states[id] {
            case .waiting, .running: true
            default: false
        }
    }

    private func answer(_ id: String, _ state: State?) {
        for waiter in waiters.removeValue(forKey: id) ?? [] { waiter.resume(returning: state) }
    }

    private func answerAll() {
        for id in Array(waiters.keys) { answer(id, nil) }
    }

    /// Applique un changement à toutes les pages en attente. Rien : la page est abandonnée.
    private func update(_ change: (Job) -> Job?) {
        queue = queue.compactMap { job in
            guard let job = change(job) else {
                states[job.id] = nil
                return nil
            }
            return job
        }
        var dropped: [Int] = []
        pages = pages.compactMap { page in
            guard let job = change(page.job) else {
                states[page.job.id] = nil
                dropped.append(page.key)
                return nil
            }
            var page = page
            page.job = job
            return page
        }
        TranslationEngine.shared.forget(dropped)
    }

    /// Réordonne la file. Une page sans priorité est abandonnée.
    func reprioritize(_ priority: (Job) -> Int?) {
        update { job in
            let value = priority(job)
            wanted[job.id] = value.flatMap { $0 < 5 ? $0 : nil }
            var job = job
            if job.isAhead {
                job.priority = value.flatMap { $0 < 5 ? $0 : nil } ?? Self.aheadPriority
                return job
            }
            guard let value else { return nil }
            job.priority = value
            return job
        }
        reroute()
        start()
    }

    func stop() {
        wanted = [:]
        update { job in
            guard job.isAhead else { return nil }
            var job = job
            job.priority = Self.aheadPriority
            return job
        }
    }

    /// Les pages demandées à l'avance ne sont plus voulues.
    func cancelAhead() {
        update { job in
            guard job.isAhead else { return job }
            guard job.priority != Self.aheadPriority else { return nil }
            var job = job
            job.isAhead = false
            return job
        }
        answerAll()
    }

    private func clear() {
        queue = []
        TranslationEngine.shared.forget(pages.map(\.key))
        pages = []
    }

    /// Fin de lecture : la file se vide et le moteur rendra sa mémoire.
    func endSession() {
        stop()
        states = [:]
        served = [:]
        webtoonJobs = [:]
        blockingError = nil
        guard !ChapterTranslator.shared.isRunning else { return }
        relay = nil
        TranslationEngine.shared.releaseWhenIdle()
        Task {
            ChapterTranslator.shared.forget(await store.trim())
            PageExchange.shared.readerDidClose()
        }
    }

    func retry(offline: Bool) {
        relay = offline ? "" : nil
        relayDate = Date()
        blockingError = nil
        generation += 1
        signatures = [:]
        keepFinishedPages()
        answerAll()
        NotificationCenter.default.post(name: .translationDidChange, object: nil)
    }

    /// Une page commencée avec l'ancien traducteur ne reviendra pas : elle sera redemandée.
    private func keepFinishedPages() {
        states = states.filter {
            switch $0.value {
                case .translated, .empty: true
                default: false
            }
        }
    }

    /// Le traducteur ne répond pas : le suivant prend la suite, sans rien demander.
    private func passOn(after failure: TranslationError) -> Bool {
        guard
            TranslationRelay.isOn, UIApplication.shared.applicationState != .background, !["page", "moteur", "perdu", "occupe"].contains(failure.kind),
            let next = TranslationRelay.next(after: relay, selected: TranslationEngine.shared.selected)
        else { return false }
        LogManager.logger.info("Relais de traduction : \(next.isEmpty ? "hors ligne" : next), \(failure.message)")
        relay = next
        relayDate = Date()
        relayTime = failure.kind == "limite" && !failure.message.contains("du jour") ? 90 : 600
        generation += 1
        signatures = [:]
        keepFinishedPages()
        clear()
        answerAll()
        NotificationCenter.default.post(name: .translationRelayDidChange, object: nil)
        NotificationCenter.default.post(name: .translationDidChange, object: nil)
        return true
    }

    /// De temps en temps, le traducteur des réglages a une nouvelle chance. Jamais au milieu d'une page.
    private func forgetOldRelay() {
        guard
            TranslationRelay.isOn, relay != nil, relayDate.timeIntervalSinceNow < -relayTime,
            queue.isEmpty, pages.isEmpty, readers == 0, translating == nil
        else { return }
        relay = nil
        signatures = [:]
    }

    /// Réglages modifiés : tout est à revoir, les pages déjà faites avec les mêmes réglages sont reprises du disque.
    func settingsDidChange() {
        generation += 1
        signatures = [:]
        states = [:]
        clear()
        blockingError = nil
        relay = nil
        aheadPauses = [:]
        TranslationEngine.shared.forgetTranslators()
        ChapterTranslator.shared.recheck()
        answerAll()
        NotificationCenter.default.post(name: .translationDidChange, object: nil)
    }

    private func set(_ state: State, for id: String) {
        states[id] = state
        switch state {
            case .waiting, .running: break
            default: answer(id, state)
        }
        NotificationCenter.default.post(name: .translationDidChange, object: id)
    }

    /// Enregistre une page corrigée à la main. Elle passe avant toute autre version, même si les réglages changent.
    func saveCorrection(_ change: TranslationEngine.Change, for id: String, series: String) async throws {
        guard let hash = hashes[id], let image = change.image else { return }
        let url = try await store.save(image, bubbles: change.bubbles, hash, signature: TranslationStore.correction)
        if let model = served[id] { ChapterVersions.shared.didCorrect(hash, from: model) }
        let chapter = ChapterVersions.shared.kept.first { $0.series == series && $0.file.hasPrefix(hash + "-") }?.chapter ?? ""
        share(image, change.bubbles, hash, series: series, chapter: chapter, signature: TranslationStore.correction)
        revisions[id, default: 0] += 1
        set(.translated(url), for: id)
        if let job = webtoonJobs[id] { await propagate(job, change.bubbles) }
    }

    /// Répliques changées par la relecture : la page garde son nom, donc les réglages qui l'ont faite.
    func apply(_ texts: [Int: String], to job: Job, at url: URL) async throws {
        guard let bubbles = await store.bubbles(beside: url), let data = await job.load() else {
            throw TranslationError(kind: "page", message: "Cette page n'est plus gardée.")
        }
        let result = try await TranslationEngine.shared.apply(texts, to: .init(
            data: data, type: data.imageMimeType, series: job.series, chapter: job.chapter,
            index: job.index, total: job.total, mode: job.mode, relay: nil, again: false
        ), bubbles: bubbles)
        try await store.replace(url, with: result.image, bubbles: result.bubbles)
        let parts = url.deletingPathExtension().lastPathComponent.split(separator: "-", maxSplits: 1).map(String.init)
        if parts.count == 2, parts[1] != "partiel" { share(result.image, result.bubbles, parts[0], series: job.series, chapter: job.chapter, signature: parts[1]) }
        revisions[job.id, default: 0] += 1
        if case .translated(url) = states[job.id] { set(.translated(url), for: job.id) }
    }

    /// Une bulle à cheval doit rester la même des deux côtés de la coupure.
    private func propagate(_ job: Job, _ source: String) async {
        for (neighbour, isAbove) in [(job.before, false), (job.after, true)] {
            let edge = "\"bord\":\(isAbove ? 1 : -1)"
            guard
                let neighbour, case .translated(let url) = states[neighbour.id],
                let bubbles = await store.bubbles(beside: url),
                source.contains(edge) || bubbles.contains("\"bord\":\(isAbove ? -1 : 1)"),
                let data = await neighbour.load(),
                let result = try? await TranslationEngine.shared.graft(.init(
                    data: data,
                    type: data.imageMimeType,
                    series: job.series,
                    chapter: job.chapter,
                    index: job.index + (isAbove ? 1 : -1),
                    total: job.total,
                    mode: job.mode,
                    relay: nil,
                    again: false
                ), bubbles: bubbles, from: source, isAbove: isAbove),
                case .translated(url) = states[neighbour.id],
                (try? await store.replace(url, with: result.image, bubbles: result.bubbles)) != nil
            else { continue }
            revisions[neighbour.id, default: 0] += 1
            set(.translated(url), for: neighbour.id)
        }
    }

    private func neighbour(_ neighbour: Neighbour?) async -> TranslationEngine.Neighbour? {
        guard let neighbour, let data = await neighbour.load() else { return nil }
        return .init(data: data, bubbles: await bubbles(for: neighbour.id))
    }

    func bubbles(for id: String) async -> String? {
        guard case .translated(let url) = states[id] else { return nil }
        return await store.bubbles(beside: url)
    }

    /// Les pages du lecteur passent même si beaucoup de pages préparées à l'avance attendent.
    private var canRead: Bool {
        guard let first = queue.map(\.priority).min() else { return false }
        return pages.count < Self.maxReadPages || first < Self.aheadPriority
    }

    private func start() {
        guard blockingError == nil else { return }
        while readers < min(readersAllowed, queue.count), canRead {
            TranslationEngine.shared.keepAlive()
            readers += 1
            Task {
                while
                    blockingError == nil, canRead,
                    let index = queue.indices.min(by: { queue[$0].priority < queue[$1].priority })
                {
                    await read(queue.remove(at: index))
                    start()
                }
                readers -= 1
            }
        }
        if translating == nil, !pages.isEmpty {
            translating = Task {
                while blockingError == nil, !pages.isEmpty {
                    // un service qui compte les demandes : les pages lues pendant l'attente partiront ensemble
                    guard let group = nextGroup() else {
                        // par petits pas : une page affichée n'attend pas le service de l'avance
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        continue
                    }
                    lastRequests[group[0].model ?? ""] = Date()
                    // la place libérée permet de continuer à lire pendant la traduction
                    start()
                    await translate(group)
                }
                translating = nil
            }
        }
    }

    private func signatures(for series: String, mode: String) async throws -> Signatures {
        let key = mode == "w" ? "w|" + series : series
        if let known = signatures[key] { return known }
        let generation = generation
        let engine = TranslationEngine.shared
        if engine.known.isEmpty { _ = try await engine.translators() }
        var seen: Set<String> = []
        let models = ([relay, engine.selected].compactMap { $0 } + TranslationRelay.aheadModels + ChapterVersions.shared.used + engine.known.filter(\.hasKey).map(\.id))
            .filter { seen.insert($0).inserted }
        let lists = try await engine.signatures(series: series, mode: mode, models: models)
        guard lists.count == models.count, let own = lists.first?.first else {
            throw TranslationError(kind: "moteur", message: "Réponse illisible du moteur.")
        }
        let value = Signatures(own: own, models: models, lists: Dictionary(uniqueKeysWithValues: zip(models, lists)))
        if generation == self.generation { signatures[key] = value }
        return value
    }

    private func fail(_ jobs: [Job], _ error: Error) {
        let failure = error as? TranslationError
            ?? TranslationError(kind: "moteur", message: "Le moteur s'est arrêté. Réessaie.")
        LogManager.logger.error("Traduction : \(failure.kind), \(failure.message), \(error)")
        if passOn(after: failure) { return }
        // l'arrêt est noté avant de prévenir le lecteur, sinon il redemanderait aussitôt les mêmes pages
        let isBlocking = failure.kind != "page"
        if isBlocking { blockingError = failure }
        let waiting = isBlocking ? queue + pages.map(\.job) : []
        if isBlocking { clear() }
        for job in jobs + waiting { set(.failed(failure), for: job.id) }
    }

    /// Étape 1 : la page est reprise du disque, ou ses bulles sont lues.
    private func read(_ job: Job) async {
        let generation = generation
        set(.running, for: job.id)
        do {
            guard let data = await job.load() else {
                throw TranslationError(kind: "page", message: "Cette page est illisible.")
            }
            let hash = await Task.detached { SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined() }.value
            hashes[job.id] = hash
            if job.mode == "w" { webtoonJobs[job.id] = job }
            if job.again {
                await store.removeCorrection(hash)
                ChapterVersions.shared.forgetCorrections([hash])
                if CloudOptions.sharesPages { Task { await CloudFolder.pages.removeCorrection(hash, series: job.series) } }
            } else {
                let known = try await signatures(for: job.series, mode: job.mode)
                var saved: (url: URL, isEmpty: Bool)?
                let made = await store.made(hash, known.lists)
                ChapterVersions.shared.note(made, series: job.series, chapter: job.chapter, page: job.index, total: job.total)
                let accepted = self.accepted(job, known)
                let owner = ChapterVersions.shared.correctionOwner(hash)
                let picked = ChapterVersions.shared.picked(job.series, job.chapter, page: job.index)
                for model in accepted {
                    // version choisie exprès : la correction d'une autre ne la remplace pas
                    let takesCorrection = owner == nil || owner == model || !picked.contains(model)
                    for signature in known.lists[model] ?? [] where saved == nil {
                        saved = await store.find(hash, signature: signature, takesCorrection: takesCorrection)
                        if saved != nil { served[job.id] = model }
                    }
                }
                let isCorrected = saved?.url.lastPathComponent.contains("-\(TranslationStore.correction).") == true
                if !isCorrected, let shared = await sharedPage(hash, job, known, accepted, onlyCorrection: saved != nil) { saved = shared }
                if let saved {
                    if generation == self.generation { set(saved.isEmpty ? .empty : .translated(saved.url), for: job.id) }
                    return
                }
            }
            let model = model(for: job), isQuality = isQuality(job)
            let before = await neighbour(job.before)
            let after = await neighbour(job.after)
            let isWhole = (job.before == nil) == (before == nil) && (job.after == nil) == (after == nil)
            let result = try await TranslationEngine.shared.read(.init(
                data: data,
                type: data.imageMimeType,
                series: job.series,
                chapter: job.chapter,
                index: job.index,
                total: job.total,
                mode: job.mode,
                relay: model,
                again: job.again,
                isQuality: isQuality,
                before: before,
                after: after
            ))
            guard let key = result.key else {
                let url = try await store.save(nil, bubbles: nil, hash, signature: isWhole ? result.signature : "partiel")
                if isWhole { remember(url, job, model) }
                if isWhole { share(nil, nil, hash, series: job.series, chapter: job.chapter, signature: result.signature, model: model) }
                if generation == self.generation { set(.empty, for: job.id) }
                return
            }
            guard generation == self.generation else { return TranslationEngine.shared.forget([key]) }
            if let blockingError {
                // le traducteur s'est arrêté pendant cette lecture
                TranslationEngine.shared.forget([key])
                return set(.failed(blockingError), for: job.id)
            }
            pages.append(.init(job: withWish(job), hash: hash, key: key, reading: result, model: model, isQuality: isQuality, isWhole: isWhole))
            reroute()
        } catch {
            guard generation == self.generation else { return }
            if skipsAhead([job], from: model(for: job), after: error) { return }
            fail([job], error)
        }
    }

    private func remember(_ url: URL, _ job: Job, _ model: String?) {
        let model = model ?? TranslationEngine.shared.selected
        served[job.id] = model
        ChapterVersions.shared.add(
            url.lastPathComponent, by: model, series: job.series, chapter: job.chapter, page: job.index, total: job.total, isAgain: job.again
        )
    }

    /// Le lecteur a pu vouloir cette page pendant qu'elle était lue ou traduite.
    private func withWish(_ job: Job) -> Job {
        guard job.isAhead, let value = wanted[job.id] else { return job }
        var job = job
        job.priority = min(job.priority, value)
        return job
    }

    /// Le traducteur de l'avance a échoué : la lecture n'est pas touchée, et ces pages iront à l'autre traducteur.
    private func skipsAhead(_ jobs: [Job], from model: String?, after error: Error) -> Bool {
        guard
            let failure = error as? TranslationError, !["page", "moteur", "perdu", "occupe"].contains(failure.kind),
            jobs.allSatisfy({ $0.isAhead }), let model, model != relay, (aheadPauses[model] ?? .distantPast) < Date()
        else { return false }
        LogManager.logger.info("Avance : \(model) ne répond pas, \(failure.message)")
        aheadPauses[model] = Date().addingTimeInterval(600)
        aheadLimits = 0
        let read = pages.filter { $0.model == model }
        TranslationEngine.shared.forget(read.map(\.key))
        pages.removeAll { $0.model == model }
        queue.append(contentsOf: (jobs + read.map(\.job)).map(withWish))
        start()
        return true
    }

    /// Page déjà traduite ou corrigée sur un autre appareil. Elle est copiée ici, puis servie comme une page d'ici.
    private func sharedPage(
        _ hash: String, _ job: Job, _ known: Signatures, _ models: [String], onlyCorrection: Bool
    ) async -> (url: URL, isEmpty: Bool)? {
        guard CloudOptions.sharesPages else { return nil }
        // une IA demandée exprès : seule sa version compte
        let rank = required(for: job) == nil ? TranslationRelay.rank(relay ?? TranslationEngine.shared.selected) : .max
        if !onlyCorrection, await HomeRelay.shared.has(hash) {
            arriving.insert(job.id)
            NotificationCenter.default.post(name: .translationDidChange, object: job.id)
        }
        defer { arriving.remove(job.id) }
        guard let page = await CloudFolder.sharedPage(
            hash, series: job.series, signatures: models.flatMap { known.lists[$0] ?? [] }, rank: rank, onlyCorrection: onlyCorrection
        ) else { return nil }
        let signature = page.isCorrection ? TranslationStore.correction : page.signature ?? known.own
        guard let url = try? await store.save(page.image, bubbles: page.bubbles, hash, signature: signature) else { return nil }
        revisions[job.id, default: 0] += 1
        if let model = page.signature.flatMap({ known.model(of: $0) }) {
            served[job.id] = model
            ChapterVersions.shared.add(
                url.lastPathComponent, by: model, series: job.series, chapter: job.chapter, page: job.index, total: job.total, isAgain: false
            )
        }
        return (url, page.image == nil)
    }

    /// Chapitre déjà traduit sur un autre appareil : ses pages arrivent du PC avant que tu les lises.
    /// Si les premières n'y sont pas, le chapitre n'a pas été fait ailleurs, et on s'arrête là.
    func fetchShared(_ jobs: [Job]) async {
        guard CloudOptions.sharesPages, HomeRelay.isOn else { return }
        var waiting = jobs[...]
        var found = 0, missing = 0
        await withTaskGroup(of: Bool?.self) { group in
            func ask() {
                guard !Task.isCancelled, found > 0 || missing < 4, let job = waiting.popFirst() else { return }
                group.addTask { @MainActor in await self.fetchShared(job) }
            }
            for _ in 0..<3 { ask() }
            for await isThere in group {
                if isThere == true { found += 1 }
                if isThere == false { missing += 1 }
                ask()
            }
        }
    }

    /// Vrai si la page est ici, faux si le PC ne l'a pas. Rien si elle n'a pas pu être regardée, ou si elle est déjà prise en charge.
    private func fetchShared(_ job: Job) async -> Bool? {
        guard isFree(job.id) else { return nil }
        let generation = generation
        guard let data = await job.load() else { return nil }
        let hash = await Task.detached { SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined() }.value
        guard await HomeRelay.shared.has(hash) else { return false }
        guard let known = try? await signatures(for: job.series, mode: job.mode) else { return nil }
        let models = accepted(job, known)
        let made = await store.made(hash, known.lists)
        if models.contains(where: { made[$0] != nil }) { return true }
        guard generation == self.generation, isFree(job.id) else { return nil }
        guard let page = await sharedPage(hash, job, known, models, onlyCorrection: false) else { return false }
        // commencée entre-temps par le lecteur : il finit lui-même
        guard generation == self.generation, isFree(job.id) else { return true }
        hashes[job.id] = hash
        if job.mode == "w" { webtoonJobs[job.id] = job }
        queue.removeAll { $0.id == job.id }
        set(page.isEmpty ? .empty : .translated(page.url), for: job.id)
        return true
    }

    /// Ni faite, ni en cours, ni à refaire.
    private func isFree(_ id: String) -> Bool {
        guard !queue.contains(where: { $0.id == id && $0.again }) else { return false }
        switch states[id] {
            case nil, .waiting: return true
            default: return false
        }
    }

    /// Traducteur d'un chapitre demandé à l'avance.
    func aheadModel(_ asked: String?) -> String {
        asked ?? QualityMode.translator ?? TranslationRelay.ahead ?? relay ?? TranslationEngine.shared.selected
    }

    /// Page finie par le PC pendant que l'app faisait autre chose. Renvoie le nom du fichier gardé.
    func receive(
        _ image: Data?, _ bubbles: String?, hash: String, signature: String, model: String,
        series: String, chapter: String, page: Int, total: Int
    ) async throws -> String {
        let url = try await store.save(image, bubbles: bubbles, hash, signature: signature)
        ChapterVersions.shared.add(url.lastPathComponent, by: model, series: series, chapter: chapter, page: page, total: total, isAgain: false)
        share(image, bubbles, hash, series: series, chapter: chapter, signature: signature, model: model)
        for (id, value) in hashes where value == hash {
            guard case .translated(url) = states[id] else { continue }
            revisions[id, default: 0] += 1
            set(.translated(url), for: id)
        }
        return url.lastPathComponent
    }

    /// Met une page finie à disposition des autres appareils, sans ralentir la suite.
    private func share(_ image: Data?, _ bubbles: String?, _ hash: String, series: String, chapter: String, signature: String, model: String? = nil) {
        guard CloudOptions.sharesPages else { return }
        let rank = TranslationRelay.rank(model ?? relay ?? TranslationEngine.shared.selected)
        Task.detached(priority: .utility) {
            await CloudFolder.pages.share(image, bubbles: bubbles, hash: hash, series: series, chapter: chapter, signature: signature, rank: rank)
        }
    }

    /// Les pages les plus urgentes du même chapitre, jusqu'à la taille que le traducteur traite bien.
    /// Rien si chaque page doit encore laisser souffler son service.
    private func nextGroup() -> [ReadPage]? {
        let sorted = pages.sorted { ($0.job.priority, $0.job.index) < ($1.job.priority, $1.job.index) }
        guard let first = sorted.first(where: {
            $0.reading.interval + (lastRequests[$0.model ?? ""] ?? .distantPast).timeIntervalSinceNow <= 0
        }) else { return nil }
        var group = [first]
        // la page affichée ne doit pas attendre la traduction de toutes les suivantes
        let isUrgent = first.job.priority == 0
        let limit = isUrgent ? first.reading.maxBubbles / 2 : first.reading.maxBubbles
        // en manga, elle part même seule : c'est elle que l'on attend
        // app fermée : des groupes courts, pour ne rien perdre de long si iOS arrête tout
        let isAway = UIApplication.shared.applicationState == .background
        let maxPages = isAway ? min(4, first.reading.maxPages) : isUrgent && first.job.mode != "w" && first.reading.interval == 0 ? 1 : first.reading.maxPages
        var count = first.reading.count
        if !first.job.again {
            for page in sorted where page.key != first.key && group.count < maxPages {
                guard
                    !page.job.again, page.job.series == first.job.series, page.job.chapter == first.job.chapter,
                    page.reading.signature == first.reading.signature, page.isQuality == first.isQuality
                else { continue }
                guard count + page.reading.count <= limit else { break }
                group.append(page)
                count += page.reading.count
            }
        }
        let keys = Set(group.map(\.key))
        pages.removeAll { keys.contains($0.key) }
        return group
    }

    /// Étapes 2 et 3 : traduire le groupe, puis dessiner et garder chaque page.
    private func translate(_ group: [ReadPage]) async {
        let generation = generation
        let model = group[0].model, isQuality = group[0].isQuality
        do {
            let isAhead = (model != relay || isQuality) && group.allSatisfy(\.job.isAhead)
            // un modèle de l'appareil ne s'interrompt pas, et il est court
            current = (Set(group.map(\.job.id)), isAhead && !DeviceTranslators.isOnDevice(model ?? ""))
            defer { current = nil }
            try await TranslationEngine.shared.translate(group.map(\.key), relay: model, again: group.contains(where: \.job.again), isQuality: isQuality)
        } catch {
            guard generation == self.generation else { return }
            if (error as? TranslationError)?.kind == "interrompu" {
                // les pages sont déjà lues : elles repartent avec la prochaine demande
                pages.append(contentsOf: group.map { page in
                    var page = page
                    page.job = withWish(page.job)
                    return page
                })
                return reroute()
            }
            let failure = error as? TranslationError
            if model != relay, let model, group.allSatisfy(\.job.isAhead), failure?.kind == "limite", failure?.message.contains("du jour") == false, aheadLimits < 4 {
                // rien ne presse : le même traducteur reprendra dans une minute, la lecture continue
                aheadLimits += 1
                lastRequests[model] = Date().addingTimeInterval(60)
                pages.append(contentsOf: group)
                return reroute()
            }
            if model != relay, skipsAhead(group.map(\.job), from: model, after: error) { return }
            return again(group.map(\.job), after: error)
        }
        if model != relay { aheadLimits = 0 }
        for (index, page) in group.enumerated() {
            let job = page.job
            do {
                let output = try await TranslationEngine.shared.render(page.key)
                losses = 0
                lastTexts = output.texts
                // un résultat partiel est montré, mais sera redemandé la prochaine fois
                let isSafe = output.isReliable && page.isWhole
                let url = try await store.save(output.image, bubbles: output.bubbles, page.hash, signature: isSafe ? output.signature : "partiel")
                if isSafe { remember(url, job, page.model) }
                if isSafe { share(output.image, output.bubbles, page.hash, series: job.series, chapter: job.chapter, signature: output.signature, model: page.model) }
                guard generation == self.generation else { return }
                revisions[job.id, default: 0] += 1
                set(output.image == nil ? .empty : .translated(url), for: job.id)
                if job.again, job.mode == "w", let bubbles = output.bubbles { await propagate(job, bubbles) }
            } catch {
                guard generation == self.generation else { return }
                return again(group.dropFirst(index).map(\.job), after: error)
            }
        }
    }

    /// Le moteur a pu redémarrer entre-temps et oublier les pages lues : elles sont relues une fois.
    private func again(_ jobs: [Job], after error: Error) {
        guard (error as? TranslationError)?.kind == "perdu", losses < 3 else { return fail(jobs, error) }
        losses += 1
        let lost = pages.map(\.job)
        TranslationEngine.shared.forget(pages.map(\.key))
        pages = []
        queue.append(contentsOf: jobs + lost)
        start()
    }
}

/// Images traduites, rangées par contenu de page et par réglages. Les originaux ne sont jamais touchés.
actor TranslationStore {
    static let limitKey = "BulleFR.storageLimit"
    static let defaultLimit = 2048
    static let correction = "corrige"

    private let folder: URL = {
        var url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Traductions", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }()

    private func file(_ hash: String, _ signature: String) -> URL {
        let name = signature.filter { $0.isLetter || $0.isNumber }
        return folder.appendingPathComponent("\(hash)-\(name).jpg")
    }

    func find(_ hash: String, signature: String, takesCorrection: Bool = true) -> (url: URL, isEmpty: Bool)? {
        let corrected = file(hash, Self.correction)
        let url = takesCorrection && FileManager.default.fileExists(atPath: corrected.path) ? corrected : file(hash, signature)
        guard let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int else { return nil }
        // la date sert à savoir ce qui a été lu récemment
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return (url, size == 0)
    }

    /// Fichier gardé pour chaque traducteur qui a déjà fait cette page.
    func made(_ hash: String, _ lists: [String: [String]]) -> [String: String] {
        lists.compactMapValues { signatures in
            signatures.lazy.map { self.file(hash, $0) }.first { FileManager.default.fileExists(atPath: $0.path) }?.lastPathComponent
        }
    }

    struct Item {
        let size: Int64
        let made: Date
        /// Dernière ouverture, ou sa création.
        let opened: Date
    }

    /// Images gardées, par nom de fichier.
    func inventory() -> [String: Item] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .creationDateKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        var items: [String: Item] = [:]
        for url in urls where url.pathExtension == "jpg" {
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            let opened = values.contentModificationDate ?? Date()
            items[url.lastPathComponent] = .init(size: Int64(values.fileSize ?? 0), made: values.creationDate ?? opened, opened: opened)
        }
        return items
    }

    func url(named name: String) -> URL { folder.appendingPathComponent(name) }

    func bubbles(named name: String) -> String? { bubbles(beside: folder.appendingPathComponent(name)) }

    /// Page sans dialogue : le fichier existe, mais il est vide.
    func isEmpty(named name: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.size] as? Int) == 0
    }

    func bubbles(beside url: URL) -> String? {
        try? String(contentsOf: url.deletingPathExtension().appendingPathExtension("json"), encoding: .utf8)
    }

    func removeCorrection(_ hash: String) {
        let url = file(hash, Self.correction)
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("json"))
    }

    func save(_ data: Data?, bubbles: String?, _ hash: String, signature: String) throws -> URL {
        let url = file(hash, signature)
        if let bubbles {
            let json = url.deletingPathExtension().appendingPathExtension("json")
            try Data(bubbles.utf8).write(to: json, options: .atomic)
        }
        try (data ?? Data()).write(to: url, options: .atomic)
        return url
    }

    /// Met à jour une page déjà gardée, sans changer son nom.
    func replace(_ url: URL, with data: Data, bubbles: String) throws {
        try Data(bubbles.utf8).write(to: url.deletingPathExtension().appendingPathExtension("json"), options: .atomic)
        try data.write(to: url, options: .atomic)
    }

    private func files() -> [(url: URL, size: Int, date: Date)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
    }

    func size(of names: Set<String>) -> Int {
        names.reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent($1).path)[.size] as? Int) ?? 0) }
    }

    /// `corrections` : pages dont la version corrigée à la main part aussi.
    func remove(_ names: Set<String>, corrections hashes: Set<String>) {
        for name in names {
            let url = folder.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("json"))
        }
        for hash in hashes { removeCorrection(hash) }
    }

    func size() -> Int { files().reduce(0) { $0 + $1.size } }

    /// Renvoie le nom des pages effacées.
    func trim() -> Set<String> {
        var removed: Set<String> = []
        let limit = UserDefaults.standard.object(forKey: Self.limitKey) as? Int ?? Self.defaultLimit
        let files = files().sorted { $0.date < $1.date }
        var total = files.reduce(0) { $0 + $1.size }
        // les pages corrigées à la main ne partent jamais toutes seules
        for file in files where total > limit * 1_000_000 && !file.url.lastPathComponent.contains("-\(Self.correction).") {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
            removed.insert(file.url.lastPathComponent)
        }
        return removed
    }

    func removeAll(keepsCorrections: Bool = false) {
        for file in files() where !keepsCorrections || !file.url.lastPathComponent.contains("-\(Self.correction).") { try? FileManager.default.removeItem(at: file.url) }
    }
}

extension Data {
    /// Type de l'image d'après ses premiers octets.
    var imageMimeType: String {
        let head = [UInt8](prefix(12))
        guard head.count == 12 else { return "image/jpeg" }
        if head[0] == 0x89, head[1] == 0x50 { return "image/png" }
        if head[0] == 0x47, head[1] == 0x49 { return "image/gif" }
        if head[0] == 0x52, head[8] == 0x57 { return "image/webp" }
        return "image/jpeg"
    }

    var isCommonImage: Bool {
        let head = [UInt8](prefix(12))
        return imageMimeType != "image/jpeg" || (head.count == 12 && head[0] == 0xFF && head[1] == 0xD8)
    }
}
