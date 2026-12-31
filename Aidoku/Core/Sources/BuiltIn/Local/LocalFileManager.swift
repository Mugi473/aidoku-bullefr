//
//  LocalFileManager.swift
//  Aidoku
//
//  Created by Skitty on 6/6/25.
//

import AidokuRunner
import CoreData
import Foundation
import ZIPFoundation

/// Manages local files stored in the documents directory for the local files source.
actor LocalFileManager {
    static let shared = LocalFileManager()

    private var lastScanTime = Date.distantPast
    private var scanTask: Task<Void, Never>?
    private var needsRescan = false

    static let allowedFileExtensions = Set(["cbz", "zip"])
    /// Files the app can add: some are converted to cbz on arrival.
    static let importExtensions = allowedFileExtensions.union(ComicConverter.extensions)
    static let allowedImageExtensions = Set(["jpg", "jpeg", "png", "webp", "gif", "heic", "avif", "jxl"])
    static let allowedTextExtensions = Set(["txt", "md"])
    static let allowedPageExtensions = allowedImageExtensions.union(allowedTextExtensions)

    private var localFolderFileDescriptor: CInt?
    private var localFolderSource: DispatchSourceFileSystemObject?

    private var suppressFileEvents = false
    /// Files that couldn't be converted, so they aren't tried again at each scan.
    private var unreadableFiles: Set<String> = []

    private init() {
        Task {
            await startFileSystemListener()
        }
    }

    deinit {
        localFolderSource?.cancel()
        localFolderSource = nil
    }
}

extension LocalFileManager {
    // get info about a file to be imported
    func loadImportFileInfo(url: URL) -> ImportFileInfo? {
        // if the given url comes from an imported file that isn't copied, we need to do this
        let accessGranted = url.startAccessingSecurityScopedResource()
        defer {
            if accessGranted { url.stopAccessingSecurityScopedResource() }
        }

        // a cbr or an epub is shown, then added, as the cbz made from it
        var url = url
        if ComicConverter.handles(url) {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Import", isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
            guard let converted = try? ComicConverter.convert(url, to: folder) else { return nil }
            url = converted
        }

        // ensure the file is one we can parse
        let pathExtension = url.pathExtension.lowercased()
        guard Self.allowedFileExtensions.contains(pathExtension) else {
            return nil
        }

        // read zip file
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            return nil
        }

        // find image entries (pages)
        let pageEntries = archive
            .filter { entry in
                let lastPathComponent = entry.path.lastPathComponent()
                guard !lastPathComponent.hasPrefix(".") else {
                    return false
                }
                let ext = entry.path.pathExtension().lowercased()
                if ext == "txt" {
                    return !entry.path.hasSuffix("desc.txt")
                }
                return Self.allowedPageExtensions.contains(ext)
            }
            .sorted {
                $0.path.localizedStandardCompare($1.path) == .orderedAscending
            }

        guard !pageEntries.isEmpty else {
            return nil
        }

        // extract the first three images for preview
        let previewImages = pageEntries
            .filter { LocalFileManager.allowedImageExtensions.contains($0.path.pathExtension().lowercased()) }
            .prefix(3)
            .compactMap { entry -> PlatformImage? in
                var imageData = Data()
                do {
                    _ = try archive.extract(
                        entry,
                        consumer: { data in
                            imageData.append(data)
                        }
                    )
                    return PlatformImage(data: imageData)
                } catch {
                    return nil
                }
            }

        let fileType = switch pathExtension {
            case "cbz": LocalFileType.cbz
            case "zip": LocalFileType.zip
            default: LocalFileType.zip
        }

        return ImportFileInfo(
            url: url,
            previewImages: previewImages,
            name: url.lastPathComponent,
            pageCount: pageEntries.count,
            fileType: fileType,
            comicInfo: ComicInfo.load(from: url)
        )
    }
}

