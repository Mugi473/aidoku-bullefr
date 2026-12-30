//
//  TachimangaBackup.swift
//  Yomibulle
//
//  Lit une sauvegarde de Tachimanga (.tmb) : titres, catégories, chapitres lus. Les réglages et les connexions ne sont jamais ouverts.
//

import AidokuRunner
import Foundation
import SQLite3
import ZIPFoundation

struct TachimangaBackup: Codable, Sendable {
    /// Les extensions de Tachimanga n'existent pas ici : ces titres gardent le nom de leur site, sans source.
    static let prefix = "tachimanga."

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct Category: Codable, Sendable, Hashable {
        var name: String
        var count: Int
    }

    struct Title: Codable, Sendable {
        var source: String
        var key: String
        var title: String
        var author: String?
        var artist: String?
        var details: String?
        var tags: [String]
        var cover: String?
        var url: String?
        var status: Int
        var added: Date
        /// Mode de lecture de Yomibulle, s'il avait été choisi pour ce titre.
        var mode: String?
        var categories: [String]
        var chapters: [Chapter]

        var identifier: MangaIdentifier { .init(sourceKey: source, mangaKey: key) }
    }

    struct Chapter: Codable, Sendable {
        var key: String
        var name: String?
        var number: Float?
        var team: String?
        var url: String?
        var date: Date?
        var isRead: Bool
        /// Page en cours, à partir de 1.
        var page: Int?
        var pages: Int
        var readAt: Date?
        var isMarked: Bool

        // le fichier partagé contient des dizaines de milliers de chapitres
        enum CodingKeys: String, CodingKey {
            case key = "k", name = "n", number = "c", team = "t", url = "u", date = "d", isRead = "r", page = "p", pages = "s", readAt = "l", isMarked = "m"
        }
    }

    var id = UUID().uuidString
    var categories: [Category]
    var titles: [Title]

    var uncategorized: Int { titles.filter(\.categories.isEmpty).count }
    var read: Int { titles.reduce(0) { $0 + $1.chapters.filter(\.isRead).count } }
    var started: Int { titles.reduce(0) { $0 + $1.chapters.filter { !$0.isRead && $0.page != nil }.count } }
    var sources: Int { Set(titles.map(\.source)).count }

    // MARK: Lecture du fichier

    static func load(from url: URL) throws -> TachimangaBackup {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tachimanga-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let wrong = Failure(message: "Ce fichier n'est pas une sauvegarde de Tachimanga.")
        func extract(_ name: String, from archive: URL) throws -> URL? {
            guard let archive = try? Archive(url: archive, accessMode: .read) else { throw wrong }
            guard let entry = archive.first(where: { $0.type == .file && $0.path.lastPathComponent() == name }) else { return nil }
            let file = folder.appendingPathComponent(name)
            _ = try archive.extract(entry, to: file)
            return file
        }
        let contents = try extract("contents.zip", from: url)
        guard let database = try extract("tachimanga.db", from: contents ?? url) else { throw wrong }
        return try read(database)
    }

