//
//  PCQueue.swift
//  Yomibulle
//
//  Chapitres confiés au PC : l'app envoie les pages, le PC finit seul, même app fermée, et l'app récupère les pages quand elle peut.
//

import AidokuRunner
import CryptoKit
import UIKit

@MainActor
final class PCQueue {
    static let shared = PCQueue()

    struct PageFile: Codable {
        var hash: String
        /// Nom du fichier gardé ici, une fois la page reprise.
        var file: String?
        /// Dernière version reprise : la relecture du PC peut encore changer une page.
        var version = 0
    }

    struct Entry: Codable {
        /// Nom du chapitre sur le PC.
        let id: String
        let manga: AidokuRunner.Manga
        let chapter: AidokuRunner.Chapter
        /// Traducteur choisi au lancement. Rien : celui des réglages.
        let asked: String?
        let model: String
        let signature: String
        let total: Int
        var exports: Bool
        /// Relecture et résumé faits par le PC.
        let reviews: Bool
        let summarizes: Bool
        var pages: [Int: PageFile] = [:]
        var isSent = false

        var chapterID: String { ChapterTranslator.id(manga, chapter) }
    }

    private struct RemotePage: Decodable {
        let st: String
        let v: Int
        let msg: String?
    }

    private struct RemoteJob: Decodable {
        struct Story: Decodable {
            let tout: String?
            let chapitre: String?
        }
        let id: String
        let pages: [String: RemotePage]?
        let etape: String?
        let fini: Bool?
        let erreur: String?
        let histoire: Story?
    }

    private struct Answer: Decodable {
        let jobs: [RemoteJob]?
        let b: Data?
        let bulles: String?
        let v: Int?
    }

    enum Sending {
        case sent
        /// Presque tout est déjà ici : l'app finit elle-même.
        case notNeeded
        case stopped
    }

    struct News {
        let entry: Entry
        let done: Int
        let step: String?
        let isFinished: Bool
        /// Des pages n'ont pas marché sur le PC : l'app les reprend.
        let hasFailures: Bool
        let isMissing: Bool
        let notice: String?
    }

    /// Essai automatique : tout se passe ici, sans rien confier au PC.
    static var isOff = false
    private(set) var entries: [Entry] = []
    private var status: (isReady: Bool, date: Date)?

    private static let file = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("chapitres-sur-pc.json")