extension LocalFileManager {
    // fetch pages for a chapter from file system
    func fetchPages(mangaId: String, chapterId: String) async throws -> [AidokuRunner.Page] {
        guard let cbzPath = await LocalFileDataManager.shared.fetchChapterArchivePath(mangaId: mangaId, chapterId: chapterId)
        else { return [] }

        if cbzPath.hasPrefix(CloudFolder.prefix) {
            // kept in the cloud folder: downloaded for the time it's being read
            let archiveURL = try await CloudFolder.shared.file(cbzPath)
            let pages = readPages(from: archiveURL)
            await addMissingCover(mangaId: mangaId, pages: pages)
            return pages
        }
        let documentsDir = FileManager.default.documentDirectory
        let archiveURL = documentsDir.appendingPathComponent(cbzPath)
        return readPages(from: archiveURL)
    }

    // read pages from an archive file
    nonisolated func readPages(from archiveURL: URL) -> [AidokuRunner.Page] {
        let archive: Archive
        do {
            archive = try Archive(url: archiveURL, accessMode: .read)
        } catch {
            LogManager.logger.error("Failed to read archive: \(error)")
            return []
        }

        var descriptionFiles: [Entry] = []

        var pages = archive
            .filter { entry in
                // ignore hidden files
                let lastPathComponent = entry.path.lastPathComponent()
                guard !lastPathComponent.hasPrefix(".") else {
                    return false
                }
                // ensure extension is allowed
                let ext = entry.path.pathExtension().lowercased()
                if ext == "txt" {
                    if entry.path.hasSuffix("desc.txt") {
                        descriptionFiles.append(entry)
                        return false
                    }
                    return true
                }
                return Self.allowedPageExtensions.contains(ext)
            }
            // sort by file name
            .sorted {
                $0.path.localizedStandardCompare($1.path) == .orderedAscending
            }
            .map { entry in
                AidokuRunner.Page(content: .zipFile(url: archiveURL, filePath: entry.path))
            }

        for entry in descriptionFiles {
            guard
                let index = entry.path
                    .lastPathComponent()
                    .split(separator: ".", maxSplits: 1)
                    .first
                    .flatMap({ Int($0) }),
                index > 0,
                index <= pages.count
            else { break }

            do {
                var descriptionData = Data()
                _ = try archive.extract(
                    entry,
                    consumer: { data in
                        descriptionData.append(data)
                    }
                )
                pages[index - 1].hasDescription = true
                pages[index - 1].description = String(data: descriptionData, encoding: .utf8)
            } catch {
                LogManager.logger.error("Failed to extract page description text from archive: \(error)")
                continue
            }
        }

        return pages
    }
}

extension LocalFileManager {
    // add a new file to the local files source
    // swiftlint:disable:next cyclomatic_complexity
    func uploadFile(
        from url: URL,
        // if the file already exists, skip uploading it to avoid duplicates
        skipUpload: Bool = false,
        // the (optional) manga id to add to
        mangaId: String? = nil,
        // optional metadata for new db objects:
        mangaCoverImage: PlatformImage? = nil,
        mangaName: String? = nil,
        mangaDescription: String? = nil,
        chapterName: String? = nil,
        volume: Float? = nil,
        chapter: Float? = nil
    ) async throws(LocalFileManagerError) {
        // disable file listener while we make changes to the disk
        self.suppressFileEvents = true
        defer { self.suppressFileEvents = false }

        let documentsDirectory = FileManager.default.documentDirectory

        // ensure the file is one we can parse
        guard Self.allowedFileExtensions.contains(url.pathExtension.lowercased()) else {
            throw LocalFileManagerError.invalidFileType
        }

        // if the url isn't in the documents directory, we need to copy it there
        var url = url
        var shouldRemoveUrl = false
        if !url.path.contains(documentsDirectory.path) {
            // if the given url comes from an imported file that isn't copied, we need to do this
            let accessGranted = url.startAccessingSecurityScopedResource()
            defer {
                if accessGranted { url.stopAccessingSecurityScopedResource() }
            }

            // create a temporary url to copy file to
            let tempUrl = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
            // copy url to temp folder
            do {
                try FileManager.default.copyItem(at: url, to: tempUrl)
            } catch {
                throw LocalFileManagerError.fileCopyFailed
            }
            // remove the temporary file when done
            shouldRemoveUrl = true
            url = tempUrl
        }
        defer {
            if shouldRemoveUrl {
                try? FileManager.default.removeItem(at: url)
            }
        }

        // read zip file
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            LogManager.logger.error("Failed to read archive at \(url.path): \(error)")
            throw LocalFileManagerError.cannotReadArchive
        }

