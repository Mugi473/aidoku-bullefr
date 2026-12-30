//
//  TachimangaImportView.swift
//  Yomibulle
//
//  Choisir une sauvegarde de Tachimanga, voir ce qu'elle contient, puis importer ce que l'on veut.
//

import AidokuRunner
import SwiftUI

struct TachimangaImportView: View {
    private enum Phase {
        case start
        case reading
        case ready(TachimangaBackup)
        case importing(Double)
        case done(TachimangaImport.Result)
    }

    @State private var phase = Phase.start
    @State private var picksFile = false
    @State private var problem: String?
    @State private var names: [String: String] = [:]
    @State private var refused = Set<String>()
    @State private var takesUncategorized = true
    @State private var takesProgress = true
    @State private var takesModes = true
    @State private var waiting: [AidokuRunner.Manga] = []
    @Environment(\.dismiss) private var dismiss

    /// Sauvegarde déjà lue, pour l'essai automatique.
    var preview: TachimangaBackup?

    var body: some View {
        NavigationStack {
            List {
                switch phase {
                    case .start: start
                    case .reading: waitingRow("Lecture de la sauvegarde…")
                    case .ready(let backup): choices(backup)
                    case .importing(let progress):
                        Section {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Import en cours…")
                                ProgressView(value: progress)
                                Text("\(Int(progress * 100)) %").font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 6)
                        } footer: {
                            Text("Garde l'app ouverte jusqu'à la fin.")
                        }
                    case .done(let result): finished(result)
                }
            }
            .navigationTitle("Tachimanga")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !isImporting { CloseButton { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if case .ready(let backup) = phase {
                        Button("Importer") { run(backup) }.disabled(chosen(backup).titles.isEmpty)
                    }
                }
            }
        }
        .interactiveDismissDisabled(isImporting)
        .sheet(isPresented: $picksFile) {
            // iOS ne connaît pas l'extension « .tmb » : tous les fichiers sont proposés, puis vérifiés
            DocumentPickerView(allowedContentTypes: [.item]) { urls in
                if let url = urls.first { read(url) }
            }
            .ignoresSafeArea()
        }
        .task {
            waiting = await TachimangaImport.waiting()
            if let preview, case .start = phase { show(preview) }
        }
    }

    private var isImporting: Bool {
        if case .importing = phase { return true }
        return false
    }

    private func waitingRow(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(text).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var start: some View {
        Section {
            Button("Choisir une sauvegarde", systemImage: "folder") { picksFile = true }
            if let problem { Text(problem).foregroundStyle(.orange) }
        } footer: {
            Text("Dans Tachimanga : Réglages › Sauvegarde › Créer. Le fichier « .tmb » est dans Fichiers › Sur mon iPhone ou Sur mon iPad › Tachimanga › backups.")
        }
        relinkSection
    }

    @ViewBuilder private func choices(_ backup: TachimangaBackup) -> some View {
        Section("Dans cette sauvegarde") {
            LabeledContent("Titres", value: backup.titles.count.formatted())
            LabeledContent("Chapitres lus", value: backup.read.formatted())
            LabeledContent("Chapitres commencés", value: backup.started.formatted())
            LabeledContent("Sites", value: backup.sources.formatted())
        }
        Section {
            ForEach(backup.categories, id: \.name) { category in
                HStack(spacing: 12) {
                    Button {
                        if refused.remove(category.name) == nil { refused.insert(category.name) }
                    } label: { check(!refused.contains(category.name)) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(category.name)
                    TextField(category.name, text: Binding { names[category.name] ?? category.name } set: { names[category.name] = $0 })
                        .foregroundStyle(refused.contains(category.name) ? .secondary : .primary)
                    Text(category.count.formatted()).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if backup.uncategorized > 0 {
                Button { takesUncategorized.toggle() } label: {
                    HStack(spacing: 12) {
                        check(takesUncategorized)
                        Text("Par défaut").foregroundStyle(takesUncategorized ? .primary : .secondary)
                        Spacer()
                        Text(backup.uncategorized.formatted()).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Catégories à reprendre")
        } footer: {
            Text("Touche un nom pour le changer.")
        }
        Section {
            Toggle("Chapitres lus et avancement", isOn: $takesProgress)
            Toggle("Sens de lecture de chaque titre", isOn: $takesModes)
        } footer: {
            Text("Rien n'est effacé dans Yomibulle. Les extensions de Tachimanga n'existent pas ici : les titres arrivent sans source, à relier ensuite à un CBZ ou à une source que tu as.")
        }
    }

    private func check(_ isOn: Bool) -> some View {
        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            .contentShape(Rectangle())
    }

    @ViewBuilder private func finished(_ result: TachimangaImport.Result) -> some View {
        Section {
            Label("Import terminé", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            LabeledContent("Titres ajoutés", value: result.added.formatted())
            if result.updated > 0 { LabeledContent("Déjà là, avancement complété", value: result.updated.formatted()) }
        } footer: {
            if CloudOptions.sharesLibrary { Text("Ton autre appareil recevra le même import à sa prochaine synchronisation.") }
        }
        relinkSection
    }

    @ViewBuilder private var relinkSection: some View {
        if !waiting.isEmpty {
            Section {
                Button("Relier les titres", systemImage: "link") {
                    let view = MigrateSelectDestinationView(selectedSeries: waiting)
                    UIApplication.shared.appDelegate?.topViewController?.present(SwiftUINavigationViewController(rootView: view), animated: true)
                }
            } footer: {
                Text("\(waiting.count) titres attendent une source. Choisis où chercher : chaque titre y est cherché par son nom, et tu vérifies avant de valider. Tu peux aussi le faire titre par titre, depuis sa fiche.")
            }
        }
    }

    private func show(_ backup: TachimangaBackup) {
        names = [:]
        refused = []
        phase = .ready(backup)
    }

    private func read(_ url: URL) {
        problem = nil
        phase = .reading
        Task {
            do {
                let backup = try await Task.detached(priority: .userInitiated) { try TachimangaBackup.load(from: url) }.value
                show(backup)
            } catch {
                LogManager.logger.error("Sauvegarde Tachimanga : \(error)")
                problem = (error as? TachimangaBackup.Failure)?.message ?? "Cette sauvegarde n'a pas pu être lue."
                phase = .start
            }
        }
    }

    private func chosen(_ backup: TachimangaBackup) -> TachimangaBackup {
        var kept: [String: String] = [:]
        for category in backup.categories where !refused.contains(category.name) {
            let name = (names[category.name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            kept[category.name] = name.isEmpty ? category.name : name
        }
        return backup.keeping(kept, uncategorized: takesUncategorized, progress: takesProgress, modes: takesModes)
    }

    private func run(_ backup: TachimangaBackup) {
        let backup = chosen(backup)
        phase = .importing(0)
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            do {
                let result = try await TachimangaImport.run(backup) { phase = .importing($0) }
                waiting = await TachimangaImport.waiting()
                phase = .done(result)
                Task { await TachimangaImport.share(backup) }
            } catch {
                LogManager.logger.error("Import Tachimanga : \(error)")
                problem = "L'import s'est arrêté. Vérifie la place libre, puis recommence : rien ne sera en double."
                phase = .start
            }
            UIApplication.shared.isIdleTimerDisabled = ChapterTranslator.shared.isRunning
        }
    }
}

/// Sur la fiche d'un titre importé.
struct TachimangaRelinkRow: View {
    let site: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Importé de Tachimanga (\(site)), sans source ici. Ton avancement est gardé.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button(action: action) {
                HStack(spacing: 6) {
                    Image(systemName: "link")
                    Text("Relier à une source")
                }
                .foregroundStyle(.white)
            }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.vertical, 8)
        .listRowInsets(.init(top: 4, leading: 20, bottom: 4, trailing: 20))
        .listRowSeparator(.hidden)
    }
}