    static func read(_ file: URL) throws -> TachimangaBackup {
        let database = try Database(file)
        defer { database.close() }

        var names: [Int64: String] = [:]
        for table in ["StubSource", "Source"] {
            for row in try database.rows(of: table) { if let id = row.int("id"), let name = row.text("name") { names[id] = name } }
        }

        var categoryNames: [Int64: String] = [:]
        var categories: [Category] = []
        let known = try database.rows(of: "Category").filter { !$0.bool("is_delete") }
        for row in known.sorted(by: { $0.int("order") ?? 0 < $1.int("order") ?? 0 }) {
            guard let id = row.int("id"), let name = row.text("name")?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { continue }
            categoryNames[id] = name
            if !categories.contains(where: { $0.name == name }) { categories.append(.init(name: name, count: 0)) }
        }
        var categoriesOf: [Int64: [String]] = [:]
        for row in try database.rows(of: "CategoryManga") {
            guard let manga = row.int("manga"), let name = row.int("category").flatMap({ categoryNames[$0] }) else { continue }
            if categoriesOf[manga]?.contains(name) != true { categoriesOf[manga, default: []].append(name) }
        }

        var modes: [Int64: String] = [:]
        for row in try database.rows(of: "MangaMeta", where: "\"key\" = 'flutter_readerMode'") {
            guard let manga = row.int("manga_ref") else { continue }
            modes[manga] = switch row.text("value") {
                case "singleHorizontalRTL", "continuousHorizontalRTL": "rtl"
                case "singleHorizontalLTR", "continuousHorizontalLTR": "ltr"
                case "singleVertical": "vertical"
                case "webtoon", "continuousVertical": "webtoon"
                default: nil
            }
        }

        var titles: [Int64: Title] = [:]
        for row in try database.rows(of: "Manga", where: "in_library = 1") {
            guard let id = row.int("id"), let key = row.text("url"), let title = row.text("title") else { continue }
            let source = row.int("source") ?? 0
            titles[id] = Title(
                source: prefix + (names[source] ?? "Site inconnu \(abs(source) % 1000)"),
                key: key,
                title: title,
                author: row.text("author"),
                artist: row.text("artist"),
                details: row.text("description"),
                tags: (row.text("genre") ?? "").components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
                cover: row.text("thumbnail_url").flatMap { $0.hasPrefix("http") ? $0 : nil },
                url: row.text("real_url").flatMap { $0.hasPrefix("http") ? $0 : nil },
                status: Int(row.int("status") ?? 0),
                added: row.date("in_library_at") ?? Date(),
                mode: modes[id],
                categories: categoriesOf[id] ?? [],
                chapters: []
            )
        }
        guard !titles.isEmpty else { throw Failure(message: "Cette sauvegarde ne contient aucun titre dans la bibliothèque.") }

        // du plus récent au plus ancien, comme les sources d'ici
        try database.each(of: "Chapter", where: "manga IN (SELECT id FROM Manga WHERE in_library = 1) ORDER BY source_order DESC") { row in
            guard let manga = row.int("manga"), titles[manga] != nil, let key = row.text("url") else { return }
            let number = row.double("chapter_number").flatMap { $0 < 0 ? nil : Float($0) }
            let isRead = row.bool("read")
            let page = Int(row.int("last_page_read") ?? 0)
            titles[manga]?.chapters.append(Chapter(
                key: key,
                name: usefulName(row.text("name"), number: number),
                number: number,
                team: row.text("scanlator"),
                url: row.text("real_url").flatMap { $0.hasPrefix("http") ? $0 : nil },
                date: row.date("date_upload"),
                isRead: isRead,
                page: !isRead && page > 0 ? page + 1 : nil,
                pages: max(0, Int(row.int("page_count") ?? 0)),
                readAt: row.date("last_read_at"),
                isMarked: row.bool("bookmark")
            ))
        }

        let list = titles.sorted { $0.key < $1.key }.map(\.value)
        for index in categories.indices { categories[index].count = list.filter { $0.categories.contains(categories[index].name) }.count }
        return TachimangaBackup(categories: categories, titles: list)
    }

    /// « Ch. 8 » n'apprend rien de plus que le numéro.
    static func usefulName(_ name: String?, number: Float?) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        guard let number else { return name }
        let text = number == number.rounded() ? String(Int(number)) : String(number)
        let bare = name.lowercased().replacingOccurrences(of: ",", with: ".")
        let pattern = "^(chapitre|chapter|chap|ch|scan|episode|épisode|ep|n°|#)?[\\s.:#-]*0*" + NSRegularExpression.escapedPattern(for: text) + "[\\s.:-]*$"
        return bare.range(of: pattern, options: .regularExpression) == nil ? name : nil
    }

    // MARK: Choix

    /// Ne garde que les catégories choisies, avec leur nouveau nom.
    func keeping(_ chosen: [String: String], uncategorized: Bool, progress: Bool, modes: Bool) -> TachimangaBackup {
        var result = self
        result.id = UUID().uuidString
        result.categories = categories.compactMap { category in chosen[category.name].map { Category(name: $0, count: category.count) } }
        result.titles = titles.compactMap { title in
            var title = title
            if title.categories.isEmpty {
                guard uncategorized else { return nil }
            } else {
                title.categories = title.categories.compactMap { chosen[$0] }
                guard !title.categories.isEmpty else { return nil }
            }
            if !modes { title.mode = nil }
            if !progress {
                for index in title.chapters.indices {
                    title.chapters[index].isRead = false
                    title.chapters[index].page = nil
                    title.chapters[index].isMarked = false
                }
            }
            return title
        }
        return result
    }
}