        // find image entries (pages)
        let pageEntries = archive
            .filter { entry in
                let lastPathComponent = entry.path.lastPathComponent()
                guard !lastPathComponent.hasPrefix(".") else {
                    return false
                }
                let ext = entry.path.pathExtension().lowercased()
                if ext == "txt" {
                    return !entry.path.hasSuffix("desc.txt")
                }
                return Self.allowedPageExtensions.contains(ext)
            }
            .sorted {
                $0.path.localizedStandardCompare($1.path) == .orderedAscending
            }

        guard !pageEntries.isEmpty else {
            throw LocalFileManagerError.noImagesFound
        }

        let comicInfo = ComicInfo.load(from: archive)

        let resolvedMangaId = (mangaId ?? mangaName ?? url.deletingPathExtension().lastPathComponent).normalized
        let mangaTitle = mangaName ?? comicInfo?.series ?? resolvedMangaId

        // create new folder for the manga
        let fileManager = FileManager.default
        let localFolder = fileManager.documentDirectory.appendingPathComponent("Local", isDirectory: true)
        localFolder.createDirectory()
        let mangaFolder = localFolder.appendingPathComponent(resolvedMangaId, isDirectory: true)
        mangaFolder.createDirectory()

        // get chapter number
        let chapter = if volume == nil && chapter == nil {
            if let comicInfo, let number = comicInfo.number, let chapter = Float(number) {
                chapter
            } else if let chapter = LocalFileNameParser.getMangaChapterNumber(from: url.lastPathComponent) {
                chapter
            } else if let mangaId {
                await LocalFileDataManager.shared.getNextChapterNumber(series: mangaId)
            } else {
                Float(1)
            }
        } else {
            chapter
        }
        let volume = volume ?? comicInfo?.volume.map { Float($0) }
            ?? LocalFileNameParser.getMangaVolumeNumber(from: url.lastPathComponent)

        let destURL: URL

        if skipUpload {
            destURL = url
        } else {
            // get new name for file if necessary
            let newFile = if let chapterName {
                if chapterName.isEmpty {
                    if let volume, let chapter {
                        "volume_\(volume)_chapter_\(chapter).\(url.pathExtension)"
                    } else if let volume {
                        "volume_\(volume).\(url.pathExtension)"
                    } else if let chapter {
                        "chapter_\(chapter).\(url.pathExtension)"
                    } else {
                        "\(resolvedMangaId).\(url.pathExtension)"
                    }
                } else {
                    "\(chapterName).\(url.pathExtension)"
                }
            } else {
                url.lastPathComponent
            }

            // copy file to Documents/Local/<mangaId>/<cbzfile>
            var newDestURL = mangaFolder.appendingPathComponent(newFile)
            var counter = 1
            while newDestURL.exists {
                // if the file already exists, append a number to the name
                let name = newFile.removingExtension() + " (\(counter)).\(url.pathExtension)"
                newDestURL = mangaFolder.appendingPathComponent(name)
                counter += 1
            }
            destURL = newDestURL
            do {
                try fileManager.copyItem(at: url, to: destURL)
            } catch {
                throw LocalFileManagerError.fileCopyFailed
            }
        }

        let coverURL: URL?
        if let mangaCoverImage {
            // save provided cover image to manga folder
            let coverFileName = "cover.png"
            let newCoverURL = mangaFolder.appendingPathComponent(coverFileName)
            do {
                if newCoverURL.exists {
                    try fileManager.removeItem(at: newCoverURL)
                }
                try mangaCoverImage.pngData()?.write(to: newCoverURL)
                coverURL = newCoverURL
            } catch {
                throw LocalFileManagerError.fileCopyFailed
            }
        } else if mangaId == nil {
            // copy first page image to use as cover image
            let firstImageEntry = pageEntries.first(where: { LocalFileManager.allowedImageExtensions.contains($0.path.pathExtension().lowercased()) })
            if let firstImageEntry {
                let coverExt = (firstImageEntry.path as NSString).pathExtension
                let coverFileName = "cover.\(coverExt)"
                let newCoverURL = mangaFolder.appendingPathComponent(coverFileName)
                do {
                    if newCoverURL.exists {
                        try? fileManager.removeItem(at: newCoverURL)
                    }
                    _ = try archive.extract(firstImageEntry, to: newCoverURL)
                    coverURL = newCoverURL
                } catch {
                    throw LocalFileManagerError.fileCopyFailed
                }
            } else {
                coverURL = nil
            }
        } else {
            coverURL = nil
        }

