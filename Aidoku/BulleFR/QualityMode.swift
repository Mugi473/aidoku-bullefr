//
//  QualityMode.swift
//  Yomibulle
//
//  Quand on ne lit pas, la qualité passe avant la vitesse : mémoire de l'histoire, relecture, traducteur plus lourd.
//

import AidokuRunner
import SwiftUI

@MainActor
enum QualityMode {
    static let memoryReadingKey = "Yomibulle.memoireLecture"
    static let memoryAwayKey = "Yomibulle.memoireAvance"
    static let reviewKey = "Yomibulle.relecture"
    static let paidKey = "Yomibulle.qualitePayante"
    /// Traducteur des chapitres demandés à l'avance. Absent : celui de l'avance, puis celui de la lecture.
    static let translatorKey = "Yomibulle.traducteurQualite"
    private static let pastKey = "Yomibulle.traducteursQualitePasses"
    private static let reviewedKey = "Yomibulle.chapitresRelus"

    private static func value(_ key: String, _ start: Bool) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? start }

    static var remembersWhileReading: Bool { value(memoryReadingKey, false) }
    static var remembersAway: Bool { value(memoryAwayKey, true) }
    static var reviews: Bool { value(reviewKey, true) }

    /// Choisi à part pour ce mode, et utilisable ici.
    static var translator: String? {
        guard let id = UserDefaults.standard.string(forKey: translatorKey), id != TranslationRelay.sameAsReading else { return nil }
        return id.isEmpty || TranslationEngine.shared.known.contains { $0.id == id && $0.hasKey } ? id : nil
    }

    /// Celui qui fait vraiment le travail.
    static var model: String { translator ?? TranslationRelay.ahead ?? TranslationEngine.shared.selected }

    static var pastTranslators: [String] { UserDefaults.standard.stringArray(forKey: pastKey) ?? [] }

    static func didChoose(_ id: String) {
        guard id != TranslationRelay.sameAsReading else { return }
        UserDefaults.standard.set(Array(([id] + pastTranslators.filter { $0 != id }).prefix(4)), forKey: pastKey)
    }

    /// Les simples traducteurs ne savent ni résumer ni relire : il faut une IA qui suit des consignes.
    static func canThink(_ id: String) -> Bool {
        !DeviceTranslators.isOnDevice(id) && id != "deepl" && !id.contains("translategemma")
    }

    static func isPaid(_ id: String) -> Bool {
        // l'offre gratuite de Gemini suffit
        !id.isEmpty && !id.hasPrefix("gemini") && TranslationEngine.shared.known.first { $0.id == id }?.isPaid ?? true
    }

    /// Mémoire et relecture coûtent des demandes en plus : un service payant attend l'accord donné dans les réglages.
    static func allows(_ id: String) -> Bool { canThink(id) && (!isPaid(id) || value(paidKey, false)) }

    static let need = "Il faut une IA qui suit des consignes : Gemma sur ton PC, Gemini, ChatGPT ou Claude."

    // MARK: Chapitres déjà relus

    static func isReviewed(_ id: String) -> Bool { UserDefaults.standard.stringArray(forKey: reviewedKey)?.contains(id) == true }

    static func didReview(_ id: String) {
        let list = UserDefaults.standard.stringArray(forKey: reviewedKey) ?? []
        guard !list.contains(id) else { return }
        UserDefaults.standard.set(Array((list + [id]).suffix(1500)), forKey: reviewedKey)
    }

    static func forgetReview(_ id: String) {
        guard let list = UserDefaults.standard.stringArray(forKey: reviewedKey), list.contains(id) else { return }
        UserDefaults.standard.set(list.filter { $0 != id }, forKey: reviewedKey)
    }

    static func forgetReviews() { UserDefaults.standard.removeObject(forKey: reviewedKey) }
}

/// Résumés des chapitres traduits, gardés aussi hors du moteur pour s'afficher sans l'attendre.
@MainActor
final class StoryMemory: ObservableObject {
    static let shared = StoryMemory()

    struct Entry: Codable, Equatable {
        /// Toute l'histoire jusqu'à la fin de ce chapitre.
        var story: String
        /// Ce chapitre seulement.
        var chapter: String
    }

