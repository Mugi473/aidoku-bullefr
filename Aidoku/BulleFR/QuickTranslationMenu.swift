//
//  QuickTranslationMenu.swift
//  Yomibulle
//
//  Appui long sur « Traduire » dans le lecteur : changer de traducteur, et le reste de la traduction.
//

import SwiftUI
import UIKit

struct QuickTranslationMenu: View {
    enum Action { case dialogues, again, settings }

    let series: String
    let chapter: String
    /// Traducteur de la page affichée.
    let shownModel: String?
    let run: (Action) -> Void

    @ObservedObject private var versions = ChapterVersions.shared

    @State private var translators: [TranslationEngine.Translator] = []
    @State private var selected = TranslationEngine.shared.selected
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    private var shown: [TranslationEngine.Translator] {
        let hidden = HiddenTranslators.ids
        return translators.filter { $0.id == selected || ($0.hasKey && !hidden.contains($0.id) && TranslationRelay.isLiveCapable($0.id)) }
    }

    var body: some View {
        List {
            let made = versions.list(series, chapter)
            if !made.isEmpty {
                Section {
                    ForEach(made) { version in
                        Button {
                            versions.choose(version.id, series, chapter)
                            TranslationCenter.shared.settingsDidChange()
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(version.id.isEmpty ? "Hors ligne, gratuit" : TranslationRelay.name(version.id)).foregroundStyle(Color.primary)
                                    Text("\(version.count) page\(version.count > 1 ? "s" : "") sur \(max(version.count, versions.total(series, chapter)))")
                                        .font(.footnote).foregroundStyle(Color.secondary)
                                }
                                Spacer()
                                if version.id == shownModel { Image(systemName: "checkmark").fontWeight(.semibold) }
                            }
                            .contentShape(Rectangle())
                        }
                    }
                } header: {
                    Text("Déjà traduit par")
                } footer: {
                    Text("Touche une version pour la lire.")
                }
            }
            Section {
                if translators.isEmpty, problem == nil {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Chargement…").foregroundStyle(.secondary)
                    }
                }
                if let problem { Text(problem).foregroundStyle(.orange) }
                ForEach(shown) { translator in
                    Button { choose(translator) } label: {
                        HStack {
                            Text(translator.name).foregroundStyle(Color.primary)
                            Spacer()
                            if translator.id == selected { Image(systemName: "checkmark").fontWeight(.semibold) }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(translator.id == selected ? .isSelected : [])
                }
            } header: {
                Text("Traducteur quand je lis")
            } footer: {
                Text("Il fait les pages qui manquent. Celles déjà traduites restent : « Refaire cette page » en refait une avec lui.")
            }
            Section {
                row("Dialogues de la page", "text.bubble", .dialogues)
                row("Refaire cette page", "arrow.clockwise", .again)
                row("Réglages de traduction", "gearshape", .settings)
            }
        }
        .contentMargins(.top, 28, for: .scrollContent)
        .task { await load() }
    }

    private func row(_ title: String, _ symbol: String, _ action: Action) -> some View {
        Button { run(action) } label: {
            Label { Text(title).foregroundStyle(Color.primary) } icon: { Image(systemName: symbol) }
        }
    }

    private func load() async {
        let engine = TranslationEngine.shared
        // la dernière liste connue s'affiche sans attendre le moteur
        translators = engine.known
        do {
            let state = try await engine.translators()
            translators = state.list
            selected = state.selected
        } catch {
            if translators.isEmpty { problem = (error as? TranslationError)?.message ?? "Le moteur de traduction n'a pas répondu." }
        }
    }

    private func choose(_ translator: TranslationEngine.Translator) {
        guard translator.id != selected else { return dismiss() }
        Task {
            guard (try? await TranslationEngine.shared.select(translator.id)) == true else {
                problem = "Ce traducteur n'est pas disponible."
                return
            }
            selected = translator.id
            TranslationCenter.shared.settingsDidChange()
            dismiss()
        }
    }
}
