//
//  ReaderTranslationController.swift
//  Yomibulle
//
//  Le bouton Traduire du lecteur, le message d'avancement et le choix des pages à préparer.
//

import AidokuRunner
import Combine
import SwiftUI
import UIKit

@MainActor
final class ReaderTranslationController: NSObject {
    /// Lecteur ouvert en ce moment.
    private(set) static weak var active: ReaderTranslationController?

    /// Les images d'un webtoon sont courtes : on en prépare davantage.
    private var pagesAhead: Int { isWebtoon ? 14 : 7 }
    private var isWebtoon: Bool { reader?.reader is ReaderWebtoonViewController }

    private weak var reader: ReaderViewController?
    private let store: ReaderTemporaryPageStore
    private var currentPages = 1...1
    private let status = UIButton(configuration: .filled())
    /// Message affiché quelques secondes.
    private var notice: String?

    private(set) lazy var button = makeButton("character.bubble", "Traduire en français") { $0.toggle() }
    private(set) lazy var dialoguesButton = makeButton("text.bubble", "Dialogues de la page") { $0.toggleDialogues() }
    private(set) lazy var againButton = makeButton("arrow.clockwise", "Refaire cette page") { $0.translateAgain() }
    private(set) lazy var settingsButton = makeButton("globe", "Réglages de traduction") { $0.openSettings() }

    /// Chapitre ouvert, depuis quand, et s'il est encore temps de proposer une version.
    private var opened: (chapter: String, date: Date, isFirst: Bool)?
    private var progressObserver: AnyCancellable?
    /// Pages déjà traduites ailleurs, prises d'avance sur le PC. Une fois par chapitre.
    private var fetching: (chapter: String, task: Task<Void, Never>)?
    private var panel: UIHostingController<PageDialoguesView>?
    private weak var sheet: UIViewController?

    private func makeButton(_ symbol: String, _ label: String, action: @escaping (ReaderTranslationController) -> Void) -> UIBarButtonItem {
        let button = UIBarButtonItem(
            title: nil,
            image: UIImage(systemName: symbol),
            primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                action(self)
            }
        )
        // avec une action principale, UIKit ignore sinon l'image donnée au bouton
        button.image = UIImage(systemName: symbol)
        button.accessibilityLabel = label
        return button
    }

    init(reader: ReaderViewController, store: ReaderTemporaryPageStore) {
        self.reader = reader
        self.store = store
        super.init()
        NativeVision.warmUp()
        progressObserver = ChapterTranslator.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatus() }
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .translationDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(relayDidChange), name: .translationRelayDidChange, object: nil)
    }

    deinit {
        // lecteur fermé d'un geste : même ménage qu'avec le bouton
        Task { @MainActor in
            if Self.active == nil { TranslationCenter.shared.endSession() }
        }
    }

    private var key: String { "BulleFR.translate.\(reader?.manga.identifier.description ?? "")" }

    /// Choix gardé pour chaque série.
    private(set) var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    private var isSupported: Bool { reader?.reader is ReaderPagedViewController || reader?.reader is ReaderStripViewController || isWebtoon }

    var isTranslating: Bool { isOn && isSupported }
}

// MARK: - Vie du lecteur
extension ReaderTranslationController {
    func attach() {
        guard let reader else { return }
        Self.active = self
        status.configuration?.cornerStyle = .capsule
        status.configuration?.baseBackgroundColor = UIColor.black.withAlphaComponent(0.78)
        status.configuration?.baseForegroundColor = .white
        status.configuration?.imagePadding = 8
        status.configuration?.titleLineBreakMode = .byTruncatingTail
        status.configuration?.contentInsets = .init(top: 8, leading: 14, bottom: 8, trailing: 14)
        status.translatesAutoresizingMaskIntoConstraints = false
        status.isHidden = true
        status.addAction(UIAction { [weak self] _ in self?.statusTapped() }, for: .touchUpInside)
        reader.view.addSubview(status)
        NSLayoutConstraint.activate([
            status.centerXAnchor.constraint(equalTo: reader.view.centerXAnchor),
            status.topAnchor.constraint(equalTo: reader.view.safeAreaLayoutGuide.topAnchor, constant: 10),
            status.widthAnchor.constraint(lessThanOrEqualTo: reader.view.widthAnchor, constant: -40)
        ])
        update()
    }

    func close() {
        guard Self.active === self else { return }
        closeDialogues()
        stopFetching()
        ChapterTranslator.shared.read(nil)
        Self.active = nil
        TranslationCenter.shared.endSession()
    }