    /// Série, puis clé de chapitre.
    @Published private(set) var entries: [String: [String: Entry]] = [:]

    private static let file = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("histoires.json")

    private init() {
        if let data = try? Data(contentsOf: Self.file) {
            entries = (try? JSONDecoder().decode([String: [String: Entry]].self, from: data)) ?? [:]
        }
    }

    private static func key(_ manga: AidokuRunner.Manga) -> String { manga.identifier.description }

    func entry(_ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter) -> Entry? { entries[Self.key(manga)]?[chapter.key] }

    func save(_ entry: Entry, _ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter) {
        entries[Self.key(manga), default: [:]][chapter.key] = entry
        try? JSONEncoder().encode(entries).write(to: Self.file, options: .atomic)
    }
}

/// Réglages du mode qualité.
struct QualityModeSection: View {
    let translators: [TranslationEngine.Translator]

    @AppStorage(QualityMode.translatorKey) private var translator = TranslationRelay.sameAsReading
    @AppStorage(QualityMode.memoryAwayKey) private var remembersAway = true
    @AppStorage(QualityMode.reviewKey) private var reviews = true
    @AppStorage(QualityMode.memoryReadingKey) private var remembersWhileReading = false
    @AppStorage(QualityMode.paidKey) private var allowsPaid = false
    @AppStorage(BackgroundTranslation.onKey) private var continuesInBackground = true

    private var added: String? {
        let durations = TranslationEngine.shared.durations.filter { $0.key.hasPrefix(TranslationEngine.reviewStep) && !$0.value.isEmpty }
        guard !durations.isEmpty else { return nil }
        return durations.sorted { $0.key < $1.key }.map { key, values in
            let middle = Double(values.sorted()[values.count / 2]) / 1000
            return "\(key.dropFirst(TranslationEngine.reviewStep.count)) : \(middle.formatted(.number.precision(.fractionLength(0...1)))) s par page"
        }.joined(separator: "\n")
    }

    var body: some View {
        Section {
            Picker("Traducteur", selection: $translator) {
                Text("Comme pour l'avance").tag(TranslationRelay.sameAsReading)
                Text("Hors ligne").tag("")
                ForEach(translators.filter { !$0.id.isEmpty && $0.hasKey }) { Text($0.name).tag($0.id) }
                if !translator.isEmpty, translator != TranslationRelay.sameAsReading, !translators.contains(where: { $0.id == translator && $0.hasKey }) {
                    Text("Indisponible ici").tag(translator)
                }
            }
            .onChange(of: translator) {
                QualityMode.didChoose(translator)
                TranslationCenter.shared.settingsDidChange()
            }
            Toggle("Mémoire de l'histoire", isOn: $remembersAway)
            Toggle("Relecture du chapitre", isOn: $reviews)
            if remembersAway || reviews || remembersWhileReading { Toggle("Aussi avec un service payant", isOn: $allowsPaid) }
        } header: {
            Text("Quand tu ne lis pas : la qualité d'abord")
        } footer: {
            Text("Pour les chapitres que tu demandes avec « Traduire ». La mémoire résume les chapitres précédents et montre tes corrections au traducteur. La relecture corrige les noms, le tu et le vous, les accords et les phrases trop longues.\n\n\(QualityMode.need)" + (added.map { "\n\nTemps ajouté :\n\($0)" } ?? ""))
        }
        Section {
            Toggle("Mémoire de l'histoire en lisant", isOn: $remembersWhileReading)
        } footer: {
            Text("Désactivée, la lecture garde sa vitesse habituelle. Activée, les pages que tu attends peuvent être un peu plus lentes.")
        }
        if BackgroundTranslation.isSupported {
            Section {
                Toggle("Continuer app fermée", isOn: $continuesInBackground)
                if !BackgroundTranslation.reports.isEmpty {
                    DisclosureGroup("Dernières fois") {
                        ForEach(Array(BackgroundTranslation.reports.enumerated()), id: \.offset) { Text($0.element).font(.footnote) }
                    }
                }
            } footer: {
                Text("iOS affiche l'avancement et peut ralentir ou arrêter la tâche : la suite reprend alors à ton retour. Fermer l'app depuis le multitâche l'arrête aussi. Fonctionne le mieux avec ton PC ou un service en ligne.")
            }
        }
    }
}
