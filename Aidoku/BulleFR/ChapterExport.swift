//
//  ChapterExport.swift
//  Yomibulle
//
//  Chapitre traduit rassemblé dans un CBZ, à partager ou à garder ailleurs.
//

import AidokuRunner
import Foundation
import ZIPFoundation

enum ChapterExport {
    enum Page {
        case translated(URL)
        /// Page sans dialogue : l'originale convient.
        case original(() async -> Data?)
    }

    private struct UnreadablePage: Error {}

    static func write(series: String, chapter: AidokuRunner.Chapter, pages: [Page]) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("\(name(series, chapter)).cbz")
        let draft = folder.appendingPathComponent("\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: draft) }

        let archive = try Archive(url: draft, accessMode: .create)
        try add(Data(info(series, chapter).utf8), "ComicInfo.xml", to: archive)
        for (index, page) in pages.enumerated() {
            let data: Data? = switch page {
                case .translated(let url): try? Data(contentsOf: url)
                case .original(let load): await load()
            }
            guard let data, !data.isEmpty else { throw UnreadablePage() }
            try add(data, String(format: "%04d.%@", index + 1, fileExtension(data)), to: archive)
        }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: draft, to: target)
        return target
    }

    /// Les images sont déjà compressées : elles sont rangées telles quelles.
    private static func add(_ data: Data, _ name: String, to archive: Archive) throws {
        try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .none) { position, size in
            let start = data.startIndex + Int(position)
            return data.subdata(in: start..<min(start + size, data.endIndex))
        }
    }

    private static func fileExtension(_ data: Data) -> String {
        switch data.imageMimeType {
            case "image/png": "png"
            case "image/gif": "gif"
            case "image/webp": "webp"
            default: "jpg"
        }
    }

    private static func number(_ value: Float) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(value)) : String(value)
    }

    private static func name(_ series: String, _ chapter: AidokuRunner.Chapter) -> String {
        let part = if let number = chapter.chapterNumber {
            "Chapitre \(Self.number(number))"
        } else if let number = chapter.volumeNumber {
            "Tome \(Self.number(number))"
        } else {
            chapter.title ?? "Chapitre"
        }
        return "\(series) - \(part) FR"
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters))
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func info(_ series: String, _ chapter: AidokuRunner.Chapter) -> String {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        var lines = ["<Series>\(escaped(series))</Series>"]
        if let title = chapter.title { lines.append("<Title>\(escaped(title))</Title>") }
        if let number = chapter.chapterNumber { lines.append("<Number>\(Self.number(number))</Number>") }
        if let volume = chapter.volumeNumber { lines.append("<Volume>\(Int(volume))</Volume>") }
        lines.append("<LanguageISO>fr</LanguageISO>")
        return "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<ComicInfo>\n  \(lines.joined(separator: "\n  "))\n</ComicInfo>\n"
    }
}