    func currentPagesDidChange(_ pages: ClosedRange<Int>) {
        let isNew = currentPages != pages
        currentPages = pages
        update()
        if isNew { NotificationCenter.default.post(name: .translationPagesDidChange, object: nil) }
    }

    /// Prépare la page affichée puis les suivantes, et met l'écran à jour.
    func update() {
        for item in [button, dialoguesButton, againButton] { item.isHidden = !isSupported }
        button.image = UIImage(systemName: isOn ? "character.bubble.fill" : "character.bubble")
        button.accessibilityLabel = isOn ? "Voir l'original" : "Traduire en français"
        dialoguesButton.image = UIImage(systemName: isShowingDialogues ? "text.bubble.fill" : "text.bubble")
        reader?.refreshBar()
        layoutPanel()
        if isTranslating, let pages = reader?.pages, !pages.isEmpty {
            let positions = Dictionary(pages.enumerated().map { ($1.translationID, $0 + 1) }, uniquingKeysWith: { first, _ in first })
            TranslationCenter.shared.reprioritize { job in
                // une page absente de la liste est une moitié de page large, ou une page du chapitre voisin
                guard let position = positions[job.id] else { return 5 }
                return self.priority(position)
            }
            let last = min(currentPages.upperBound + pagesAhead, pages.count)
            prepareChapters(pages.count)
            fetchShared(pages)
            if currentPages.lowerBound >= 1, currentPages.lowerBound <= last {
                TranslationCenter.shared.enqueue((currentPages.lowerBound...last).compactMap { position in
                    job(in: pages, at: position, priority: priority(position) ?? 5)
                })
            }
            offerVersions()
        }
        updateStatus()
    }

    /// Les pages affichées d'abord, puis la suite, puis le début du chapitre.
    private func fetchShared(_ pages: [Page]) {
        guard let chapter = reader?.chapter.key, fetching?.chapter != chapter, pages.contains(where: { $0.chapterId == chapter }) else { return }
        fetching?.task.cancel()
        let first = min(max(currentPages.lowerBound, 1), pages.count)
        let order = Array(first...pages.count) + Array(1..<first)
        let jobs = order.compactMap { job(in: pages, at: $0, priority: 5) }
        fetching = (chapter, Task { await TranslationCenter.shared.fetchShared(jobs) })
    }

    private func stopFetching() {
        fetching?.task.cancel()
        fetching = nil
    }

    /// Le chapitre en cours se traduit en entier, puis le suivant.
    private func prepareChapters(_ count: Int) {
        guard let reader else { return }
        let translator = ChapterTranslator.shared
        let next = reader.chapterToPrepare
        let current = ChapterTranslator.id(reader.manga, reader.chapter)
        translator.read(current)
        translator.keepAutomatic(Set([current] + [next].compactMap { $0.map { ChapterTranslator.id(reader.manga, $0) } }))
        if TranslationRelay.preparesCurrent { translator.prepare(reader.manga, reader.chapter, isCurrent: true) }
        // sans le chapitre entier, le suivant attend la fin de la lecture
        let isTime = TranslationRelay.preparesCurrent || currentPages.upperBound * 10 >= count * 7
        if TranslationRelay.preparesNext, isTime, let next { translator.prepare(reader.manga, next) }
    }

    private func priority(_ position: Int) -> Int? {
        if currentPages.contains(position) { return 0 }
        let distance = position - currentPages.upperBound
        if distance > 0 { return distance <= pagesAhead ? distance : nil }
        return position == currentPages.lowerBound - 1 || (isWebtoon && position == currentPages.lowerBound - 2) ? 4 : nil
    }

    private func job(in pages: [Page], at position: Int, priority: Int, again: Bool = false) -> TranslationCenter.Job? {
        guard let reader, let page = pages[safe: position - 1] else { return nil }
        return .make(
            page,
            in: pages,
            at: position,
            series: reader.manga.title,
            chapter: chapterName(page.chapterId),
            mode: reader.readingMode.translationMode,
            store: store,
            priority: priority,
            again: again
        )
    }

    private func chapterName(_ key: String) -> String {
        guard let reader else { return key }
        let chapter = reader.chapter.key == key ? reader.chapter : reader.chapterList.first { $0.key == key }
        return chapter?.translationName ?? key
    }