/// Lecture d'une base SQLite, colonne par colonne : une colonne absente d'une ancienne version donne simplement « rien ».
private final class Database {
    struct Row {
        fileprivate let statement: OpaquePointer?
        fileprivate let columns: [String: Int32]

        private func column(_ name: String) -> Int32? {
            guard let index = columns[name], sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
            return index
        }

        func int(_ name: String) -> Int64? { column(name).map { sqlite3_column_int64(statement, $0) } }
        func double(_ name: String) -> Double? { column(name).map { sqlite3_column_double(statement, $0) } }
        func bool(_ name: String) -> Bool { int(name) ?? 0 != 0 }
        func text(_ name: String) -> String? {
            guard let index = column(name), let text = sqlite3_column_text(statement, index) else { return nil }
            let value = String(cString: text)
            return value.isEmpty ? nil : value
        }

        /// En secondes ou en millisecondes, selon la colonne.
        func date(_ name: String) -> Date? {
            guard let value = int(name), value > 0 else { return nil }
            return Date(timeIntervalSince1970: value > 100_000_000_000 ? Double(value) / 1000 : Double(value))
        }
    }

    /// Une ligne recopiée, utilisable après la lecture.
    struct Copy {
        private var values: [String: (Int64, String?)] = [:]

        fileprivate init(_ row: Row) {
            for name in row.columns.keys { if let value = row.int(name) { values[name] = (value, row.text(name)) } }
        }

        func int(_ name: String) -> Int64? { values[name]?.0 }
        func text(_ name: String) -> String? { values[name]?.1 }
        func bool(_ name: String) -> Bool { int(name) ?? 0 != 0 }
        func date(_ name: String) -> Date? {
            guard let value = int(name), value > 0 else { return nil }
            return Date(timeIntervalSince1970: value > 100_000_000_000 ? Double(value) / 1000 : Double(value))
        }
    }

    private var handle: OpaquePointer?

    init(_ file: URL) throws {
        guard sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            close()
            throw TachimangaBackup.Failure(message: "La base de cette sauvegarde est illisible.")
        }
    }

    func close() {
        sqlite3_close(handle)
        handle = nil
    }

    private func has(_ table: String) -> Bool {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        return sqlite3_prepare_v2(handle, "SELECT 1 FROM \"\(table)\" LIMIT 1", -1, &statement, nil) == SQLITE_OK
    }

    func each(of table: String, where condition: String? = nil, _ body: (Row) -> Void) throws {
        guard has(table) else { return }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let query = "SELECT * FROM \"\(table)\"" + (condition.map { " WHERE " + $0 } ?? "")
        guard sqlite3_prepare_v2(handle, query, -1, &statement, nil) == SQLITE_OK else {
            throw TachimangaBackup.Failure(message: "Cette version de sauvegarde n'est pas reconnue.")
        }
        var columns: [String: Int32] = [:]
        for index in 0..<sqlite3_column_count(statement) {
            if let name = sqlite3_column_name(statement, index) { columns[String(cString: name)] = index }
        }
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            autoreleasepool { body(Row(statement: statement, columns: columns)) }
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw TachimangaBackup.Failure(message: "Cette sauvegarde est abîmée.") }
    }

    func rows(of table: String, where condition: String? = nil) throws -> [Copy] {
        var result: [Copy] = []
        try each(of: table, where: condition) { result.append(Copy($0)) }
        return result
    }
}
