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
        /// Change quand le PC a retiré des pages. Absent d'un PC plus ancien.
        let g: Int64?
        /// Liaison utilisée : elle change avec le PC relié.
        let p: String?
    }

    struct File {
        let size: Int64
        let date: Date
    }

    struct PageList {
        let computer: String?
        let files: [String: File]
        /// Par contenu : une page se cherche sans relire toute la liste.
        let names: [String: [String]]

        init(computer: String?, files: [String: File]) {
            self.computer = computer
            self.files = files
            names = Dictionary(grouping: files.keys) { String($0.prefix { $0 != "-" }) }
        }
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
    private var pages: (list: PageList, date: Date)?
    /// Jusqu'où va la liste gardée : la suite seule est demandée, sauf si des pages ont été retirées.
    private var listed: (removals: Int64, last: Int64)?
    private var refreshing: Task<Void, Never>?
    /// Du nouveau est arrivé, et la synchronisation ne l'a pas encore pris.
    private var hasNews = false

    var isReachable: Bool { Self.isOn && Date() > pausedUntil }
    /// Le PC a répondu il y a moins d'une minute.
    var isInTouch: Bool { isReachable && (lastContact?.timeIntervalSinceNow ?? -999) > -60 }

    private func ask(_ operation: String, _ folder: String, _ name: String = "", more: [String: String] = [:], body: Data = Data(), timeout: Double? = nil) async throws -> Answer {
        var query = ["op": operation, "d": folder].merging(more) { $1 }
        if !name.isEmpty { query["n"] = name }
        do {
            let data = try await TranslationEngine.shared.request("api/pc/relais", query, body: body, timeout: timeout)
            let wasAway = (lastContact?.timeIntervalSinceNow ?? -999) < -60
            lastContact = Date()
            failures = 0
            if wasAway { Task { @MainActor in PageExchange.shared.computerDidAppear() } }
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

    /// Vrai quand le PC a toute la page. Série et chapitre lui servent à la ranger.
    @discardableResult
    func share(_ name: String, image: Data?, bubbles: String?, series: String = "", chapter: String = "") async -> Bool {
        guard isReachable, Reachability.getConnectionType() == .wifi else { return false }
        do {
            if let bubbles { _ = try await ask("ecrire", "pages", name + ".json", body: Data(bubbles.utf8)) }
            // l'image en dernier : la page n'est complète qu'avec elle
            _ = try await ask("ecrire", "pages", name + ".jpg", more: ["s": series, "c": chapter], body: image ?? Data())
            change { $0[name] = .init(size: Int64(image?.count ?? 0), date: Date()) }
            return true
        } catch {
            LogManager.logger.info("Relais du PC : \(error)")
            return false
        }
    }

    private func change(_ edit: (inout [String: File]) -> Void) {
        guard let pages else { return }
        var files = pages.list.files
        edit(&files)
        self.pages = (.init(computer: pages.list.computer, files: files), pages.date)
    }

    func names(_ hash: String) async -> [String] { await list()?.names[hash] ?? [] }

    /// Pages que le PC a en ce moment. Rien s'il ne répond pas.
    func list() async -> PageList? {
        guard isReachable else { return nil }
        if let pages, pages.date.timeIntervalSinceNow > -20 { return pages.list }
        guard Reachability.getConnectionType() == .wifi else { return nil }
        // une seconde de marge : deux pages peuvent arriver au même instant
        let start = listed.map { max(0, $0.last - 1000) } ?? 0
        guard var answer = try? await ask("liste", "pages", more: ["j": "1", "dep": String(start)], timeout: 10) else { return nil }
        var files = pages?.list.files ?? [:]
        // des pages sont parties, le PC a changé, ou il est trop ancien pour le dire
        if answer.g == nil || answer.g != listed?.removals || answer.p != pages?.list.computer {
            files = [:]
            if start > 0 {
                guard let whole = try? await ask("liste", "pages", more: ["j": "1"], timeout: 10) else { return nil }
                answer = whole
            }
        }
        var last: Int64 = files.isEmpty ? 0 : listed?.last ?? 0
        for file in answer.l ?? [] where file.n.hasSuffix(".jpg") {
            files[String(file.n.dropLast(4))] = .init(size: file.s, date: Date(timeIntervalSince1970: Double(file.t) / 1000))
            last = max(last, file.t)
        }
        listed = answer.g.map { ($0, last) }
        let list = PageList(computer: answer.p, files: files)
        pages = (list, Date())
        return list
    }

    func pageNames() async -> [String] { await list().map { Array($0.files.keys) } ?? [] }

    /// Le PC a-t-il une version de cette page ?
    func has(_ hash: String) async -> Bool { await !names(hash).isEmpty }

    /// Rien si la page n'est plus là. Une image vide : page sans dialogue.
    func page(_ name: String) async -> (image: Data, bubbles: String?)? {
        // demandés ensemble, et attendus tous les deux : une demande abandonnée passerait pour un PC éteint
        async let picture = ask("lire", "pages", name + ".jpg", timeout: 15)
        async let text = ask("lire", "pages", name + ".json", timeout: 15)
        guard let answers = try? await (picture, text) else { return nil }
        guard let image = answers.0.b, !image.isEmpty else {
            // vide parce qu'effacée entre-temps, ou vraiment sans dialogue ? La liste le dit
            return pages?.list.files[name]?.size ?? 0 > 0 ? nil : (Data(), nil)
        }
        guard let data = answers.1.b, let bubbles = String(data: data, encoding: .utf8) else { return nil }
        return (image, bubbles)
    }

    func removePages(_ isGone: (String) -> Bool) async {
        for name in await pageNames().filter(isGone) {
            _ = try? await ask("retirer", "pages", name + ".jpg")
            _ = try? await ask("retirer", "pages", name + ".json")
            change { $0[name] = nil }
        }
    }
}
