//
//  DeviceTranslators.swift
//  Yomibulle
//
//  Traducteurs qui tournent sur l'appareil : le traducteur d'Apple, l'IA d'Apple, et les modèles téléchargés.
//

import SwiftUI
import Translation
#if canImport(FoundationModels)
import FoundationModels
#endif

@MainActor
enum DeviceTranslators {
    struct Request: Decodable {
        struct Bubble: Decodable {
            let id: Int
            let en: String
        }
        struct Line: Decodable {
            let en: String
            let fr: String
        }
        struct Person: Decodable {
            let nom: String
            let genre: String?
            let details: String?
        }
        let cmd: String
        var model: String?
        var bubbles: [Bubble]?
        var only: [Int]?
        var previous: [Line]?
        var people: [Person]?
        var rel: [String]?
        var vary: Bool?
    }

    /// Dernière erreur de l'IA d'Apple, pour l'essai automatique.
    private(set) static var intelligenceError = ""
    static let appleID = "apple"
    static let appleIntelligenceID = "apple-ia"

    /// Moteur hors ligne, outils d'Apple et modèles téléchargés.
    static func isOnDevice(_ id: String) -> Bool { id.isEmpty || id == appleID || id == appleIntelligenceID || id.hasPrefix("ia:") }

    /// Consignes données à l'IA d'Apple. Modifiables dans les réglages.
    static let guidelinesKey = "Yomibulle.consignesIA"
    static let usualGuidelines = """
        Tu es le traducteur d'une maison d'édition de mangas. Tu traduis des dialogues de fiction, de l'anglais vers le français. \
        Écris un français parlé et naturel. Rends les expressions par leur équivalent, jamais mot à mot. \
        Garde le même tutoiement ou vouvoiement entre deux personnages. Reste aussi court que l'anglais.
        """
    private static var guidelines: String {
        let own = UserDefaults.standard.string(forKey: guidelinesKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return own.isEmpty ? usualGuidelines : String(own.prefix(1500))
    }
    private static let english = Locale.Language(identifier: "en")
    private static let french = Locale.Language(identifier: "fr")

    /// Traducteurs utilisables maintenant, ou après un simple téléchargement proposé par iOS.
    static func available() async -> [String] {
        var list: [String] = []
        if await appleStatus() != .unavailable { list.append(appleID) }
        if intelligenceProblem == nil { list.append(appleIntelligenceID) }
        return list + LocalModel.allCases.filter { LocalModelStore.shared.isInstalled($0) }.map(\.rawValue)
    }

    /// Ce qui empêche d'utiliser l'IA d'Apple. Rien si elle est prête.
    static var intelligenceProblem: String? {
        #if canImport(FoundationModels)
        guard #available(iOS 26.0, *) else { return "Il faut iOS ou iPadOS 26." }
        switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(.deviceNotEligible): return "Cet appareil n'est pas compatible avec Apple Intelligence."
            case .unavailable(.appleIntelligenceNotEnabled): return "Active Apple Intelligence dans les Réglages de l'appareil."
            case .unavailable(.modelNotReady): return "Apple Intelligence se télécharge encore. Réessaie plus tard."
            default: return "Apple Intelligence n'est pas disponible."
        }
        #else
        return "Il faut iOS ou iPadOS 26."
        #endif
    }