    /// Demande venue d'une page déjà affichée ou préchargée par Aidoku.
    func request(_ page: Page) {
        guard isTranslating, let reader else { return }
        let id = page.translationID
        if let index = reader.pages.firstIndex(where: { $0.translationID == id }) {
            guard let priority = priority(index + 1) else { return }
            TranslationCenter.shared.enqueue([job(in: reader.pages, at: index + 1, priority: priority)].compactMap { $0 })
        } else {
            // moitié de page large, ou page d'un chapitre voisin
            let neighbours = (reader.reader as? ReaderWebtoonViewController)?.pages
                .first { $0.first?.chapterId == page.chapterId }?
                .filter { $0.type == .imagePage } ?? []
            if let index = neighbours.firstIndex(where: { $0.translationID == id }) {
                TranslationCenter.shared.enqueue([job(in: neighbours, at: index + 1, priority: 5)].compactMap { $0 })
            } else {
                TranslationCenter.shared.enqueue([
                    .make(
                        page,
                        in: [],
                        at: page.index + 1,
                        series: reader.manga.title,
                        chapter: chapterName(page.chapterId),
                        mode: reader.readingMode.translationMode,
                        store: store,
                        priority: 5
                    )
                ].compactMap { $0 })
            }
        }
    }
}

// MARK: - Commandes
extension ReaderTranslationController {
    /// Appui long sur le bouton Traduire.
    func openMenu(from view: UIView) {
        guard let presenter, presenter.presentedViewController == nil else { return }
        let menu = UIHostingController(rootView: QuickTranslationMenu(
            series: reader?.manga.title ?? "",
            chapter: reader?.chapter.translationName ?? "",
            shownModel: shownModel
        ) { [weak self, weak presenter] action in
            presenter?.dismiss(animated: true) {
                switch action {
                    case .dialogues: self?.toggleDialogues()
                    case .again: self?.translateAgain()
                    case .settings: self?.openSettings()
                }
            }
        })
        if UIDevice.current.userInterfaceIdiom == .pad {
            menu.modalPresentationStyle = .popover
            menu.preferredContentSize = CGSize(width: 340, height: 480)
            menu.popoverPresentationController?.sourceView = view
            menu.popoverPresentationController?.sourceRect = view.bounds
        } else {
            menu.sheetPresentationController?.detents = [.medium(), .large()]
            menu.sheetPresentationController?.prefersGrabberVisible = true
        }
        presenter.present(menu, animated: true)
    }

    /// Traducteur de la page affichée.
    var shownModel: String? {
        guard let page = reader?.pages[safe: currentPages.lowerBound - 1] else { return nil }
        return TranslationCenter.shared.served[page.translationID]
    }

    /// Chapitre fait par plusieurs traducteurs, à l'ouverture : lequel lire ? Demandé une seule fois par chapitre.
    private func offerVersions() {
        guard let reader, isTranslating, !ChapterTranslator.isTesting, reader.viewIfLoaded?.window != nil, presenter?.presentedViewController == nil else { return }
        let series = reader.manga.title, chapter = reader.chapter.translationName
        if opened?.chapter != chapter { opened = (chapter, Date(), opened == nil) }
        guard let opened, opened.isFirst, opened.date.timeIntervalSinceNow > -20 else { return }
        let versions = ChapterVersions.shared
        let least = max(2, versions.total(series, chapter) / 3)
        let list = versions.list(series, chapter).filter { $0.count >= least }
        guard list.count > 1, versions.choice(series, chapter) == nil else { return }
        self.opened?.isFirst = false
        let alert = UIAlertController(
            title: "Chapitre déjà traduit",
            message: "Quelle traduction veux-tu lire ? Un appui long sur Traduire permet d'en changer.",
            preferredStyle: .alert
        )
        for version in list {
            alert.addAction(UIAlertAction(title: "\(TranslationRelay.name(version.id)) (\(version.count) pages)", style: .default) { _ in
                versions.choose(version.id, series, chapter)
                TranslationCenter.shared.settingsDidChange()
            })
        }
        alert.addAction(UIAlertAction(title: "La meilleure", style: .cancel))
        reader.present(alert, animated: true)
    }

    func toggle() {
        isOn.toggle()
        if !isOn {
            stopFetching()
            ChapterTranslator.shared.keepAutomatic([])
            TranslationCenter.shared.stop()
        }
        update()
        NotificationCenter.default.post(name: .translationDidChange, object: nil)
    }

    func translateAgain() {
        guard let pages = reader?.pages, !pages.isEmpty else { return }
        if !isOn { isOn = true }
        TranslationCenter.shared.enqueue(currentPages.compactMap { position in
            guard position >= 1, position <= pages.count else { return nil }
            return job(in: pages, at: position, priority: 0, again: true)
        })
        update()
    }

