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
        UserDefaults.standard.set(false, forKey: TranslationRelay.onKey)
        Task {
            await prepareLibrary()
            if environment["AIDOKU_FR_PC"] != nil {
                result["essai-pc"] = true
                await openChapter()
                _ = try? await TranslationEngine.shared.setting("pc-relier", ["v": environment["AIDOKU_FR_CODE"] ?? ""])
                if let gemma = try? await TranslationEngine.shared.translators().list.first(where: { $0.id.hasPrefix("pc:") }) {
                    _ = try? await TranslationEngine.shared.select(gemma.id)
                }
                TranslationCenter.shared.settingsDidChange()
                await computerAlone { _ in true }
                result["fini"] = true
                return save()
            }
            if environment["AIDOKU_FR_VITE"] != nil {
                await quick()
                result["fini"] = true
                return save()
            }
            await chapterOrder()
            save()
            await seriesPage()
            save()
            await webtoon()
            save()
            await openChapter()
            save()
            if isReaderOpen { await translate(code: environment["AIDOKU_FR_CODE"] ?? "") }
            result["fini"] = true
            save()
        }
    }

    /// Essai court : seulement la version en cours, et l'ouverture de la bande plusieurs fois.
    private static func quick() async {
        window?.overrideUserInterfaceStyle = .dark
        try? FileManager.default.moveItem(
            at: documents.appendingPathComponent("Confort"), to: documents.appendingPathComponent("Local/Confort")
        )
        await LocalFileManager.shared.scanLocalFiles()
        if let backup = try? TachimangaBackup.load(from: documents.appendingPathComponent("essai.tmb")) {
            _ = try? await TachimangaImport.run(backup) { _ in }
        }
        await pause(2)
        isQuick = true
        await versionThree()
        await versionFour()
        guard let host = window?.rootViewController, let (manga, _) = await find("Confort"),
              let source = await SourceManager.shared.source(for: manga.sourceKey),
              let first = await LocalFileDataManager.shared.fetchChapters(mangaId: manga.key).first(where: { $0.chapterNumber == 1 })
        else { return }
        UserDefaults.standard.set("horizontal-rtl", forKey: "Reader.readingMode.\(manga.identifier)")
        var times: [Double] = []
        for _ in 0..<15 {
            let reader = ReaderViewController(source: source, manga: manga, chapter: first, startPage: 1)
            let navigation = ReaderNavigationController(readerViewController: reader)
            navigation.modalPresentationStyle = .fullScreen
            let start = Date()
            host.present(navigation, animated: false)
            let isOpen = await wait(12) { !reader.pages.isEmpty }
            times.append((Date().timeIntervalSince(start) * 10).rounded() / 10)
            if !isOpen {
                sample()
                await pause(6)
            }
            host.dismiss(animated: false)
            await pause(0.4)
        }
        result["bande-ouvertures"] = times
        result["bande-ouvre"] = times.allSatisfy { $0 < 12 }
    }

    private static var isQuick = false

    /// L'écran montre-t-il quelque chose en son milieu ? Une page restée vide est toute noire.
    private static func isDrawn() -> Bool {
        guard let window else { return false }
        let size = CGSize(width: 40, height: 40)
        var pixels = [UInt8](repeating: 0, count: 1600)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        guard
            let whole = image.cgImage,
            let part = whole.cropping(to: CGRect(
                x: Double(whole.width) * 0.1, y: Double(whole.height) * 0.16, width: Double(whole.width) * 0.8, height: Double(whole.height) * 0.3
            )),
            let context = CGContext(data: &pixels, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 40, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        else { return false }
        context.draw(part, in: CGRect(origin: .zero, size: size))
        return pixels.filter { $0 > 14 }.count > 200
    }

    /// Toutes les vues de la fenêtre, avec leur place et leur opacité.
    private static func dump(_ name: String) {
        guard let window else { return }
        var lines: [String] = []
        func visit(_ view: UIView, _ depth: Int) {
            guard depth < 40, lines.count < 900 else { return }
            let layer = view.layer
            lines.append(String(repeating: " ", count: depth) + "\(type(of: view)) \(view.frame) a\(view.alpha)\(view.isHidden ? " CACHE" : "")"
                + "\(layer.animationKeys().map { " anim\($0)" } ?? "")\(layer.speed == 1 ? "" : " vitesse\(layer.speed)")\(layer.contents == nil ? "" : " image")")
            view.subviews.forEach { visit($0, depth + 1) }
        }
        visit(window, 0)
        result["vues-\(name)"] = lines
    }

    /// Ouvre le calendrier, regarde s'il s'affiche, et revient.
    private static func checkCalendar(_ step: String) async {
        guard isQuick, let host = window?.rootViewController as? TabBarController, host.presentedViewController == nil else { return }
        let index = host.selectedIndex
        host.selectedIndex = 0
        await pause(0.7)
        guard let navigation = host.selectedViewController as? UINavigationController, let library = navigation.viewControllers.first as? LibraryViewController else {
            result["cal-\(step)"] = "pas de bibliothèque"
            return
        }
        library.openCalendar()
        await pause(2.5)
        let isVisible = isDrawn()
        result["cal-\(step)"] = isVisible
        navigation.popToRootViewController(animated: false)
        if !isVisible { await tryOtherScreens(library, navigation) }
        await pause(0.5)
        host.selectedIndex = index
        await pause(0.7)
        save()
    }

    private static func tryOtherScreens(_ library: LibraryViewController, _ navigation: UINavigationController) async {
        guard result["cal-variantes"] == nil else { return }
        // le même écran d'autres façons, pour savoir ce qui casse
        var found: [String: Bool] = [:]
        func test(_ name: String, animated: Bool = true, _ make: () -> UIViewController) async {
            await pause(0.5)
            navigation.pushViewController(make(), animated: animated)
            await pause(2.5)
            found[name] = isDrawn()
            photo("v-\(name.replacingOccurrences(of: " ", with: "-"))")
            navigation.popToRootViewController(animated: false)
        }
        let path = NavigationCoordinator(rootViewController: library)
        await test("sans animation", animated: false) { UIHostingController(rootView: ReleaseCalendarView().environmentObject(path)) }
        await test("liste simple") { UIHostingController(rootView: List { ForEach(0..<20, id: \.self) { Text("Ligne \($0)") } }) }
        await test("texte") { UIHostingController(rootView: VStack { ForEach(0..<20, id: \.self) { Text("Ligne \($0)").font(.largeTitle) } }) }
        await test("stockage") { UIHostingController(rootView: StorageView().environmentObject(path)) }
        await test("mises a jour") { UIHostingController(rootView: MangaUpdatesView().environmentObject(path)) }
        await test("uikit") {
            let controller = UIViewController()
            controller.view.backgroundColor = .systemTeal
            return controller
        }
        result["cal-variantes"] = found
    }

    /// Demande au script de noter ce que fait l'app en ce moment.
    private static func sample() { try? Data().write(to: documents.appendingPathComponent("echantillon")) }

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

    /// 1.5.2 : un chapitre demandé, puis un chapitre ouvert, passent devant ce que l'app prépare toute seule.
    private static func chapterOrder() async {
        guard let (series, automatic) = await find("Webtoon"), let (manga, chapter) = await find("Essai") else { return }
        let translator = ChapterTranslator.shared, center = TranslationCenter.shared
        let first = ChapterTranslator.id(series, automatic), second = ChapterTranslator.id(manga, chapter)
        ChapterTranslator.isTesting = true
        PCQueue.isOff = true
        defer { PCQueue.isOff = false }
        var detail: [Bool] = []
        for isOpened in [false, true] {
            translator.prepare(series, automatic)
            detail.append(await wait(20) { translator.item(first)?.phase == .running })
            if isOpened {
                translator.read(second)
                translator.prepare(manga, chapter, isCurrent: true)
            } else {
                translator.add(manga, [chapter])
            }
            detail.append(translator.item(first)?.phase == .waiting)
            detail.append(await wait(180) { translator.finished[second] != nil })
            // l'autre a bien attendu, puis il reprend et se termine
            detail.append(translator.finished[first] == nil)
            translator.read(nil)
            detail.append(await wait(180) { translator.finished[first] != nil && !translator.isRunning })
            translator.removeAll()
            await center.store.removeAll()
            translator.forgetAll()
            center.endSession()
        }
        result["ordre"] = detail.count == 10 && !detail.contains(false)
        result["ordre-detail"] = detail
    }

    /// 1.5.3 : iCloud coincé n'arrête plus la traduction, et la fiche d'une série montre ses deux boutons.
    private static func seriesPage() async {
        CloudFolder.testDelay = 14
        var times: [Double] = []
        for _ in 0..<2 {
            let start = Date()
            _ = await CloudFolder.sharedPage("essai", series: "Essai", signatures: [], rank: 0, onlyCorrection: false)
            times.append(Date().timeIntervalSince(start))
        }
        CloudFolder.testDelay = 0
        result["icloud-coince"] = times[0] > 4 && times[0] < 10 && times[1] < 2
        result["icloud-coince-secondes"] = times
        await CloudFolder.closeLookup()

        guard let (manga, chapter) = await find("Webtoon") else { return }
        let translator = ChapterTranslator.shared, id = ChapterTranslator.id(manga, chapter)
        let wasOn = SeriesTranslation.isOn(manga)
        SeriesTranslation.set(true, manga)
        let isOn = SeriesTranslation.isOn(manga)
        translator.prepare(manga, chapter)
        let isPrepared = translator.item(id) != nil
        open(manga)
        await pause(4)
        photo("s1-fiche")
        SeriesTranslation.set(false, manga)
        let isStopped = translator.item(id) == nil && !SeriesTranslation.isOn(manga)
        await pause(1)
        photo("s2-fiche-sans-traducteur")
        await ComputerStatus.shared.refresh(isAsked: true)
        let isUnlinked = ComputerStatus.shared.state == .unlinked
        result["fiche-boutons"] = isOn && isPrepared && isStopped && isUnlinked
        result["fiche-boutons-detail"] = [isOn, isPrepared, isStopped, isUnlinked]
        let host = UIApplication.shared.appDelegate?.topViewController
        host?.present(form(SeriesPageSettingsView()), animated: false)
        await pause(2)
        photo("s3-reglages-fiche")
        host?.dismiss(animated: false)
        await pause(1)
        // la fiche déjà ouverte doit changer de couleur sans être rouverte
        ThemeColor.choose("bleu")
        await pause(1)
        photo("s4-fiche-bleue")
        host?.present(form(ThemeColorSettingsView()), animated: false)
        await pause(2)
        photo("s5-couleur")
        host?.dismiss(animated: false)
        let isReadable = ThemeColor.text(ThemeColor.color("#FFFFFF")) != "#FFFFFF" && ThemeColor.text(ThemeColor.color("#2F7FF0")) == "#2F7FF0"
        result["couleur"] = isReadable && ThemeColor.text(ThemeColor.current) == "#2F7FF0" && ThemeColor.color("abîmé") == .systemPink
        ThemeColor.choose(ThemeColor.start)
        await pause(1)
        SeriesTranslation.set(wasOn, manga)
        _ = await wait(60) { !translator.isRunning }
        await TranslationCenter.shared.store.removeAll()
        translator.forgetAll()
        TranslationCenter.shared.endSession()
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
        ConverterViewController.present(from: UIApplication.shared.appDelegate?.topViewController)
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
        result["barre"] = reader.bottomBar.window != nil && reader.bottomBar.alpha == 1 && !reader.bottomBar.isHidden
        save()

        // 3. réglages
        controller.openSettings()
        await pause(3)
        photo("3-reglages")
        await dismiss()
        await forms(in: reader)

        // 4. Gemma sur un PC relié
        guard !code.isEmpty else { return }
        reader.present(form(ComputerLinkView(code: code) {}), animated: true)
        for _ in 0..<20 {
            await pause(2)
            if let state = try? await TranslationEngine.shared.translators(), !state.selected.isEmpty { break }
        }
        photo("4-liaison")
        await dismiss()
        if let state = try? await TranslationEngine.shared.translators(), state.selected.isEmpty {
            // Mac surchargé : la première recherche du PC a pu échouer
            result["liaison-reprise"] = true
            reader.present(form(ComputerLinkView {}), animated: true)
            await pause(8)
            await dismiss()
            if let gemma = try? await TranslationEngine.shared.translators().list.first(where: { $0.id.hasPrefix("pc:") }) {
                _ = try? await TranslationEngine.shared.select(gemma.id)
                center.settingsDidChange()
            }
        }
        result["gemma"] = await wait(60) { done(0) && center.lastTexts.contains { $0.last?.contains("Pour de vrai") == true } }
        result["gemma-texte"] = center.lastTexts
        await pause(1.5)
        photo("5-gemma")
        save()
        await versions(reader, controller, done)
        save()
        await separateTranslator(done)
        save()
        await computerAlone(done)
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

        // 6. PC toujours coupé, avec le relais : la page doit arriver sans rien demander
        UserDefaults.standard.set(true, forKey: TranslationRelay.onKey)
        center.retry(offline: false)
        controller.translateAgain()
        result["relais-message"] = await wait(90) { controller.statusText?.hasPrefix("Relais") == true }
        photo("7b-relais")
        result["relais"] = await wait(60) { done(0) } && center.relay != nil && center.blockingError == nil
        result["relais-vers"] = center.relay ?? "personne"
        save()
        await deviceTranslators(done)
        save()
        await icons()
        await dismiss()
        await cover()
        await checkCalendar("cover")
        save()
        await cloud()
        await checkCalendar("cloud")
        save()
        await library()
        await checkCalendar("library")
        await comfort()
        await checkCalendar("comfort")
        await versionThree()
        await checkCalendar("versionThree")
        await versionFour()
    }

    /// Modèle téléchargé, choisi, utilisé puis désinstallé ; et état des outils d'Apple.
    private static func deviceTranslators(_ done: (Int) -> Bool) async {
        let center = TranslationCenter.shared
        let engine = TranslationEngine.shared
        result["apple"] = "\(await DeviceTranslators.appleStatus())"
        result["apple-ia"] = DeviceTranslators.intelligenceProblem ?? "prête"
        result["lignes"] = DeviceTranslators.parse("1. Un\n2) Deux\n\n4: Quatre", count: 4) == [0: "Un", 1: "Deux", 3: "Quatre"]
        center.retry(offline: false)
        if DeviceTranslators.intelligenceProblem == nil {
            let bubbles = ["Give me a break!", "I'll sleep on it.", "Over my dead body!"].enumerated().map { ["id": $0.offset, "en": $0.element] as [String: Any] }
            let request = try? JSONSerialization.data(withJSONObject: ["cmd": "traduire", "model": DeviceTranslators.appleIntelligenceID, "bubbles": bubbles])
            result["apple-ia-reponse"] = await DeviceTranslators.answer(request.flatMap { String(data: $0, encoding: .utf8) } ?? "")
            result["apple-ia-erreur"] = DeviceTranslators.intelligenceError
        }
        if (try? await engine.select(DeviceTranslators.appleID)) == true {
            // sinon la page déjà faite par le PC serait reprise
            await center.store.removeAll()
            ChapterVersions.shared.forgetAll()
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
        result["modele"] = await wait(420) { store.installed.contains(model) || store.problems[model] != nil } && store.installed.contains(model)
        result["modele-message"] = store.problems[model] ?? ""
        await dismiss()
        result["modele-choisi"] = (try? await engine.select(model.rawValue)) == true
        await center.store.removeAll()
        ChapterVersions.shared.forgetAll()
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
        for name in ["Chapitre 007.cbz", "Chapitre 008.cbz"] { try? FileManager.default.copyItem(at: source, to: series.appendingPathComponent(name)) }
        let serie = "Série du nuage".normalized
        let entry = LibrarySync.Entry(source: "local", manga: serie, title: serie, viewer: 0, nsfw: 0, categories: ["Essais"], date: Date())
        let library = ["entries": [entry]]
        var libraryFile = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(library))) as? [String: Any] ?? [:]
        libraryFile["version"] = 1
        try? JSONSerialization.data(withJSONObject: libraryFile).write(to: progress.appendingPathComponent("bibliotheque-autre.json"))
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
        guard
            let cloudManga = await find("Série du nuage")?.manga,
            let cloudChapter = await LocalFileDataManager.shared.fetchChapters(mangaId: cloudManga.key).first(where: { $0.chapterNumber == 7 })
        else { return result["nuage"] = false }
        result["nuage"] = true
        func page(_ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter) -> Int? {
            CoreDataManager.shared.getProgress(chapterId: .init(sourceKey: "local", mangaKey: manga.key, chapterKey: chapter.key)).progress
        }
        await pause(1)
        result["nuage-avance"] = [page(essai, chapter) ?? -9, page(cloudManga, cloudChapter) ?? -9]
        result["nuage-synchro"] = page(essai, chapter) == 2 && page(cloudManga, cloudChapter) == 3
        result["nuage-appareils"] = sync.devices.map(\.name) == ["Autre appareil"]
        // une nouvelle avance arrive pendant que l'app est ouverte : elle s'applique sans rien toucher
        var later = record(essai.key, name, 1)
        later["date"] = date + 60
        let arrival: [String: Any] = ["version": 1, "device": "autre", "name": "iPad", "records": [later, record(serie, "Chapitre 007.cbz", 3)]]
        try? JSONSerialization.data(withJSONObject: arrival).write(to: progress.appendingPathComponent("avance-autre.json"), options: .atomic)
        let sent = Date()
        result["nuage-arrivee"] = await wait(25) { page(essai, chapter) == 1 }
        result["nuage-arrivee-secondes"] = Date().timeIntervalSince(sent)
        result["nuage-lieu"] = CloudFolder.place?.path ?? "-"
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
        result["nuage-detail"] = [
            "avant \(essai.key) \(chapter.key)", "après \(await find("Essai")?.manga.key ?? "-") \(again ?? "-")", "pages \(count ?? -1)",
            "chemin \(await LocalFileDataManager.shared.fetchChapterArchivePath(mangaId: essai.key, chapterId: chapter.key) ?? "-")",
            "chapitres \(await LocalFileDataManager.shared.fetchChapters(mangaId: essai.key).map(\.key))"
        ]
        let own = (try? FileManager.default.contentsOfDirectory(atPath: progress.path)) ?? []
        result["nuage-fichiers"] = own.filter { $0.hasPrefix("avance-") }.count == 2 && own.filter { $0.hasPrefix("bibliotheque-") }.count == 2
        result["nuage-bibliotheque"] = await inLibrary(cloudManga, category: "Essais")
        result["bibliotheque-regles"] = libraryRules()
        save()
        await sharedPages(cloudManga, cloudChapter, folder: progress)
        save()
        open(essai)
        await pause(3)
        photo("9b-manga")
        let host = UIApplication.shared.appDelegate?.topViewController
        CloudSettingsView.present(from: host)
        await pause(2)
        photo("9c-reglages-nuage")
        host?.dismiss(animated: false)
    }

    /// Appui long, version déjà faite relue sans la refaire, puis changement de version.
    private static func versions(_ reader: ReaderViewController, _ controller: ReaderTranslationController, _ done: (Int) -> Bool) async {
        let center = TranslationCenter.shared, engine = TranslationEngine.shared, versions = ChapterVersions.shared
        let series = reader.manga.title, chapter = reader.chapter.translationName, computer = engine.selected
        guard let page = reader.pages.first?.translationID, computer.hasPrefix("pc:") else { return }
        func shown() -> String { center.served[page] ?? "?" }
        // les essais d'avant ont refait et corrigé des pages : on repart sans choix
        versions.forgetAll()
        await center.store.removeAll()
        center.settingsDidChange()
        let isMade = await wait(60) { done(0) && shown() == computer }
        // le geste est bien posé sur le bouton
        func button(_ view: UIView) -> UIView? {
            if view.gestureRecognizers?.contains(where: { $0 is UILongPressGestureRecognizer && $0.name == "traducteurs" }) == true { return view }
            return view.subviews.lazy.compactMap(button).first
        }
        let hold = button(reader.bottomBar)
        reader.bottomBar.openTranslationMenu?(hold ?? reader.view)
        await pause(3)
        let isOpen = reader.presentedViewController != nil
        photo("5a-appui-long")
        await dismiss()
        // lecture hors ligne : la page du PC reste
        _ = try? await engine.select("")
        center.settingsDidChange()
        _ = await wait(40) { done(0) }
        let isKept = shown() == computer
        // l'autre version, si elle existe, vient sans traduire
        controller.translateAgain()
        _ = await wait(40) { done(0) && shown().isEmpty }
        let isAgain = shown().isEmpty
        versions.choose(computer, series, chapter)
        center.settingsDidChange()
        _ = await wait(40) { done(0) }
        let isBack = shown() == computer
        versions.choose("", series, chapter)
        center.settingsDidChange()
        _ = await wait(40) { done(0) }
        let isOther = shown().isEmpty
        result["versions"] = isMade && hold != nil && isOpen && isKept && isAgain && isBack && isOther
        result["versions-detail"] = [isMade, hold != nil, isOpen, isKept, isAgain, isBack, isOther]
        versions.choose(nil, series, chapter)
        _ = try? await engine.select(computer)
        center.settingsDidChange()
        _ = await wait(60) { done(0) }
    }

    /// Lecture hors ligne pendant que le PC prépare un autre chapitre, puis pages gardées après un changement de réglage.
    private static func separateTranslator(_ done: (Int) -> Bool) async {
        guard let (manga, chapter) = await find("Webtoon") else { return }
        let center = TranslationCenter.shared, engine = TranslationEngine.shared, translator = ChapterTranslator.shared
        let computer = engine.selected, id = ChapterTranslator.id(manga, chapter)
        guard computer.hasPrefix("pc:"), (try? await engine.select("")) == true else { return }
        await center.store.removeAll()
        translator.forgetAll()
        UserDefaults.standard.set(computer, forKey: TranslationRelay.aheadKey)
        TranslationRelay.didChooseAhead(computer)
        center.settingsDidChange()
        PCQueue.isOff = true
        defer { PCQueue.isOff = false }
        translator.add(manga, [chapter])
        var isFromComputer = false
        let isReady = await wait(150) {
            isFromComputer = isFromComputer || center.lastTexts.contains { $0.last?.contains("Pour de vrai") == true }
            return translator.finished[id] != nil
        }
        _ = await wait(60) { translator.item(id) == nil }
        await quality(manga, chapter, id)
        let isLive = await wait(60) { done(0) }
        result["avance-separee"] = isReady && isFromComputer && isLive
        result["avance-separee-detail"] = [isReady, isFromComputer, isLive]
        // retour au même traducteur : les pages faites par le PC ne sont pas refaites
        let files = translator.finished[id]
        result["versions-chapitre"] = ChapterVersions.shared.list(manga.title, chapter.translationName).contains { $0.id == computer }
            && ChapterVersions.shared.files(manga.title, chapter.translationName, best: [computer]) != nil
            && translator.isTranslated(manga, chapter)
        translator.forgetAll()
        for key in ["Yomibulle.traducteursAvancePasses", "Yomibulle.traducteursQualitePasses"] { UserDefaults.standard.removeObject(forKey: key) }
        UserDefaults.standard.set(TranslationRelay.sameAsReading, forKey: TranslationRelay.aheadKey)
        center.settingsDidChange()
        translator.add(manga, [chapter])
        _ = await wait(60) { translator.finished[id] != nil }
        result["avance-gardee"] = files != nil && translator.finished[id] == files
        // gestion des traductions : écrans, puis suppression de la version du PC
        let host = UIApplication.shared.appDelegate?.topViewController
        let target = TranslationEraser.Target(series: manga.title, chapter: chapter.translationName, id: id)
        for (name, view) in [
            ("h1-oeuvres", AnyView(TranslatedWorksView())), ("h2-chapitres", AnyView(TranslatedChaptersView(series: target.series))),
            ("h3-versions", AnyView(TranslatedVersionsView(series: target.series, chapter: target.chapter))),
            ("h4-synchro", AnyView(CloudSettingsView()))
        ] {
            host?.present(UIHostingController(rootView: NavigationStack { view }), animated: false)
            await pause(3)
            photo(name)
            host?.dismiss(animated: false)
            await pause(1)
        }
        let names = ChapterVersions.shared.names(target.series, target.chapter, model: computer)
        let isHere = await center.store.size(of: names) > 0
        await TranslationEraser.erase([target], model: computer)
        let isGone = await center.store.size(of: names) == 0
        let isForgotten = !ChapterVersions.shared.list(target.series, target.chapter).contains { $0.id == computer }
        await TranslationEraser.erase([target])
        result["effacer"] = isHere && isGone && isForgotten && !translator.isTranslated(manga, chapter)
        result["effacer-detail"] = [isHere, isGone, isForgotten, translator.isTranslated(manga, chapter)]
        _ = try? await engine.select(computer)
        await center.store.removeAll()
        translator.forgetAll()
        center.settingsDidChange()
        _ = await wait(60) { done(0) }
    }

    /// 1.5 : le PC finit seul un chapitre, même si l'app est fermée entre-temps, puis il sert de relais.
    private static func computerAlone(_ done: (Int) -> Bool) async {
        let center = TranslationCenter.shared, translator = ChapterTranslator.shared, queue = PCQueue.shared
        for (name, title) in [("pc-seul", "Webtoon")] {
            guard let (manga, chapter) = await find(title) else { continue }
            let id = ChapterTranslator.id(manga, chapter), computer = TranslationEngine.shared.selected
            await center.store.removeAll()
            translator.forgetAll()
            center.settingsDidChange()
            queue.forgetStatus()
            let isReady = await queue.isReady()
            await ComputerStatus.shared.refresh(isAsked: true)
            result["etat-pc"] = ComputerStatus.shared.state == .ready
            translator.add(manga, [chapter], model: computer)
            var steps: [String] = []
            let isAway = await wait(60) {
                if let step = translator.item(id)?.step, steps.last != step { steps.append(step) }
                return translator.item(id)?.phase == .away
            }
            // app fermée : plus rien ici, le PC continue
            translator.forgetItems()
            let isStopped = await wait(20) { !translator.isRunning }
            let isKept = queue.entry(id) != nil
            await pause(5)
            translator.resume()
            let isBack = translator.item(id)?.phase == .away
            if name == "pc-seul" {
                let host = UIApplication.shared.appDelegate?.topViewController
                host?.present(form(List { ChapterTranslationSection() }), animated: false)
                await pause(2)
                photo("k1-pc-seul")
                host?.dismiss(animated: false)
            }
            let isDone = await wait(420) {
                if let step = translator.item(id)?.step, steps.last != step { steps.append(step) }
                return translator.finished[id] != nil && translator.item(id) == nil
            }
            let isWhole = ChapterVersions.shared.files(manga.title, chapter.translationName, best: [computer]) != nil
            let isClean = queue.entries.isEmpty
            let hasStory = StoryMemory.shared.entry(manga, chapter) != nil && QualityMode.isReviewed(id)
            result[name] = isReady && isAway && isStopped && isKept && isBack && isDone && isWhole && isClean && hasStory
            result[name + "-detail"] = [isReady, isAway, isStopped, isKept, isBack, isDone, isWhole, isClean, hasStory]
            result[name + "-etapes"] = steps + [translator.notice ?? "", translator.item(id).map { "\($0.phase)" } ?? ""]
        }

        // relais : un autre appareil a écrit sur le PC, et les pages d'ici y arrivent
        guard let (manga, chapter) = await find("Webtoon") else { return }
        let folder = documents.appendingPathComponent("Relais", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await CloudSync.shared.choose(folder)
        let path = await LocalFileDataManager.shared.fetchChapterArchivePath(mangaId: manga.key, chapterId: chapter.key) ?? ""
        await HistoryManager.shared.removeHistory(chapterIds: [.init(sourceKey: "local", mangaKey: manga.key, chapterKey: chapter.key)])
        let record: [String: Any] = [
            "source": "local", "manga": manga.key, "chapter": path.lastPathComponent(), "page": 2, "total": 6,
            "date": Date().addingTimeInterval(60).timeIntervalSinceReferenceDate, "completed": false
        ]
        let other: [String: Any] = ["version": 1, "device": "maison", "name": "iPad", "records": [record]]
        let body = (try? JSONSerialization.data(withJSONObject: other)) ?? Data()
        _ = try? await TranslationEngine.shared.request("api/pc/relais", ["op": "ecrire", "d": "synchro", "n": "avance-maison.json"], body: body)
        let sent = Date()
        let isReceived = await wait(30) {
            CoreDataManager.shared.getProgress(chapterId: .init(sourceKey: "local", mangaKey: manga.key, chapterKey: chapter.key)).progress == 2
        }
        result["relais-pc-secondes"] = Date().timeIntervalSince(sent)
        func list(_ folder: String) async -> String {
            (try? await TranslationEngine.shared.request("api/pc/relais", ["op": "liste", "d": folder])).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        await pause(6)
        let isSent = await list("synchro").contains("avance-\(CloudSync.device).json")
        await HomeRelay.shared.share("essai-sign-3-\(CloudSync.device)", image: Data([1, 2, 3]), bubbles: "{}")
        let page = await HomeRelay.shared.page("essai-sign-3-\(CloudSync.device)")
        let isKnown = await HomeRelay.shared.has("essai"), isUnknown = await HomeRelay.shared.has("ess")
        // une page faite sans le PC y arrive à l'échange suivant, et ne repart pas une fois effacée là-bas
        let lone = "echange0"
        if let url = try? await center.store.save(Data([4, 5]), bubbles: "{}", lone, signature: "sign") {
            ChapterVersions.shared.add(url.lastPathComponent, by: "essai", series: "Essai", chapter: "1", page: 1, total: 1, isAgain: false)
            await pause(21)
            await PageExchange.shared.exchangeNow()
            let arrived = await HomeRelay.shared.names(lone)
            result["echange-pages"] = arrived.count == 1
            await HomeRelay.shared.removePages { $0.hasPrefix(lone) }
            await pause(21)
            await PageExchange.shared.exchangeNow()
            result["echange-efface"] = await HomeRelay.shared.names(lone).isEmpty
        }
        result["relais-pc"] = isReceived && isSent && page?.image.count == 3 && isKnown && !isUnknown
        result["relais-pc-detail"] = [isReceived, isSent, page != nil]
        result["relais-pc-avance"] = CoreDataManager.shared.getProgress(chapterId: .init(sourceKey: "local", mangaKey: manga.key, chapterKey: chapter.key)).progress ?? -9
        await CloudSync.shared.forget()
        translator.removeAll()
        try? FileManager.default.removeItem(at: folder)
        await center.store.removeAll()
        translator.forgetAll()
        center.settingsDidChange()
        _ = await wait(60) { done(0) }
    }

    /// Version 5 : mémoire de l'histoire, relecture, fiche en français, rappel et chapitres non lus.
    private static func quality(_ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter, _ id: String) async {
        let center = TranslationCenter.shared, engine = TranslationEngine.shared, translator = ChapterTranslator.shared
        func bubbles() async -> String {
            var text = ""
            let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Traductions")
            for name in translator.finished[id] ?? [] { text += await center.store.bubbles(beside: folder.appendingPathComponent(name)) ?? "" }
            return text
        }
        result["qualite-message"] = translator.notice ?? "ok"
        result["histoire"] = StoryMemory.shared.entry(manga, chapter)?.story.hasPrefix("HISTOIRE") == true
        result["relecture"] = await bubbles().contains("Relu ") && QualityMode.isReviewed(id)
        result["qualite"] = engine.durations.keys.contains { $0.hasSuffix(", mode qualité") } && engine.durations.keys.contains { $0.hasPrefix(TranslationEngine.reviewStep) }

        // relecture à la main : proposée, puis posée
        let host = UIApplication.shared.appDelegate?.topViewController
        let review = ChapterReview(manga, chapter)
        await review.start()
        let after = review.fixes.first?.after ?? "?"
        let isProposed = review.phase == .ready
        host?.present(UIHostingController(rootView: ChapterReviewView(manga: manga, chapter: chapter)), animated: false)
        await pause(6)
        photo("g1-relecture")
        host?.dismiss(animated: false)
        await pause(1)
        host?.present(UIHostingController(rootView: LaunchTranslationView(
            work: [(manga, Array(repeating: chapter, count: 12))], choice: LaunchTranslationView.precise
        )), animated: false)
        await pause(2)
        photo("g1b-lancer")
        host?.dismiss(animated: false)
        await pause(1)
        let isApplied = await review.apply()
        let isWritten = await bubbles().contains(after.replacingOccurrences(of: " !", with: ""))
        result["relecture-main"] = isProposed && isApplied && isWritten
        result["relecture-detail"] = "\(after), \([isProposed, isApplied, isWritten]), \(review.phase)"

        // fiche en français
        var english = manga
        english.description = "A young boy finds a strange sword in the forest.\n\nHe leaves his village to find his missing father."
        var second = chapter
        second.title = "The beginning of a long journey"
        second.language = "en"
        english.chapters = [second]
        await SeriesTexts.shared.load(english)
        let french = SeriesTexts.shared.french(english.description) ?? ""
        result["fiche"] = !french.isEmpty && french != english.description && french.components(separatedBy: "\n").count == 3
            && SeriesTexts.shared.translated(second).title != second.title
        result["fiche-texte"] = [french, SeriesTexts.shared.translated(second).title ?? ""]
        host?.present(UIHostingController(rootView: List {
            SeriesDescription(text: english.description ?? "", isExpanded: .constant(true))
            StoryRecapRow(manga: manga, chapters: [chapter], history: [chapter.key: (page: -1, date: Int(Date().timeIntervalSince1970) - 30 * 86400)])
        }.environmentObject(NavigationCoordinator(rootViewController: nil))), animated: false)
        await pause(2)
        photo("g2-fiche")
        host?.dismiss(animated: false)
        await pause(1)

        host?.present(UIHostingController(rootView: StoryRecapView(manga: manga, read: [chapter], days: 30)), animated: false)
        await pause(2)
        photo("g3-rappel")
        host?.dismiss(animated: false)
        await pause(1)
        let list = (try? await engine.translators().list) ?? []
        host?.present(form(List { QualityModeSection(translators: list); SeriesTextsSection() }), animated: false)
        await pause(2)
        photo("g4-qualite")
        host?.dismiss(animated: false)
        await pause(1)

        // non lus : le chapitre fini n'est pas redemandé
        let isDone = await UnreadTranslation.chapters(of: { var copy = manga; copy.chapters = [chapter]; return copy }()).isEmpty
        var other = manga
        other.chapters = (1...12).map { .init(key: "essai-\($0)", title: nil, chapterNumber: Float($0)) }.reversed()
        let unread = await UnreadTranslation.chapters(of: other)
        result["non-lus"] = isDone && unread.count == 12 && unread.first?.chapterNumber == 1
        UnreadTranslation.ask([other])
        await pause(2)
        photo("g5-non-lus")
        UIApplication.shared.appDelegate?.topViewController?.dismiss(animated: false)
        await pause(1)
        save()
    }

    /// Catégories, marque-pages, mises à jour, téléchargements et import de Tachimanga.
    private static func library() async {
        guard let (essai, chapter) = await find("Essai") else { return }
        window?.rootViewController?.dismiss(animated: false)
        await pause(1)
        let data = CoreDataManager.shared
        let isCreated = await CategoryPrompt.create("À lire")
        let isKnown = await CategoryPrompt.create("À lire")
        await MangaManager.shared.addToLibrary(manga: essai, chapters: await LocalFileDataManager.shared.fetchChapters(mangaId: essai.key))
        await MangaManager.shared.setCategories(mangaId: essai.identifier, categories: ["À lire"])
        let isReserved = await CategoryPrompt.create("none")
        result["categories"] = isCreated && isKnown && !isReserved
        let host = UIApplication.shared.appDelegate?.topViewController
        host?.present(UINavigationController(rootViewController: CategorySelectViewController(manga: essai)), animated: false)
        await pause(1.5)
        photo("b1-choix-categorie")
        host?.dismiss(animated: false)

        // marque-page, et suite à télécharger
        let id = ChapterIdentifier(sourceKey: essai.sourceKey, mangaKey: essai.key, chapterKey: chapter.key)
        ChapterBookmarks.shared.set([id], true)
        let marks = { (date: Double, removed: Bool) in
            ChapterBookmarks.Entry(source: "s", manga: "m", chapter: "c", date: Date(timeIntervalSince1970: date), isRemoved: removed)
        }
        let merged = ChapterBookmarks.merge([marks(1, false).key: marks(1, false)], [marks(5, true), marks(3, false)])
        result["marque-pages"] = ChapterBookmarks.shared.contains(id) && merged.values.first == marks(5, true)
        let list = (1...20).reversed().map { AidokuRunner.Chapter(key: "\($0)", chapterNumber: Float($0), locked: $0 == 7) }
        result["telechargements"] = AutomaticDownloads.following(list[15], in: list, count: 3).map(\.key) == ["6", "8", "9"]
            && AutomaticDownloads.pick(list).map(\.key) == (11...20).map(String.init)
        open(essai)
        await pause(3)
        photo("b2-marque-page")

        // mises à jour
        await data.container.performBackgroundTask { context in
            for object in data.getChapters(mangaId: essai.identifier, context: context) {
                data.createMangaUpdate(mangaId: essai.identifier, chapterObject: object, context: context)
            }
            try? context.save()
        }
        let updates = UINavigationController(rootViewController: UIHostingController(
            rootView: MangaUpdatesView().environmentObject(NavigationCoordinator(rootViewController: host))
        ))
        host?.present(updates, animated: false)
        await pause(2.5)
        photo("b3-mises-a-jour")
        result["mises-a-jour"] = await data.container.performBackgroundTask { context in
            let count = data.getUpdates(context: context).count
            data.clearUpdates(context: context)
            try? context.save()
            return count > 0 && data.getUpdates(context: context).isEmpty
        }
        host?.dismiss(animated: false)
        host?.present(form(AutomaticDownloadsPreview()), animated: false)
        await pause(1.5)
        photo("b4-telechargements")
        host?.dismiss(animated: false)
        await pause(1)
        save()
        await tachimanga(relinkedTo: essai, host: host)
    }

    private struct AutomaticDownloadsPreview: View {
        var body: some View {
            List { AutomaticDownloadsSection() }
                .onAppear { AppSettings.downloads.newChapters.set(true) }
                .navigationTitle("Téléchargements")
        }
    }

    private static func tachimanga(relinkedTo essai: AidokuRunner.Manga, host: UIViewController?) async {
        let data = CoreDataManager.shared
        let backup: TachimangaBackup
        do {
            backup = try TachimangaBackup.load(from: documents.appendingPathComponent("essai.tmb"))
        } catch {
            result["import-erreur"] = "\(error)"
            return
        }
        let light = backup.titles.first { $0.title == "Le Phare de minuit" }
        result["import-lu"] = backup.titles.count == 3 && backup.categories.map(\.name) == ["mag an", "Manga"] && backup.uncategorized == 1
            && backup.read == 15 && backup.started == 3 && backup.sources == 3 && light?.mode == "webtoon"
            && light?.chapters.first?.number == 12 && light?.chapters.last?.name == nil && light?.chapters.first?.name != nil
        host?.present(UIHostingController(rootView: TachimangaImportView(preview: backup)), animated: false)
        await pause(2.5)
        photo("b5-import")
        host?.dismiss(animated: false)
        await pause(1)

        let chosen = backup.keeping(["Manga": "Manga", "mag an": "Manga VF"], uncategorized: true, progress: true, modes: true)
        guard let light else { return }
        func state() async -> (titles: Int, read: Int, page: Int, categories: [String]) {
            await data.container.performBackgroundTask { context in
                let all = data.getLibraryManga(context: context).filter { $0.manga?.sourceId.hasPrefix(TachimangaBackup.prefix) == true }
                let history = data.getHistoryForManga(mangaId: light.identifier, context: context)
                return (
                    all.count, history.filter(\.completed).count, history.filter { !$0.completed }.map { Int($0.progress) }.first ?? 0,
                    data.getCategories(mangaId: light.identifier, context: context).compactMap(\.title)
                )
            }
        }
        let first = try? await TachimangaImport.run(chosen) { _ in }
        let after = await state()
        result["import"] = first == .init(added: 3, updated: 0) && after == (3, 5, 7, ["Manga"])
            && ChapterBookmarks.shared.contains(.init(sourceKey: light.source, mangaKey: light.key, chapterKey: "/m/1/3"))
        result["import-detail"] = "\(String(describing: first)) \(after)"
        let second = try? await TachimangaImport.run(chosen) { _ in }
        let again = await state()
        result["import-double"] = second == .init(added: 0, updated: 3) && again == (3, 5, 7, ["Manga"])
        await pause(2)
        photo("b6-bibliotheque")
        func popAll(_ controller: UIViewController) {
            (controller as? UINavigationController)?.popToRootViewController(animated: false)
            controller.children.forEach(popAll)
        }
        if let root = window?.rootViewController { popAll(root) }
        await pause(2)
        photo("b7-onglets")
        result["onglets"] = tabs(in: window)
        header(in: window)?.setSelectedOption(IndexPath(row: 0, section: 1))
        await pause(2)
        photo("b7b-categorie")
        header(in: window)?.move(by: -1)
        await pause(1)
        result["onglets-choisi"] = AppSettings.library.currentCategory.get() ?? "tout"
        header(in: window)?.setSelectedOption(IndexPath(row: 1, section: 0))
        if let manga = await TachimangaImport.waiting().first(where: { $0.title == light.title }) {
            let path = NavigationCoordinator(rootViewController: host)
            host?.present(UINavigationController(rootViewController: MangaViewController(manga: manga, parent: host)), animated: false)
            _ = path
            await pause(3)
            photo("b8-sans-source")
            host?.dismiss(animated: false)
        }

        // un import fait ailleurs arrive ici, sans remettre deux fois la même chose
        await TachimangaImport.share(chosen)
        let folder = documents.appendingPathComponent("Nuage/Yomibulle", isDirectory: true)
        let mine = folder.appendingPathComponent("tachimanga-\(CloudSync.device).json")
        result["import-partage"] = mine.exists
        await MangaManager.shared.removeFromLibrary(mangaId: light.identifier)
        try? FileManager.default.moveItem(at: mine, to: folder.appendingPathComponent("tachimanga-autre.json"))
        try? await TachimangaImport.receive()
        let received = await state()
        result["import-recu"] = received.titles == 3 && received.read == 5
        await MangaManager.shared.removeFromLibrary(mangaId: light.identifier)
        try? await TachimangaImport.receive()
        let ignored = await state()
        result["import-recu"] = received.titles == 3 && received.read == 5 && ignored.titles == 2

        // relié à une vraie série : une nouvelle sauvegarde ne le remet pas
        _ = try? await TachimangaImport.run(chosen) { _ in }
        if let manga = await TachimangaImport.waiting().first(where: { $0.title == light.title }) {
            await MangaManager.shared.migrate(copy: false, fromSeries: [manga], toSeries: [manga.identifier: essai])
        }
        let relinked = await state()
        let third = try? await TachimangaImport.run(chosen) { _ in }
        let last = await state()
        result["import-relie"] = relinked.titles == 2 && third == .init(added: 0, updated: 3) && last.titles == 2
        result["import-relie-detail"] = "\(relinked) \(String(describing: third))"
    }

    /// Confort de lecture : format selon les tags, double page, filtres, barre verticale, page qui se tourne, chapitres enchaînés, onglets.
    private static func comfort() async {
        typealias C = ReaderComfort
        result["tags"] = C.format(for: ["Action", "Manhwa"]) == .webtoon && C.format(for: ["Long Strip", "Manga"]) == .webtoon
            && C.format(for: ["Manga", "Drama"]) == .rtl && C.format(for: ["Shōnen"]) == .rtl && C.format(for: ["Bande dessinée"]) == .ltr
            && C.format(for: ["Action", "Western"]) == nil

        window?.rootViewController?.dismiss(animated: false)
        await pause(1)
        try? FileManager.default.moveItem(
            at: documents.appendingPathComponent("Confort"), to: documents.appendingPathComponent("Local/Confort")
        )
        await LocalFileManager.shared.scanLocalFiles()
        guard var (manga, _) = await find("Confort") else { return }
        let chapters = await LocalFileDataManager.shared.fetchChapters(mangaId: manga.key)
        guard chapters.count == 2, let first = chapters.min(by: { ($0.chapterNumber ?? 0) < ($1.chapterNumber ?? 0) }) else { return }
        let second = chapters.first { $0 != first }
        manga.chapters = chapters
        let defaults = UserDefaults.standard
        let source = await SourceManager.shared.source(for: manga.sourceKey)

        func tagged(_ tags: [String]) -> AidokuRunner.Manga {
            var tagged = manga
            tagged.tags = tags
            return tagged
        }
        @MainActor func show(_ tags: [String]) async -> ReaderViewController {
            window?.rootViewController?.dismiss(animated: false)
            await pause(1)
            let reader = ReaderViewController(source: source, manga: tagged(tags), chapter: first, startPage: 1)
            let navigation = ReaderNavigationController(readerViewController: reader)
            navigation.modalPresentationStyle = .fullScreen
            window?.rootViewController?.present(navigation, animated: false)
            _ = await wait(15) { !reader.pages.isEmpty }
            await pause(2)
            return reader
        }
        func set(_ values: [String: Any]) {
            for (key, value) in values { defaults.set(value, forKey: key) }
            NotificationCenter.default.post(name: C.didChange, object: nil)
        }

        // manga : page de droite à gauche, et double page couchée
        var reader = await show(["Manga"])
        result["format-manga"] = reader.readingMode == .rtl && reader.reader is ReaderPagedViewController
        result["ecran-allume"] = UIApplication.shared.isIdleTimerDisabled
        result["confort-pages"] = reader.pages.count
        guard let paged = reader.reader as? ReaderPagedViewController, !reader.pages.isEmpty else { return }
        paged.move(toPage: 2, animated: false)
        await pause(2)
        photo("d1-double-page")
        let wide = paged.pageViewControllers.first { $0.isWideImage }?.pageView
        result["double-page"] = wide.map { view in
            view.isRotated && max(view.imageView.frame.height / view.bounds.height, view.imageView.frame.width / view.bounds.width) > 0.99
        } ?? false
        result["double-page-detail"] = "\(wide?.imageView.frame ?? .zero) \(wide?.bounds ?? .zero)"
        set([C.wideKey: "non"])
        await pause(1)
        photo("d2-double-page-droite")
        result["double-page-coupee"] = wide?.isRotated == false
        set([C.wideKey: "droite", C.warmKey: 0.8, C.dimKey: 0.3])
        await pause(1)
        photo("d3-filtre-chaud")
        set([C.warmKey: 0.0, C.dimKey: 0.0, C.grayKey: true])
        await pause(1)
        photo("d4-gris")
        set([C.grayKey: false, C.invertKey: true])
        await pause(1)
        photo("d5-inverse")

        // page qui se tourne, puis chapitre suivant sans page d'annonce
        set([C.invertKey: false, C.curlKey: true, C.chainKey: true])
        defaults.set(true, forKey: "Reader.animatePageTransitions")
        await pause(1.5)
        paged.moveLeft()
        await pause(0.25)
        photo("d6-page-tournee")
        await pause(2)
        paged.move(toPage: 3, animated: false)
        await pause(1.5)
        paged.moveLeft()
        _ = await wait(8) { reader.chapter == second }
        await pause(2)
        photo("d7-chapitre-enchaine")
        result["enchaine"] = reader.chapter == second
        paged.moveRight()
        _ = await wait(8) { reader.chapter == first }
        await pause(1.5)
        result["enchaine-retour"] = reader.chapter == first
        // deux pages côte à côte : une seule feuille se tourne
        let layout = defaults.string(forKey: "Reader.pagedPageLayout")
        set([C.chainKey: false])
        await pause(1)
        paged.loadNextChapter()
        _ = await wait(8) { reader.chapter == second && paged.displayPageCount == 4 }
        await pause(1)
        defaults.set("double", forKey: "Reader.pagedPageLayout")
        NotificationCenter.default.post(name: .init("Reader.pagedPageLayout"), object: nil)
        await pause(1)
        if let start = (1...max(paged.displayPageCount, 1)).first(where: { page in
            paged.move(toPage: page, animated: false)
            return paged.currentSpread is ReaderDoublePageViewController
        }) {
            result["livre-depart"] = start
            await pause(1.5)
            photo("db-livre")
            let origin = paged.currentSpread
            var steps: [Bool] = []
            steps.append(paged.dragLeaf(startsRight: false))
            for (index, progress) in [0.2, 0.5, 0.8].enumerated() {
                paged.bookTurner.follow(progress)
                await pause(0.3)
                photo("db\(index + 1)-livre")
            }
            // relâchée trop tôt, la feuille revient
            paged.releaseLeaf(turned: false)
            await pause(1.2)
            steps.append(paged.currentSpread === origin && paged.bookTurner.leaf == nil)
            photo("db4-livre-revenu")
            paged.moveLeft()
            await pause(0.3)
            steps.append(paged.bookTurner.leaf != nil)
            await pause(1.5)
            steps.append(paged.currentSpread !== origin && paged.bookTurner.leaf == nil)
            photo("db5-livre-tourne")
            // dans l'autre sens, l'autre feuille
            steps.append(paged.dragLeaf(startsRight: true))
            paged.bookTurner.follow(0.5)
            await pause(0.3)
            photo("db6-livre-arriere")
            paged.releaseLeaf(turned: true)
            await pause(1.2)
            steps.append(paged.bookTurner.leaf == nil && paged.getIndex(of: paged.currentSpread ?? paged) == origin.flatMap { paged.getIndex(of: $0) })
            result["livre-etapes"] = steps
            result["livre"] = steps.count == 6 && !steps.contains(false)
        }
        defaults.set(layout, forKey: "Reader.pagedPageLayout")
        NotificationCenter.default.post(name: .init("Reader.pagedPageLayout"), object: nil)
        await pause(1)
        paged.loadPreviousChapter()
        _ = await wait(8) { reader.chapter == first }
        await pause(1)
        set([C.curlKey: false, C.chainKey: false])
        await pause(1.5)
        photo("d8-retour")

        // boutons choisis
        defaults.set("compact", forKey: ReaderBar.styleKey)
        set([:])
        await pause(1)
        photo("d9-barre-compacte")
        ReaderBar.custom = .init(left: [.bookmark, .chapters, .previous], right: [.next, .crop, .light, .translate, .settings])
        set([ReaderBar.styleKey: "perso"])
        await pause(1)
        photo("d9b-barre-perso")
        result["barre-perso"] = ReaderBar.custom.left.count == 3 && ReaderBar.custom.right.count == 5
        set([ReaderBar.styleKey: "classique", ReaderBar.separateKey: true])
        await pause(1)
        photo("d9c-traduction-separee")
        set([ReaderBar.separateKey: false])
        await pause(1)
        // chapitre suivant par la barre, puis retour
        reader.nextChapter()
        result["barre-suivant"] = await wait(8) { reader.chapter == second }
        reader.previousChapter()
        result["barre-precedent"] = await wait(8) { reader.chapter == first }
        await pause(1.5)
        reader.hideBars()
        await pause(1.5)
        photo("d9d-sans-barres")
        result["barres-cachees"] = reader.additionalSafeAreaInsets.bottom == 0
        reader.showBars()
        await pause(1.5)
        result["barres-visibles"] = reader.additionalSafeAreaInsets.bottom > 40
        // pages qui se tournent seules, puis arrêt
        set([ReaderComfort.pageSecondsKey: 3, "Reader.autoScroll": true])
        let start = reader.currentPage
        reader.toggleAutoScroll()
        result["pages-seules"] = await wait(10) { reader.currentPage != start }
        reader.toggleAutoScroll()
        result["pages-arret"] = !reader.isScrollingAlone
        set(["Reader.autoScroll": false])
        // la suite en mode sombre
        window?.overrideUserInterfaceStyle = .dark
        reader.showBars()
        await pause(1.5)
        photo("d9d2-sombre")
        ReaderPreference.set("custom", "Reader.backgroundColor")
        await pause(1)
        photo("d9d3-fond-libre")
        ReaderPreference.set("black", "Reader.backgroundColor")
        reader.openReaderPanel()
        await pause(2)
        photo("d9e-panneau")
        ReaderChoices.mode(tagged(["Manga"]))
        await pause(1.5)
        photo("d9f-mode")
        reader.dismiss(animated: false)
        await pause(1)
        ReaderChoices.layout(tagged(["Manga"]))
        await pause(1.5)
        photo("d9g-disposition")
        reader.dismiss(animated: false)
        await pause(1)
        reader.present(form(ReaderBarSettingsView()), animated: false)
        await pause(1.5)
        photo("d9h-reglage-barre")
        reader.dismiss(animated: false)
        await pause(1)
        reader.present(UIHostingController(rootView: ReaderFilterSheet()), animated: false)
        await pause(1.5)
        photo("d10-luminosite")
        reader.dismiss(animated: false)
        await pause(1)
        reader.openReaderSettings()
        await pause(2)
        photo("d11-reglages")

        // webtoon : barre verticale
        reader = await show(["Manhwa"])
        result["format-webtoon"] = reader.readingMode == .webtoon && reader.reader is ReaderWebtoonViewController
        photo("d12-webtoon")
        if UIDevice.current.userInterfaceIdiom == .pad, let strip = reader.reader as? ReaderWebtoonViewController {
            // pincer : la bande se resserre, et la page regardée reste la même
            let old = strip.widthPinch.width, page = strip.getCurrentPagePath()
            strip.widthPinch.setWidth(0.6)
            await pause(1)
            photo("d12b-webtoon-resserre")
            let node = page.flatMap { strip.collectionNode.nodeForItem(at: $0) } as? ReaderWebtoonPageNode
            let share = (node?.imageNode.frame.width ?? 0) / max(1, strip.view.bounds.width)
            result["pincer-largeur"] = abs(share - 0.6) < 0.02 && strip.getCurrentPagePath() == page
            strip.widthPinch.setWidth(1)
            await pause(0.5)
            result["pincer-pleine-largeur"] = strip.widthPinch.width == 1
            strip.widthPinch.setWidth(old)
        }
        func slider(_ view: UIView) -> ReaderVerticalSlider? {
            view as? ReaderVerticalSlider ?? view.subviews.lazy.compactMap { slider($0) }.first
        }
        result["barre-verticale"] = slider(reader.view)?.isHidden == false
        reader = await show(["Comics"])
        result["format-comics"] = reader.readingMode == .ltr
        window?.rootViewController?.dismiss(animated: false)
        await pause(1.5)
        result["ecran-libere"] = !UIApplication.shared.isIdleTimerDisabled

        // onglets
        let host = window?.rootViewController as? UITabBarController
        host?.present(form(TabsSettingsView()), animated: false)
        await pause(1.5)
        photo("d13-choix-onglets")
        host?.dismiss(animated: false)
        await pause(1)
        MainTab.shown = [.library, .updates, .browse, .history, .settings]
        NotificationCenter.default.post(name: MainTab.didChange, object: nil)
        await pause(1.5)
        photo("d14-onglets-app")
        if #available(iOS 18.0, *) {
            let titles = (host?.tabs ?? []).map(\.title)
            result["onglets-app"] = titles.count == 5 && titles == MainTab.shown.map(\.title)
        }
        MainTab.shown = MainTab.start
        NotificationCenter.default.post(name: MainTab.didChange, object: nil)
        await pause(1)
        host?.present(form(ReaderComfortView()), animated: false)
        await pause(1.5)
        photo("d15-confort")
        host?.dismiss(animated: false)
        await pause(1)
        save()
    }

    /// Version 4 : livres, bande horizontale, calendrier, stockage, suivis.
    private static func versionFour() async {
        guard let host = window?.rootViewController as? TabBarController else { return }
        host.dismiss(animated: false)
        await pause(1)

        // CBR et EPUB d'images rangés en CBZ, roman refusé
        let documents = FileManager.default.documentDirectory
        let folder = documents.appendingPathComponent("Local/Livres", isDirectory: true)
        try? FileManager.default.copyItem(at: documents.appendingPathComponent("Livres"), to: folder)
        await LocalFileManager.shared.scanLocalFiles()
        let names = Set(folder.contents.map(\.lastPathComponent))
        result["livres-fichiers"] = names.sorted()
        let comic = LocalFileManager.shared.readPages(from: folder.appendingPathComponent("Comics 001.cbz"))
        let book = LocalFileManager.shared.readPages(from: folder.appendingPathComponent("Tome 01.cbz"))
        result["cbr"] = comic.count == 4 && !names.contains("Comics 001.cbr")
        result["epub"] = book.count == 3 && !names.contains("Tome 01.epub")
        result["roman"] = names.contains("Roman.epub") && !names.contains("Roman.cbz") && {
            do {
                _ = try ComicConverter.convert(folder.appendingPathComponent("Roman.epub"), to: FileManager.default.temporaryDirectory)
                return false
            } catch ComicConverter.Problem.textBook { return true } catch { return false }
        }()
        let chapters = await LocalFileDataManager.shared.fetchChapters(mangaId: "Livres")
        result["livres-chapitres"] = chapters.count == 2

        // rythme d'une série
        let calendar = Calendar.current, today = calendar.startOfDay(for: Date())
        func days(_ list: [Int]) -> [Date] { list.compactMap { calendar.date(byAdding: .day, value: -$0, to: today) } }
        let weekly = ReleaseRhythm(dates: days([2, 9, 16, 30, 37]), status: .ongoing)
        result["rythme"] = weekly?.interval == 7 && weekly?.next == calendar.date(byAdding: .day, value: 5, to: today)
            && ReleaseRhythm(dates: days([2, 9, 16]), status: .completed) == nil
            && ReleaseRhythm(dates: days([200, 207, 214]), status: .ongoing) == nil
            && ReleaseRhythm(dates: days([3]), status: .ongoing) == nil
        result["meme-titre"] = BulkTrackingView.isSame("Pokémon: Adventures", "pokemon adventures") && !BulkTrackingView.isSame("One Piece", "One Punch")

        // calendrier, avec des dates données à une série de la bibliothèque
        await CoreDataManager.shared.container.performBackgroundTask { context in
            guard let item = CoreDataManager.shared.getLibraryManga(context: context).first(where: { $0.manga?.title == "Sans rangement" }),
                  let manga = item.manga?.toNewManga() else { return }
            item.manga?.status = 1
            for (index, chapter) in CoreDataManager.shared.getChapters(mangaId: manga.identifier, context: context).enumerated() {
                chapter.dateUploaded = calendar.date(byAdding: .day, value: -7 * index - 2, to: today)
            }
            try? context.save()
        }
        let releases = await ReleaseCalendarView.releases()
        result["calendrier"] = releases.values.joined().contains { $0.rhythm == nil } && releases.values.joined().contains { $0.rhythm != nil }
        host.selectedIndex = 0
        await pause(1)
        func find<T: UIViewController>(_ type: T.Type, in controller: UIViewController?) -> T? {
            guard let controller else { return nil }
            return controller as? T ?? controller.children.lazy.compactMap { find(type, in: $0) }.first
        }
        if let library = find(LibraryViewController.self, in: host) {
            // un écran quelconque d'abord : est-ce le calendrier, ou la première ouverture qui reste vide ?
            result["pile-avant"] = library.navigationController?.viewControllers.map { "\(type(of: $0))" } ?? []
            if let navigation = library.navigationController {
                navigation.pushViewController(
                    UIHostingController(rootView: List { ForEach(0..<20, id: \.self) { Text("Ligne \($0)") } }.navigationTitle("Temoin")), animated: true
                )
                await pause(3)
                let isWitnessDrawn = isDrawn()
                result["temoin-visible"] = isWitnessDrawn
                photo("f0-temoin")
                if !isWitnessDrawn { dump("temoin") }
                navigation.popToRootViewController(animated: false)
                await pause(0.7)
            }
            let start = Date()
            library.openCalendar()
            result["calendrier-ouverture"] = Date().timeIntervalSince(start)
            await pause(2.5)
            // au-delà de 2,5 s : l'écran a été bloqué
            result["calendrier-secondes"] = Date().timeIntervalSince(start)
            photo("f1-calendrier")
            await pause(5)
            photo("f1b-calendrier")
            let isCalendarDrawn = isDrawn()
            result["calendrier-visible"] = isCalendarDrawn
            if !isCalendarDrawn {
                dump("calendrier")
                sample()
                await pause(10)
            }
            let top = library.navigationController?.topViewController
            result["calendrier-etat"] = [
                "\(type(of: top))", "\(top?.view.frame ?? .zero)", "transition \(library.navigationController?.transitionCoordinator != nil)",
                "animations \(UIView.areAnimationsEnabled)", "vitesse \(window?.layer.speed ?? 0)",
                "fenetre \(window?.isUserInteractionEnabled ?? false)", "actif \(UIApplication.shared.applicationState.rawValue)"
            ]
            library.navigationController?.popToRootViewController(animated: false)
            if let navigation = library.navigationController {
                // l'ancienne construction, ouverte pour la première fois elle aussi
                await pause(0.5)
                navigation.pushViewController(
                    UIHostingController(rootView: OldCalendar().environmentObject(NavigationCoordinator(rootViewController: library))), animated: true
                )
                await pause(3)
                result["calendrier-ancien"] = isDrawn() ? "visible" : "vide"
                navigation.popToRootViewController(animated: false)
                await pause(0.5)
                if !isCalendarDrawn { await tryOtherScreens(library, navigation) }
            }
            if let info = (library.viewModel.pinnedManga + library.viewModel.manga).first(where: { $0.title == "Sans rangement" }) {
                library.openInfoView(info: info, zoom: false)
                await pause(2.5)
                photo("f2-prochain")
                library.navigationController?.popToRootViewController(animated: false)
            }
            await pause(1)
            let some = (library.viewModel.pinnedManga + library.viewModel.manga).map { $0.toManga().toNew() }
            library.present(UIHostingController(rootView: BulkTrackingView(manga: some)), animated: false)
            await pause(1.5)
            photo("f2b-suivi-groupe")
            library.dismiss(animated: false)
        }

        // stockage
        let sizes = await StorageView.measure()
        result["stockage"] = (sizes[.local] ?? 0) > 100_000 && (sizes[.other] ?? 0) > 0
        let path = NavigationCoordinator(rootViewController: host)
        host.present(form(StorageView().environmentObject(path)), animated: false)
        await pause(3)
        photo("f3-stockage")
        host.dismiss(animated: false)
        await pause(1)
        host.present(form(SettingsTrackingView()), animated: false)
        await pause(2)
        photo("f4-suivi")
        host.dismiss(animated: false)
        await pause(1)
        save()
        // « Tout mettre à jour » dans Parcourir, avec deux fausses sources sans fichier : le bouton va au bout et le dit
        host.selectedIndex = MainTab.shown.firstIndex(of: .browse) ?? 1
        // la page relit ses listes en arrivant : les fausses sources viennent après
        await pause(6)
        if let browse = find(BrowseViewController.self, in: host) {
            browse.viewModel.updatesSources = ["Source A", "Source B"].map {
                .init(sourceId: $0, name: $0, languages: ["en"], version: 2, contentRating: .safe)
            }
            browse.updateDataSource()
            await pause(1)
            photo("f9-sources")
            await browse.updateAllSources()
            await pause(1)
            photo("f9b-sources")
            let alert = browse.presentedViewController as? UIAlertController
            result["sources-toutes"] = browse.updateProgress == nil && alert?.message?.contains("Source A, Source B") == true
            browse.dismiss(animated: false)
            await pause(1)
        }
        host.selectedIndex = 0
        await pause(1)

        // recherche globale relancée depuis un autre onglet, alors qu'un écran y était resté ouvert
        func page() -> UIViewController { UIHostingController(rootView: List { ForEach(0..<20, id: \.self) { Text("Ligne \($0)") } }) }
        host.search(for: "a")
        await pause(2)
        (host.selectedViewController as? UINavigationController)?.pushViewController(page(), animated: true)
        await pause(1.5)
        host.selectedIndex = 0
        await pause(1)
        host.search(for: "b")
        await pause(2)
        if let navigation = host.selectedViewController as? UINavigationController {
            let isBack = navigation.viewControllers.count == 1
            navigation.pushViewController(page(), animated: true)
            await pause(2.5)
            result["recherche-relancee"] = isBack && isDrawn()
            navigation.popToRootViewController(animated: false)
            await pause(1)
        }
        // la même chose quand l'onglet Recherche est masqué
        MainTab.shown = MainTab.start.filter { $0 != .search }
        NotificationCenter.default.post(name: MainTab.didChange, object: nil)
        await pause(1)
        host.selectedIndex = MainTab.shown.firstIndex(of: .browse) ?? 1
        await pause(1)
        (host.selectedViewController as? UINavigationController)?.pushViewController(page(), animated: true)
        await pause(1.5)
        host.selectedIndex = 0
        await pause(1)
        host.search(for: "a")
        await pause(2.5)
        photo("fa-recherche-masquee")
        if let navigation = host.selectedViewController as? UINavigationController {
            let isShown = navigation.viewControllers.count == 2 && navigation.topViewController is SearchViewController
                && navigation.topViewController?.viewIfLoaded?.window != nil
            navigation.popToRootViewController(animated: false)
            await pause(1)
            navigation.pushViewController(page(), animated: true)
            await pause(2.5)
            result["recherche-masquee"] = isShown && isDrawn()
            navigation.popToRootViewController(animated: false)
            await pause(1)
        }
        MainTab.shown = MainTab.start
        NotificationCenter.default.post(name: MainTab.didChange, object: nil)
        await pause(1)
        host.selectedIndex = 0
        save()

        // vraie recherche chez MangaUpdates : dépend du site, donc notée sans être exigée
        do {
            result["mangaupdates"] = try await TrackerManager.mangaupdates.search(title: "Berserk", includeNsfw: false).prefix(3).map { $0.title ?? "" }
        } catch { result["mangaupdates"] = "\(error)" }

        // bande horizontale, dans les deux sens
        guard let (manga, _) = await Self.find("Confort"), let source = await SourceManager.shared.source(for: manga.sourceKey) else { return }
        let all = await LocalFileDataManager.shared.fetchChapters(mangaId: manga.key)
        guard let first = all.first(where: { $0.chapterNumber == 1 }), let second = all.first(where: { $0.chapterNumber == 2 }) else { return }
        for (mode, name) in [("horizontal-rtl", "droite"), ("horizontal-ltr", "gauche")] {
            UserDefaults.standard.set(mode, forKey: "Reader.readingMode.\(manga.identifier)")
            let reader = ReaderViewController(source: source, manga: manga, chapter: first, startPage: 1)
            let navigation = ReaderNavigationController(readerViewController: reader)
            navigation.modalPresentationStyle = .fullScreen
            host.present(navigation, animated: false)
            let isOpen = await wait(15) { !reader.pages.isEmpty }
            if !isOpen {
                // où l'attente se fait : la base, l'archive ou la source
                var steps: [String] = []
                let work = Task {
                    let start = Date()
                    func note(_ name: String) { steps.append("\(name) \((Date().timeIntervalSince(start) * 100).rounded() / 100)") }
                    _ = await LocalFileDataManager.shared.fetchChapters(mangaId: manga.key)
                    note("base")
                    _ = await LocalFileManager.shared.setCover(for: "rien", image: UIImage())
                    note("fichiers")
                    _ = try? await source.getPageList(manga: manga, chapter: first)
                    note("source")
                }
                _ = await wait(20) { steps.count == 3 }
                work.cancel()
                result["bande-attente"] = steps
                result["bande-lecteur"] = "\(type(of: reader.reader)) \(reader.chapterList.count) \(reader.currentPage)"
                save()
                _ = await wait(20) { !reader.pages.isEmpty }
            }
            await pause(2.5)
            guard let strip = reader.reader as? ReaderStripViewController else { return result["bande-\(name)"] = false }
            let start = reader.currentPage
            photo("f5-bande-\(name)")
            func turn() { mode == "horizontal-rtl" ? strip.moveLeft() : strip.moveRight() }
            turn()
            await pause(1.5)
            photo("f6-bande-\(name)-suite")
            // jusqu'au chapitre suivant, sans coupure
            var count = 0
            while reader.chapter != second, count < 25 {
                turn()
                await pause(0.7)
                count += 1
            }
            await pause(1.5)
            photo("f7-bande-\(name)-chapitre")
            result["bande-\(name)"] = start == 1 && reader.chapter == second && count > 1
            strip.sliderStopped(value: 1)
            await pause(1)
            result["bande-\(name)-barre"] = reader.currentPage == reader.pages.count
            if mode == "horizontal-rtl" {
                if let controller = ReaderTranslationController.active {
                    if !controller.isTranslating { controller.toggle() }
                    result["bande-traduite"] = await wait(90) {
                        guard let page = reader.pages.last else { return false }
                        switch TranslationCenter.shared.state(of: page.translationID) {
                            case .translated, .empty: return true
                            default: return false
                        }
                    }
                    controller.toggle()
                }
                reader.openReaderPanel()
                await pause(1.5)
                photo("f8-bande-panneau")
                reader.dismiss(animated: false)
                await pause(1)
            }
            host.dismiss(animated: false)
            await pause(1.5)
        }
        UserDefaults.standard.removeObject(forKey: "Reader.readingMode.\(manga.identifier)")
        save()
    }

    /// Version 3 : mise à jour de la bibliothèque, sélection, recherche, fiche d'une série, paramètres.
    private static func versionThree() async {
        func find<T: UIViewController>(_ type: T.Type, in controller: UIViewController?) -> T? {
            guard let controller else { return nil }
            return controller as? T ?? controller.children.lazy.compactMap { find(type, in: $0) }.first
        }
        guard let host = window?.rootViewController as? TabBarController else { return }
        host.dismiss(animated: false)
        window?.overrideUserInterfaceStyle = .dark
        host.selectedIndex = 0
        guard let library = find(LibraryViewController.self, in: host) else { return }
        library.navigationController?.popToRootViewController(animated: false)
        await pause(1)

        await checkCalendar("0-depart")
        // vraie mise à jour : la source locale répond, les titres de Tachimanga n'ont pas de source
        await MangaManager.shared.refreshLibrary(forceAll: true)
        let items = LibraryRefresh.shared.items
        result["maj-etats"] = items.map { "\($0.title) : \($0.state)" }
        result["maj"] = !LibraryRefresh.shared.isRunning && items.contains { $0.state == .noSource }
            && items.allSatisfy { $0.state != .waiting && $0.state != .running }

        // bandeau et récapitulatif, avec des états inventés
        let infos = items.map(\.info)
        let states: [LibraryRefresh.State] = [.done(new: 2), .running, .waiting, .failed("Le site n'a pas répondu"), .noSource]
        LibraryRefresh.shared.start(infos.enumerated().map { .init(info: $1, state: states[$0 % states.count], unread: 3 * $0) })
        await pause(1.5)
        photo("e1-bandeau")
        library.openRefreshSummary()
        await pause(1.5)
        photo("e2-recapitulatif")
        library.navigationController?.popViewController(animated: false)
        LibraryRefresh.shared.stop()
        result["maj-arret"] = !LibraryRefresh.shared.isRunning
        await pause(1)

        await checkCalendar("1-recap")
        // sélection
        library.setEditing(true, animated: false)
        await pause(1)
        library.selectAllItems()
        await pause(1.5)
        photo("e3-selection")
        func titles(_ menu: [UIMenuElement]) -> [String] { menu.flatMap { [$0.title] + titles(($0 as? UIMenu)?.children ?? []) } }
        result["suivi-groupe"] = titles(library.selectionMenu()).contains("Suivre sur un service")
        library.stopEditing()
        await pause(1.5)

        await checkCalendar("2-selection")
        // recherche dans la bibliothèque, avec le lien vers les sources
        if let search = library.navigationItem.searchController {
            search.isActive = true
            search.searchBar.text = "Sword"
            library.updateSearchResults(for: search)
            await pause(1.5)
            photo("e4-recherche")
            search.searchBar.text = ""
            search.isActive = false
            library.updateSearchResults(for: search)
            await pause(1)
        }

        await checkCalendar("3-recherche")
        // fiche d'une série
        if let info = (library.viewModel.pinnedManga + library.viewModel.manga).first {
            library.openInfoView(info: info, zoom: false)
            await pause(2.5)
            photo("e5-fiche")
            library.navigationController?.popViewController(animated: false)
        }
        if let info = infos.first(where: { $0.title == "Mon Essai" }) {
            library.openInfoView(info: info, zoom: false)
            await pause(4)
            photo("e6-fiche-locale")
            library.navigationController?.popViewController(animated: false)
            // changer d'onglet dans le même instant laisserait la navigation à moitié finie : l'écran suivant s'ouvrirait vide
            await pause(1)
        }

        await checkCalendar("4-fiche")
        // paramètres rangés
        host.selectedIndex = MainTab.shown.firstIndex(of: .settings) ?? 3
        await pause(1.5)
        photo("e7-parametres")
        if let split = host.selectedViewController as? SettingsSplitViewController {
            // iPad : menu et rubrique côte à côte, et une autre rubrique remplace la première
            let first = split.detail
            split.openPage(at: 2)
            await pause(1.5)
            photo("e7b-parametres-lecteur")
            result["parametres-colonnes"] = !split.isCollapsed && split.displayMode == .oneBesideSecondary && first != nil && split.detail !== first
        }
        await checkCalendar("5-parametres")
        host.search(for: "")
        await pause(2)
        photo("e8-recherche-globale")
        result["recherche"] = host.selectedViewController != nil
        host.selectedIndex = 0
        await pause(1)
        await checkCalendar("6-recherche-globale")
        save()
    }

    private static func header(in view: UIView?) -> LibraryCategorySelectionHeader? {
        guard let view else { return nil }
        if let header = view as? LibraryCategorySelectionHeader, !header.isHidden, header.window != nil { return header }
        return view.subviews.lazy.compactMap { header(in: $0) }.first
    }

    /// Onglets visibles, avec leur nombre de séries.
    private static func tabs(in view: UIView?) -> Bool {
        guard let view else { return false }
        if let header = view as? LibraryCategorySelectionHeader, !header.isHidden, header.window != nil {
            result["onglets-detail"] = header.options.map { section in zip(section.options, section.counts).map { "\($0) \($1 ?? -1)" } }
            let titles = header.options.flatMap(\.options)
            return titles.contains("Par défaut") && titles.contains("Manga VF")
                && (!AppSettings.library.categoryCounts.get() || ((header.options.first?.counts.first ?? nil) ?? 0) >= 4)
        }
        return view.subviews.contains { tabs(in: $0) }
    }

    private static func form(_ view: some View) -> UIViewController { UIHostingController(rootView: NavigationStack { view }) }

    /// Écrans de réglages : ils s'affichent, et ce qu'ils enregistrent se relit.
    private static func forms(in reader: UIViewController) async {
        let engine = TranslationEngine.shared
        let terms = ["serie": "Essai", "v": [["en": "Zoro", "fr": "Zoro"], ["en": "Straw Hat", "fr": "Chapeau de paille"]]] as [String: Any]
        let people = [
            "serie": "Essai", "v": [["n": "Zoro", "g": "h", "d": "bretteur, parle peu"], ["n": "Nami", "g": "f", "d": "navigatrice"]],
            "relations": [["a": "Zoro", "b": "Nami", "t": "tu"]]
        ] as [String: Any]
        _ = try? await engine.setting("termes", terms)
        _ = try? await engine.setting("persos", people)
        let read = try? await engine.setting("serie", ["serie": "Essai"])
        result["ecrans-serie"] = (read?["termes"] as? [Any])?.count == 2 && (read?["persos"] as? [Any])?.count == 2 && (read?["relations"] as? [Any])?.count == 1
        _ = try? await engine.setting("plafond", ["v": 3.5])
        let keys = try? await engine.setting("cles")
        result["ecrans-cles"] = (keys?["services"] as? [Any])?.count == 4 && keys?["plafond"] as? Double == 3.5
        do {
            _ = try await engine.setting("plafond", ["v": 0])
            result["ecrans-erreur"] = false
        } catch {
            result["ecrans-erreur"] = (error as? TranslationError)?.message.contains("plafond") == true
        }
        let views: [(String, UIViewController)] = [
            ("3c-cles", form(TranslationKeysView())), ("3d-lexique", form(GlossaryView(series: "Essai"))),
            ("3e-personnages", form(CharactersView(series: "Essai"))), ("3f-liaison", form(ComputerLinkView {})),
            ("3g-service", form(ServiceKeyView(service: .init(
                id: "gemini", name: "Gemini", hasKey: true, site: "aistudio.google.com", info: "Offre gratuite, sans activer la facturation.",
                models: [.init(name: "Gemini 3.8 Flash", price: "0,09 $")]
            )) {}))
        ]
        for (name, view) in views {
            reader.present(view, animated: false)
            await pause(3)
            photo(name)
            await dismiss()
        }
        // la série d'essai redevient comme avant, sans lexique ni personnages
        _ = try? await engine.setting("termes", ["serie": "Essai", "v": [Any]()])
        _ = try? await engine.setting("persos", ["serie": "Essai", "v": [Any](), "relations": [Any]()])
        TranslationCenter.shared.settingsDidChange()
    }

    /// Écran noir du multitâche.
    private static func cover() async {
        guard let scene = window?.windowScene, let delegate = scene.delegate as? SceneDelegate else { return result["ecran-noir"] = false }
        delegate.privacyCover.show(in: scene)
        await pause(0.7)
        let shown = scene.windows.max { $0.windowLevel < $1.windowLevel }
        if let shown {
            let image = UIGraphicsImageRenderer(bounds: shown.bounds).image { _ in shown.drawHierarchy(in: shown.bounds, afterScreenUpdates: true) }
            try? image.jpegData(compressionQuality: 0.7)?.write(to: documents.appendingPathComponent("vue-8b-ecran-noir.jpg"))
        }
        let isShown = delegate.privacyCover.isShown
        delegate.privacyCover.hide()
        await pause(0.5)
        result["ecran-noir"] = isShown && !delegate.privacyCover.isShown && scene.windows.allSatisfy { $0.windowLevel <= .alert || $0.isHidden }
    }

    private static func inLibrary(_ manga: AidokuRunner.Manga, category: String) async -> Bool {
        for _ in 0..<20 {
            let titles = await CoreDataManager.shared.container.performBackgroundTask { context in
                CoreDataManager.shared.getCategories(mangaId: manga.identifier, context: context).compactMap(\.title)
            }
            if titles == [category] { return true }
            await pause(0.5)
        }
        return false
    }

    /// Ajouts, retraits et catégories, sans passer par des fichiers.
    private static func libraryRules() -> Bool {
        typealias Entry = LibrarySync.Entry
        let old = Date(timeIntervalSince1970: 1000), now = Date(timeIntervalSince1970: 5000), later = Date(timeIntervalSince1970: 9000)
        func entry(_ id: String, _ date: Date, _ categories: [String] = [], removed: Bool = false) -> Entry {
            Entry(source: "s", manga: id, title: id, viewer: 0, nsfw: 0, categories: categories, date: date, isRemoved: removed)
        }
        func table(_ list: [Entry]) -> [String: Entry] { Dictionary(list.map { ($0.key, $0) }) { first, _ in first } }
        // retirée ici depuis la dernière fois
        let removed = LibrarySync.changes(from: table([entry("a", old), entry("b", old)]), to: table([entry("a", old)]), now: now)
        let isRemoved = removed == table([entry("a", old), entry("b", now, removed: true)])
        // bibliothèque vidée d'un coup : rien ne se propage
        let many = (0..<10).map { entry("\($0)", old) }
        let emptied = LibrarySync.changes(from: table(many), to: [:], now: now).isEmpty
        // le plus récent gagne
        let merged = LibrarySync.merge(table([entry("a", now, ["x"])]), [entry("a", later, removed: true), entry("c", old)])
        let isMerged = merged == table([entry("a", later, removed: true), entry("c", old)])
        // premier passage : catégories réunies, ancien retrait ignoré
        let first = LibrarySync.firstMerge(table([entry("a", old, ["x"]), entry("b", old)]), [entry("a", now, ["y"]), entry("b", now, removed: true)], now: later)
        let isFirst = first == table([entry("a", later, ["x", "y"]), entry("b", later)])
        return isRemoved && emptied && isMerged && isFirst
    }

    /// Page traduite reprise d'un « autre appareil », puis chapitre suivant préparé tout seul.
    private static func sharedPages(_ manga: AidokuRunner.Manga, _ chapter: AidokuRunner.Chapter, folder: URL) async {
        let center = TranslationCenter.shared
        await center.store.removeAll()
        ChapterTranslator.shared.forgetAll()
        open(manga, chapter)
        _ = await wait(20) { isReaderOpen && !(reader?.pages.isEmpty ?? true) }
        guard let reader, let controller = ReaderTranslationController.active else { return }
        await pause(1)
        if !controller.isTranslating { controller.toggle() }
        center.settingsDidChange()
        func file() -> URL? {
            guard let page = reader.pages.last, case .translated(let url) = center.state(of: page.translationID) else { return nil }
            return url
        }
        _ = await wait(90) { file() != nil }
        // le chapitre lu se traduit en entier, avec son avancement, puis le suivant part tout seul
        let id = ChapterTranslator.id(manga, chapter)
        var texts: [String] = []
        result["chapitre-entier"] = await wait(120) {
            if let text = controller.statusText, texts.last != text { texts.append(text) }
            return ChapterTranslator.shared.isReady(id)
        }
        await pause(1)
        if let text = controller.statusText { texts.append(text) }
        result["suivi-textes"] = texts
        result["suivi"] = texts.contains { $0.contains("/") } && texts.last?.hasPrefix("Chapitre") == true && texts.last?.contains("traduit") == true
        photo("w8-suivi")
        let next = await LocalFileDataManager.shared.fetchChapters(mangaId: manga.key).first { $0.chapterNumber == 8 }
        if let next { result["suivant"] = await wait(120) { ChapterTranslator.shared.finished[ChapterTranslator.id(manga, next)] != nil } }
        guard let hash = file()?.lastPathComponent.split(separator: "-").first.map(String.init) else { return result["partage"] = false }
        await pause(2)
        let shared = folder.appendingPathComponent("Traductions/\(manga.title)", isDirectory: true)
        let mine = shared.contents.map(\.lastPathComponent).filter { $0.hasPrefix(hash) }
        result["partage"] = mine.count == 2
        // la même page, renommée comme si elle venait d'ailleurs, avec d'autres réglages et une image reconnaissable
        var size = 0
        for name in mine {
            let source = shared.appendingPathComponent(name)
            guard var data = try? Data(contentsOf: source) else { continue }
            if name.hasSuffix(".jpg") {
                data.append(contentsOf: [1, 2, 3])
                size = data.count
            }
            try? data.write(to: shared.appendingPathComponent("\(hash)-autre-3-AUTRE.\(name.pathExtension())"))
            try? FileManager.default.removeItem(at: source)
        }
        controller.toggle()
        await center.store.removeAll()
        await CloudFolder.pages.close()
        await CloudFolder.closeLookup()
        center.settingsDidChange()
        controller.toggle()
        _ = await wait(60) { file() != nil }
        result["partage-repris"] = size > 0 && file().flatMap { try? Data(contentsOf: $0).count } == size
        reader.navigationController?.dismiss(animated: false)
        await pause(1.5)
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

/// Première version du calendrier, gardée pour comparer : une liste, des liens vers les fiches et un geste.
private struct OldCalendar: View {
    @State private var manga: [AidokuRunner.Manga] = []
    @EnvironmentObject private var path: NavigationCoordinator

    var body: some View {
        List {
            Section {
                VStack { ForEach(0..<6, id: \.self) { Text("Ligne \($0)").font(.title) } }
                    .frame(maxWidth: .infinity)
                    .gesture(DragGesture(minimumDistance: 40).onEnded { _ in })
            }
            ForEach(manga, id: \.key) { item in NavigationLink { MangaView(manga: item, path: path) } label: { Text(item.title) } }
        }
        .navigationTitle("Ancien")
        .toolbar { Button("Test") {} }
        .task { manga = await ReleaseCalendarView.releases().values.joined().map(\.manga) }
    }
}
#endif