    /// Réponse au moteur, en JSON.
    static func answer(_ text: String) async -> String {
        func encode(_ value: [String: Any]) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: value) else { return "{}" }
            return String(data: data, encoding: .utf8) ?? "{}"
        }
        guard let request = try? JSONDecoder().decode(Request.self, from: Data(text.utf8)) else {
            return encode(["kind": "moteur", "msg": "Demande illisible."])
        }
        if request.cmd == "liste" { return encode(["modeles": await available()]) }
        do {
            let result = try await translate(request)
            return encode([
                "t": result.map { ["id": $0.key, "fr": $0.value] as [String: Any] },
                "notes": "", "cost": 0
            ])
        } catch let error as TranslationFailure {
            return encode(["kind": error.kind, "msg": error.message])
        } catch {
            LogManager.logger.error("Traducteur de l'appareil : \(error)")
            return encode(["kind": "local", "msg": "Le traducteur de l'appareil a échoué. Réessaie, ou choisis-en un autre."])
        }
    }

    struct TranslationFailure: Error {
        let kind: String
        let message: String
    }

    private static func translate(_ request: Request) async throws -> [Int: String] {
        let all = request.bubbles ?? []
        let only = Set(request.only ?? [])
        let wanted = only.isEmpty ? all : all.filter { only.contains($0.id) }
        guard !wanted.isEmpty else { return [:] }
        guard #available(iOS 26.0, *) else { throw TranslationFailure(kind: "local", message: "Il faut iOS ou iPadOS 26.") }

        switch request.model {
            case appleID:
                return try await apple(wanted)
            case appleIntelligenceID:
                let about = context(request)
                var result = try await inGroups(wanted, previous: request.previous ?? []) { prompt, previous, _ in
                    try await intelligence(prompt, about: about, previous: previous)
                }
                // ce que l'IA refuse ou oublie passe par le traducteur d'Apple, puis par le moteur hors ligne
                let missing = wanted.filter { result[$0.id] == nil }
                if !missing.isEmpty, let rest = try? await apple(missing) { result.merge(rest) { first, _ in first } }
                return result
            default:
                guard let model = LocalModel(rawValue: request.model ?? ""), LocalModelStore.shared.isInstalled(model) else {
                    throw TranslationFailure(kind: "local", message: "Ce modèle n'est pas téléchargé. Ouvre les réglages de traduction.")
                }
                // iOS interdit la carte graphique en arrière-plan
                while UIApplication.shared.applicationState == .background { try await Task.sleep(nanoseconds: 500_000_000) }
                let url = LocalModelStore.shared.file(model)
                return try await inGroups(wanted, previous: []) { prompt, _, count in
                    try await LocalModelRunner.shared.generate(model, at: url, prompt: prompt, lines: count)
                }
        }
    }

    // MARK: Traducteur d'Apple

    enum AppleStatus { case installed, downloadable, unavailable }

    static func appleStatus() async -> AppleStatus {
        guard #available(iOS 26.0, *) else { return .unavailable }
        return switch await LanguageAvailability().status(from: english, to: french) {
            case .installed: .installed
            case .supported: .downloadable
            default: .unavailable
        }
    }

    /// Prêt depuis la dernière vérification, et session déjà ouverte : les refaire à chaque page prend du temps.
    private static var isAppleReady = false
    private static var appleSession: Any?

    @available(iOS 26.0, *)
    private static func apple(_ bubbles: [Request.Bubble]) async throws -> [Int: String] {
        let status = isAppleReady ? .installed : await appleStatus()
        if status == .unavailable {
            throw TranslationFailure(kind: "local", message: "Le traducteur d'Apple n'est pas disponible sur cet appareil.")
        }
        guard status == .installed else {
            throw TranslationFailure(
                kind: "langue",
                message: "Le français du traducteur d'Apple n'est pas encore téléchargé. Ouvre les réglages de traduction, puis touche Télécharger."
            )
        }
        isAppleReady = true
        let requests = bubbles.map { TranslationSession.Request(sourceText: $0.en, clientIdentifier: String($0.id)) }
        func run(_ session: TranslationSession) async throws -> [Int: String] {
            var result: [Int: String] = [:]
            for response in try await session.translations(from: requests) {
                guard let id = response.clientIdentifier.flatMap(Int.init) else { continue }
                result[id] = response.targetText
            }
            return result
        }
        if let session = appleSession as? TranslationSession, let result = try? await run(session), !result.isEmpty { return result }
        // première page, ou session fermée par iOS
        appleSession = nil
        var sessions: [TranslationSession] = []
        if #available(iOS 26.4, *) {
            // la version soignée s'appuie sur Apple Intelligence : 25 fois plus lente sur iPad, et l'IA d'Apple fait mieux
            sessions = [
                .init(installedSource: english, target: french, preferredStrategy: .lowLatency),
                .init(installedSource: english, target: french, preferredStrategy: .highFidelity)
            ]
        } else {
            sessions = [.init(installedSource: english, target: french)]
        }
        var problem: Error?
        for session in sessions {
            do {
                let result = try await run(session)
                guard !result.isEmpty else { continue }
                appleSession = session
                return result
            } catch {
                problem = error
            }
        }
        isAppleReady = false
        if let problem { throw problem }
        return [:]
    }

    /// Textes simples, dans le même ordre. Rien si Apple ne peut pas les traduire ici.
    static func texts(_ list: [String]) async -> [String]? {
        guard #available(iOS 26.0, *), await appleStatus() == .installed else { return nil }
        let bubbles = list.enumerated().map { Request.Bubble(id: $0.offset, en: $0.element) }
        guard let result = try? await apple(bubbles), !result.isEmpty else { return nil }
        return list.indices.map { result[$0] ?? "" }
    }

    // MARK: IA d'Apple

    /// Personnages de la série et qui tutoie qui, en quelques lignes : la mémoire de ce modèle est courte.
    private static func context(_ request: Request) -> String {
        let people = (request.people ?? []).prefix(8).map { person in
            let details = [person.genre, person.details].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
            return details.isEmpty ? person.nom : "\(person.nom) (\(details.prefix(80)))"
        }
        let lines = [people.isEmpty ? "" : "Personnages : " + people.joined(separator: " ; ") + "."] + (request.rel ?? []).prefix(8).map { $0 + "." }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    @available(iOS 26.0, *)
    private static func intelligence(_ prompt: String, about: String, previous: [Request.Line]) async throws -> String {
        #if canImport(FoundationModels)
        if let intelligenceProblem { throw TranslationFailure(kind: "local", message: intelligenceProblem) }
        let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
        var instructions = guidelines
        if !about.isEmpty { instructions += "\n\n" + about }
        if !previous.isEmpty {
            instructions += "\n\nRépliques juste avant, déjà traduites. Elles servent seulement à suivre la conversation :\n"
                + previous.suffix(6).map { "\($0.en.prefix(140)) → \($0.fr.prefix(140))" }.joined(separator: "\n")
        }
        instructions += "\n\nRéponds uniquement par les répliques demandées, traduites, avec le même numéro au début de chaque ligne."
        let session = LanguageModelSession(model: model, instructions: instructions)
        do {
            return try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.2)).content
        } catch {
            // refus du modèle : le traducteur d'Apple prend le relais pour ces bulles
            LogManager.logger.info("IA d'Apple : \(error)")
            let text = "\(error)"
            intelligenceError = text
            if ["guardrail", "refus", "sensitive"].contains(where: text.lowercased().contains) { return "" }
            throw TranslationFailure(kind: "local", message: "L'IA d'Apple n'a pas répondu. Vérifie qu'Apple Intelligence est bien activé, en français.")
        }
        #else
        return ""
        #endif
    }

    // MARK: Répliques numérotées

    /// Les petits modèles suivent mal une longue liste : douze répliques à la fois.
    private static func inGroups(
        _ bubbles: [Request.Bubble],
        previous: [Request.Line],
        generate: (String, [Request.Line], Int) async throws -> String
    ) async throws -> [Int: String] {
        var result: [Int: String] = [:]
        var previous = previous
        for start in stride(from: 0, to: bubbles.count, by: 12) {
            try Task.checkCancellation()
            let group = Array(bubbles[start..<min(start + 12, bubbles.count)])
            let lines = parse(try await generate(number(group.map(\.en)), previous, group.count), count: group.count)
            for (index, line) in lines { result[group[index].id] = line }
            previous += lines.sorted { $0.key < $1.key }.map { .init(en: group[$0.key].en, fr: $0.value) }
        }
        return result
    }

    static func number(_ lines: [String]) -> String {
        lines.enumerated().map { "\($0.offset + 1). \($0.element.replacingOccurrences(of: "\n", with: " "))" }.joined(separator: "\n")
    }

    static func parse(_ text: String, count: Int) -> [Int: String] {
        var result: [Int: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            let digits = line.prefix(while: \.isNumber)
            let rest = line.dropFirst(digits.count)
            guard let number = Int(digits), (1...count).contains(number), let mark = rest.first, ".):".contains(mark) else { continue }
            let content = rest.dropFirst().trimmingCharacters(in: .whitespaces)
            if !content.isEmpty, result[number - 1] == nil { result[number - 1] = content }
        }
        // une seule réplique : le numéro est parfois oublié
        if count == 1, result.isEmpty {
            let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty, !content.contains("\n") { result[0] = content }
        }
        return result
    }
}

/// Fait apparaître la fenêtre d'iOS qui télécharge l'anglais et le français.
struct AppleLanguageDownload: ViewModifier {
    @Binding var isRequested: Bool
    let onEnd: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.modifier(Download(isRequested: $isRequested, onEnd: onEnd))
        } else {
            content
        }
    }

    @available(iOS 18.0, *)
    private struct Download: ViewModifier {
        @Binding var isRequested: Bool
        let onEnd: () -> Void
        @State private var configuration: TranslationSession.Configuration?

        func body(content: Content) -> some View {
            content
                .translationTask(configuration) { session in
                    try? await session.prepareTranslation()
                    isRequested = false
                    onEnd()
                }
                .onChange(of: isRequested) {
                    guard isRequested else { return }
                    if configuration == nil {
                        configuration = .init(source: .init(identifier: "en"), target: .init(identifier: "fr"))
                    } else {
                        configuration?.invalidate()
                    }
                }
        }
    }
}
