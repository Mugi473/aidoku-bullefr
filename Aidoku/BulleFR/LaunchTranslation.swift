//
//  LaunchTranslation.swift
//  Yomibulle
//
//  Avant de lancer un travail : le traducteur, déjà réglé sur celui des paramètres.
//

import AidokuRunner
import SwiftUI
import UIKit

/// Choix du traducteur pour une seule demande. Rien : celui des paramètres.
struct LaunchModelPicker: View {
    @Binding var model: String?
    /// Relire et résumer demandent une IA qui suit des consignes.
    var needsThinking = false

    @State private var translators = TranslationEngine.shared.known

    private var choices: [TranslationEngine.Translator] {
        let hidden = HiddenTranslators.ids
        return translators.filter { $0.hasKey && (!hidden.contains($0.id) || $0.id == usual) && (!needsThinking || QualityMode.canThink($0.id)) }
    }

    private var usual: String { QualityMode.model }
    private var current: String { model ?? usual }

    var body: some View {
        Picker("Traducteur", selection: Binding(get: { current }, set: { model = $0 == usual ? nil : $0 })) {
            ForEach(choices) { Text($0.name).tag($0.id) }
            if !choices.contains(where: { $0.id == current }) {
                Text(translators.isEmpty ? "Chargement…" : "À choisir").tag(current)
            }
        }
        .task {
            if let list = try? await TranslationEngine.shared.translators().list { translators = list }
        }
        if !translators.isEmpty, QualityMode.isPaid(current) {
            Label("Service payant : ton plafond de dépense s'applique.", systemImage: "eurosign.circle").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct LaunchTranslationView: View {
    typealias Work = [(manga: AidokuRunner.Manga, chapters: [AidokuRunner.Chapter])]

    let work: Work
    var exports = false

    @State private var model: String?
    @State var choice = Int.max
    /// Nombre précis, quand aucun choix tout fait ne convient.
    @State private var number = ""
    @FocusState private var isTyping: Bool
    static let precise = -1
    @Environment(\.dismiss) private var dismiss

    private var count: Int { work.reduce(0) { $0 + min($1.chapters.count, limit) } }
    private var limit: Int { choice == Self.precise ? Int(number.filter(\.isNumber)) ?? 0 : choice }
    private var longest: Int { work.map(\.chapters.count).max() ?? 0 }
    private var limits: [Int] { [5, 10, 20].filter { limit in work.contains { $0.chapters.count > limit } } }

    static func present(_ work: Work, exports: Bool = false) {
        guard let host = UIApplication.shared.appDelegate?.topViewController else { return }
        let view = UIHostingController(rootView: LaunchTranslationView(work: work, exports: exports))
        view.modalPresentationStyle = .formSheet
        view.sheetPresentationController?.detents = [.medium(), .large()]
        view.sheetPresentationController?.prefersGrabberVisible = true
        host.present(view, animated: true)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LaunchModelPicker(model: $model)
                    if longest > 1 {
                        Picker(work.count == 1 ? "Chapitres" : "Chapitres par série", selection: $choice) {
                            ForEach(limits, id: \.self) { Text("Les \($0) prochains").tag($0) }
                            Text("Nombre précis…").tag(Self.precise)
                            Text("Tous").tag(Int.max)
                        }
                        if choice == Self.precise {
                            LabeledContent("Combien, sur \(longest)") {
                                TextField("Nombre", text: $number)
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                                    .focused($isTyping)
                            }
                            .onAppear { isTyping = true }
                        }
                    }
                } header: {
                    Text(work.count == 1 ? work[0].manga.title : "\(work.count) séries")
                } footer: {
                    Text("Ce choix ne vaut que pour cette fois. Le traducteur par défaut se règle dans Réglages de traduction, « Quand tu ne lis pas ».")
                }
                Section {
                    Button(action: start) {
                        Text(count == 0 ? "Choisis un nombre" : count > 1 ? "Traduire \(count) chapitres" : exports ? "Créer le CBZ français" : "Traduire ce chapitre")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(count == 0)
                }
            }
            .navigationTitle(exports ? "Exporter en français" : "Traduire à l'avance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                // le pavé numérique n'a pas de touche pour se fermer
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("OK") { isTyping = false }
                }
            }
        }
    }

    private func start() {
        BackgroundTranslation.askForNotifications()
        for item in work { ChapterTranslator.shared.add(item.manga, Array(item.chapters.prefix(limit)), exports: exports, model: model) }
        dismiss()
    }
}
