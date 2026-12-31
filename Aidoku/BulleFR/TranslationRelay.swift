//
//  TranslationRelay.swift
//  Yomibulle
//
//  Qui prend la suite quand le traducteur choisi ne répond pas, et préparation du chapitre suivant.
//

import SwiftUI

@MainActor
enum TranslationRelay {
    static let onKey = "Yomibulle.relais"
    static let firstKey = "Yomibulle.relais1"
    static let secondKey = "Yomibulle.relais2"
    static let nextKey = "Yomibulle.chapitreSuivant"
    static let nextPaidKey = "Yomibulle.chapitreSuivantPayant"

    /// Traducteur des chapitres préparés à l'avance. Absent : le même que pour la lecture.
    static let aheadKey = "Yomibulle.traducteurAvance"
    static let sameAsReading = "="
    /// Traducteurs déjà utilisés à l'avance : leurs pages restent bonnes si l'on en change.
    private static let pastAheadKey = "Yomibulle.traducteursAvancePasses"

    /// Trop lent, ou limité en demandes, pour des pages que l'on attend à l'écran.
    static func isLiveCapable(_ id: String) -> Bool { !id.hasPrefix("gemini") && !id.contains("26b") }

    /// Rien si c'est le même que pour la lecture, ou s'il n'est pas disponible.
    static var ahead: String? {
        guard let id = UserDefaults.standard.string(forKey: aheadKey), id != sameAsReading, id != TranslationEngine.shared.selected else { return nil }
        return id.isEmpty || TranslationEngine.shared.known.contains { $0.id == id && $0.hasKey } ? id : nil
    }

    static var aheadModels: [String] {
        let past = UserDefaults.standard.stringArray(forKey: pastAheadKey) ?? []
        let chosen = [QualityMode.translator, ahead].compactMap { $0 }
        var seen: Set<String> = [TranslationEngine.shared.selected]
        return (chosen + QualityMode.pastTranslators + past)
            .filter { seen.insert($0).inserted }
            .filter { id in id.isEmpty || TranslationEngine.shared.known.contains { $0.id == id } }
    }

    static func didChooseAhead(_ id: String) {
        guard id != sameAsReading else { return }
        let past = UserDefaults.standard.stringArray(forKey: pastAheadKey) ?? []
        UserDefaults.standard.set(Array(([id] + past.filter { $0 != id }).prefix(4)), forKey: pastAheadKey)
    }

    private static func value(_ key: String, _ start: Bool) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? start }

    static var isOn: Bool { value(onKey, true) }
    static let currentKey = "Yomibulle.chapitreEnEntier"
    /// Tout le chapitre en cours, au lieu des quelques pages qui suivent.
    static var preparesCurrent: Bool { value(currentKey, true) }
    static var preparesNext: Bool { value(nextKey, true) }
    static var preparesNextWhenPaid: Bool { value(nextPaidKey, false) }

    /// Le moteur hors ligne ferme toujours la marche.
    private static var order: [String] {
        let first = UserDefaults.standard.string(forKey: firstKey) ?? DeviceTranslators.appleID
        let second = UserDefaults.standard.string(forKey: secondKey) ?? ""
        return [first, second, ""]
    }

    /// Rien s'il n'y a plus personne.
    static func next(after relay: String?, selected: String) -> String? {
        guard relay != "", !(relay == nil && selected.isEmpty) else { return nil }
        let known = Set(TranslationEngine.shared.known.filter(\.hasKey).map(\.id))
        let chain = order.filter { $0.isEmpty || ($0 != selected && known.contains($0) && isLiveCapable($0)) }
        guard let relay, let index = chain.firstIndex(of: relay) else { return chain.first }
        return chain[(index + 1)...].first { $0 != relay }
    }

    static func name(_ id: String) -> String {
        id.isEmpty ? "moteur hors ligne" : TranslationEngine.shared.known.first { $0.id == id }?.name ?? id
    }

    /// Qualité attendue, pour savoir si la page d'un autre appareil vaut celle que l'on ferait ici.
    static func rank(_ id: String) -> Int {
        if id.isEmpty { return 0 }
        if id == DeviceTranslators.appleID { return 1 }
        // à qualité proche, mieux vaut reprendre la page d'un autre appareil que la refaire
        return 3
    }
}

struct TranslationRelaySection: View {
    let translators: [TranslationEngine.Translator]
    let selected: String

    @AppStorage(TranslationRelay.onKey) private var isOn = true
    @AppStorage(TranslationRelay.firstKey) private var first = DeviceTranslators.appleID
    @AppStorage(TranslationRelay.secondKey) private var second = ""
    @AppStorage(TranslationRelay.aheadKey) private var ahead = TranslationRelay.sameAsReading
    @AppStorage(TranslationRelay.currentKey) private var preparesCurrent = true
    @AppStorage(TranslationRelay.nextKey) private var preparesNext = true
    @AppStorage(TranslationRelay.nextPaidKey) private var preparesNextWhenPaid = false

    private func picker(_ title: String, _ value: Binding<String>) -> some View {
        let choices = translators.filter { !$0.id.isEmpty && $0.hasKey && $0.id != selected && TranslationRelay.isLiveCapable($0.id) }
        return Picker(title, selection: value) {
            Text("Hors ligne").tag("")
            ForEach(choices) { Text($0.name).tag($0.id) }
            // un choix momentanément absent, comme un PC jamais relié, reste gardé
            if !value.wrappedValue.isEmpty, !choices.contains(where: { $0.id == value.wrappedValue }) {
                Text(value.wrappedValue == selected ? "Déjà choisi" : "Indisponible ici").tag(value.wrappedValue)
            }
        }
    }

    var body: some View {
        Section {
            Toggle("Relais automatique", isOn: $isOn)
            if isOn {
                picker("En premier", $first)
                if !first.isEmpty { picker("Ensuite", $second) }
            }
        } header: {
            Text("Si le traducteur ne répond pas")
        } footer: {
            Text("PC éteint, quota atteint, pas de réseau : le suivant prend la suite sans arrêter la lecture. Le moteur hors ligne passe toujours en dernier. Le traducteur choisi est réessayé à la prochaine lecture.")
        }
        Section {
            Picker("Traducteur", selection: $ahead) {
                Text("Comme pour la lecture").tag(TranslationRelay.sameAsReading)
                Text("Hors ligne").tag("")
                ForEach(translators.filter { !$0.id.isEmpty && $0.hasKey }) { Text($0.name).tag($0.id) }
                if !ahead.isEmpty, ahead != TranslationRelay.sameAsReading, !translators.contains(where: { $0.id == ahead && $0.hasKey }) {
                    Text("Indisponible ici").tag(ahead)
                }
            }
            .onChange(of: ahead) {
                TranslationRelay.didChooseAhead(ahead)
                TranslationCenter.shared.settingsDidChange()
            }
            Toggle("Traduire tout le chapitre en cours", isOn: $preparesCurrent)
            Toggle("Préparer le chapitre suivant", isOn: $preparesNext)
            if preparesNext || preparesCurrent { Toggle("Aussi avec un service payant", isOn: $preparesNextWhenPaid) }
        } header: {
            Text("Chapitres préparés à l'avance")
        } footer: {
            Text("Gemini et Gemma 4 26B sont proposés ici seulement : trop lents ou trop limités pour les pages que tu es en train de lire. Si ce traducteur ne répond pas, celui de la lecture prend la suite. Le chapitre que tu lis se traduit en entier, puis le suivant commence tout seul.")
        }
    }
}
