//
//  TranslationEngine.swift
//  Yomibulle
//
//  Le moteur de BulleFR : un petit serveur Go dans l'app, piloté par une page web invisible.
//

import BulleMoteur
import Security
import UIKit
import WebKit

struct TranslationError: LocalizedError {
    let kind: String
    let message: String
    var errorDescription: String? { message }
}

@MainActor
final class TranslationEngine: NSObject {
    static let shared = TranslationEngine()

    private static let folder = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("BulleFR", isDirectory: true)

    private static var address: URL?
    private static var starting: Task<URL?, Never>?

    private(set) var webView: WKWebView?
    private var loading: Task<WKWebView, Error>?
    private var loadContinuation: CheckedContinuation<Void, Error>?
    private var releaseTask: Task<Void, Never>?
    private var busyCount = 0
    /// Détail des derniers incidents, pour les journaux et l'essai automatique.
    private(set) var incidents: [String] = []
    /// Durée des dernières étapes, en millièmes de seconde.
    private(set) var durations: [String: [Int]] = [:]
    /// Dernier état connu, pour ne pas interroger le moteur à chaque page.
    private(set) var known: [Translator] = []
    private(set) var selected = ""
    weak var dialogHost: ConverterViewController?
    private(set) var lastConversion: (added: Int, failed: Int)?

    override private init() {
        super.init()
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { _ in
            // le système ferme parfois le port quand l'app est en arrière-plan
            DispatchQueue.global(qos: .userInitiated).async { BulleResume() }
        }
    }
}