    private init() {
        if let data = try? Data(contentsOf: Self.file) {
            entries = (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
        }
    }

    private func save() {
        try? JSONEncoder().encode(entries).write(to: Self.file, options: .atomic)
    }

    func entry(_ chapterID: String) -> Entry? { entries.first { $0.chapterID == chapterID } }

    private func update(_ id: String, _ change: (inout Entry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        change(&entries[index])
        save()
    }

    func setExports(_ chapterID: String) {
        if let entry = entry(chapterID) { update(entry.id) { $0.exports = true } }
    }

    /// Le PC est relié, à portée, et sa version sait finir un chapitre seule.
    func isReady() async -> Bool {
        if Self.isOff { return false }
        if let status, status.date.timeIntervalSinceNow > (status.isReady ? -300 : -45) { return status.isReady }
        struct PC: Decodable { let linked: Bool; let up: Bool; let sait: [String]? }
        let data = try? await TranslationEngine.shared.request("api/pc", method: "GET")
        let pc = data.flatMap { try? JSONDecoder().decode(PC.self, from: $0) }
        let isReady = pc.map { $0.linked && $0.up && $0.sait?.contains("envois") == true } ?? false
        status = (isReady, Date())
        return isReady
    }

    /// Liaison changée : la réponse gardée ne vaut plus.
    func forgetStatus() { status = nil }

    private func ask(_ operation: String, job: String = "", page: Int = 0, body: Data = Data()) async throws -> Answer {
        var query = ["op": operation]
        if !job.isEmpty { query["j"] = job }
        if page > 0 { query["i"] = String(page) }
        return try JSONDecoder().decode(Answer.self, from: try await TranslationEngine.shared.request("api/pc/envoi", query, body: body))
    }

    /// Loin de l'écran, iOS coupe le réseau : l'envoi reprend au retour, sans rien perdre.
    private func insist<Value>(_ work: () async throws -> Value) async throws -> Value {
        var attempts = 0
        while true {
            do {
                return try await work()
            } catch {
                if error is CancellationError { throw error }
                if UIApplication.shared.applicationState != .active {
                    await BackgroundTranslation.waitUntilAllowed()
                    attempts += 1
                    if attempts > 2 { await BackgroundTranslation.waitForReturn(); attempts = 0 }
                } else {
                    attempts += 1
                    if attempts >= 3 { throw error }
                }
                try await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    private static func hash(_ data: Data) async -> String {
        await Task.detached { SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined() }.value
    }

    /// Envoie toutes les pages. Une reprise ne renvoie que ce qui manque.
    func send(
        _ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter, asked: String?, model: String, exports: Bool,
        jobs: [TranslationCenter.Job], isWanted: () -> Bool, progress: (Int) -> Void
    ) async throws -> Sending {
        let engine = TranslationEngine.shared, store = TranslationCenter.shared.store
        guard let mode = jobs.first?.mode, let total = jobs.map(\.index).max() else { return .notNeeded }
        // « qualité » : la dernière signature est celle sans le mode rapide
        guard let signatures = try await engine.signatures(series: manga.title, mode: mode, models: [model]).first, let signature = signatures.last else {
            throw TranslationError(kind: "moteur", message: "Réponse illisible du moteur.")
        }
        var pages: [Int: PageFile] = [:]
        var missing = 0
        for job in jobs {
            guard let data = await job.load() else { throw TranslationError(kind: "page", message: "Une page n'a pas pu être chargée.") }
            let hash = await Self.hash(data)
            pages[job.index] = .init(hash: hash)
            var isHere = false
            for signature in signatures where !isHere { isHere = await store.find(hash, signature: signature, takesCorrection: false) != nil }
            if !isHere { missing += 1 }
            guard isWanted() else { return .stopped }
        }
        guard missing > 3 || missing == jobs.count, missing > 0 else { return .notNeeded }

        // juste après un changement de réglage, la liste est vide : Gemma passerait pour un service payant, sans relecture ni résumé
        if engine.known.isEmpty { _ = try await engine.translators() }
        let thinker = QualityMode.canThink(model) && QualityMode.allows(model)
        let chapterID = ChapterTranslator.id(manga, chapter)
        let reviews = thinker && QualityMode.reviews && (asked != nil || !QualityMode.isReviewed(chapterID))
        let summarizes = thinker && QualityMode.remembersAway && StoryMemory.shared.entry(manga, chapter) == nil
        let name = await Self.hash(Data([chapterID, signature, pages.sorted { $0.key < $1.key }.map(\.value.hash).joined()].joined(separator: "|").utf8))
        let id = String(name.prefix(24))
        if let old = entry(chapterID), old.id != id { await drop(chapterID) }
        if entry(chapterID) == nil {
            entries.append(.init(
                id: id, manga: manga, chapter: chapter, asked: asked, model: model, signature: signature, total: total,
                exports: exports, reviews: reviews, summarizes: summarizes, pages: pages
            ))
            save()
        }
        let context = try await engine.context(series: manga.title, chapter: chapter.translationName)
        let request: [String: Any] = [
            "id": id, "serie": manga.title, "chap": chapter.translationName, "mode": mode, "model": model, "total": total,
            "vite": false, "memoire": QualityMode.remembersAway, "relire": reviews, "resumer": summarizes, "contexte": context
        ]
        let body = try JSONSerialization.data(withJSONObject: request)
        let opened = try await insist { try await ask("ouvrir", job: id, body: body) }
        let known = Set((opened.jobs?.first?.pages ?? [:]).keys.compactMap(Int.init))
        var sent = known.count
        progress(sent)
        for job in jobs where !known.contains(job.index) {
            guard let data = await job.load() else { throw TranslationError(kind: "page", message: "Une page n'a pas pu être chargée.") }
            _ = try await insist { try await ask("page", job: id, page: job.index, body: data) }
            sent += 1
            progress(sent)
            guard isWanted() else { return .stopped }
        }
        update(id) { $0.isSent = true }
        return .sent
    }

    /// Demande où en est le PC, et reprend les pages prêtes.
    func collect(onPage: () -> Void) async throws -> [News] {
        let remote = Dictionary((try await ask("etat").jobs ?? []).map { ($0.id, $0) }) { first, _ in first }
        var news: [News] = []
        for entry in entries where entry.isSent {
            guard let job = remote[entry.id] else {
                news.append(.init(entry: entry, done: 0, step: nil, isFinished: false, hasFailures: false, isMissing: true, notice: nil))
                continue
            }
            let states = Dictionary(uniqueKeysWithValues: (job.pages ?? [:]).compactMap { key, value in Int(key).map { ($0, value) } })
            for (index, page) in states.sorted(by: { $0.key < $1.key }) where page.st == "ok" || page.st == "vide" {
                guard let old = self.entry(entry.chapterID)?.pages[index], old.file == nil || old.version < page.v else { continue }
                var image: Data?, bubbles: String?, version = page.v
                if page.st == "ok" {
                    let answer = try await ask("prendre", job: entry.id, page: index)
                    guard let data = answer.b, !data.isEmpty else { continue }
                    (image, bubbles, version) = (data, answer.bulles, answer.v ?? page.v)
                }
                // arrêté pendant le transfert
                guard self.entry(entry.chapterID) != nil else { break }
                let file = try await TranslationCenter.shared.receive(
                    image, bubbles, hash: old.hash, signature: entry.signature, model: entry.model,
                    series: entry.manga.title, chapter: entry.chapter.translationName, page: index, total: entry.total
                )
                if old.file == nil { onPage() }
                update(entry.id) {
                    $0.pages[index]?.file = file
                    $0.pages[index]?.version = version
                }
            }
            guard let current = self.entry(entry.chapterID) else { continue }
            let isFinished = job.fini == true
            if isFinished, let story = job.histoire, let text = story.tout, !text.isEmpty {
                StoryMemory.shared.save(.init(story: text, chapter: story.chapitre ?? ""), entry.manga, entry.chapter)
                try? await TranslationEngine.shared.keep(
                    story: text, chapterStory: story.chapitre ?? "", series: entry.manga.title, chapter: entry.chapter.translationName
                )
            }
            if isFinished, entry.reviews, job.erreur?.isEmpty ?? true { QualityMode.didReview(entry.chapterID) }
            news.append(.init(
                entry: current,
                done: current.pages.values.filter { $0.file != nil }.count,
                step: job.etape,
                isFinished: isFinished,
                hasFailures: isFinished && current.pages.values.contains { $0.file == nil },
                isMissing: false,
                notice: isFinished ? job.erreur : nil
            ))
        }
        return news
    }

    /// Chapitre repris, ou plus voulu : le PC rend la place.
    func drop(_ chapterID: String) async {
        guard let entry = entry(chapterID) else { return }
        entries.removeAll { $0.id == entry.id }
        save()
        _ = try? await ask("retirer", job: entry.id)
    }
}

extension TranslationEngine {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 100
        configuration.connectionProxyDictionary = [:]
        configuration.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: configuration)
    }()

    /// Demande directe au petit serveur du moteur, sans passer par sa page.
    func request(_ path: String, _ query: [String: String] = [:], method: String = "POST", body: Data = Data(), timeout: Double? = nil) async throws -> Data {
        guard
            let home = await serverAddress(), var parts = URLComponents(url: home, resolvingAgainstBaseURL: false),
            let token = parts.queryItems?.first(where: { $0.name == "t" })?.value
        else { throw TranslationError(kind: "moteur", message: "Le moteur de traduction n'a pas démarré.") }
        parts.path = "/" + path
        parts.queryItems = query.isEmpty ? nil : query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = parts.url else { throw TranslationError(kind: "moteur", message: "Adresse refusée.") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let timeout { request.timeoutInterval = timeout }
        request.setValue(token, forHTTPHeaderField: "X-Token")
        if method != "GET" { request.httpBody = body }
        let (data, response) = try await Self.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            struct Failure: Decodable { let kind: String?; let msg: String? }
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            throw TranslationError(kind: failure?.kind ?? "moteur", message: failure?.msg ?? "Le moteur n'a pas répondu.")
        }
        return data
    }

    /// Lexique, personnages, histoire et style : le PC traduit avec les réglages de cet appareil.
    func context(series: String, chapter: String) async throws -> [String: Any] {
        try await bridge("return JSON.parse(JSON.stringify(await window.lecteur.contexte(o)))", ["serie": series, "chap": chapter]) as? [String: Any] ?? [:]
    }

    /// Histoire écrite par le PC, gardée pour les chapitres suivants.
    func keep(story: String, chapterStory: String, series: String, chapter: String) async throws {
        _ = try await bridge("return await window.lecteur.retenir(o)", ["serie": series, "chap": chapter, "tout": story, "chapitre": chapterStory])
    }
}
