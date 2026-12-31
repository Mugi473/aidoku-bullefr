//
//  ComicConverter.swift
//  Yomibulle
//
//  CBR, RAR et EPUB d'images : rangés en CBZ à l'arrivée, puis lus et traduits comme les autres.
//

import Foundation
import ZIPFoundation

enum ComicConverter {
    enum Problem: Error {
        case unreadable
        case encrypted
        /// Ancien RAR dont les fichiers dépendent les uns des autres.
        case solid
        case noImages
        /// Un roman : du texte, avec au plus quelques illustrations.
        case textBook

        var message: String {
            switch self {
                case .unreadable: "Ce fichier est abîmé ou dans un format que l'app ne sait pas ouvrir."
                case .encrypted: "Ce fichier est protégé par un mot de passe ou un verrou : il ne peut pas être lu ici."
                case .solid: "Cet ancien RAR est de type « solide », que l'iPhone et l'iPad ne savent pas ouvrir. Convertis-le en CBZ sur ton PC."
                case .noImages: "Aucune image trouvée dans ce fichier."
                case .textBook: "Cet EPUB est un roman. Yomibulle lit seulement les EPUB faits d'images : mangas et comics."
            }
        }
    }

    static let extensions: Set<String> = ["cbr", "rar", "epub"]

    static func handles(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    /// Raison du dernier refus, pour l'expliquer dans la fenêtre d'import.
    nonisolated(unsafe) private(set) static var lastProblem: Problem?

    /// Écrit un CBZ du même nom dans `folder`.
    static func convert(_ url: URL, to folder: URL) throws -> URL {
        lastProblem = nil
        do {
            let target = folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".cbz")
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("conversion-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: work) }
            let draft = work.appendingPathComponent("livre.cbz")
            if url.pathExtension.lowercased() == "epub" {
                try convertBook(url, to: draft)
            } else {
                try convertArchive(url, work: work, to: draft)
            }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: draft, to: target)
            return target
        } catch {
            let problem = error as? Problem ?? .unreadable
            LogManager.logger.error("Conversion de \(url.lastPathComponent) : \(error)")
            lastProblem = problem
            throw problem
        }
    }

    private static func isImage(_ path: String) -> Bool {
        !path.lastPathComponent().hasPrefix(".") && !path.hasPrefix("__MACOSX")
            && LocalFileManager.allowedImageExtensions.contains(path.pathExtension().lowercased())
    }

