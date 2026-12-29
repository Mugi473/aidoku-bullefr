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
        result["pages"] = try? await LocalFileManager.shared.fetchPages(mangaId: manga.key, chapterId: chapter.key).count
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
                let top = UIApplication.shared.appDelegate?.topViewController as? UINavigationController
                result["entourer"] = top?.topViewController is BubblePickerViewController && controller.isShowingDialogues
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
        await deviceTranslators(done)
        save()
        await icons()
        await dismiss()
        save()
        await cloud()
    }

    /// Modèle téléchargé, choisi, utilisé puis désinstallé ; et état des outils d'Apple.
    private static func deviceTranslators(_ done: (Int) -> Bool) async {
        let center = TranslationCenter.shared
        let engine = TranslationEngine.shared
        result["apple"] = "\(await DeviceTranslators.appleStatus())"
        result["apple-ia"] = DeviceTranslators.intelligenceProblem ?? "prête"
        result["lignes"] = DeviceTranslators.parse("1. Un\n2) Deux\n\n4: Quatre", count: 4) == [0: "Un", 1: "Deux", 3: "Quatre"]
        center.retry(offline: false)
        if (try? await engine.select(DeviceTranslators.appleID)) == true {
            center.settingsDidChange()
            result["apple-page"] = await wait(90) { done(0) || center.blockingError != nil }
            result["apple-message"] = center.blockingError?.message ?? "traduit"
            result["apple-texte"] = center.lastTexts
        }
        guard ProcessInfo.processInfo.environment["AIDOKU_FR_MODELE"] != nil else { return }
        let store = LocalModelStore.shared
        let model = LocalModel.translateGemma
        store.download(model)
        await pause(1)
        reader?.present(UIHostingController(rootView: NavigationStack { TranslationSettingsView(isComplete: true) }), animated: false)
        await pause(3)
        photo("3b-reglages-complets")
        result["modele"] = await wait(180) { store.installed.contains(model) || store.problems[model] != nil } && store.installed.contains(model)
        result["modele-message"] = store.problems[model] ?? ""
        await dismiss()
        result["modele-choisi"] = (try? await engine.select(model.rawValue)) == true
        center.settingsDidChange()
        result["modele-page"] = await wait(120) { done(0) || center.blockingError != nil } && center.blockingError == nil
        result["modele-erreur"] = center.blockingError?.message ?? ""
        result["modele-texte"] = center.lastTexts
        if let url = Optional(store.file(model)) {
            result["modele-brut"] = (try? await LocalModelRunner.shared.generate(
                model, at: url, prompt: DeviceTranslators.number(["Where are you going today?", "I am sure of it."]), lines: 2
            )) ?? "échec"
        }
        await store.remove(model)
        result["modele-efface"] = !FileManager.default.fileExists(atPath: store.file(model).path)
        _ = try? await engine.select("")
        center.settingsDidChange()
    }

    /// Dossier « iCloud » d'essai : une série à télécharger, l'avance d'un autre appareil, puis l'envoi des fichiers locaux.
    private static func cloud() async {
        guard let (essai, chapter) = await find("Essai") else { return }
        let folder = documents.appendingPathComponent("Nuage", isDirectory: true)
        let series = folder.appendingPathComponent("Série du nuage", isDirectory: true)
        let progress = folder.appendingPathComponent("Yomibulle", isDirectory: true)
        for url in [series, progress] { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        // l'essai a pu trouver « Essai » ou « Mon Essai »
        guard let path = await LocalFileDataManager.shared.fetchChapterArchivePath(mangaId: essai.key, chapterId: chapter.key) else { return }
        let name = path.lastPathComponent()
        let source = documents.appendingPathComponent(path)
        try? FileManager.default.copyItem(at: source, to: series.appendingPathComponent("Chapitre 007.cbz"))
        let date = Date().addingTimeInterval(60).timeIntervalSinceReferenceDate
        func record(_ manga: String, _ chapter: String, _ page: Int) -> [String: Any] {
            ["source": "local", "manga": manga, "chapter": chapter, "page": page, "total": 3, "date": date, "completed": false]
        }
        let other: [String: Any] = ["version": 1, "device": "autre", "records": [
            record(essai.key, name, 2), record("Série du nuage".normalized, "Chapitre 007.cbz", 3)
        ]]
        try? JSONSerialization.data(withJSONObject: other).write(to: progress.appendingPathComponent("avance-autre.json"))

        reader?.navigationController?.dismiss(animated: false)
        await pause(2)
        let sync = CloudSync.shared
        await sync.choose(folder)
        result["nuage-etat"] = "\(sync.status)"
        guard let (cloudManga, cloudChapter) = await find("Série du nuage") else { return result["nuage"] = false }
        result["nuage"] = true
        func page(_ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter) -> Int? {
            CoreDataManager.shared.getProgress(chapterId: .init(sourceKey: "local", mangaKey: manga.key, chapterKey: chapter.key)).progress
        }
        await pause(1)
        result["nuage-avance"] = [page(essai, chapter) ?? -9, page(cloudManga, cloudChapter) ?? -9]
        result["nuage-synchro"] = page(essai, chapter) == 2 && page(cloudManga, cloudChapter) == 3
        result["nuage-lecture"] = (try? await LocalFileManager.shared.fetchPages(mangaId: cloudManga.key, chapterId: cloudChapter.key).count) == 3
        open(cloudManga)
        await pause(3)
        photo("9-manga-nuage")

        await HistoryManager.shared.removeHistory(chapterIds: [.init(sourceKey: "local", mangaKey: essai.key, chapterKey: chapter.key)])
        await pause(1)
        await sync.sync()
        // l'autre appareil a lu « après » (date dans le futur) : sa lecture revient, ce qui est voulu
        await sync.uploadLocalFiles()
        result["nuage-envoi"] = sync.uploadMessage ?? ""
        result["nuage-place"] = !source.exists && folder.appendingPathComponent("\(essai.key)/\(name)").exists
        await LocalFileManager.shared.scanLocalFiles()
        let again = await find("Essai")?.chapter.key
        let count = try? await LocalFileManager.shared.fetchPages(mangaId: essai.key, chapterId: chapter.key).count
        result["nuage-relu"] = again == chapter.key && count == 3
        let own = (try? FileManager.default.contentsOfDirectory(atPath: progress.path)) ?? []
        result["nuage-fichiers"] = own.count == 2
        open(essai)
        await pause(3)
        photo("9b-manga")
        let host = UIApplication.shared.appDelegate?.topViewController
        CloudSettingsView.present(from: host)
        await pause(2)
        photo("9c-reglages-nuage")
        host?.dismiss(animated: false)
    }

    /// Sans changer l'icône : iOS affiche alors un message qui bloque l'essai jusqu'à ce qu'on touche OK.
    private static func icons() async {
        reader?.present(UINavigationController(rootViewController: UIHostingController(rootView: AppIconSettingsView())), animated: false)
        await pause(1.5)
        photo("8-icones")
        result["icones"] = UIApplication.shared.supportsAlternateIcons && AppIcon.allCases.allSatisfy { $0.image != nil }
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