    /// Sur iPhone, le panneau des dialogues est déjà une fenêtre : on s'affiche par-dessus.
    private var presenter: UIViewController? { sheet ?? reader }

    func openSettings() {
        guard let reader else { return }
        TranslationSettingsView.present(from: presenter, series: reader.manga.title)
    }

    private func statusTapped() {
        guard let error = currentError else { return }
        let alert = UIAlertController(title: "Traduction interrompue", message: error.message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Réessayer", style: .default) { [weak self] _ in
            TranslationCenter.shared.retry(offline: TranslationCenter.shared.isOffline)
            self?.update()
        })
        if error.kind != "page", !TranslationCenter.shared.isOffline {
            alert.addAction(UIAlertAction(title: "Continuer hors ligne", style: .default) { [weak self] _ in
                TranslationCenter.shared.retry(offline: true)
                self?.update()
            })
        }
        alert.addAction(UIAlertAction(title: "Réglages de traduction", style: .default) { [weak self] _ in self?.openSettings() })
        alert.addAction(UIAlertAction(title: "Fermer", style: .cancel))
        presenter?.present(alert, animated: true)
    }
}

// MARK: - Dialogues de la page
extension ReaderTranslationController {
    private enum Container { case sheet, panel }

    private static let panelWidth: CGFloat = 350

    var isShowingDialogues: Bool { panel != nil || sheet != nil }

    /// Pages affichées, avec de quoi les ouvrir dans le panneau.
    var visiblePages: [(position: Int, job: TranslationCenter.Job)] {
        guard let pages = reader?.pages else { return [] }
        return currentPages.compactMap { position in
            guard
                position >= 1, position <= pages.count,
                let job = job(in: pages, at: position, priority: 0)
            else { return nil }
            return (position, job)
        }
    }

    func toggleDialogues() {
        if isShowingDialogues { return closeDialogues() }
        guard let reader, let navigation = reader.navigationController else { return }
        if !isOn { toggle() }
        let isPanel = reader.traitCollection.horizontalSizeClass == .regular
        let view = PageDialoguesView(controller: self, isPanel: isPanel) { [weak self] in self?.closeDialogues() }
        if isPanel {
            // grand écran : panneau à droite, la page se resserre à côté
            let panel = UIHostingController(rootView: view)
            panel.view.backgroundColor = .clear
            panel.view.translatesAutoresizingMaskIntoConstraints = false
            // pas de addChild : une navigation prendrait le panneau pour son écran du dessus, et viderait la barre des pages
            panel.beginAppearanceTransition(true, animated: false)
            navigation.view.addSubview(panel.view)
            NSLayoutConstraint.activate([
                panel.view.widthAnchor.constraint(equalToConstant: Self.panelWidth),
                panel.view.trailingAnchor.constraint(equalTo: navigation.view.safeAreaLayoutGuide.trailingAnchor, constant: -10),
                panel.view.topAnchor.constraint(equalTo: navigation.navigationBar.bottomAnchor, constant: 8),
                panel.view.bottomAnchor.constraint(equalTo: navigation.view.safeAreaLayoutGuide.bottomAnchor, constant: -64)
            ])
            panel.endAppearanceTransition()
            self.panel = panel
        } else {
            let sheet = UIHostingController(rootView: view)
            sheet.sheetPresentationController?.detents = [.medium(), .large()]
            sheet.sheetPresentationController?.largestUndimmedDetentIdentifier = .medium
            sheet.sheetPresentationController?.prefersGrabberVisible = true
            sheet.sheetPresentationController?.prefersScrollingExpandsWhenScrolledToEdge = false
            reader.present(sheet, animated: true)
            self.sheet = sheet
        }
        update()
    }

    func closeDialogues() {
        closeDialogues(only: .panel)
        closeDialogues(only: .sheet)
    }

    private func closeDialogues(only container: Container) {
        switch container {
            case .panel:
                guard let panel else { return }
                self.panel = nil
                panel.beginAppearanceTransition(false, animated: false)
                panel.view.removeFromSuperview()
                panel.endAppearanceTransition()
            case .sheet:
                guard let sheet else { return }
                self.sheet = nil
                sheet.dismiss(animated: true)
        }
        update()
    }

    private func layoutPanel() {
        guard let reader, let page = reader.reader?.view, page.superview === reader.view else { return }
        var frame = reader.view.bounds
        if panel != nil { frame.size.width = max(320, frame.width - Self.panelWidth - 20) }
        guard page.frame != frame else { return }
        if let webtoon = reader.reader as? ReaderWebtoonViewController {
            webtoon.resize { page.frame = frame }
        } else {
            page.frame = frame
            page.setNeedsLayout()
        }
    }
}