        // create the objects in db
        let hasMangaObject = if let mangaId {
            await LocalFileDataManager.shared.hasSeries(id: mangaId)
        } else {
            false
        }
        if !hasMangaObject {
            let cover = coverURL?.toAidokuImageUrl()?.absoluteString ?? {
                // if no cover url, try finding one in the directory
                for ext in Self.allowedImageExtensions {
                    let coverPath = mangaFolder.appendingPathComponent("cover.\(ext)")
                    if coverPath.exists {
                        return coverPath.toAidokuImageUrl()?.absoluteString
                    }
                }
                return nil
            }()
            await LocalFileDataManager.shared.createManga(
                url: mangaFolder,
                id: resolvedMangaId,
                title: mangaTitle,
                cover: cover,
                description: mangaDescription,
                comicInfo: comicInfo
            )
        }

        let title = if let chapterName {
            chapterName.isEmpty ? nil : chapterName
        } else {
            url.deletingPathExtension().lastPathComponent
        }

        await LocalFileDataManager.shared.createChapter(
            mangaId: resolvedMangaId,
            url: destURL,
            id: UUID().uuidString,
            title: title,
            volume: volume,
            chapter: chapter,
            comicInfo: comicInfo
        )
    }
}

// MARK: Converted Files
extension LocalFileManager {
    /// Moves converted files (one folder per series) to the local files, and adds the series to the library.
    func importConverted(from folder: URL) async -> (added: Int, failed: Int, paths: Set<String>) {
        let fileManager = FileManager.default
        let localFolder = fileManager.documentDirectory.appendingPathComponent("Local", isDirectory: true)
        localFolder.createDirectory()
        var added = 0
        var failed = 0
        var paths = Set<String>()
        for series in folder.contents where series.isDirectory {
            let name = series.lastPathComponent
            let id = name.normalized
            let isNew = await !LocalFileDataManager.shared.hasSeries(id: id)
            let destination = localFolder.appendingPathComponent(id, isDirectory: true)
            let files = series.contents
                .filter { Self.allowedFileExtensions.contains($0.pathExtension.lowercased()) }
                .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            guard !files.isEmpty else { continue }

            self.suppressFileEvents = true
            destination.createDirectory()
            var moved: [URL] = []
            for file in files {
                var target = destination.appendingPathComponent(file.lastPathComponent)
                var counter = 1
                while target.exists {
                    target = destination.appendingPathComponent("\(file.deletingPathExtension().lastPathComponent) (\(counter)).cbz")
                    counter += 1
                }
                do {
                    try fileManager.moveItem(at: file, to: target)
                    moved.append(target)
                } catch {
                    LogManager.logger.error("Failed to move converted file \(file.lastPathComponent): \(error)")
                    failed += 1
                }
            }
            let coverURL = series.appendingPathComponent("cover.jpg")
            let hasCover = Self.allowedImageExtensions.contains { destination.appendingPathComponent("cover.\($0)").exists }
            if !hasCover, coverURL.exists {
                try? fileManager.moveItem(at: coverURL, to: destination.appendingPathComponent("cover.jpg"))
            }
            for file in moved {
                let title = file.deletingPathExtension().lastPathComponent
                let number = title.split(separator: " ").dropFirst().first.flatMap { Float($0) }
                let isVolume = title.hasPrefix("Tome ") && number != nil
                let isChapter = title.hasPrefix("Chapitre ") && number != nil
                do {
                    try await uploadFile(
                        from: file,
                        skipUpload: true,
                        mangaId: id,
                        mangaName: name,
                        chapterName: isVolume || isChapter ? "" : title,
                        volume: isVolume ? number : nil,
                        chapter: isChapter ? number : nil
                    )
                    added += 1
                    paths.insert("Local/\(id)/\(file.lastPathComponent)")
                } catch {
                    LogManager.logger.error("Failed to add converted file \(title): \(error)")
                    failed += 1
                }
            }
            self.suppressFileEvents = false
            try? fileManager.removeItem(at: series)

            guard isNew, let manga = await LocalFileDataManager.shared.fetchLocalSeries(id: id) else { continue }
            let chapters = await LocalFileDataManager.shared.fetchChapters(mangaId: id)
            await MangaManager.shared.addToLibrary(manga: manga, chapters: chapters)
        }
        return (added, failed, paths)
    }
}

