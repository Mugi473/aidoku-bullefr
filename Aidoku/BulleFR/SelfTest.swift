//
//  SelfTest.swift
//  Aidoku FR
//
//  Essai automatique, dans le simulateur seulement : ouvre un CBZ, le traduit, relie un PC, coupe le PC, et note tout.
//

#if targetEnvironment(simulator)
import AidokuRunner
import SwiftUI
import UIKit

@MainActor
enum SelfTest {
    private static var result: [String: Any] = [:]
    private static let documents = FileManager.default.documentDirectory

    static func runIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard environment["AIDOKU_FR_TEST"] != nil else { return }
        Task {
            await openChapter()
            save()
            if isReaderOpen { await translate(code: environment["AIDOKU_FR_CODE"] ?? "") }
            result["fini"] = true
            save()
        }
    }

    private static func save() {
        result["incidents"] = TranslationEngine.shared.incidents
        let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        try? data?.write(to: documents.appendingPathComponent(result["fini"] == nil ? "encours.json" : "test.json"))
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private static func wait(_ seconds: Double, until condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            await pause(0.2)
        }
        return condition()
    }

    private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first
    }

    private static func photo(_ name: String) {
        guard let window else { return }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try? image.jpegData(compressionQuality: 0.7)?.write(to: documents.appendingPathComponent("vue-\(name).jpg"))
    }

    private static func openChapter() async {
        result["nom"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ""
        _ = await SourceManager.shared.getLoadedSources()
        if !SourceManager.shared.store.localSourceInstalled {
            _ = await SourceManager.shared.createCustomSource(.local)
        }
        await LocalFileManager.shared.scanLocalFiles()
        guard
            let manga = await LocalFileDataManager.shared.fetchLocalSeries().first,
            let chapter = await LocalFileDataManager.shared.fetchChapters(mangaId: manga.key).first
        else { return }
        result["pages"] = await LocalFileManager.shared.fetchPages(mangaId: manga.key, chapterId: chapter.key).count
        await pause(2)
        photo("0-accueil")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.")
        let path = [manga.key, chapter.key]
            .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }
            .joined(separator: "/")
        if let url = URL(string: "aidoku://local/\(path)?action=read") {
            UIApplication.shared.appDelegate?.handleUrl(url: url)
        }
        result["lecteur"] = await wait(20) { isReaderOpen }
        await pause(2)
    }

    private static func translate(code: String) async {
        guard let controller = ReaderTranslationController.active, let reader else { return }
        let center = TranslationCenter.shared
        func done(_ index: Int) -> Bool {
            guard let page = reader.pages[safe: index], case .translated = center.state(of: page.translationID) else { return false }
            return true
        }

        // 1. hors ligne, puis pages suivantes préparées
        var start = Date()
        controller.toggle()
        await pause(0.5)
        result["message"] = controller.statusText ?? ""
        result["traduite"] = await wait(150) { done(0) || center.blockingError != nil } && done(0)
        result["secondes"] = Date().timeIntervalSince(start).rounded()
        await pause(1.5)
        photo("1-francais")
        guard done(0) else { return photo("0-echec") }
        result["suivantes"] = await wait(150) { done(1) && done(2) }
        result["texte"] = center.lastTexts
        save()

        // 2. retour à l'anglais, puis reprise des pages gardées
        controller.toggle()
        await pause(0.7)
        photo("2-anglais")
        center.settingsDidChange()
        start = Date()
        controller.toggle()
        result["reprise"] = await wait(20) { done(0) }
        result["reprise-secondes"] = Date().timeIntervalSince(start)
        save()

        // 2 bis. panneau des dialogues : corriger, agrandir, changer de police, puis retrouver la page corrigée
        controller.toggleDialogues()
        result["dialogues"] = await wait(30) { PageDialoguesModel.current?.phase == .ready }
        await pause(1.5)
        photo("2b-dialogues")
        if let model = PageDialoguesModel.current, let bubble = model.bubbles.first, let page = reader.pages.first {
            let before = center.revisions[page.translationID] ?? 0
            model.bubbles[0].french = "Vite, il faut absolument partir d'ici, tout de suite !"
            model.type(bubble.id, french: true)
            await pause(1)
            model.change(bubble.id, "police", value: "bangers")
            model.change(bubble.id, "plus")
            result["corrections"] = await wait(30) { (center.revisions[page.translationID] ?? 0) >= before + 3 }
            model.findVersions(bubble.id)
            _ = await wait(30) { model.versions[bubble.id] != nil }
            result["versions"] = model.versions[bubble.id] ?? []
            result["notice"] = model.notice
            await pause(1)
            photo("2c-corrige")
            center.settingsDidChange()
            _ = await wait(20) { done(0) }
            if case .translated(let url) = center.state(of: page.translationID) {
                result["gardee"] = url.lastPathComponent.contains("corrige")
            }
            result["rouvert"] = await wait(20) { model.phase == .ready }
            controller.translateAgain()
            await pause(1)
            _ = await wait(60) { done(0) }
            if case .translated(let url) = center.state(of: page.translationID) {
                result["refaite"] = !url.lastPathComponent.contains("corrige")
            }
        }
        controller.closeDialogues()
        await pause(1.5)
        photo("2d-ferme")
        result["barre"] = reader.navigationController?.topViewController === reader
            && reader.navigationController?.toolbar.items?.isEmpty == false
        save()

        // 3. réglages
        controller.openSettings()
        await pause(3)
        photo("3-reglages")
        await dismiss()

        // 4. Gemma sur un PC relié
        guard !code.isEmpty else { return }
        reader.present(TranslationDialogViewController(.computer, code: code) { center.settingsDidChange() }, animated: true)
        await pause(6)
        photo("4-liaison")
        await dismiss()
        result["gemma"] = await wait(60) { done(0) }
        result["gemma-texte"] = center.lastTexts
        await pause(1.5)
        photo("5-gemma")
        save()

        // 5. PC coupé : le lecteur doit le dire, puis continuer hors ligne
        let flag = documents.appendingPathComponent("couper-le-pc")
        try? Data().write(to: flag)
        _ = await wait(30) { !FileManager.default.fileExists(atPath: flag.path) }
        controller.translateAgain()
        result["panne"] = await wait(90) {
            guard let page = reader.pages.first, case .failed = center.state(of: page.translationID) else { return false }
            return true
        }
        await pause(0.5)
        result["panne-message"] = [controller.statusText ?? "", center.blockingError?.message ?? ""]
        photo("6-panne")
        center.retry(offline: true)
        result["secours"] = await wait(60) { done(0) }
        await pause(1)
        photo("7-secours")
    }

    private static func dismiss() async {
        reader?.dismiss(animated: false)
        await pause(1.5)
    }

    private static var isReaderOpen: Bool { reader != nil }

    private static var reader: ReaderViewController? {
        func find(_ controller: UIViewController?) -> ReaderViewController? {
            guard let controller else { return nil }
            if let reader = controller as? ReaderViewController { return reader }
            for child in controller.children {
                if let reader = find(child) { return reader }
            }
            return find(controller.presentedViewController)
        }
        return find(window?.rootViewController)
    }
}
#endif
