//
//  TranslatedWorks.swift
//  Yomibulle
//
//  Œuvres déjà traduites : par série, par chapitre, puis par traducteur, avec de quoi les supprimer.
//

import AidokuRunner
import SwiftUI

@MainActor
enum TranslationEraser {
    /// Chapitre à vider. `id` : pour retrouver les pages faites avant que l'app note leur traducteur.
    struct Target {
        let series: String
        let chapter: String
        var id: String?
    }

    /// Pages gardées dont le traducteur n'est pas connu.
    static func unknownFiles(_ target: Target) -> Set<String> {
        guard let id = target.id, let files = ChapterTranslator.shared.finished[id] else { return [] }
        return files.subtracting(ChapterVersions.shared.names(target.series, target.chapter))
            .filter { !$0.contains("-\(TranslationStore.correction).") }
    }

    /// `model` : un seul traducteur. Rien : toutes les versions, corrections comprises.
    /// Les pages partent de cet appareil et du dossier iCloud. Le chapitre d'origine et l'avance de lecture ne changent pas.
    static func erase(_ targets: [Target], model: String? = nil) async {
        let versions = ChapterVersions.shared, translator = ChapterTranslator.shared, center = TranslationCenter.shared
        for target in targets {
            // une traduction en cours recréerait aussitôt ce qui part
            for item in translator.items where item.manga.title == target.series && item.chapter.translationName == target.chapter {
                translator.remove(item.id)
            }
            var names = versions.names(target.series, target.chapter, model: model)
            if model == nil { names.formUnion(unknownFiles(target)) }
            let all = versions.names(target.series, target.chapter)
            versions.remove(target.series, target.chapter, model: model)
            let isLast = versions.list(target.series, target.chapter).isEmpty
            // la même page, de garde par exemple, peut servir à un autre chapitre
            names = versions.unused(names)
            let hashes = Set((isLast ? all.union(names) : []).compactMap { $0.split(separator: "-").first.map(String.init) })
            let pages = Set(all.compactMap { $0.split(separator: "-").first.map(String.init) })
            let corrections = hashes.union(pages.filter { model != nil && versions.correctionOwner($0) == model })
            await center.store.remove(names, corrections: corrections)
            versions.forgetCorrections(corrections)
            translator.didErase(names, target)
            if CloudFolder.isChosen {
                let series = target.series
                Task.detached(priority: .utility) { await CloudFolder.pages.removeShared(names, hashes: hashes, corrections: corrections, series: series) }
            }
        }
        center.settingsDidChange()
    }

    /// « Chapitre 012.0 » devient « Chapitre 12 ».
    static func title(_ chapter: String) -> String {
        for prefix in ["Chapitre ", "Tome "] where chapter.hasPrefix(prefix) {
            guard let number = Double(chapter.dropFirst(prefix.count)) else { continue }
            return prefix + number.formatted(.number.precision(.fractionLength(0...1)).grouping(.never))
        }
        return chapter
    }

    static func name(_ model: String) -> String { model.isEmpty ? "Hors ligne, gratuit" : TranslationRelay.name(model) }

    static func pages(_ count: Int) -> String { "\(count) page\(count > 1 ? "s" : "")" }
}

/// Toutes les séries qui ont au moins une page traduite.
struct TranslatedWorksView: View {
    @ObservedObject private var versions = ChapterVersions.shared
    @State private var search = ""