    /// Les images sont déjà compressées : elles sont rangées telles quelles.
    private static func add(_ data: Data, _ name: String, to archive: Archive) throws {
        try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .none) { position, size in
            let start = data.startIndex + Int(position)
            return data.subdata(in: start..<min(start + size, data.endIndex))
        }
    }

    private static func pageName(_ index: Int, _ path: String) -> String {
        String(format: "%04d.%@", index + 1, path.pathExtension().lowercased())
    }

    // MARK: CBR et RAR

    private static func convertArchive(_ url: URL, work: URL, to target: URL) throws {
        guard let reader = SystemArchive(url) else { throw Problem.unreadable }
        // une archive se lit dans l'ordre où elle a été écrite, rarement celui des pages
        var images: [(path: String, file: URL)] = []
        var info: Data?
        while let path = try reader.next() {
            if path.lastPathComponent().lowercased() == "comicinfo.xml" {
                info = try reader.read()
            } else if isImage(path) {
                let file = work.appendingPathComponent("\(images.count)")
                try reader.read().write(to: file)
                images.append((path, file))
            }
        }
        guard !images.isEmpty else { throw Problem.noImages }
        images.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        let archive = try Archive(url: target, accessMode: .create)
        if let info { try add(info, "ComicInfo.xml", to: archive) }
        for (index, image) in images.enumerated() {
            try autoreleasepool { try add(Data(contentsOf: image.file), pageName(index, image.path), to: archive) }
        }
    }

    // MARK: EPUB

    private static func convertBook(_ url: URL, to target: URL) throws {
        guard let book = try? Archive(url: url, accessMode: .read) else { throw Problem.unreadable }
        func data(_ path: String) -> Data? {
            // certains EPUB n'ont pas la même casse dans le sommaire et dans l'archive
            guard let entry = book[path] ?? book.first(where: { $0.path.caseInsensitiveCompare(path) == .orderedSame }) else { return nil }
            var data = Data()
            return (try? book.extract(entry) { data.append($0) }) == nil ? nil : data
        }
        if book["META-INF/rights.xml"] != nil { throw Problem.encrypted }
        if let encryption = data("META-INF/encryption.xml") {
            // les polices brouillées ne gênent pas, des pages chiffrées si
            let locked = BookParser.parse(encryption).filter { $0.name == "CipherReference" }.compactMap { $0.attributes["URI"] }
            if locked.contains(where: { isImage($0) || $0.pathExtension().lowercased().hasSuffix("html") }) { throw Problem.encrypted }
        }
        guard
            let container = data("META-INF/container.xml"),
            let packagePath = BookParser.parse(container).first(where: { $0.name == "rootfile" })?.attributes["full-path"],
            let package = data(packagePath)
        else { throw Problem.unreadable }

        let elements = BookParser.parse(package)
        var files: [String: (path: String, type: String)] = [:]
        for item in elements where item.name == "item" {
            guard let id = item.attributes["id"], let href = item.attributes["href"] else { continue }
            files[id] = (resolve(href, from: packagePath), item.attributes["media-type"] ?? "")
        }
        let pages = elements.filter { $0.name == "itemref" }.compactMap { $0.attributes["idref"].flatMap { files[$0] } }

        // les pages dans l'ordre de lecture, puis les images de chacune
        var images: [String] = []
        var words = 0
        for page in pages {
            if page.type.hasPrefix("image/"), !page.type.contains("svg") {
                images.append(page.path)
                continue
            }
            guard let text = data(page.path).flatMap({ String(data: $0, encoding: .utf8) }) else { continue }
            let body = text.range(of: "<body", options: .caseInsensitive).map { String(text[$0.lowerBound...]) } ?? text
            words += body.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .split(whereSeparator: \.isWhitespace).count
            for reference in references(in: body) {
                let path = resolve(reference, from: page.path)
                if isImage(path), !images.contains(path) { images.append(path) }
            }
        }
        if words > max(400, images.count * 60) { throw Problem.textBook }
        guard !images.isEmpty else { throw Problem.noImages }

        func value(_ name: String) -> String? {
            elements.first { $0.name == name }?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let isLeftward = elements.first { $0.name == "spine" }?.attributes["page-progression-direction"] == "rtl"
        let archive = try Archive(url: target, accessMode: .create)
        try add(info(title: value("title"), author: value("creator"), language: value("language"), isLeftward: isLeftward), "ComicInfo.xml", to: archive)
        var count = 0
        for path in images {
            try autoreleasepool {
                guard let image = data(path), !image.isEmpty else { return }
                try add(image, pageName(count, path), to: archive)
                count += 1
            }
        }
        guard count > 0 else { throw Problem.noImages }
    }

    /// `<img src>` et `<image xlink:href>` : une page peut être un dessin SVG qui contient l'image.
    private static func references(in text: String) -> [String] {
        guard let pattern = try? NSRegularExpression(
            pattern: "<(?:[a-z]+:)?(?:img|image)\\b[^>]*?\\s(?:src|xlink:href|href)\\s*=\\s*[\"']([^\"']+)[\"']",
            options: .caseInsensitive
        ) else { return [] }
        let all = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: all.length)).map { all.substring(with: $0.range(at: 1)) }
    }

    private static func resolve(_ reference: String, from file: String) -> String {
        let clean = (reference.split(separator: "#").first.map(String.init) ?? "").replacingOccurrences(of: "&amp;", with: "&")
        let path = clean.removingPercentEncoding ?? clean
        var parts = path.hasPrefix("/") ? [] : file.split(separator: "/").dropLast().map(String.init)
        for part in path.split(separator: "/") {
            switch part {
                case ".": continue
                case "..": _ = parts.popLast()
                default: parts.append(String(part))
            }
        }
        return parts.joined(separator: "/")
    }

    private static func info(title: String?, author: String?, language: String?, isLeftward: Bool) -> Data {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        var lines: [String] = []
        if let title, !title.isEmpty { lines.append("<Title>\(escaped(title))</Title>") }
        if let author, !author.isEmpty { lines.append("<Writer>\(escaped(author))</Writer>") }
        if let language, !language.isEmpty { lines.append("<LanguageISO>\(escaped(language))</LanguageISO>") }
        if isLeftward { lines.append("<Manga>YesAndRightToLeft</Manga>") }
        return Data("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<ComicInfo>\(lines.joined())</ComicInfo>\n".utf8)
    }
}

