//
//  ChapterVersions.swift
//  Yomibulle
//
//  Quels traducteurs ont déjà fait chaque chapitre, et lequel tu as choisi de lire.
//

import Foundation

@MainActor
final class ChapterVersions: ObservableObject {
    static let shared = ChapterVersions()

    struct Version: Identifiable, Equatable {
        /// Traducteur. Vide : le moteur hors ligne.
        let id: String
        let count: Int
    }

    private struct Entry: Codable {
        /// Traducteur, puis numéro de page et nom du fichier gardé.
        var files: [String: [Int: String]] = [:]
        var total = 0
        var choice: String?
        /// Pages refaites une par une : elles passent devant le choix du chapitre.
        var again: [Int: String] = [:]
    }

    private struct Saved: Codable {
        var entries: [String: Entry] = [:]
        var series: [String: String] = [:]
        var used: [String] = []
        /// Page corrigée à la main : traducteur dont elle part. Absent des anciennes versions.
        var corrections: [String: String]?
    }

    private var saved = Saved()
    private var saving: Task<Void, Never>?
    private static let maxEntries = 3000

    private static let file = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("traductions-faites.json")

    private init() {
        if let data = try? Data(contentsOf: Self.file), let value = try? JSONDecoder().decode(Saved.self, from: data) { saved = value }
    }

    private static func key(_ series: String, _ chapter: String) -> String { series + "\n" + chapter }

    /// Tous les traducteurs déjà utilisés, même absents en ce moment.
    var used: [String] { saved.used }

    /// `files` : pages gardées par traducteur. Un traducteur absent n'a pas, ou plus, cette page.
    func note(_ files: [String: String], series: String, chapter: String, page: Int, total: Int) {
        let key = Self.key(series, chapter)
        let old = saved.entries[key]
        var entry = old ?? Entry()
        entry.total = max(entry.total, total)
        for model in Set(entry.files.keys).union(files.keys) { entry.files[model, default: [:]][page] = files[model] }
        entry.files = entry.files.filter { !$0.value.isEmpty }
        if old?.files == entry.files, old?.total == entry.total { return }
        if entry.files.isEmpty, old == nil { return }
        saved.entries[key] = entry
        save()
    }

    func add(_ file: String, by model: String, series: String, chapter: String, page: Int, total: Int, isAgain: Bool) {
        let key = Self.key(series, chapter)
        var entry = saved.entries[key] ?? Entry()
        entry.total = max(entry.total, total)
        entry.files[model, default: [:]][page] = file
        if isAgain { entry.again[page] = model }
        saved.entries[key] = entry
        if !saved.used.contains(model) { saved.used.append(model) }
        save()
    }

    func list(_ series: String, _ chapter: String) -> [Version] {
        (saved.entries[Self.key(series, chapter)]?.files ?? [:])
            .map { Version(id: $0.key, count: $0.value.count) }
            .sorted { ($0.count, $1.id) > ($1.count, $0.id) }
    }

    func total(_ series: String, _ chapter: String) -> Int { saved.entries[Self.key(series, chapter)]?.total ?? 0 }

    func choice(_ series: String, _ chapter: String) -> String? { saved.entries[Self.key(series, chapter)]?.choice }

    func correctionOwner(_ hash: String) -> String? { saved.corrections?[hash] }

    /// Une page déjà corrigée garde son traducteur.
    func didCorrect(_ hash: String, from model: String) {
        guard saved.corrections?[hash] == nil else { return }
        saved.corrections = (saved.corrections ?? [:]).merging([hash: model]) { $1 }
        save()
    }

    func forgetCorrections(_ hashes: Set<String>) {
        saved.corrections = saved.corrections?.filter { !hashes.contains($0.key) }
        save()
    }

    /// Traducteurs à prendre d'abord pour une page.
    func picked(_ series: String, _ chapter: String, page: Int) -> [String] {
        let entry = saved.entries[Self.key(series, chapter)]
        return [entry?.again[page], entry?.choice, saved.series[series]].compactMap { $0 }
    }

