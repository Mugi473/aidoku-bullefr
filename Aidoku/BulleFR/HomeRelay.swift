//
//  HomeRelay.swift
//  Yomibulle
//
//  À la maison, le PC relié passe les petits fichiers de synchronisation et les pages traduites d'un appareil à l'autre, sans attendre iCloud.
//  iCloud reste écrit en plus : il sert ailleurs, ou quand le PC est éteint.
//

import Foundation

actor HomeRelay {
    static let shared = HomeRelay()
    static let onKey = "Yomibulle.relaisMaison"
    private static let kinds = ["avance", "bibliotheque", "marques"]

    private struct Remote: Decodable {
        let n: String
        let t: Int64
        let s: Int64
    }

    private struct Answer: Decodable {
        let l: [Remote]?
        let b: Data?
    }

    nonisolated static var isOn: Bool { CloudFolder.isChosen && UserDefaults.standard.object(forKey: onKey) as? Bool ?? true }

    /// PC éteint ou hors de portée : inutile de le chercher à chaque fois.
    private var pausedUntil = Date.distantPast
    private var failures = 0
    /// Dernier échange réussi.
    private(set) var lastContact: Date?
    /// Fichiers des autres appareils, tels que le PC les a donnés.
    private var received: [String: (stamp: Int64, data: Data)] = [:]
    /// Derniers fichiers d'ici, et ceux que le PC a déjà.
    private var own: [String: Data] = [:]
    private var pushed: [String: Data] = [:]
    private var pages: (names: Set<String>, date: Date)?
    private var refreshing: Task<Void, Never>?
    /// Du nouveau est arrivé, et la synchronisation ne l'a pas encore pris.
    private var hasNews = false

    var isReachable: Bool { Self.isOn && Date() > pausedUntil }
    /// Le PC a répondu il y a moins d'une minute.
    var isInTouch: Bool { isReachable && (lastContact?.timeIntervalSinceNow ?? -999) > -60 }

    private func ask(_ operation: String, _ folder: String, _ name: String = "", body: Data = Data(), timeout: Double? = nil) async throws -> Answer {
        var query = ["op": operation, "d": folder]
        if !name.isEmpty { query["n"] = name }
        do {
            let data = try await TranslationEngine.shared.request("api/pc/relais", query, body: body, timeout: timeout)
            lastContact = Date()
            failures = 0
            return try JSONDecoder().decode(Answer.self, from: data)
        } catch {
            // un raté isolé ne coûte que quelques secondes, un PC éteint n'est plus cherché que toutes les deux minutes
            pausedUntil = Date().addingTimeInterval(min(120, 8 * pow(2, Double(failures))))
            failures += 1
            throw error
        }
    }

    /// L'app revient à l'écran : le PC a pu être allumé entre-temps.
    func wake() {
        pausedUntil = .distantPast
        failures = 0
    }

    /// Envoie ce qui a changé ici et prend ce qui a changé ailleurs. Vrai s'il y a du nouveau.
    func refresh() async -> Bool {
        await run()
        defer { hasNews = false }
        return hasNews
    }

    private func run() async {
        if let refreshing { return await refreshing.value }
        guard isReachable, Reachability.getConnectionType() == .wifi else { return }
        let task = Task { await exchange() }
        refreshing = task
        await task.value
        refreshing = nil
    }

    private func exchange() async {
        do {
            for (name, data) in own where pushed[name] != data {
                _ = try await ask("ecrire", "synchro", name, body: data)
                pushed[name] = data
            }
            for file in try await ask("liste", "synchro").l ?? [] where !file.n.contains(CloudSync.device) && file.n.hasSuffix(".json") {
                guard received[file.n]?.stamp != file.t, let data = try await ask("lire", "synchro", file.n).b else { continue }
                // le même contenu, réécrit : rien de nouveau
                if received[file.n]?.data != data { hasNews = true }
                received[file.n] = (file.t, data)
            }
        } catch {
            LogManager.logger.info("Relais du PC : \(error)")
        }
    }

    func save(_ kind: String, _ data: Data) async {
        guard Self.isOn, Self.kinds.contains(kind) else { return }
        own["\(kind)-\(CloudSync.device).json"] = data
        // ce qui arrive en même temps reste signalé pour la prochaine synchronisation
        await run()
    }

    /// Fichiers des autres appareils. Ils s'ajoutent à ceux d'iCloud : le changement le plus récent gagne de toute façon.
    func files(_ kind: String) -> [Data] {
        guard Self.isOn else { return [] }
        return received.filter { $0.key.hasPrefix(kind + "-") }.map(\.value.data)
    }

    // MARK: Pages traduites

    func share(_ name: String, image: Data?, bubbles: String?) async {
        guard isReachable, Reachability.getConnectionType() == .wifi else { return }
        do {
            if let bubbles { _ = try await ask("ecrire", "pages", name + ".json", body: Data(bubbles.utf8)) }
            // l'image en dernier : la page n'est complète qu'avec elle
            _ = try await ask("ecrire", "pages", name + ".jpg", body: image ?? Data())
            pages?.names.insert(name)
        } catch {
            LogManager.logger.info("Relais du PC : \(error)")
        }
    }

    func pageNames() async -> Set<String> {
        guard isReachable else { return [] }
        if let pages, pages.date.timeIntervalSinceNow > -20 { return pages.names }
        guard Reachability.getConnectionType() == .wifi, let list = try? await ask("liste", "pages", timeout: 6).l else { return [] }
        let names = Set(list.map(\.n).filter { $0.hasSuffix(".jpg") }.map { String($0.dropLast(4)) })
        pages = (names, Date())
        return names
    }

    /// Le PC a-t-il une version de cette page ?
    func has(_ hash: String) async -> Bool { await pageNames().contains { $0.hasPrefix(hash + "-") } }

    /// Rien si la page n'est plus là. Une image vide : page sans dialogue.
    func page(_ name: String) async -> (image: Data, bubbles: String?)? {
        // demandés ensemble, et attendus tous les deux : une demande abandonnée passerait pour un PC éteint
        async let picture = ask("lire", "pages", name + ".jpg", timeout: 15)
        async let text = ask("lire", "pages", name + ".json", timeout: 15)
        guard let answers = try? await (picture, text) else { return nil }
        guard let image = answers.0.b, !image.isEmpty else { return (Data(), nil) }
        guard let data = answers.1.b, let bubbles = String(data: data, encoding: .utf8) else { return nil }
        return (image, bubbles)
    }

    func removePages(_ isGone: (String) -> Bool) async {
        for name in await pageNames().filter(isGone) {
            _ = try? await ask("retirer", "pages", name + ".jpg")
            _ = try? await ask("retirer", "pages", name + ".json")
            pages?.names.remove(name)
        }
    }
}
