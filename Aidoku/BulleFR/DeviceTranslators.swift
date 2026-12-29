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
        let cmd: String
        var model: String?
        var bubbles: [Bubble]?
        var only: [Int]?
        var previous: [Line]?
        var vary: Bool?
    }

    /// Dernière erreur de l'IA d'Apple, pour l'essai automatique.
    private(set) static var intelligenceError = ""
    static let appleID = "apple"
    static let appleIntelligenceID = "apple-ia"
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
                var result = try await inGroups(wanted, previous: request.previous ?? [], generate: intelligence)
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
                return try await inGroups(wanted, previous: request.previous ?? []) { prompt, count in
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

    @available(iOS 26.0, *)
    private static func apple(_ bubbles: [Request.Bubble]) async throws -> [Int: String] {
        let status = await appleStatus()
        if status == .unavailable {
            throw TranslationFailure(kind: "local", message: "Le traducteur d'Apple n'est pas disponible sur cet appareil.")
        }
        guard status == .installed else {
            throw TranslationFailure(
                kind: "langue",
                message: "Le français du traducteur d'Apple n'est pas encore téléchargé. Ouvre les réglages de traduction, puis touche Télécharger."
            )
        }
        let requests = bubbles.map { TranslationSession.Request(sourceText: $0.en, clientIdentifier: String($0.id)) }
        func run(_ session: TranslationSession) async throws -> [Int: String] {
            var result: [Int: String] = [:]
            for response in try await session.translations(from: requests) {
                guard let id = response.clientIdentifier.flatMap(Int.init) else { continue }
                result[id] = response.targetText
            }
            return result
        }
        if #available(iOS 26.4, *) {
            // la version soignée s'appuie sur Apple Intelligence quand elle est là
            if let result = try? await run(.init(installedSource: english, target: french, preferredStrategy: .highFidelity)), !result.isEmpty {
                return result
            }
            return try await run(.init(installedSource: english, target: french, preferredStrategy: .lowLatency))
        }
        return try await run(.init(installedSource: english, target: french))
    }

    // MARK: IA d'Apple

    @available(iOS 26.0, *)
    private static func intelligence(_ prompt: String, _ count: Int) async throws -> String {
        #if canImport(FoundationModels)
        if let intelligenceProblem { throw TranslationFailure(kind: "local", message: intelligenceProblem) }
        let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
        let session = LanguageModelSession(model: model, instructions: """
            Tu es le traducteur d'une maison d'édition de mangas. Tu traduis des dialogues de fiction, de l'anglais vers le français. \
            Écris un français parlé et naturel. Rends les expressions par leur équivalent, jamais mot à mot. \
            Garde le même tutoiement ou vouvoiement entre deux personnages. Reste aussi court que l'anglais. \
            Réponds uniquement par les répliques traduites, avec le même numéro au début de chaque ligne.
            """)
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
        generate: (String, Int) async throws -> String
    ) async throws -> [Int: String] {
        var result: [Int: String] = [:]
        for start in stride(from: 0, to: bubbles.count, by: 12) {
            try Task.checkCancellation()
            let group = Array(bubbles[start..<min(start + 12, bubbles.count)])
            let lines = parse(try await generate(number(group.map(\.en)), group.count), count: group.count)
            for (index, line) in lines { result[group[index].id] = line }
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
