//
//  DeviceTranslatorsView.swift
//  Yomibulle
//
//  Réglages : traducteurs de l'appareil, traducteurs affichés, et temps de chaque étape.
//

import SwiftUI

/// Traducteurs masqués dans la liste.
enum HiddenTranslators {
    static let key = "Yomibulle.masques"

    static var ids: Set<String> {
        get {
            // ChatGPT et Claude sont masqués au départ
            let start = ["gpt-6.2-sol", "gpt-6-luna", "claude-sonnet-5-6", "claude-haiku-5-5"]
            return Set(UserDefaults.standard.stringArray(forKey: key) ?? start)
        }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: key) }
    }
}

struct ShownTranslatorsRows: View {
    let translators: [TranslationEngine.Translator]
    let selected: String
    /// Prévient la liste au-dessus.
    let onChange: () -> Void
    @State private var hidden = HiddenTranslators.ids

    var body: some View {
        DisclosureGroup {
            ForEach(translators.filter { !$0.id.isEmpty && ($0.id == selected || TranslationRelay.isLiveCapable($0.id)) }) { translator in
                Toggle(translator.name, isOn: Binding(
                    get: { !hidden.contains(translator.id) },
                    set: { isShown in
                        if isShown { hidden.remove(translator.id) } else { hidden.insert(translator.id) }
                        HiddenTranslators.ids = hidden
                        onChange()
                    }
                ))
                .disabled(translator.id == selected)
            }
            Text("Seuls les traducteurs cochés apparaissent dans la bulle Traduction. Celui que tu utilises reste affiché, et le moteur hors ligne aussi. Une clé enregistrée n'est pas effacée.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } label: {
            Label("Traducteurs affichés", systemImage: "eye")
        }
    }
}

/// Traducteur d'Apple, IA d'Apple, et modèles à télécharger.
struct DeviceTranslatorsSection: View {
    /// Appelé quand un traducteur devient disponible ou disparaît.
    let onChange: () -> Void

    @ObservedObject private var store = LocalModelStore.shared
    @State private var appleStatus: DeviceTranslators.AppleStatus?
    @State private var isDownloadingLanguage = false
    @State private var removed: LocalModel?

    var body: some View {
        Section {
            if #available(iOS 26.0, *) { appleRow }
            row("IA d'Apple", detail: DeviceTranslators.intelligenceProblem ?? "Prête. Elle peut refuser certaines répliques : le traducteur d'Apple les reprend.") {
                if DeviceTranslators.intelligenceProblem == nil { ready }
            }
            if LocalModelStore.isSupported {
                ForEach(LocalModel.allCases) { model in modelRow(model) }
            }
        } header: {
            Text("Sur cet appareil")
        } footer: {
            Text(LocalModelStore.isSupported
                ? "Gratuit et sans connexion. Les modèles téléchargés sont plus lents et utilisent davantage la batterie."
                : "Gratuit et sans connexion. TranslateGemma et Gemma 4 demandent 8 Go de mémoire : cet appareil n'en a pas assez.")
        }
        .task {
            await store.resume()
            appleStatus = await DeviceTranslators.appleStatus()
        }
        .onChange(of: store.installed) { onChange() }
        .modifier(AppleLanguageDownload(isRequested: $isDownloadingLanguage) {
            Task {
                appleStatus = await DeviceTranslators.appleStatus()
                TranslationCenter.shared.settingsDidChange()
                onChange()
            }
        })
        .confirmationDialog(
            "Désinstaller \(removed?.name ?? "") ?",
            isPresented: Binding(get: { removed != nil }, set: { if !$0 { removed = nil } }),
            titleVisibility: .visible,
            presenting: removed
        ) { model in
            Button("Désinstaller", role: .destructive) { Task { await store.remove(model) } }
        } message: { model in
            Text("Libère \(size(model)). Les pages déjà traduites restent, et tu pourras le télécharger à nouveau.")
        }
    }

    private var ready: some View {
        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Prêt")
    }

    private func size(_ model: LocalModel) -> String {
        ByteCountFormatter.string(fromByteCount: model.size, countStyle: .file)
    }

