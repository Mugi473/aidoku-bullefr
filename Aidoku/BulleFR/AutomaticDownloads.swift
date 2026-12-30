//
//  AutomaticDownloads.swift
//  Yomibulle
//
//  Chapitres téléchargés sans rien demander : les nouveautés, et la suite pendant la lecture.
//

import AidokuRunner
import SwiftUI

enum AutomaticDownloads {
    /// Une source qui renomme ses chapitres les fait tous passer pour nouveaux : on ne reprend pas toute la série.
    private static let maxPerSeries = 10

    static var isAllowed: Bool {
        !AppSettings.downloads.downloadOnlyOnWifi.get() || Reachability.getConnectionType() == .wifi
    }

    static func wants(_ categories: [String]) -> Bool {
        guard AppSettings.downloads.newChapters.get() else { return false }
        let chosen = AppSettings.downloads.newChapterCategories.get()
        return chosen.isEmpty || chosen.contains(where: categories.contains)
    }

    /// Les chapitres trouvés vont du plus récent au plus ancien ; ils se téléchargent dans l'ordre de lecture.
    static func pick(_ found: [AidokuRunner.Chapter]) -> [AidokuRunner.Chapter] {
        Array(found.filter { !$0.locked }.prefix(maxPerSeries).reversed())
    }

    static func newChapters(_ found: [AidokuRunner.Chapter], of manga: AidokuRunner.Manga) async {
        let chapters = pick(found)
        guard !chapters.isEmpty, manga.sourceKey != LocalSourceRunner.sourceKey, isAllowed else { return }
        await DownloadManager.shared.download(manga: manga, chapters: chapters)
    }

    /// Chapitres qui suivent `chapter`. La liste va du plus récent au plus ancien.
    static func following(_ chapter: AidokuRunner.Chapter, in list: [AidokuRunner.Chapter], count: Int) -> [AidokuRunner.Chapter] {
        guard count > 0, let index = list.firstIndex(where: { $0.key == chapter.key }) else { return [] }
        return Array(list[..<index].reversed().filter { !$0.locked }.prefix(count))
    }

    static func download(_ chapters: [AidokuRunner.Chapter], of manga: AidokuRunner.Manga) async {
        let missing = chapters.filter {
            let status = DownloadManager.shared.getDownloadStatus(
                for: .init(sourceKey: manga.sourceKey, mangaKey: manga.key, chapterKey: $0.key)
            )
            return status == .none || status == .failed
        }
        guard !missing.isEmpty else { return }
        await DownloadManager.shared.download(manga: manga, chapters: missing)
    }

    @MainActor
    static func whileReading(_ chapter: AidokuRunner.Chapter, in list: [AidokuRunner.Chapter], of manga: AidokuRunner.Manga) {
        let count = Int(AppSettings.downloads.whileReading.get()) ?? 0
        guard count > 0, isAllowed, manga.sourceKey != LocalSourceRunner.sourceKey, !AppSettings.general.incognitoMode.get() else { return }
        let chapters = following(chapter, in: list, count: count)
        Task { await download(chapters, of: manga) }
    }
}

/// Réglages, dans l'écran des téléchargements.
struct AutomaticDownloadsSection: View {
    @AppStorage(AppSettings.downloads.newChapters.key) private var newChapters = false
    @AppStorage(AppSettings.downloads.whileReading.key) private var whileReading = "0"
    @State private var chosen = AppSettings.downloads.newChapterCategories.get()
    @State private var categories: [String] = []

    var body: some View {
        Section {
            Toggle("Nouveaux chapitres", isOn: $newChapters)
            if newChapters, !categories.isEmpty {
                Menu {
                    Button { choose([]) } label: { row("Toutes les séries", chosen.isEmpty) }
                    Section {
                        ForEach(categories, id: \.self) { title in
                            Button {
                                choose(chosen.contains(title) ? chosen.filter { $0 != title } : chosen + [title])
                            } label: { row(title, chosen.contains(title)) }
                        }
                    }
                } label: {
                    LabeledContent("Pour") {
                        Text(chosen.isEmpty ? "Toutes les séries" : chosen.joined(separator: ", ")).lineLimit(1)
                    }
                }
                .foregroundStyle(.primary)
                .menuActionDismissDisabled()
            }
            Picker("Pendant la lecture", selection: $whileReading) {
                Text("Rien").tag("0")
                Text("Le suivant").tag("1")
                Text("Les 3 suivants").tag("3")
                Text("Les 5 suivants").tag("5")
                Text("Les 10 suivants").tag("10")
            }
        } header: {
            Text("Téléchargement automatique")
        } footer: {
            Text("Les nouveaux chapitres se téléchargent quand la bibliothèque se met à jour, dix au plus par série. iOS limite le travail en arrière-plan : c'est plus sûr avec l'app ouverte.")
        }
        .task {
            categories = await CoreDataManager.shared.container.performBackgroundTask { context in
                CoreDataManager.shared.getCategoryTitles(context: context)
            }
            // une catégorie supprimée depuis ne doit pas tout bloquer
            let known = chosen.filter(categories.contains)
            if known != chosen { choose(known) }
        }
    }

    private func row(_ title: String, _ isOn: Bool) -> some View {
        Label { Text(title) } icon: { if isOn { Image(systemName: "checkmark") } }
    }

    private func choose(_ titles: [String]) {
        chosen = titles
        AppSettings.downloads.newChapterCategories.set(titles)
    }
}
