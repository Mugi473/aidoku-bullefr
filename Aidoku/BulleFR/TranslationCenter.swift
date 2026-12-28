//
//  TranslationCenter.swift
//  Aidoku FR
//
//  File d'attente des pages à traduire, et traductions gardées sur l'appareil.
//

import CryptoKit
import UIKit

extension Notification.Name {
    /// `object` : identifiant de la page (String), ou nil si toutes les pages sont concernées.
    static let translationDidChange = Notification.Name("BulleFR.translationDidChange")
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
        let load: () async -> Data?
    }

    private(set) var states: [String: State] = [:]
    /// Augmente à chaque correction : l'image change alors que le fichier garde son nom.
    private(set) var revisions: [String: Int] = [:]
    private var hashes: [String: String] = [:]
    private var queue: [Job] = []
    private var worker: Task<Void, Never>?
    private var signatures: [String: String] = [:]
    /// Change à chaque nouveau réglage : un résultat commencé avant est ignoré.
    private var generation = 0
    /// Choisi quand le traducteur ne répond pas : hors ligne jusqu'à la fermeture du lecteur.
    private(set) var isOffline = false
    /// Un échec du traducteur arrête la file, pour ne pas répéter la même erreur à chaque page.
    private(set) var blockingError: TranslationError?
    private(set) var lastTexts: [[String]] = []

    let store = TranslationStore()

    private init() {}

    func state(of id: String) -> State? { states[id] }

    func enqueue(_ jobs: [Job]) {
        for job in jobs {
            if let index = queue.firstIndex(where: { $0.id == job.id }) {
                queue[index].priority = min(queue[index].priority, job.priority)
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

    /// Réordonne la file. Une page sans priorité est abandonnée.
    func reprioritize(_ priority: (Job) -> Int?) {
        queue = queue.compactMap { job in
            guard let value = priority(job) else {
                states[job.id] = nil
                return nil
            }
            var job = job
            job.priority = value
            return job
        }
    }

    func stop() {
        for job in queue { states[job.id] = nil }
        queue = []
    }

    /// Fin de lecture : la file se vide et le moteur rendra sa mémoire.
    func endSession() {
        stop()
        states = [:]
        isOffline = false
        blockingError = nil
        TranslationEngine.shared.releaseWhenIdle()
        Task { await store.trim() }
    }

    func retry(offline: Bool) {
        isOffline = offline
        blockingError = nil
        generation += 1
        signatures = [:]
        states = states.filter { if case .failed = $0.value { false } else { true } }
        NotificationCenter.default.post(name: .translationDidChange, object: nil)
    }

    /// Réglages modifiés : tout est à revoir, les pages déjà faites avec les mêmes réglages sont reprises du disque.
    func settingsDidChange() {
        generation += 1
        signatures = [:]
        states = [:]
        queue = []
        blockingError = nil
        isOffline = false
        NotificationCenter.default.post(name: .translationDidChange, object: nil)
    }

    private func set(_ state: State, for id: String) {
        states[id] = state
        NotificationCenter.default.post(name: .translationDidChange, object: id)
    }

    /// Enregistre une page corrigée à la main. Elle passe avant toute autre version, même si les réglages changent.
    func saveCorrection(_ change: TranslationEngine.Change, for id: String) async throws {
        guard let hash = hashes[id], let image = change.image else { return }
        let url = try await store.save(image, bubbles: change.bubbles, hash, signature: TranslationStore.correction)
        revisions[id, default: 0] += 1
        set(.translated(url), for: id)
    }

    func bubbles(for id: String) async -> String? {
        guard case .translated(let url) = states[id] else { return nil }
        return await store.bubbles(beside: url)
    }

    private func start() {
        guard worker == nil, blockingError == nil else { return }
        TranslationEngine.shared.keepAlive()
        worker = Task {
            while blockingError == nil, let index = queue.indices.min(by: { queue[$0].priority < queue[$1].priority }) {
                await run(queue.remove(at: index))
            }
            worker = nil
        }
    }

    private func signature(for series: String) async throws -> String {
        if let known = signatures[series] { return known }
        let generation = generation
        let value = try await TranslationEngine.shared.signature(series: series, offline: isOffline)
        if generation == self.generation { signatures[series] = value }
        return value
    }

    private func run(_ job: Job) async {
        let generation = generation
        set(.running, for: job.id)
        do {
            guard let data = await job.load() else {
                throw TranslationError(kind: "page", message: "Cette page est illisible.")
            }
            let hash = await Task.detached { SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined() }.value
            hashes[job.id] = hash
            if job.again {
                await store.removeCorrection(hash)
            } else {
                let signature = try await signature(for: job.series)
                if let saved = await store.find(hash, signature: signature) {
                    if generation == self.generation { set(saved.isEmpty ? .empty : .translated(saved.url), for: job.id) }
                    return
                }
            }
            let output = try await TranslationEngine.shared.translate(.init(
                data: data,
                type: data.imageMimeType,
                series: job.series,
                chapter: job.chapter,
                index: job.index,
                total: job.total,
                mode: job.mode,
                offline: isOffline,
                again: job.again
            ))
            lastTexts = output.texts
            // un résultat partiel est montré, mais sera redemandé la prochaine fois
            let url = try await store.save(output.image, bubbles: output.bubbles, hash, signature: output.isReliable ? output.signature : "partiel")
            guard generation == self.generation else { return }
            revisions[job.id, default: 0] += 1
            set(output.image == nil ? .empty : .translated(url), for: job.id)
        } catch {
            guard generation == self.generation else { return }
            let failure = error as? TranslationError
                ?? TranslationError(kind: "moteur", message: "Le moteur s'est arrêté. Réessaie.")
            LogManager.logger.error("Traduction : \(failure.kind), \(failure.message), \(error)")
            set(.failed(failure), for: job.id)
            guard failure.kind != "page" else { return }
            blockingError = failure
            for waiting in queue { set(.failed(failure), for: waiting.id) }
            queue = []
        }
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

    func find(_ hash: String, signature: String) -> (url: URL, isEmpty: Bool)? {
        let corrected = file(hash, Self.correction)
        let url = FileManager.default.fileExists(atPath: corrected.path) ? corrected : file(hash, signature)
        guard let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int else { return nil }
        // la date sert à savoir ce qui a été lu récemment
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return (url, size == 0)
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

    private func files() -> [(url: URL, size: Int, date: Date)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
    }

    func size() -> Int { files().reduce(0) { $0 + $1.size } }

    func trim() {
        let limit = UserDefaults.standard.object(forKey: Self.limitKey) as? Int ?? Self.defaultLimit
        let files = files().sorted { $0.date < $1.date }
        var total = files.reduce(0) { $0 + $1.size }
        // les pages corrigées à la main ne partent jamais toutes seules
        for file in files where total > limit * 1_000_000 && !file.url.lastPathComponent.contains("-\(Self.correction).") {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
        }
    }

    func removeAll() {
        for file in files() { try? FileManager.default.removeItem(at: file.url) }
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