extension LocalFileManager {
    func setCover(for mangaKey: String, image: PlatformImage) async -> String? {
        let mangaData = await LocalFileDataManager.shared.fetchLocalSeries(id: mangaKey)

        // remove the cover image file if it exists
        if let cover = mangaData?.cover, let url = URL(string: cover) {
            let fileURL = url.toAidokuFileUrl() ?? url
            if fileURL.isFileURL {
                fileURL.removeItem()
            }
        }

        // upload the new cover
        let fileManager = FileManager.default
        let localFolder = fileManager.documentDirectory.appendingPathComponent("Local", isDirectory: true)
        let mangaFolder = localFolder.appendingPathComponent(mangaKey, isDirectory: true)
        let coverFileName = "cover.png"
        let newCoverURL = mangaFolder.appendingPathComponent(coverFileName)
        do {
            try image.pngData()?.write(to: newCoverURL)
        } catch {
            LogManager.logger.error("Failed to write cover image for manga \(mangaKey): \(error)")
            return nil
        }

        // set cover image in coredata
        return await CoreDataManager.shared.setCover(
            mangaId: .init(sourceKey: LocalSourceRunner.sourceKey, mangaKey: mangaKey),
            coverUrl: newCoverURL.toAidokuImageUrl()?.absoluteString
        )
    }
}