/// Sommaire d'un EPUB, à plat : le nom de chaque balise sans son préfixe, ses attributs et son texte.
private final class BookParser: NSObject, XMLParserDelegate {
    struct Element {
        let name: String
        let attributes: [String: String]
        var text = ""
    }

    private var elements: [Element] = []
    private var open: [Int] = []

    static func parse(_ data: Data) -> [Element] {
        let parser = XMLParser(data: data)
        let reader = BookParser()
        parser.delegate = reader
        parser.parse()
        return reader.elements
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]
    ) {
        open.append(elements.count)
        elements.append(.init(name: name.split(separator: ":").last.map(String.init) ?? name, attributes: attributes))
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { _ = open.popLast() }

    func parser(_ parser: XMLParser, foundCharacters text: String) {
        if let index = open.last { elements[index].text += text }
    }
}

// MARK: - Archives RAR
/// iOS sait ouvrir les RAR avec sa bibliothèque libarchive, présente sur chaque appareil. Elle est appelée par son nom.
private final class SystemArchive {
    private typealias New = @convention(c) () -> OpaquePointer?
    private typealias Setup = @convention(c) (OpaquePointer) -> Int32
    private typealias Open = @convention(c) (OpaquePointer, UnsafePointer<CChar>, Int) -> Int32
    private typealias Next = @convention(c) (OpaquePointer, UnsafeMutablePointer<OpaquePointer?>) -> Int32
    private typealias Name = @convention(c) (OpaquePointer) -> UnsafePointer<CChar>?
    private typealias Read = @convention(c) (OpaquePointer, UnsafeMutableRawPointer, Int) -> Int
    private typealias Flag = @convention(c) (OpaquePointer) -> Int32

    private static let library = dlopen("/usr/lib/libarchive.2.dylib", RTLD_LAZY)

    private static func function<T>(_ name: String, as type: T.Type) -> T? {
        guard let library, let symbol = dlsym(library, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }

    private let archive: OpaquePointer
    private var entry: OpaquePointer?
    private let nextHeader: Next
    private let readData: Read
    private let names: [Name]
    private let isLocked: Flag?
    private var count = 0

    init?(_ url: URL) {
        guard
            let new = Self.function("archive_read_new", as: New.self),
            let filters = Self.function("archive_read_support_filter_all", as: Setup.self),
            let formats = Self.function("archive_read_support_format_all", as: Setup.self),
            let open = Self.function("archive_read_open_filename", as: Open.self),
            let nextHeader = Self.function("archive_read_next_header", as: Next.self),
            let readData = Self.function("archive_read_data", as: Read.self),
            let archive = new()
        else { return nil }
        self.archive = archive
        self.nextHeader = nextHeader
        self.readData = readData
        names = ["archive_entry_pathname_utf8", "archive_entry_pathname"].compactMap { Self.function($0, as: Name.self) }
        isLocked = Self.function("archive_entry_is_encrypted", as: Flag.self)
        _ = filters(archive)
        _ = formats(archive)
        guard open(archive, url.path, 65536) == 0 else { return nil }
    }

    deinit { _ = Self.function("archive_read_free", as: Setup.self)?(archive) }

    private var problem: ComicConverter.Problem {
        let text = Self.function("archive_error_string", as: Name.self)?(archive).map { String(cString: $0).lowercased() } ?? ""
        if text.contains("solid") { return .solid }
        return text.contains("encrypt") ? .encrypted : .unreadable
    }

    /// Fichier suivant. Rien à la fin de l'archive.
    func next() throws -> String? {
        let status = nextHeader(archive, &entry)
        if status == 1 { return nil }
        // -20 : simple avertissement, comme un nom mal encodé
        guard status >= -20, let entry else { throw problem }
        if let isLocked, isLocked(entry) != 0 { throw ComicConverter.Problem.encrypted }
        count += 1
        for name in names { if let text = name(entry) { return String(cString: text) } }
        return "\(count)"
    }

    func read() throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1 << 17)
        while true {
            let size = buffer.withUnsafeMutableBytes { readData(archive, $0.baseAddress!, $0.count) }
            if size == 0 { return data }
            guard size > 0 else { throw problem }
            data.append(contentsOf: buffer.prefix(size))
        }
    }
}