    private func row(_ name: String, detail: String, @ViewBuilder accessory: () -> some View) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            accessory()
        }
    }

    private var appleDetail: String {
        switch appleStatus {
            case .installed: "Prêt."
            case .downloadable: "L'anglais et le français sont à télécharger une fois."
            case .unavailable: "Pas disponible sur cet appareil."
            case nil: "Vérification…"
        }
    }

    private var appleRow: some View {
        row("Traducteur d'Apple", detail: appleDetail) {
            switch appleStatus {
                case .installed: ready
                case .downloadable:
                    if isDownloadingLanguage {
                        ProgressView()
                    } else {
                        Button("Télécharger") { isDownloadingLanguage = true }.buttonStyle(.bordered)
                    }
                default: EmptyView()
            }
        }
    }

    private func modelRow(_ model: LocalModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            row("\(model.name), \(size(model))", detail: store.problems[model] ?? model.detail) {
                if store.progress[model] != nil {
                    Button("Annuler") { store.cancel(model) }.buttonStyle(.bordered)
                } else if store.installed.contains(model) {
                    Button("Désinstaller", role: .destructive) { removed = model }.buttonStyle(.bordered)
                } else {
                    Button("Télécharger") { store.download(model) }.buttonStyle(.bordered)
                }
            }
            if let progress = store.progress[model] {
                ProgressView(value: progress) { Text("\(Int(progress * 100)) %").font(.footnote).monospacedDigit() }
            }
        }
    }
}

/// Temps mesurés sur l'appareil pendant les dernières pages, un traducteur à la fois.
struct TranslationTimesSection: View {
    @State private var isCopied = false
    @State private var durations = TranslationEngine.shared.durations

    private static let reading = [
        ("trouver", "chercher les bulles"), ("lire", "lire le texte"), ("police", "reconnaître la police"),
        ("forme", "forme des bulles"), ("puce", "dont calculs de la puce")
    ]

    private var rows: [(step: String, name: String)] {
        let translators = durations.keys.filter { $0.hasPrefix(TranslationEngine.textStep) }.sorted()
        return [("lecture", "Trouver et lire les bulles")]
            + translators.map { ($0, "Traduire : " + $0.dropFirst(TranslationEngine.textStep.count)) }
            + [("dessin", "Dessiner la page")]
    }

    private func median(_ step: String) -> Double? {
        let values = (durations[step] ?? []).sorted()
        return values.isEmpty ? nil : Double(values[values.count / 2]) / 1000
    }

    private func text(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(value < 1 ? 2 : 1))) + " s" }

    private func line(_ step: String, _ name: String) -> String {
        "\(name) : \((durations[step] ?? []).map(String.init).joined(separator: ", ")) ms"
    }

    var body: some View {
        Section {
            if durations.isEmpty {
                Text("Pas encore mesuré").foregroundStyle(.secondary)
            } else {
                ForEach(rows, id: \.step) { row in
                    LabeledContent(row.name, value: median(row.step).map(text) ?? "–")
                }
                Button(isCopied ? "Copié" : "Copier les temps", systemImage: isCopied ? "checkmark" : "doc.on.doc") {
                    let lines = rows.map { line($0.step, $0.name) }
                        + Self.reading.filter { durations["lecture." + $0.0] != nil }.map { line("lecture." + $0.0, "  " + $0.1) }
                    UIPasteboard.general.string = (["Yomibulle, \(UIDevice.current.model), \(UIDevice.current.systemVersion)"] + lines).joined(separator: "\n")
                    isCopied = true
                }
                Button("Effacer les temps", systemImage: "arrow.counterclockwise") {
                    TranslationEngine.shared.forgetDurations()
                    durations = [:]
                    isCopied = false
                }
            }
        } header: {
            Text("Temps de traduction")
        } footer: {
            Text("Temps par page, valeur du milieu sur les 20 dernières mesures depuis l'ouverture de l'app. Plusieurs pages avancent en même temps : l'attente réelle est plus courte que la somme.")
        }
        .onAppear { durations = TranslationEngine.shared.durations }
    }
}

/// Ce que l'IA d'Apple reçoit avant chaque traduction.
struct GuidelinesView: View {
    @AppStorage(DeviceTranslators.guidelinesKey) private var own = ""

    var body: some View {
        Form {
            Section {
                TextEditor(text: Binding(
                    get: { own.isEmpty ? DeviceTranslators.usualGuidelines : own },
                    set: { own = $0 == DeviceTranslators.usualGuidelines ? "" : $0 }
                ))
                .frame(minHeight: 220)
            } footer: {
                Text("L'app ajoute d'elle-même les dernières répliques, les personnages de la série et la façon de répondre. Reste court, 1 500 caractères au plus. Les pages déjà traduites ne changent pas : touche « Refaire cette page » pour comparer.")
            }
            Section {
                Button("Revenir aux consignes de départ", role: .destructive) { own = "" }.disabled(own.isEmpty)
            }
        }
        .navigationTitle("Consignes de l'IA d'Apple")
        .navigationBarTitleDisplayMode(.inline)
    }
}