// MARK: - Démarrage
extension TranslationEngine {
    /// Clé propre à l'appareil, gardée dans le trousseau : elle chiffre les clés des traducteurs.
    private nonisolated static func deviceSecret(folder: URL) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "bullefr",
            kSecAttrAccount as String: "appareil"
        ]
        var found: CFTypeRef?
        let read = query.merging([kSecReturnData as String: true]) { $1 }
        if SecItemCopyMatching(read as CFDictionary, &found) == errSecSuccess, let data = found as? Data {
            return data.base64EncodedString()
        }
        let file = folder.appendingPathComponent("appareil.bin")
        if let data = try? Data(contentsOf: file), data.count == 32 {
            return data.base64EncodedString()
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let data = Data(bytes)
        let add = query.merging([
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]) { $1 }
        if SecItemAdd(add as CFDictionary, nil) != errSecSuccess {
            // trousseau indisponible : fichier protégé par iOS
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        return data.base64EncodedString()
    }

    private nonisolated static func startServer(folder: URL) -> URL? {
        let documents = folder.appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let data = strdup(folder.path)
        let docs = strdup(documents.path)
        let secret = strdup(deviceSecret(folder: folder))
        defer {
            free(data)
            free(docs)
            free(secret)
        }
        guard let result = BulleStart(data, docs, secret) else { return nil }
        defer { free(result) }
        NativeVision.install()
        return URL(string: String(cString: result))
    }

    private func ready() async throws -> WKWebView {
        if let loading { return try await loading.value }
        let task = Task {
            var attempt = 0
            while true {
                do {
                    return try await self.load()
                } catch {
                    // le premier lancement du navigateur intégré peut échouer sur un appareil chargé
                    attempt += 1
                    guard attempt < 4 else { throw error }
                    try await Task.sleep(nanoseconds: UInt64(attempt) * 700_000_000)
                }
            }
        }
        loading = task
        do {
            return try await task.value
        } catch {
            loading = nil
            throw error
        }
    }

    func serverAddress() async -> URL? {
        if let address = Self.address { return address }
        // un seul démarrage, même si deux demandes arrivent ensemble
        let task = Self.starting ?? Task.detached(priority: .userInitiated) { [folder = Self.folder] in Self.startServer(folder: folder) }
        Self.starting = task
        let address = await task.value
        Self.starting = nil
        if Self.address == nil { Self.address = address }
        return Self.address
    }

    func bridge(_ script: String, _ options: [String: Any]) async throws -> Any? { try await call(script, ["o": options]) }

    private func load() async throws -> WKWebView {
        guard let address = await serverAddress(), address.host != nil else {
            throw TranslationError(kind: "moteur", message: "Le moteur de traduction n'a pas démarré.")
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(WeakMessageHandler(self), name: "bulle")
        configuration.userContentController.addScriptMessageHandler(DeviceTranslatorHandler(), contentWorld: .page, name: "natif")
        configuration.userContentController.addUserScript(WKUserScript(
            source: """
            window.__incidents = [];
            addEventListener('error', e => __incidents.push(String(e.message || e.target?.src || 'ressource')), true);
            addEventListener('unhandledrejection', e => __incidents.push(String(e.reason?.message || e.reason)));
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600), configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        self.webView = webView
        hide(webView)
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                loadContinuation = continuation
                webView.load(URLRequest(url: address))
            }
            _ = try await evaluate(
                webView,
                """
                for (let i = 0; !window.lecteur && i < 200; i++) await new Promise(r => setTimeout(r, 100));
                if (!window.lecteur) throw Error('pont absent : ' + window.__incidents.join(' ; '));
                return await window.lecteur.pret();
                """,
                [:]
            )
        } catch {
            note("chargement", error)
            if self.webView === webView { discard() }
            throw error
        }
        return webView
    }

    /// La page doit rester dans une fenêtre, sinon iOS la met en pause : on la glisse derrière l'écran de l'app.
    func hide(_ webView: WKWebView) {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.windows.first })
            .first
        else { return }
        webView.isUserInteractionEnabled = false
        webView.autoresizingMask = []
        webView.frame = CGRect(x: 0, y: 0, width: 400, height: 600)
        window.insertSubview(webView, at: 0)
    }

    private func note(_ step: String, _ error: Error?) {
        let details = (error as NSError?).map { "\($0.domain) \($0.code) \($0.userInfo)" } ?? ""
        let text = "\(step) : \(details)"
        incidents = incidents.suffix(9) + [text]
        LogManager.logger.error("Moteur de traduction, \(text)")
    }

    private func discard() {
        webView?.removeFromSuperview()
        webView?.configuration.userContentController.removeAllScriptMessageHandlers()
        webView = nil
        loading = nil
        // le modèle de traduction rend aussi sa mémoire
        Task { await LocalModelRunner.shared.unload() }
        finishLoading(TranslationError(kind: "moteur", message: "Le moteur de traduction s'est arrêté."))
    }

    private func finishLoading(_ error: Error?) {
        guard let continuation = loadContinuation else { return }
        loadContinuation = nil
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
    }

    /// Rend la mémoire quand plus rien ne se traduit depuis un moment.
    func releaseWhenIdle(after seconds: UInt64 = 180) {
        releaseTask?.cancel()
        releaseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            guard let self, !Task.isCancelled, busyCount == 0, dialogHost == nil else { return }
            discard()
        }
    }

    func keepAlive() {
        releaseTask?.cancel()
        releaseTask = nil
    }
}

// MARK: - Appels
extension TranslationEngine {
    private func evaluate(_ webView: WKWebView, _ script: String, _ arguments: [String: Any]) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { result in
                switch result {
                    case .success(let value): continuation.resume(returning: value)
                    case .failure(let error): continuation.resume(throwing: error)
                }
            }
        }
    }

    private func call(_ script: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        busyCount += 1
        defer { busyCount -= 1 }
        do {
            return try await evaluate(try await ready(), script, arguments)
        } catch let error as TranslationError {
            throw error
        } catch {
            // page arrêtée par le système : on repart d'une page neuve, en lui laissant le temps de libérer la mémoire
            note("appel", error)
            for attempt in 1...2 {
                discard()
                try await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000)
                do {
                    return try await evaluate(try await ready(), script, arguments)
                } catch let error as TranslationError {
                    throw error
                } catch {
                    note("nouvel appel", error)
                }
            }
            throw error
        }
    }

    struct Output {
        let signature: String
        let image: Data?
        /// Faux si le service choisi n'a pas tout traduit : le résultat n'est alors pas gardé.
        let isReliable: Bool
        /// Bulles de la page, pour pouvoir les corriger ensuite.
        let bubbles: String?
        let texts: [[String]]
    }

    /// Page dont les bulles ont été lues, en attente de sa traduction.
    struct Reading {
        let signature: String
        /// Rien si la page n'a aucun dialogue.
        let key: Int?
        let count: Int
        /// Taille conseillée d'un groupe de pages, selon le traducteur.
        let maxPages: Int
        let maxBubbles: Int
        /// Secondes à laisser entre deux demandes, pour les services qui les comptent.
        let interval: Double
    }

    struct Input {
        let data: Data
        let type: String
        let series: String
        let chapter: String
        let index: Int
        let total: Int
        let mode: String
        /// Traducteur de relais. Rien : celui des réglages.
        let relay: String?
        let again: Bool
        /// Personne n'attend cette page : le traducteur prend le temps de bien faire.
        var isQuality = false
        /// Webtoon : images collées au-dessus et en dessous, car une bulle peut être à cheval sur deux images.
        var before: Neighbour?
        var after: Neighbour?
    }

    struct Neighbour {
        let data: Data
        /// Ses bulles, si elle est déjà traduite avec les mêmes réglages.
        let bubbles: String?

        fileprivate var options: [String: Any] {
            var options: [String: Any] = ["b64": data.base64EncodedString(), "type": data.imageMimeType]
            if let bubbles { options["bulles"] = bubbles }
            return options
        }
    }

    /// Image finie : d'un seul tenant, ou en tranches pour les très longues images de webtoon.
    private func image(from result: [String: Any]) async -> Data? {
        if let text = result["b64"] as? String {
            return await Task.detached { Data(base64Encoded: text) }.value
        }
        guard
            let slices = result["tranches"] as? [String],
            let width = result["w"] as? Double, let height = result["h"] as? Double
        else { return nil }
        return await Task.detached {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            format.preferredRange = .standard
            return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
                .jpegData(withCompressionQuality: 0.92) { _ in
                    var y: CGFloat = 0
                    for slice in slices {
                        autoreleasepool {
                            guard let data = Data(base64Encoded: slice), let image = UIImage(data: data) else { return }
                            image.draw(at: CGPoint(x: 0, y: y))
                            y += image.size.height
                        }
                    }
                }
        }.value
    }

    /// Gemma en une passe au lieu de deux : deux fois plus rapide, style un peu moins travaillé.
    static let fastKey = "BulleFR.rapide"
    /// Consignes de style pour les mangas, envoyées à DeepL avec le texte.
    static let styleRulesKey = "Yomibulle.reglesDeepL"
    static var usesStyleRules: Bool { UserDefaults.standard.object(forKey: styleRulesKey) as? Bool ?? true }
    static var isFast: Bool { UserDefaults.standard.object(forKey: fastKey) as? Bool ?? true }

    /// Étape 1 : trouver et lire les bulles.
    func read(_ input: Input) async throws -> Reading {
        let base64 = await Task.detached { input.data.base64EncodedString() }.value
        var options: [String: Any] = [
            "b64": base64, "type": input.type, "serie": input.series, "chap": input.chapter,
            "i": input.index, "total": input.total, "mode": input.mode, "refaire": input.again,
            "vite": Self.isFast && !input.isQuality
        ]
        if let relay = input.relay { options["modele"] = relay }
        if let before = input.before { options["avant"] = await Task.detached { before.options }.value }
        if let after = input.after { options["apres"] = await Task.detached { after.options }.value }
        let result = try checked(try await call("return await window.lecteur.lire(o)", ["o": options]))
        guard let signature = result["sig"] as? String else {
            throw TranslationError(kind: "moteur", message: "Réponse illisible du moteur.")
        }
        time("lecture", result)
        for (step, value) in result["temps"] as? [String: Double] ?? [:] { add("lecture." + step, value) }
        let group = result["lot"] as? [String: Any]
        return Reading(
            signature: signature,
            key: result["cle"] as? Int,
            count: result["n"] as? Int ?? 0,
            maxPages: group?["pages"] as? Int ?? 1,
            maxBubbles: group?["bulles"] as? Int ?? 1,
            interval: group?["pause"] as? Double ?? 0
        )
    }

    /// Étape 2 : traduire les bulles de plusieurs pages en une demande.
    func translate(_ keys: [Int], relay: String?, again: Bool, isQuality: Bool = false) async throws {
        let remembers = (isQuality ? QualityMode.remembersAway : QualityMode.remembersWhileReading) && QualityMode.allows(relay ?? selected)
        var options: [String: Any] = [
            "cles": keys, "refaire": again, "vite": Self.isFast && !isQuality, "regles": Self.usesStyleRules, "memoire": remembers
        ]
        if let relay { options["modele"] = relay }
        let id = relay ?? selected
        let name = id.isEmpty ? "Hors ligne" : known.first { $0.id == id }?.name ?? id
        let result = try checked(try await call("return await window.lecteur.traduireLot(o)", ["o": options]))
        // une demande peut porter plusieurs pages
        if let duration = result["ms"] as? Double { add(Self.textStep + name + (isQuality ? ", mode qualité" : ""), duration / Double(max(1, keys.count))) }
    }

    /// Abandonne la demande en cours : `translate` échoue alors avec « interrompu », et ses pages restent lues.
    func interrupt() {
        webView?.evaluateJavaScript("window.lecteur.interrompre(); 1", completionHandler: nil)
    }

    /// Étape 3 : dessiner la page finie.
    func render(_ key: Int) async throws -> Output {
        var options: [String: Any] = ["cle": key]
        #if targetEnvironment(simulator)
        options["texte"] = true
        #endif
        let result = try checked(try await call("return await window.lecteur.rendre(o)", ["o": options]))
        guard let signature = result["sig"] as? String else {
            throw TranslationError(kind: "moteur", message: "Réponse illisible du moteur.")
        }
        time("dessin", result)
        return Output(
            signature: signature,
            image: await image(from: result),
            isReliable: result["sure"] as? Bool ?? true,
            bubbles: result["bulles"] as? String,
            texts: result["fr"] as? [[String]] ?? []
        )
    }

    static let reviewStep = "relecture."

    struct Fix: Identifiable, Hashable {
        let page: Int
        let bubble: Int
        let english: String
        let before: String
        let after: String
        let reason: String
        var id: String { "\(page)-\(bubble)" }
    }

    /// Chapitre fini : ce qu'il faudrait corriger, et l'histoire jusqu'ici.
    func finish(
        series: String, chapter: String, pages: [(index: Int, bubbles: String)], model: String, reviews: Bool, summarizes: Bool
    ) async throws -> (fixes: [Fix], story: StoryMemory.Entry?) {
        let options: [String: Any] = [
            "serie": series, "chap": chapter, "modele": model, "relire": reviews, "resumer": summarizes,
            "pages": pages.map { ["i": $0.index, "bulles": $0.bubbles] as [String: Any] }
        ]
        let result = try checked(try await call("return await window.lecteur.finir(o)", ["o": options]))
        if let duration = result["ms"] as? Double {
            add(Self.reviewStep + (known.first { $0.id == model }?.name ?? model), duration / Double(max(1, pages.count)))
        }
        let fixes = (result["corrections"] as? [[String: Any]] ?? []).compactMap { item -> Fix? in
            guard let page = item["i"] as? Int, let bubble = item["k"] as? Int, let after = item["fr"] as? String else { return nil }
            return Fix(
                page: page, bubble: bubble, english: item["en"] as? String ?? "",
                before: item["avant"] as? String ?? "", after: after, reason: item["pourquoi"] as? String ?? ""
            )
        }
        let story = result["resume"] as? String ?? ""
        return (fixes, story.isEmpty ? nil : .init(story: story, chapter: result["chapitre"] as? String ?? ""))
    }

    /// Change des répliques d'une page déjà traduite, et la redessine.
    func apply(_ texts: [Int: String], to input: Input, bubbles: String) async throws -> (image: Data, bubbles: String) {
        let base64 = await Task.detached { input.data.base64EncodedString() }.value
        let options: [String: Any] = [
            "b64": base64, "type": input.type, "serie": input.series, "chap": input.chapter, "i": input.index, "mode": input.mode,
            "bulles": bubbles, "textes": Dictionary(uniqueKeysWithValues: texts.map { (String($0.key), $0.value) })
        ]
        let result = try checked(try await call("return await window.lecteur.appliquer(o)", ["o": options]))
        guard let image = await image(from: result), let bubbles = result["bulles"] as? String else {
            throw TranslationError(kind: "moteur", message: "La page corrigée n'a pas pu être dessinée.")
        }
        return (image, bubbles)
    }

    /// Textes simples : résumé d'une série, titres de chapitres.
    func texts(_ list: [String], series: String, model: String) async throws -> [String] {
        let result = try checked(try await call("return await window.lecteur.textes(o)", ["o": ["l": list, "serie": series, "modele": model] as [String: Any]]))
        return result["l"] as? [String] ?? []
    }

    /// Pages lues qui ne sont plus voulues.
    func forget(_ keys: [Int]) {
        guard !keys.isEmpty else { return }
        webView?.evaluateJavaScript("window.lecteur.oublier(\(keys)); 1", completionHandler: nil)
    }

    private func time(_ step: String, _ result: [String: Any]) {
        if let duration = result["ms"] as? Double { add(step, duration) }
    }

    static let textStep = "texte."

    private func add(_ step: String, _ duration: Double) {
        durations[step, default: []].append(Int(duration))
        durations[step] = durations[step]?.suffix(20)
    }

    func forgetDurations() { durations = [:] }

    /// Ouvre une page traduite pour la corriger.
    func openPage(_ input: Input, bubbles: String) async throws -> PageDialogues {
        let base64 = await Task.detached { input.data.base64EncodedString() }.value
        let options: [String: Any] = [
            "b64": base64, "type": input.type, "serie": input.series, "chap": input.chapter,
            "i": input.index, "mode": input.mode, "bulles": bubbles
        ]
        let result = try checked(try await call("return await window.lecteur.page(o)", ["o": options]))
        return PageDialogues(result["vue"] as? [String: Any] ?? [:])
    }

    struct Change {
        let image: Data?
        let bubbles: String
        let dialogues: PageDialogues
        let message: String
    }

    /// Une page sans bulle s'ouvre aussi, pour en ajouter une.
    func change(_ operation: String, bubble: Int, value: Any? = nil) async throws -> Change {
        var options: [String: Any] = ["op": operation, "k": bubble]
        if let value { options["v"] = value }
        let result = try checked(try await call("return await window.lecteur.agir(o)", ["o": options]))
        return Change(
            image: await image(from: result),
            bubbles: result["bulles"] as? String ?? "",
            dialogues: PageDialogues(result["vue"] as? [String: Any] ?? [:]),
            message: result["msg"] as? String ?? ""
        )
    }

    /// Reporte dans une image les bulles à cheval qui ont changé dans l'image voisine. Rien si elles sont déjà pareilles.
    func graft(_ input: Input, bubbles: String, from source: String, isAbove: Bool) async throws -> (image: Data, bubbles: String)? {
        let base64 = await Task.detached { input.data.base64EncodedString() }.value
        let options: [String: Any] = [
            "b64": base64, "type": input.type, "serie": input.series, "chap": input.chapter,
            "i": input.index, "mode": input.mode, "bulles": bubbles, "source": source, "d": isAbove ? -1 : 1
        ]
        let result = try checked(try await call("return await window.lecteur.greffe(o)", ["o": options]))
        guard let image = await self.image(from: result), let bubbles = result["bulles"] as? String else { return nil }
        return (image, bubbles)
    }

    func versions(bubble: Int) async throws -> [String] {
        let options: [String: Any] = ["op": "versions", "k": bubble]
        return try checked(try await call("return await window.lecteur.agir(o)", ["o": options]))["versions"] as? [String] ?? []
    }

    func closePage() {
        webView?.evaluateJavaScript("window.lecteur.fermerPage(); 1", completionHandler: nil)
    }

    private func checked(_ value: Any?) throws -> [String: Any] {
        let result = value as? [String: Any] ?? [:]
        if let message = result["err"] as? String {
            throw TranslationError(kind: result["kind"] as? String ?? "autre", message: message)
        }
        return result
    }

    /// Change dès que le traducteur, le style, le lexique ou les personnages changent.
    /// La première est celle des nouvelles pages, les autres restent acceptées.
    func signatures(series: String, mode: String, models: [String]) async throws -> [[String]] {
        let options: [String: Any] = ["serie": series, "mode": mode, "vite": Self.isFast, "modeles": models]
        return try await call("return await window.lecteur.signatures(o)", ["o": options]) as? [[String]] ?? []
    }

    struct Translator: Identifiable, Hashable {
        let id: String
        let name: String
        let service: String
        let hasKey: Bool
        let isPaid: Bool
    }

    /// Réglages modifiés : la liste sera relue.
    func forgetTranslators() { known = [] }

    func translators() async throws -> (list: [Translator], selected: String) {
        let result = try await call("return await window.lecteur.etat()") as? [String: Any] ?? [:]
        let list = (result["traducteurs"] as? [[String: Any]] ?? []).map {
            Translator(
                id: $0["id"] as? String ?? "",
                name: $0["nom"] as? String ?? "",
                service: $0["service"] as? String ?? "",
                hasKey: $0["cle"] as? Bool ?? false,
                isPaid: $0["payant"] as? Bool ?? false
            )
        }
        known = list
        selected = result["choisi"] as? String ?? ""
        return (list, selected)
    }

    func select(_ id: String) async throws -> Bool {
        let isDone = try await call("return await window.lecteur.choisir(m)", ["m": id]) as? Bool ?? false
        if isDone { selected = id }
        return isDone
    }

    /// Lit ou change un réglage du moteur : clés, style, lexique, personnages, liaison.
    func setting(_ name: String, _ values: [String: Any] = [:]) async throws -> [String: Any] {
        try checked(try await call("return await window.lecteur.reglage(o)", ["o": values.merging(["q": name]) { $1 }]))
    }

    func openConverter() async throws {
        _ = try await call("return await window.lecteur.ouvrir()")
    }

    func prepare() async throws { _ = try await ready() }

    /// Range les fichiers convertis dans les fichiers locaux et la bibliothèque.
    func storeConverted() async {
        let folder = Self.folder.appendingPathComponent("Documents/Traduits", isDirectory: true)
        let result = await LocalFileManager.shared.importConverted(from: folder)
        let message = switch (result.added, result.failed) {
            case (0, _): "Les fichiers convertis n'ont pas pu être rangés. Vérifie la place libre."
            case (1, 0): "C'est rangé dans ta bibliothèque."
            case (let added, 0): "\(added) fichiers rangés dans ta bibliothèque."
            case (let added, let failed): "\(added) rangés dans ta bibliothèque, \(failed) en échec. Vérifie la place libre."
        }
        lastConversion = (result.added, result.failed)
        if CloudOptions.sendsConverted, CloudFolder.isChosen { Task { await CloudSync.shared.uploadLocalFiles(only: result.paths) } }
        guard let dialogHost, dialogHost.presentedViewController == nil else { return }
        let alert = UIAlertController(title: result.added > 0 ? "Conversion terminée" : nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        dialogHost.present(alert, animated: true)
    }

    #if targetEnvironment(simulator)
    func debug(_ script: String) async -> Any? { try? await call(script) }
    #endif

    func closeDialog() {
        webView?.evaluateJavaScript("window.lecteur.fermer()", completionHandler: nil)
    }
}

// MARK: - Page web
extension TranslationEngine: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        finishLoading(nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?, withError error: Error) {
        finishLoading(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: Error) {
        finishLoading(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // mémoire insuffisante : la page repartira à la prochaine demande
        guard webView === self.webView else { return }
        note("page arrêtée par le système", nil)
        dialogHost?.engineDidStop()
        discard()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let url = action.request.url
        let isHome = url?.host == Self.address?.host && url?.port == Self.address?.port
        decisionHandler(isHome || url?.scheme == "about" ? .allow : .cancel)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor () -> Void
    ) {
        guard let dialogHost else { return completionHandler() }
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        dialogHost.present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (Bool) -> Void
    ) {
        guard let dialogHost else { return completionHandler(false) }
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Annuler", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        dialogHost.present(alert, animated: true)
    }
}

extension TranslationEngine: WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard
            message.frameInfo.isMainFrame,
            let body = message.body as? [String: Any],
            let command = body["cmd"] as? String
        else { return }
        switch command {
            case "ferme": dialogHost?.dismiss(animated: true)
            case "converti": Task { await storeConverted() }
            default: break
        }
    }
}

/// Traductions faites par l'appareil, demandées par la page.
private final class DeviceTranslatorHandler: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(
        _ controller: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        guard message.frameInfo.isMainFrame, let text = message.body as? String else { return replyHandler(nil, "refusé") }
        Task { @MainActor in replyHandler(await DeviceTranslators.answer(text), nil) }
    }
}

private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