// MARK: Removing
extension LocalFileManager {
    // remove all db objects and local files associated with a given mangaId
    func removeManga(with mangaId: String) async {
        // remove from db
        let filePath = await LocalFileDataManager.shared.removeManga(with: mangaId)
        guard let filePath else { return }

        // disable file listener while we make changes to the disk
        self.suppressFileEvents = true
        defer { self.suppressFileEvents = false }

        let documentsDir = FileManager.default.documentDirectory
        let fileURL = documentsDir.appendingPathComponent(filePath)
        if fileURL.exists {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    // remove a chapter from a given local manga
    func removeChapter(mangaId: String, chapterId: String) async {
        // remove from db
        let filePath = await LocalFileDataManager.shared.removeChapter(mangaId: mangaId, chapterId: chapterId)

        if let filePath {
            // disable file listener while we make changes to the disk
            self.suppressFileEvents = true
            defer { self.suppressFileEvents = false }

            let documentsDir = FileManager.default.documentDirectory
            let fileURL = documentsDir.append(path: filePath)
            if fileURL.exists {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }

        // remove the manga entry once no chapters remain
        if await LocalFileDataManager.shared.fetchChapters(mangaId: mangaId).isEmpty {
            await removeManga(with: mangaId)
        }
    }

    // remove all local source files and db objects
    func removeAllLocalFiles() async {
        // disable file listener while we make changes to the disk
        self.suppressFileEvents = true

        let fileManager = FileManager.default
        let documentsDir = fileManager.documentDirectory
        let localFolder = documentsDir.appendingPathComponent("Local", isDirectory: true)
        do {
            try fileManager.removeItem(at: localFolder)
        } catch {
            LogManager.logger.error("Failed to remove Local folder: \(error)")
        }

        // update database
        self.suppressFileEvents = false
        await scanLocalFiles()
    }
}

// MARK: Scanning
extension LocalFileManager {
    // performs a scan if the last one was over an hour ago (or if one hasn't been run this app launch)
//    func scanIfNecessary() async {
//        if lastScanTime < Date().addingTimeInterval(-60 * 60) {
//            await scanLocalFiles()
//            lastScanTime = Date()
//        }
//    }

    // scan the local files folder and synchronize the db to match the file system
    func scanLocalFiles() async {
        // don't scan while suppressing file events
        guard !suppressFileEvents else { return }

        // ensure only one scan is running at a time
        guard scanTask == nil else {
            // files may have changed since it started: it runs once more before it ends
            needsRescan = true
            await scanTask?.value
            return
        }

        scanTask = Task {
            repeat {
                needsRescan = false
                await scanOnce()
            } while needsRescan
            scanTask = nil
        }
        await scanTask?.value
    }

    private func scanOnce() async {
        let fileManager = FileManager.default
        let documentsDir = fileManager.documentDirectory
        let localFolder = documentsDir.appendingPathComponent("Local", isDirectory: true)
        localFolder.createDirectory()

        // series kept in the cloud folder have a local folder too, that only holds their cover
        let cloudSeries = await CloudFolder.shared.series()
        let cloud = cloudSeries.map { series in
            Dictionary(series.map { ($0.key.normalized, $0) }) { first, _ in first }
        }
        if let cloud {
            for id in cloud.keys { localFolder.appendingPathComponent(id, isDirectory: true).createDirectory() }
            for folder in localFolder.contents where folder.isDirectory && cloud[folder.lastPathComponent.normalized] == nil {
                let hasArchive = folder.contents.contains { Self.allowedFileExtensions.contains($0.pathExtension.lowercased()) }
                let marker = folder.appendingPathComponent(".nuage")
                // the series was removed from the cloud folder
                if !hasArchive, marker.exists { try? fileManager.removeItem(at: folder) }
            }
        }

        // get all manga folders
        let mangaFolders = localFolder.contents.filter { $0.isDirectory }

        // cbr and epub files put here from the files app become cbz files
        for file in mangaFolders.flatMap(\.contents) where ComicConverter.handles(file) && !unreadableFiles.contains(file.path) {
            if (try? ComicConverter.convert(file, to: file.deletingLastPathComponent())) != nil {
                try? fileManager.removeItem(at: file)
            } else {
                unreadableFiles.insert(file.path)
            }
        }

        let (toRemove, toAdd) = await LocalFileDataManager.shared.findMangaDiskChanges(mangaFolders: mangaFolders)

        // remove manga from db that no longer exist on disk
        for mangaId in toRemove {
            await removeManga(with: mangaId)
        }

        // for each manga folder, ensure chapters in db match local files
        for folder in mangaFolders {
            let mangaId = folder.lastPathComponent.normalized

            // find cbz files in this folder
            let cbzFiles = folder.contents
                .filter {
                    Self.allowedFileExtensions.contains($0.pathExtension.lowercased())
                }
                .sorted {
                    $0.path.localizedStandardCompare($1.path) == .orderedAscending
                }

            // add manga to db that exist on disk but not in db yet
            if toAdd.contains(mangaId) {
                // add cbz files as chapters
                for cbzFile in cbzFiles {
                    do {
                        try await uploadFile(from: cbzFile, skipUpload: true, mangaId: mangaId)
                    } catch {
                        LogManager.logger.error("Failed to process file \(cbzFile.lastPathComponent) for new manga \(mangaId): \(error)")
                    }
                }
            } else {
                // add missing chapters
                let cbzFileNames = Set(cbzFiles.map { $0.lastPathComponent })
                // listed after the local files: an archive being moved to the cloud is copied, then removed,
                // so it's always seen on one side or the other
                let cloudFolder = cloud?[mangaId]?.key ?? mangaId
                let cloudFiles = cloud == nil ? nil : await CloudFolder.shared.archives(in: cloudFolder)

                let dbChapterFileNames = await LocalFileDataManager.shared.removeMissingChapters(
                    mangaId: mangaId,
                    availableChapters: cbzFileNames,
                    cloudFolder: cloudFolder,
                    cloudChapters: cloudFiles
                )

                // add chapters for new cbz files
                let chaptersToAdd = cbzFiles.filter { !dbChapterFileNames.contains($0.lastPathComponent) }
                for cbzFile in chaptersToAdd {
                    do {
                        try await uploadFile(from: cbzFile, skipUpload: true, mangaId: mangaId)
                    } catch {
                        LogManager.logger.error("Failed to process file \(cbzFile.lastPathComponent) for manga \(mangaId): \(error)")
                    }
                }
            }
        }

        for (mangaId, series) in cloud ?? [:] {
            await addCloudChapters(mangaId: mangaId, folder: series.key, files: series.value)
        }
    }
}

// MARK: Cloud Files
extension LocalFileManager {
    /// Adds the chapters that are only in the cloud folder, without downloading them.
    private func addCloudChapters(mangaId: String, folder: String, files: Set<String>) async {
        let known = await LocalFileDataManager.shared.archiveNames(mangaId: mangaId)
        let missing = files.subtracting(known).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !missing.isEmpty else { return }

        let mangaFolder = FileManager.default.documentDirectory
            .appendingPathComponent("Local", isDirectory: true)
            .appendingPathComponent(mangaId, isDirectory: true)
        try? Data().write(to: mangaFolder.appendingPathComponent(".nuage"))
        if await !LocalFileDataManager.shared.hasSeries(id: mangaId) {
            let coverURL = mangaFolder.appendingPathComponent("cover.jpg")
            if !coverURL.exists, let cover = await CloudFolder.shared.cover(of: folder) { try? cover.write(to: coverURL) }
            await LocalFileDataManager.shared.createManga(
                url: mangaFolder,
                id: mangaId,
                title: folder,
                cover: coverURL.exists ? coverURL.toAidokuImageUrl()?.absoluteString : nil
            )
        }
        for file in missing {
            let volume = LocalFileNameParser.getMangaVolumeNumber(from: file)
            let chapter = LocalFileNameParser.getMangaChapterNumber(from: file)
            await LocalFileDataManager.shared.createChapter(
                mangaId: mangaId,
                url: FileManager.default.documentDirectory.appendingPathComponent("\(CloudFolder.prefix)\(folder)/\(file)"),
                id: UUID().uuidString,
                title: file.removingExtension(),
                volume: volume,
                chapter: chapter
            )
        }
    }

    /// The first page read becomes the cover of a series that has none.
    private func addMissingCover(mangaId: String, pages: [AidokuRunner.Page]) async {
        guard
            let manga = await LocalFileDataManager.shared.fetchLocalSeries(id: mangaId), manga.cover == nil,
            case .zipFile(let url, let filePath) = pages.first?.content,
            let archive = try? Archive(url: url, accessMode: .read), let entry = archive[filePath]
        else { return }
        var data = Data()
        _ = try? archive.extract(entry) { data.append($0) }
        guard let image = PlatformImage(data: data) else { return }
        _ = await setCover(for: mangaId, image: image)
    }

    /// The archive was copied to the cloud folder: the local one is removed, and the chapter keeps its history.
    func replaceWithCloudFile(_ url: URL, path: String, by cloudPath: String) async {
        // a scan in progress works with an older list of files
        await scanTask?.value
        suppressFileEvents = true
        defer { suppressFileEvents = false }
        guard await LocalFileDataManager.shared.move(path, to: cloudPath) else { return }
        try? Data().write(to: url.deletingLastPathComponent().appendingPathComponent(".nuage"))
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: File Listener
extension LocalFileManager {
    // start listening for file system changes in the local folder
    func startFileSystemListener() {
        let localFolder = FileManager.default.documentDirectory
            .appendingPathComponent("Local", isDirectory: true)
        localFolder.createDirectory()

        let fd = open(localFolder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        localFolderFileDescriptor = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename],
            // the scan holds this actor: in the background, a busy device could stall it, and any chapter being opened with it
            queue: DispatchQueue.global(qos: .userInitiated)
        )
        source.setEventHandler {
            // run a scan when a file is changed
            Task(priority: .userInitiated) { await LocalFileManager.shared.scanLocalFiles() }
        }
        source.setCancelHandler {
            Task { await LocalFileManager.shared.closeLocalFolderFileDescriptor() }
        }
        localFolderSource = source
        source.resume()
    }

    // stop file system listener
//    func stopFileSystemListener() {
//        localFolderSource?.cancel()
//        localFolderSource = nil
//    }

    private func closeLocalFolderFileDescriptor() {
        if let fd = self.localFolderFileDescriptor {
            close(fd)
            self.localFolderFileDescriptor = nil
        }
    }
}