    private var works: [ChapterVersions.Work] {
        versions.works.filter { search.isEmpty || $0.series.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            Section {
                ForEach(works) { work in
                    NavigationLink { TranslatedChaptersView(series: work.series) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(work.series)
                            Text("\(work.chapters.count) chapitre\(work.chapters.count > 1 ? "s" : "")").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text(works.isEmpty ? "Aucune traduction gardée." : "Un chapitre traduit il y a longtemps apparaît ici dès que tu l'ouvres à nouveau.")
            }
        }
        .searchable(text: $search, prompt: "Chercher une œuvre")
        .navigationTitle("Œuvres traduites")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct TranslatedChaptersView: View {
    let series: String
    @ObservedObject private var versions = ChapterVersions.shared
    @State private var confirms = false
    @Environment(\.dismiss) private var dismiss

    private var chapters: [String] { versions.works.first { $0.series == series }?.chapters ?? [] }

    var body: some View {
        List {
            Section {
                ForEach(chapters, id: \.self) { chapter in
                    NavigationLink { TranslatedVersionsView(series: series, chapter: chapter) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(TranslationEraser.title(chapter))
                            Text(versions.list(series, chapter).map { TranslationEraser.name($0.id) }.joined(separator: ", "))
                                .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .swipeActions {
                        Button("Supprimer", role: .destructive) { erase([chapter]) }
                    }
                }
            }
            if !chapters.isEmpty {
                Section {
                    Button("Supprimer toutes les traductions", role: .destructive) { confirms = true }
                        .confirmationDialog("Supprimer toutes les traductions de « \(series) » ?", isPresented: $confirms, titleVisibility: .visible) {
                            Button("Tout supprimer", role: .destructive) {
                                erase(chapters)
                                dismiss()
                            }
                        } message: {
                            Text("Les chapitres d'origine et ton avancement ne changent pas.")
                        }
                }
            }
        }
        .navigationTitle(series)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func erase(_ chapters: [String]) {
        let targets = chapters.map { TranslationEraser.Target(series: series, chapter: $0) }
        Task { await TranslationEraser.erase(targets) }
    }
}

struct TranslatedVersionsView: View {
    let series: String
    let chapter: String
    @ObservedObject private var versions = ChapterVersions.shared
    @State private var sizes: [String: Int] = [:]
    @State private var removed: String?

    var body: some View {
        let list = versions.list(series, chapter)
        List {
            Section {
                ForEach(list) { version in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(TranslationEraser.name(version.id))
                            Text(detail(version)).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) { removed = version.id } label: {
                            Image(systemName: "trash").frame(minWidth: 44, minHeight: 32).contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Supprimer la version de \(TranslationEraser.name(version.id))")
                    }
                }
            } header: {
                Text("Traducteurs")
            } footer: {
                Text(list.isEmpty ? "Plus aucune traduction pour ce chapitre." : "La suppression vaut pour cet appareil et pour iCloud. Une page que tu as corrigée à la main part avec la version qu'elle corrige. Un autre appareil garde les pages qu'il a déjà.")
            }
        }
        .navigationTitle(TranslationEraser.title(chapter))
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Supprimer la version de \(TranslationEraser.name(removed ?? "")) ?",
            isPresented: Binding(get: { removed != nil }, set: { if !$0 { removed = nil } }),
            titleVisibility: .visible,
            presenting: removed
        ) { model in
            Button("Supprimer", role: .destructive) {
                Task { await TranslationEraser.erase([.init(series: series, chapter: chapter)], model: model) }
            }
        }
        .task(id: list) {
            for version in list {
                sizes[version.id] = await TranslationCenter.shared.store.size(of: versions.names(series, chapter, model: version.id))
            }
        }
    }

    private func detail(_ version: ChapterVersions.Version) -> String {
        let total = max(version.count, versions.total(series, chapter))
        let size = sizes[version.id].map { ", " + ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""
        return "\(TranslationEraser.pages(version.count)) sur \(total)\(size)"
    }
}

/// Dans le menu d'un chapitre : supprimer une version, ou toutes.
struct EraseTranslationMenu: View {
    let manga: AidokuRunner.Manga
    let chapter: AidokuRunner.Chapter

    var body: some View {
        let target = TranslationEraser.Target(series: manga.title, chapter: chapter.translationName, id: ChapterTranslator.id(manga, chapter))
        let list = ChapterVersions.shared.list(target.series, target.chapter)
        Menu {
            ForEach(list) { version in
                Button(role: .destructive) {
                    Task { await TranslationEraser.erase([target], model: version.id) }
                } label: {
                    Text("\(TranslationEraser.name(version.id)) (\(TranslationEraser.pages(version.count)))")
                }
            }
            if list.count != 1 || !TranslationEraser.unknownFiles(target).isEmpty {
                Button(role: .destructive) { Task { await TranslationEraser.erase([target]) } } label: {
                    Label("Toutes les versions", systemImage: "trash")
                }
            }
        } label: {
            Label("Supprimer la traduction", systemImage: "trash")
        }
    }
}

extension TranslationEraser {
    /// Toutes les traductions d'une série, depuis sa fiche.
    static func targets(_ manga: AidokuRunner.Manga, _ chapters: [AidokuRunner.Chapter]) -> [Target] {
        var targets: [String: Target] = [:]
        for name in ChapterVersions.shared.works.first(where: { $0.series == manga.title })?.chapters ?? [] {
            targets[name] = Target(series: manga.title, chapter: name)
        }
        for chapter in chapters where ChapterTranslator.shared.isTranslated(manga, chapter) {
            let id = ChapterTranslator.id(manga, chapter)
            // le même chapitre publié par deux équipes : une cible par identifiant
            targets[targets[chapter.translationName]?.id == nil ? chapter.translationName : id] = Target(series: manga.title, chapter: chapter.translationName, id: id)
        }
        return Array(targets.values)
    }

    static func confirm(_ manga: AidokuRunner.Manga, _ chapters: [AidokuRunner.Chapter]) {
        guard let host = UIApplication.shared.appDelegate?.topViewController else { return }
        let targets = targets(manga, chapters)
        let count = Set(targets.map(\.chapter)).count
        let alert = UIAlertController(
            title: count == 0 ? "Aucune traduction" : "Supprimer toutes les traductions ?",
            message: count == 0
                ? "Cette œuvre n'a pas de chapitre traduit."
                : "\(count) chapitre\(count > 1 ? "s" : "") de « \(manga.title) ». Les chapitres d'origine et ton avancement ne changent pas.",
            preferredStyle: .alert
        )
        if count > 0 {
            alert.addAction(UIAlertAction(title: "Tout supprimer", style: .destructive) { _ in Task { await erase(targets) } })
        }
        alert.addAction(UIAlertAction(title: count == 0 ? "OK" : "Annuler", style: .cancel))
        host.present(alert, animated: true)
    }
}