    /// Le choix vaut pour ce chapitre, et pour les suivants de la série quand ce traducteur les a faits.
    func choose(_ model: String?, _ series: String, _ chapter: String) {
        let key = Self.key(series, chapter)
        var entry = saved.entries[key] ?? Entry()
        entry.choice = model
        entry.again = [:]
        saved.entries[key] = entry
        saved.series[series] = model
        save()
    }

    /// Pages d'un chapitre entièrement gardé, dans l'ordre. Rien s'il en manque.
    func files(_ series: String, _ chapter: String, best models: [String]) -> [(page: Int, file: String)]? {
        guard let entry = saved.entries[Self.key(series, chapter)], entry.total > 0 else { return nil }
        let order = models + list(series, chapter).map(\.id)
        var pages: [(Int, String)] = []
        for page in 1...entry.total {
            guard let file = order.lazy.compactMap({ entry.files[$0]?[page] }).first else { return nil }
            pages.append((page, file))
        }
        return pages
    }

    struct Kept {
        let series: String
        let chapter: String
        let model: String
        let file: String
    }

    /// Toutes les pages gardées ici, avec leur chapitre.
    var kept: [Kept] {
        saved.entries.flatMap { key, entry -> [Kept] in
            let parts = key.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2 else { return [] }
            return entry.files.flatMap { model, files in
                files.values.map { Kept(series: parts[0], chapter: parts[1], model: model, file: $0) }
            }
        }
    }

    struct Work: Identifiable {
        let series: String
        let chapters: [String]
        var id: String { series }
    }

    /// Séries et chapitres qui ont au moins une page traduite.
    var works: [Work] {
        var result: [String: [String]] = [:]
        for (key, entry) in saved.entries where !entry.files.isEmpty {
            let parts = key.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2 else { continue }
            result[parts[0], default: []].append(parts[1])
        }
        return result.map { Work(series: $0.key, chapters: $0.value.sorted { $0.localizedStandardCompare($1) == .orderedAscending }) }
            .sorted { $0.series.localizedStandardCompare($1.series) == .orderedAscending }
    }

    /// Fichiers d'un chapitre, d'un traducteur ou de tous.
    func names(_ series: String, _ chapter: String, model: String? = nil) -> Set<String> {
        let files = saved.entries[Self.key(series, chapter)]?.files ?? [:]
        return Set(files.filter { model == nil || $0.key == model }.values.flatMap(\.values))
    }

    /// Parmi ces fichiers, ceux dont plus aucun chapitre ne se sert.
    func unused(_ names: Set<String>) -> Set<String> {
        var left = names
        for entry in saved.entries.values where !left.isEmpty {
            for files in entry.files.values { left.subtract(files.values) }
        }
        return left
    }

    func remove(_ series: String, _ chapter: String, model: String?) {
        let key = Self.key(series, chapter)
        guard var entry = saved.entries[key] else { return }
        if let model {
            entry.files[model] = nil
            entry.again = entry.again.filter { $0.value != model }
            if entry.choice == model { entry.choice = nil }
        } else {
            entry.files = [:]
        }
        saved.entries[key] = entry.files.isEmpty ? nil : entry
        save()
    }

    /// Pages effacées pour faire de la place.
    func forget(_ names: Set<String>) {
        for (key, entry) in saved.entries {
            var entry = entry
            entry.files = entry.files.mapValues { $0.filter { !names.contains($0.value) } }.filter { !$0.value.isEmpty }
            saved.entries[key] = entry
        }
        save()
    }

    func forgetAll() {
        saved.entries = [:]
        saved.series = [:]
        saved.corrections = nil
        save()
    }

    private func save() {
        objectWillChange.send()
        guard saving == nil else { return }
        saving = Task {
            // plusieurs pages à la suite ne font qu'une écriture
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            saving = nil
            if saved.entries.count > Self.maxEntries {
                // les entrées sans page ni choix partent d'abord
                saved.entries = saved.entries.filter { !$0.value.files.isEmpty || $0.value.choice != nil }
            }
            let value = saved, file = Self.file
            await Task.detached(priority: .utility) { try? JSONEncoder().encode(value).write(to: file, options: .atomic) }.value
        }
    }
}