// MARK: - Message d'avancement
extension ReaderTranslationController {
    @objc private func changed(_ notification: Notification) {
        if notification.object == nil {
            // réglages modifiés ou nouvel essai : la file repart
            if Self.active === self { update() }
        } else {
            updateStatus()
        }
    }

    /// Un autre traducteur a pris la suite : on le dit, sans arrêter la lecture.
    @objc private func relayDidChange() {
        guard Self.active === self, let relay = TranslationCenter.shared.relay else { return }
        notice = "Relais : " + TranslationRelay.name(relay)
        updateStatus()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            self?.notice = nil
            self?.updateStatus()
        }
    }

    private var currentStates: [TranslationCenter.State] {
        guard let pages = reader?.pages else { return [] }
        return currentPages.compactMap { position in
            guard position >= 1, position <= pages.count else { return nil }
            return TranslationCenter.shared.state(of: pages[position - 1].translationID)
        }
    }

    private var currentError: TranslationError? {
        for case .failed(let error) in currentStates { return error }
        return nil
    }

    var statusText: String? { status.isHidden ? nil : status.configuration?.title }

    private func shortName(_ chapter: AidokuRunner.Chapter) -> String {
        if let number = chapter.chapterNumber { return "chapitre " + String(format: "%g", number) }
        if let number = chapter.volumeNumber { return "tome " + String(format: "%g", number) }
        return "« " + chapter.formattedTitle() + " »"
    }

    /// Une page affichée arrive du PC, déjà traduite.
    private var isArriving: Bool {
        guard let pages = reader?.pages else { return false }
        return currentPages.contains { position in
            pages[safe: position - 1].map { TranslationCenter.shared.arriving.contains($0.translationID) } ?? false
        }
    }

    /// « Traduction du chapitre 5 : 12/45 », puis l'avancement du suivant.
    private var progressText: String? {
        guard isTranslating, let reader else { return nil }
        let pages = reader.pages.filter { $0.type == .imagePage && !$0.isTextPage }
        guard !pages.isEmpty else { return nil }
        let translator = ChapterTranslator.shared
        let id = ChapterTranslator.id(reader.manga, reader.chapter)
        let seen = Set(pages.map(\.translationID)).filter {
            switch TranslationCenter.shared.state(of: $0) {
                case .translated, .empty: true
                default: false
            }
        }.count
        let total = max(translator.item(id)?.total ?? 0, pages.count)
        let done = min(max(seen, translator.item(id)?.done ?? 0), total)
        guard translator.isReady(id) || done == total else { return "Traduction, \(shortName(reader.chapter)) : \(done)/\(total)" }
        let name = shortName(reader.chapter)
        let ready: String = name.prefix(1).uppercased() + name.dropFirst() + " traduit"
        guard let nextChapter = reader.chapterToPrepare else { return ready }
        let next = ChapterTranslator.id(reader.manga, nextChapter)
        if let item = translator.item(next) {
            return ready + " · \(shortName(nextChapter)) : " + (item.total == 0 ? "début" : "\(item.done)/\(item.total)")
        }
        return translator.finished[next] == nil ? ready : ready + " · \(shortName(nextChapter)) prêt"
    }

    func updateStatus() {
        let isBusy = currentStates.contains {
            switch $0 {
                case .waiting, .running: true
                default: false
            }
        }
        let progress = progressText
        // barres cachées, le suivi ne reste affiché qu'à la fin du chapitre
        let showsProgress = progress != nil && reader.map { $0.bottomBar.alpha > 0 || currentPages.upperBound >= $0.pages.count } == true
        guard isTranslating, currentError != nil || isBusy || notice != nil || showsProgress else {
            status.isHidden = true
            return
        }
        let text = currentError == nil ? notice ?? (isArriving ? "Récupération depuis ton PC…" : showsProgress ? progress : nil) ?? "Traduction…" : "Traduction interrompue, touche ici"
        status.configuration?.showsActivityIndicator = currentError == nil && isBusy
        status.configuration?.image = currentError == nil ? nil : UIImage(systemName: "exclamationmark.triangle.fill")
        status.configuration?.attributedTitle = AttributedString(
            text,
            attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 14, weight: .medium)])
        )
        status.isUserInteractionEnabled = currentError != nil
        status.isHidden = false
    }
}
