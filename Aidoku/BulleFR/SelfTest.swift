//
//  SelfTest.swift
//  Aidoku FR
//
//  Essai automatique, dans le simulateur seulement : range un CBZ, l'ouvre dans le lecteur et note le résultat.
//

#if targetEnvironment(simulator)
import AidokuRunner
import UIKit

enum SelfTest {
    static func runIfRequested() {
        guard ProcessInfo.processInfo.environment["AIDOKU_FR_TEST"] != nil else { return }
        Task { @MainActor in
            var result: [String: Any] = [
                "id": Bundle.main.bundleIdentifier ?? "",
                "nom": Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ""
            ]
            _ = await SourceManager.shared.getLoadedSources()
            if !SourceManager.shared.store.localSourceInstalled {
                _ = await SourceManager.shared.createCustomSource(.local)
            }
            await LocalFileManager.shared.scanLocalFiles()
            let series = await LocalFileDataManager.shared.fetchLocalSeries()
            result["series"] = series.map(\.title)
            if let manga = series.first {
                let chapters = await LocalFileDataManager.shared.fetchChapters(mangaId: manga.key)
                result["chapitres"] = chapters.count
                if let chapter = chapters.first {
                    result["pages"] = await LocalFileManager.shared.fetchPages(mangaId: manga.key, chapterId: chapter.key).count
                    var allowed = CharacterSet.alphanumerics
                    allowed.insert(charactersIn: "-_.")
                    let path = [manga.key, chapter.key]
                        .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }
                        .joined(separator: "/")
                    if let url = URL(string: "aidoku://local/\(path)?action=read") {
                        UIApplication.shared.appDelegate?.handleUrl(url: url)
                    }
                }
            }
            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if readerIsOpen { break }
            }
            result["lecteur"] = readerIsOpen
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            let file = FileManager.default.documentDirectory.appendingPathComponent("test.json")
            try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]).write(to: file)
        }
    }

    @MainActor
    private static var readerIsOpen: Bool {
        func contains(_ controller: UIViewController?) -> Bool {
            guard let controller else { return false }
            return controller is ReaderNavigationController
                || controller.children.contains(where: contains)
                || contains(controller.presentedViewController)
        }
        return UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.windows.first?.rootViewController }
            .contains(where: contains)
    }
}
#endif
