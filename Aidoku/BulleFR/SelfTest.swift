//
//  SelfTest.swift
//  Yomibulle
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
            await prepareLibrary()
            await webtoon()
            save()
            await openChapter()
            save()
            if isReaderOpen { await translate(code: environment["AIDOKU_FR_CODE"] ?? "") }
            result["fini"] = true
            save()
        }
    }

    private static func save() {
        result["incidents"] = TranslationEngine.shared.incidents
        result["durees"] = TranslationEngine.shared.durations
        result["natif"] = NativeVision.calls > 0
        result["natif-appels"] = NativeVision.calls
        result["natif-erreurs"] = NativeVision.failures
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

    private static func find(_ title: String) async -> (manga: AidokuRunner.Manga, chapter: AidokuRunner.Chapter)? {
        guard
            let manga = await LocalFileDataManager.shared.fetchLocalSeries().first(where: { $0.title.contains(title) }),
            let chapter = await LocalFileDataManager.shared.fetchChapters(mangaId: manga.key).first
        else { return nil }
        return (manga, chapter)
    }

    private static func open(_ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter? = nil) {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.")
        let path = [manga.key, chapter?.key].compactMap { $0 }
            .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }
            .joined(separator: "/")
        if let url = URL(string: "aidoku://local/\(path)\(chapter == nil ? "" : "?action=read")") {
            UIApplication.shared.appDelegate?.handleUrl(url: url)
        }
    }

    /// Webtoon : chapitre traduit à l'avance, lu en défilement, avec une bulle à cheval corrigée.
    private static func webtoon() async {
        guard let (manga, chapter) = await find("Webtoon") else { return }
        let id = ChapterTranslator.id(manga, chapter)
        let translator = ChapterTranslator.shared
        let center = TranslationCenter.shared
        UserDefaults.standard.set("webtoon", forKey: "Reader.readingMode.\(manga.identifier)")
        open(manga)
        await pause(3)
        var start = Date()
        ChapterTranslator.isTesting = true
        translator.add(manga, [chapter], exports: true)
        _ = await wait(90) { (translator.item(id)?.done ?? 0) >= 2 || translator.item(id) == nil }
        photo("w0-avance")
        result["avance"] = await wait(240) {
            if case .failed(let message) = translator.item(id)?.phase { result["avance-message"] = message }
            return translator.finished[id] != nil
        }
        result["avance-secondes"] = Date().timeIntervalSince(start).rounded()
        _ = await wait(20) { !translator.exported.isEmpty }
        if let file = translator.exported.first {
            result["export"] = LocalFileManager.shared.readPages(from: file).count == 6
            result["export-nom"] = file.lastPathComponent
        }
        await convert()
        await pause(1)
        photo("w1-pret")
        save()

        open(manga, chapter)
        _ = await wait(20) { isReaderOpen && !(reader?.pages.isEmpty ?? true) }
        guard let reader, let controller = ReaderTranslationController.active else { return }
        await pause(2)
        guard let strip = reader.reader as? ReaderWebtoonViewController else { return }
        result["webtoon"] = true
        photo("w2-anglais")
        func done(_ index: Int) -> Bool {
            guard let page = reader.pages[safe: index], case .translated = center.state(of: page.translationID) else { return false }
            return true
        }
        start = Date()
        controller.toggle()
        result["avance-reprise"] = await wait(25) { done(0) && done(1) && done(2) }
        result["avance-reprise-secondes"] = Date().timeIntervalSince(start)
        await pause(2)
        photo("w3-francais")
        for step in 1...3 {
            strip.scrollView.setContentOffset(CGPoint(x: 0, y: strip.scrollView.contentOffset.y + strip.scrollView.bounds.height * 0.9), animated: false)
            await pause(2)
            photo("w4-suite-\(step)")
        }
        strip.scrollView.setContentOffset(.zero, animated: false)
        await pause(1.5)

        // correction d'une bulle coupée entre deux images : les deux doivent changer
        reader.setCurrentPage(1)
        controller.toggleDialogues()
        _ = await wait(30) { PageDialoguesModel.current?.phase == .ready }
        await pause(1.5)
        if let model = PageDialoguesModel.current, let last = model.bubbles.indices.last {
            let position = max(0, model.position - 1)
            let ids = [position - 1, position + 1].compactMap { reader.pages[safe: $0]?.translationID }
            let before = ids.map { center.revisions[$0] ?? 0 }
            for index in [0, last] {
                model.bubbles[index].french = "Phrase corrigée à la main, numéro \(index + 1) !"
                model.type(model.bubbles[index].id, french: true)
            }
            result["couture"] = await wait(30) { ids.map { center.revisions[$0] ?? 0 } != before }
            await pause(2)
            result["textes"] = model.bubbles.allSatisfy { $0.french.hasPrefix("Phrase") }
        }
        photo("w5-corrige")
        controller.closeDialogues()
        await pause(2)
        photo("w6-ferme")
        controller.toggle()
        await pause(1.5)
        photo("w7-original")
        reader.close()
        await pause(2)
        save()
    }

    /// Convertit un faux tome de trois images, puis vérifie qu'il est rangé.
    private static func convert() async {
        let engine = TranslationEngine.shared
        TranslationDialogViewController.presentConverter(from: UIApplication.shared.appDelegate?.topViewController)
        await pause(4)
        _ = await engine.debug("""
        const l = [];
        for (let i = 1; i < 4; i++) { const c = new OffscreenCanvas(900, 1300), g = c.getContext('2d'); g.fillStyle = '#fff'; g.fillRect(0, 0, 900, 1300); g.fillStyle = '#345'; g.fillRect(120, 150, 660, 1000); g.fillStyle = '#fff'; g.font = '90px sans-serif'; g.fillText('Page ' + i, 300, 600);
          const f = new File([await c.convertToBlob({ type: 'image/jpeg' })], `p${i}.jpg`, { type: 'image/jpeg' }); Object.defineProperty(f, 'webkitRelativePath', { value: 'Mon Essai/Mon Essai T02/' + f.name }); l.push(f); }
        await window.bulleConv(l); return 1;
        """)
        await pause(1.5)
        photo("c1-liste")
        _ = await engine.debug("document.querySelector('#conv .go').click(); return 1;")
        result["conversion"] = await wait(40) { engine.lastConversion?.added == 1 }
        await pause(1.5)
        photo("c2-fini")
        let series = await LocalFileDataManager.shared.fetchLocalSeries(id: "Mon Essai")
        result["conversion-serie"] = await LocalFileDataManager.shared.fetchChapters(mangaId: "Mon Essai").map { "tome \($0.volumeNumber ?? 0), \($0.title ?? "sans titre")" }
        result["conversion"] = result["conversion"] as? Bool == true && series?.cover != nil
        window?.rootViewController?.dismiss(animated: false)
        await pause(2)
    }

    private static func prepareLibrary() async {
        result["nom"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ""
        _ = await SourceManager.shared.getLoadedSources()
        if !SourceManager.shared.store.localSourceInstalled {
            _ = await SourceManager.shared.createCustomSource(.local)
        }
        await LocalFileManager.shared.scanLocalFiles()
        await pause(2)
        photo("0-accueil")
    }

    private static func openChapter() async {
        guard let (manga, chapter) = await find("Essai") else { return }
        result["pages"] = await LocalFileManager.shared.fetchPages(mangaId: manga.key, chapterId: chapter.key).count
        open(manga, chapter)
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
            // une bulle remise en anglais, puis entourée à la main comme si elle avait été oubliée
            if let bubble = model.bubbles.first {
                let count = model.bubbles.count
                let box = bubble.box.insetBy(dx: -6, dy: -6)
                model.change(bubble.id, "original")
                _ = await wait(20) { model.bubbles.count == count - 1 }
                await pause(1)
                model.add(box)
                result["ajout"] = await wait(30) { model.phase == .ready && model.bubbles.count == count }
                result["ajout-texte"] = model.bubbles.map(\.english)
                await pause(1)
                photo("2e-ajout")
                if let image = await model.pageImage() { BubblePickerViewController.present(image) { _ in } }
                await pause(1.5)
                photo("2f-entourer")
                UIApplication.shared.appDelegate?.topViewController?.dismiss(animated: false)
                await pause(1)
            }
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
        // la barre des pages doit rester à l'écran
        result["barre"] = reader.toolbarItems?.first?.customView?.window != nil
        save()

        // 3. réglages
        controller.openSettings()
        await pause(3)
        photo("3-reglages")
        await dismiss()

        // 4. Gemma sur un PC relié
        guard !code.isEmpty else { return }
        reader.present(TranslationDialogViewController(.computer, code: code) { center.settingsDidChange() }, animated: true)
        for _ in 0..<20 {
            await pause(2)
            if let state = try? await TranslationEngine.shared.translators(), !state.selected.isEmpty { break }
        }
        photo("4-liaison")
        await dismiss()
        result["gemma"] = await wait(60) { done(0) && center.lastTexts.contains { $0.last?.contains("Pour de vrai") == true } }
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
        save()
        await icons()
    }

    /// En dernier : iOS affiche un message à chaque changement d'icône.
    private static func icons() async {
        reader?.present(UINavigationController(rootViewController: UIHostingController(rootView: AppIconSettingsView())), animated: false)
        await pause(1.5)
        photo("8-icones")
        result["icones-ecran"] = true
        save()
        var isGood = UIApplication.shared.supportsAlternateIcons
        for icon in AppIcon.allCases where isGood && icon.image == nil { isGood = false }
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(AppIcon.livre.name)
            } catch {
                result["icones-message"] = "\(error)"
            }
        }
        result["icones-images"] = isGood
        save()
        let hasChanged = await wait(15) { AppIcon.current == .livre }
        result["icones"] = isGood && hasChanged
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
