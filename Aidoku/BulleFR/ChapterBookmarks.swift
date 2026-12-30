//
//  ChapterBookmarks.swift
//  Yomibulle
//
//  Marque-pages posés sur des chapitres, communs à tous les appareils.
//

import AidokuRunner
import SwiftUI

@MainActor
final class ChapterBookmarks: ObservableObject {
    static let shared = ChapterBookmarks()

    struct Entry: Codable, Equatable {
        var source: String
        var manga: String
        /// Identifiant du chapitre, ou nom du CBZ dans le fichier partagé : son identifiant change d'un appareil à l'autre.
        var chapter: String
        var date: Date
        var isRemoved = false

        var key: String { [source, manga, chapter].joined(separator: "\u{1}") }
    }

    private struct File: Codable {
        var version = 1
        var entries: [Entry]
    }

    @Published private var entries: [String: Entry] = [:]

    private static let file = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("marque-pages.json")

    private init() {
        guard let data = try? Data(contentsOf: Self.file), let file = try? JSONDecoder().decode(File.self, from: data) else { return }
        entries = Dictionary(file.entries.map { ($0.key, $0) }) { first, _ in first }
    }

    private static func key(_ id: ChapterIdentifier) -> String {
        [id.sourceKey, id.mangaKey, id.chapterKey].joined(separator: "\u{1}")
    }

    func contains(_ id: ChapterIdentifier) -> Bool {
        entries[Self.key(id)].map { !$0.isRemoved } ?? false
    }

    var count: Int { entries.values.filter { !$0.isRemoved }.count }

    func set(_ ids: [ChapterIdentifier], _ isMarked: Bool, date: Date = Date()) {
        var changed = entries
        for id in ids where contains(id) != isMarked {
            changed[Self.key(id)] = Entry(
                source: id.sourceKey, manga: id.mangaKey, chapter: id.chapterKey, date: date, isRemoved: !isMarked
            )
        }
        guard changed != entries else { return }
        entries = changed
        save()
        NotificationCenter.default.post(name: .chapterBookmarksDidChange, object: nil)
    }

    func toggle(_ id: ChapterIdentifier) { set([id], !contains(id)) }

    private func save() {
        do {
            try JSONEncoder().encode(File(entries: Array(entries.values))).write(to: Self.file, options: .atomic)
        } catch {
            LogManager.logger.error("Marque-pages : \(error)")
        }
    }

    /// Le changement le plus récent gagne.
    nonisolated static func merge(_ own: [String: Entry], _ others: [Entry]) -> [String: Entry] {
        var result = own
        for entry in others {
            if let known = result[entry.key], known.date >= entry.date { continue }
            result[entry.key] = entry
        }
        return result
    }

    /// `files` : série locale → identifiant du chapitre → nom du CBZ.
    func sync(files: [String: [String: String]]) async throws {
        let local = LocalSourceRunner.sourceKey
        let decoder = JSONDecoder()
        let others = try await CloudFolder.pages.deviceFiles("marques")
            .compactMap { try? decoder.decode(File.self, from: $0) }.flatMap(\.entries)
        let ids = files.mapValues { Dictionary($0.map { ($0.value, $0.key) }) { first, _ in first } }
        let received = others.compactMap { entry -> Entry? in
            guard entry.source == local else { return entry }
            // le CBZ n'est pas encore connu ici : ce sera pour une prochaine fois
            guard let id = ids[entry.manga]?[entry.chapter] else { return nil }
            var entry = entry
            entry.chapter = id
            return entry
        }
        let merged = Self.merge(entries, received)
        if merged != entries {
            entries = merged
            save()
            NotificationCenter.default.post(name: .chapterBookmarksDidChange, object: nil)
        }
        let shared = merged.values.compactMap { entry -> Entry? in
            guard entry.source == local else { return entry }
            guard let name = files[entry.manga]?[entry.chapter] else { return nil }
            var entry = entry
            entry.chapter = name
            return entry
        }
        guard !shared.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try await CloudFolder.pages.saveDeviceFile("marques", encoder.encode(File(entries: shared.sorted { $0.key < $1.key })))
    }
}

extension Notification.Name {
    static let chapterBookmarksDidChange = Notification.Name("Yomibulle.chapterBookmarksDidChange")
}

/// Repère sur la ligne d'un chapitre.
struct ChapterBookmarkBadge: View {
    let id: ChapterIdentifier
    @ObservedObject private var bookmarks = ChapterBookmarks.shared

    var body: some View {
        if bookmarks.contains(id) {
            Image(systemName: "bookmark.fill")
                .imageScale(.small)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel("Marque-page")
        }
    }
}

/// Entrée du menu d'un chapitre.
struct ChapterBookmarkButton: View {
    let id: ChapterIdentifier

    var body: some View {
        let isMarked = ChapterBookmarks.shared.contains(id)
        Button { ChapterBookmarks.shared.toggle(id) } label: {
            Label(isMarked ? "Retirer le marque-page" : "Ajouter un marque-page", systemImage: isMarked ? "bookmark.slash" : "bookmark")
        }
    }
}
