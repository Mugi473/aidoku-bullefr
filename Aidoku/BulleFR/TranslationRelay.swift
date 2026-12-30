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

    private static func value(_ key: String, _ start: Bool) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? start }

    static var isOn: Bool { value(onKey, true) }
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
        let chain = order.filter { $0.isEmpty || ($0 != selected && known.contains($0)) }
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
    @AppStorage(TranslationRelay.nextKey) private var preparesNext = true
    @AppStorage(TranslationRelay.nextPaidKey) private var preparesNextWhenPaid = false

    private func picker(_ title: String, _ value: Binding<String>) -> some View {
        let choices = translators.filter { !$0.id.isEmpty && $0.hasKey && $0.id != selected }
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
            Toggle("Préparer le chapitre suivant", isOn: $preparesNext)
            if preparesNext { Toggle("Aussi avec un service payant", isOn: $preparesNextWhenPaid) }
        } footer: {
            Text("Vers la fin d'un chapitre, le suivant commence à se traduire.")
        }
    }
}
