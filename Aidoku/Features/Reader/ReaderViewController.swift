//
//  ReaderViewController.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 8/14/22.
//

import AidokuRunner
import SafariServices
import SwiftUI
import UIKit

class ReaderViewController: BaseObservingViewController {
    enum Reader {
        case paged
        case scroll
        case strip
        case text
    }

    let source: AidokuRunner.Source?
    let manga: AidokuRunner.Manga
    var chapter: AidokuRunner.Chapter
    var pages: [Page] = []
    var readingMode: ReadingMode = .rtl
    var defaultReadingMode: ReadingMode?
    private var tapZone: TapZone?
    private let temporaryPageStore = ReaderTemporaryPageStore()

    private(set) var chapterList: [AidokuRunner.Chapter]
    private var chaptersToMark: [AidokuRunner.Chapter] = []
    private var chaptersToRemoveDownload: [AidokuRunner.Chapter] = [] {
        didSet {
            // ensure chapters queued for deletion are persistent, in case of app termination
            if chaptersToRemoveDownload.isEmpty {
                UserDefaults.standard.removeObject(forKey: "Data.chaptersToBeDeleted")
            } else {
                let data = try? JSONEncoder().encode(chaptersToRemoveDownload.map {
                    ChapterIdentifier(sourceKey: manga.sourceKey, mangaKey: manga.key, chapterKey: $0.key)
                })
                UserDefaults.standard.set(data, forKey: "Data.chaptersToBeDeleted")
            }
        }
    }
    private var forceStartPage: Int?
    private(set) var currentPage = 1
    private var currentPosition: Double?
    private var sessionReadPages: Set<Int> = []
    private var sessionStartDate: Date?
    private var sessionLastInteraction: Date?

    weak var reader: ReaderReaderDelegate?

    private(set) lazy var translationController = ReaderTranslationController(reader: self, store: temporaryPageStore)

    // Dictionary popup state
    private lazy var dictionaryCoordinator = ReaderDictionaryCoordinator(owner: self)
    private var _dictionaryLongPressSelection: Any?
    @available(iOS 18.0, *)
    private var dictionaryLongPressSelection: TextRecognizer.Result? {
        get { _dictionaryLongPressSelection as? TextRecognizer.Result }
        set { _dictionaryLongPressSelection = newValue }
    }
    private var isDictionaryOCRActiveForCurrentChapter: Bool {
        AppSettings.dictionary.isOCREnabled(language: chapter.language ?? source?.languages.first)
    }
    private var isDictionarySingleTapLookupActiveForCurrentChapter: Bool {
        AppSettings.dictionary.lookupGesture.get() == .singleTap && isDictionaryOCRActiveForCurrentChapter
    }
    private var isDictionaryLongPressLookupActiveForCurrentChapter: Bool {
        AppSettings.dictionary.lookupGesture.get() == .longPress && isDictionaryOCRActiveForCurrentChapter
    }

    // Yomibulle
    private let filter = ReaderFilter()
    private let verticalSlider = ReaderVerticalSlider()
    private var shownLayout: ReaderBar.Layout?
    private var toolItems: [ReaderTool: UIBarButtonItem] = [:]
    private(set) lazy var bottomBar = ReaderBottomBar(slider: toolbarView)
    private var bottomBarHeight: NSLayoutConstraint?
    private lazy var titleButton: UIButton = {
        var configuration: UIButton.Configuration
        if #available(iOS 26.0, *) {
            configuration = .glass()
        } else {
            configuration = .gray()
        }
        configuration.cornerStyle = .capsule
        configuration.baseForegroundColor = .label
        configuration.image = UIImage(systemName: "chevron.down")
        configuration.imagePlacement = .trailing
        configuration.imagePadding = 8
        configuration.preferredSymbolConfigurationForImage = .init(pointSize: 10, weight: .semibold)
        configuration.contentInsets = .init(top: 11, leading: 18, bottom: 11, trailing: 14)
        configuration.titleLineBreakMode = .byTruncatingTail
        let button = UIButton(configuration: configuration)
        button.addTarget(self, action: #selector(openChapterList), for: .touchUpInside)
        button.accessibilityHint = "Ouvre la liste des chapitres"
        return button
    }()
    /// Pages qui se tournent toutes seules.
    private var pageTimer: Timer?
    private var stopTimer: Timer?
    /// Chapitres déjà lus à l'ouverture, pour pouvoir les sauter.
    private var readChapters: Set<String> = []

    private lazy var activityIndicator = UIActivityIndicatorView(style: .medium)
    private lazy var toolbarView = ReaderToolbarView()

    private var squeezeTimer: Timer?
    private var longSqueezeTimer: Timer?
    private var squeezeStartTime: Date?
    private let doubleSqueezeInterval: TimeInterval = 0.3
    private let longSqueezeThreshold: TimeInterval = 0.5

    private lazy var autoScrollButton: UIButton = {
        var configuration = UIButton.Configuration.filled()
        if #available(iOS 26.0, *) {
            configuration = .glass()
        } else {
            configuration = .filled()
            configuration.baseBackgroundColor = .secondarySystemBackground
            configuration.baseForegroundColor = .label
        }
        configuration.cornerStyle = .capsule
        configuration.image = UIImage(systemName: "play.fill")
        configuration.contentInsets = .init(top: 10, leading: 10, bottom: 10, trailing: 10)

        let button = UIButton(configuration: configuration)
        button.addTarget(self, action: #selector(toggleAutoScroll), for: .touchUpInside)
        button.addTarget(self, action: #selector(autoScrollButtonTouchDown), for: .touchDown)
        button.addTarget(
            self,
            action: #selector(autoScrollButtonTouchEnded),
            for: [.touchUpInside, .touchUpOutside, .touchCancel]
        )
        button.translatesAutoresizingMaskIntoConstraints = false
        button.isHidden = true
        return button
    }()
    private var isInteractingWithAutoScrollButton = false
    private lazy var autoScrollButtonLeadingConstraint =
        autoScrollButton.leadingAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.leadingAnchor,
            constant: 16
        )
    private lazy var autoScrollButtonTrailingConstraint =
        autoScrollButton.trailingAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.trailingAnchor,
            constant: -16
        )

    private lazy var descriptionButtonController: UIHostingController<ReaderPageDescriptionButtonView> = {
        let buttonView = ReaderPageDescriptionButtonView(source: source, pages: [])
        let hostingController = UIHostingController(rootView: buttonView)
        hostingController.view.backgroundColor = .clear
        hostingController.view.alpha = 0
        hostingController.view.isHidden = true
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false
        return hostingController
    }()
    private lazy var descriptionTrailingConstraint =
        descriptionButtonController.view.trailingAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.trailingAnchor,
            constant: -16
        )
    private lazy var descriptionTrailingToAutoScrollConstraint =
        descriptionButtonController.view.trailingAnchor.constraint(
            equalTo: autoScrollButton.leadingAnchor,
            constant: -16
        )

    private var barToggleTapGesture: UITapGestureRecognizer?
    private var barToggleSecondaryTapGesture: UITapGestureRecognizer?
    private var barDismissNavigationBarTapGesture: UITapGestureRecognizer?
    private var dictionaryLongPressGesture: UILongPressGestureRecognizer?

    var statusBarHidden = false

    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
        UIStatusBarAnimation.fade
    }
    override var preferredStatusBarStyle: UIStatusBarStyle {
        // l'heure reste lisible sur un fond noir, même avec l'app en clair
        guard reader is ReaderPagedViewController || reader is ReaderWebtoonViewController || reader is ReaderStripViewController else { return .default }
        var white: CGFloat = 0
        ReaderComfort.pageColor.resolvedColor(with: traitCollection).getWhite(&white, alpha: nil)
        return white < 0.5 ? .lightContent : .darkContent
    }
    override var prefersStatusBarHidden: Bool {
        statusBarHidden
    }
    override var prefersHomeIndicatorAutoHidden: Bool {
        statusBarHidden
    }

    init(
        source: AidokuRunner.Source?,
        manga: AidokuRunner.Manga,
        chapter: AidokuRunner.Chapter,
        startPage: Int? = nil
    ) {
        self.source = source
        self.manga = manga
        self.chapter = chapter
        self.chapterList = manga.chapters ?? []
        self.chaptersToMark = [chapter]
        self.defaultReadingMode = switch manga.viewer {
            case .rightToLeft: .rtl
            case .leftToRight: .ltr
            case .vertical: .vertical
            case .webtoon: .webtoon
            case .unknown: .none
        }
        self.forceStartPage = startPage
        super.init()
    }

    deinit {
        Task { [temporaryPageStore] in
            await temporaryPageStore.removeAll()
        }
    }

    override func configure() {
        node.backgroundColor = ReaderComfort.pageColor
        navigationController?.navigationBar.prefersLargeTitles = false

        // en haut : retour, chapitre, et le reste dans un menu
        let back = UIBarButtonItem(image: UIImage(systemName: "chevron.left"), style: .plain, target: self, action: #selector(close))
        back.accessibilityLabel = "Fermer le lecteur"
        navigationItem.leftBarButtonItems = [back]
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in completion(self?.moreMenu() ?? []) }
        ]))
        more.accessibilityLabel = "Autres actions"
        navigationItem.rightBarButtonItems = [more]
        bottomBar.source = { [weak self] in self?.item(for: $0) ?? UIBarButtonItem() }
        bottomBar.openTranslationMenu = { [weak self] in self?.translationController.openMenu(from: $0) }

        // fix navbar being clear
        let navigationBarAppearance = UINavigationBarAppearance()
        navigationBarAppearance.configureWithDefaultBackground()
        navigationController?.navigationBar.standardAppearance = navigationBarAppearance
        navigationController?.navigationBar.compactAppearance = navigationBarAppearance
        navigationController?.navigationBar.scrollEdgeAppearance = navigationBarAppearance

        loadNavbarTitle()

        // barre d'avancement
        toolbarView.sliderView.addTarget(self, action: #selector(sliderMoved(_:)), for: .valueChanged)
        toolbarView.sliderView.addTarget(self, action: #selector(sliderStopped(_:)), for: .editingDidEnd)
        add(child: descriptionButtonController)
        filter.install(in: view, below: descriptionButtonController.view)
        verticalSlider.isHidden = true
        verticalSlider.translatesAutoresizingMaskIntoConstraints = false
        verticalSlider.addTarget(self, action: #selector(verticalSliderMoved), for: .valueChanged)
        verticalSlider.addTarget(self, action: #selector(verticalSliderStopped), for: .editingDidEnd)
        view.addSubview(verticalSlider)
        Task { [weak self, id = manga.identifier] in
            let history = await CoreDataManager.shared.getReadingHistory(mangaId: id)
            self?.readChapters = Set(history.filter { $0.value.page == -1 }.keys)
        }
        view.addSubview(autoScrollButton)

        navigationController?.isToolbarHidden = true
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomBar)
        updateButtons()

        // loading indicator
        activityIndicator.startAnimating()
        activityIndicator.hidesWhenStopped = true
        activityIndicator.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(activityIndicator)

        // initialize dictionary engine
        if
            #available(iOS 18.0, *),
            AppSettings.dictionary.enable.get()
                {
            DictionaryManager.shared.rebuildLookupQuery()
        }
        configureDictionaryLookupGesture()
        configureDictionaryOverlayInteractionMode()

        // bar toggle tap gesture
        configureBarToggleTapGestures()

        // page offset tap gesture
        let pageOffsetGesture = UITapGestureRecognizer(target: self, action: #selector(toggleOffset))
        pageOffsetGesture.numberOfTouchesRequired = 2
        pageOffsetGesture.numberOfTapsRequired = 2
        view.addGestureRecognizer(pageOffsetGesture)

        // set reader
        let readingModeKey = "Reader.readingMode.\(manga.identifier)"
        UserDefaults.standard.register(defaults: [readingModeKey: "default"])
        setReadingMode(UserDefaults.standard.string(forKey: readingModeKey))

        // set up apple pencil squeeze handler
        if #available(iOS 17.5, *) {
            let pencilInteraction = UIPencilInteraction(delegate: self)
            view.addInteraction(pencilInteraction)
        }

        translationController.attach()

        // load current tap zone
        updateTapZone()

        // load chapter list
        loadCurrentChapter()
    }

    override func constrain() {
        // sous la zone sûre, que la barre agrandit de sa hauteur
        let wide = bottomBar.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -24)
        wide.priority = .defaultHigh
        let height = bottomBar.heightAnchor.constraint(equalToConstant: bottomBar.height)
        bottomBarHeight = height
        NSLayoutConstraint.activate([
            wide, height,
            bottomBar.widthAnchor.constraint(lessThanOrEqualToConstant: UIDevice.current.userInterfaceIdiom == .pad ? 720 : 560),
            bottomBar.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            bottomBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: 6)
        ])

        NSLayoutConstraint.activate([
            activityIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor),

            descriptionButtonController.view.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            autoScrollButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            verticalSlider.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -4),
            verticalSlider.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            verticalSlider.widthAnchor.constraint(equalToConstant: 44),
            verticalSlider.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.5)
        ])

        updateAutoScrollButton()
    }

    override func observe() {
        addObserver(forName: "Reader.backgroundColor") { [weak self] _ in
            self?.node.backgroundColor = ReaderComfort.pageColor
        }
        addObserver(forName: "Reader.cropBorders") { [weak self] _ in
            self?.updateChapterButtons()
        }
        addObserver(forName: ReaderComfort.didChange) { [weak self] _ in
            self?.comfortDidChange()
        }
        addObserver(forName: .chapterBookmarksDidChange) { [weak self] _ in
            self?.updateChapterButtons()
        }
        addObserver(forName: .readerShowingBars) { [weak self] _ in
            self?.updateVerticalSlider()
        }
        addObserver(forName: .readerHidingBars) { [weak self] _ in
            self?.updateVerticalSlider()
        }
        addObserver(forName: "Reader.readingMode.\(manga.identifier)") { [weak self] _ in
            guard let self else { return }
            self.setReadingMode(UserDefaults.standard.string(forKey: "Reader.readingMode.\(self.manga.identifier)"))
            self.reader?.setChapter(self.chapter, startPage: self.currentPage)
            // if the tap zone is auto, it will changed based on the current reader
            self.updateTapZone()
        }
        addObserver(forName: "Reader.disableDoubleTap") { [weak self] _ in
            self?.configureBarToggleTapGestures()
        }
        addObserver(forName: "Reader.autoScroll") { [weak self] _ in
            self?.updateAutoScrollButton()
        }
        addObserver(forName: .readerTapZones) { [weak self] _ in
            self?.updateTapZone()
        }
        let reloadBlock: (Notification) -> Void = { [weak self] _ in
            guard let self else { return }
            self.reader?.setChapter(self.chapter, startPage: self.currentPage)
        }
        // reload pages when processors change
        addObserver(forName: "Reader.downsampleImages", using: reloadBlock)
        addObserver(forName: "Reader.upscaleImages", using: reloadBlock)
        addObserver(forName: AppSettings.reader.upscaleQuality.key, using: reloadBlock)
        addObserver(forName: "Reader.cropBorders", using: reloadBlock)
        addObserver(forName: "Reader.liveText", using: reloadBlock)
        addObserver(forName: AppSettings.dictionary.overlayPadding.key, using: reloadBlock)
        addObserver(forName: AppSettings.dictionary.overlayTextScaleMultiplier.key, using: reloadBlock)
        let dictionaryReloadBlock: (Notification) -> Void = { [weak self] _ in
            guard let self else { return }
            self.configureBarToggleTapGestures()
            self.configureDictionaryLookupGesture()
            self.configureDictionaryOverlayInteractionMode()
            self.reader?.setChapter(self.chapter, startPage: self.currentPage)
        }
        for key in [
            AppSettings.dictionary.enable.key,
            AppSettings.dictionary.lookupGesture.key,
            AppSettings.dictionary.textOverlayMode.key,
            AppSettings.dictionary.restrictOCRLanguages.key,
            AppSettings.dictionary.restrictedOCRLanguages.key
        ] {
            addObserver(forName: key, using: dictionaryReloadBlock)
        }
        addObserver(forName: .dictionaryDictionariesChanged, using: dictionaryReloadBlock)
        // Switch text reader style (paged <-> scroll) without restart
        addObserver(forName: "Reader.textReaderStyle") { [weak self] _ in
            guard let self else { return }
            // Only switch if we're currently in a text reader
            if self.reader is ReaderTextViewController || self.reader is ReaderPagedTextViewController {
                // Save current position before switching so the new reader can restore it
                Task {
                    await self.updateReadPosition()
                    await MainActor.run {
                        self.setReader(.text)
                        self.reader?.setChapter(self.chapter, startPage: self.currentPage)
                        self.updateTapZone()
                    }
                }
            }
        }
        addObserver(forName: ReaderTextTheme.changeNotification) { [weak self] _ in
            self?.updateTextThemeOverride()
        }
        addObserver(forName: UIScene.willDeactivateNotification) { [weak self] _ in
            guard let self else { return }
            Task {
                await self.updateReadPosition()
            }

            if #available(iOS 26.0, *) {
                statusBarHidden = false
            }
        }
        addObserver(forName: UIScene.didActivateNotification) { [weak self] _ in
            guard let self else { return }
            if self.sessionStartDate == nil {
                self.sessionReadPages = [self.currentPage]
                self.sessionStartDate = Date.now
                self.sessionLastInteraction = nil
            }
        }
        if #available(iOS 26.0, *) {
            addObserver(forName: UIScene.willEnterForegroundNotification) { [weak self] _ in
                if self?.bottomBar.alpha == 0 {
                    self?.hideBars()
                }
            }
        }
        addObserver(forName: "Reader.autoScroll") { [weak self] _ in
            self?.updateAutoScrollButton()
        }
        addObserver(forName: AppSettings.reader.autoScrollPosition.key) { [weak self] _ in
            guard let self else { return }
            self.updateAutoScrollButtonPosition(visible: self.showsAutoScroll, animated: true)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        ReaderComfort.readerDidOpen()

        sessionReadPages = [self.currentPage]
        sessionStartDate = Date.now
        sessionLastInteraction = nil

        if bottomBar.alpha == 0 {
            hideBars()
        } else {
            updateBarInsets()
        }

        disableSwipeGestures()
        configureNavigationBarDismissTapGesture(enabled: isDictionarySingleTapLookupActiveForCurrentChapter)

        // resume auto scroll if it was paused when presenting a sheet
        if let reader = reader as? ReaderWebtoonViewController {
            reader.resumeAutoScroll()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)

        (reader as? ReaderWebtoonViewController)?.stopAutoScroll()
        stopPageTimer()

        if !chaptersToRemoveDownload.isEmpty {
            Task {
                await DownloadManager.shared.delete(chapters: chaptersToRemoveDownload.map {
                    .init(sourceKey: manga.sourceKey, mangaKey: manga.key, chapterKey: $0.key)
                })
                chaptersToRemoveDownload = []
            }
        }

        guard currentPage >= 1 else { return }
        Task {
            await updateReadPosition()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        ReaderComfort.readerDidClose()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)

        coordinator.animate(alongsideTransition: nil) { _ in self.updateBarInsets() }
    }
}

extension ReaderViewController {
    func disableSwipeGestures() {
        let isVerticalReader = reader is ReaderWebtoonViewController || readingMode == .vertical

        // the view with the target gesture recognizers changes based on if it was presented from uikit or swiftui
        let gestureRecognizers = (parent?.view.gestureRecognizers ?? []) + (parent?.view.superview?.superview?.gestureRecognizers ?? [])

        for recognizer in gestureRecognizers {
            switch String(describing: type(of: recognizer)) {
                case "_UIParallaxTransitionPanGestureRecognizer": // swipe edge gesture
                    recognizer.isEnabled = isVerticalReader

                case "_UIContentSwipeDismissGestureRecognizer": // swipe down gesture
                    recognizer.isEnabled = !isVerticalReader
                    recognizer.delegate = self // ensure gesture only activates on swipe down, not swipe right

//                case "_UITransformGestureRecognizer": // pinch gesture
//                    recognizer.isEnabled = true

                default:
                    break
            }
        }
    }

    func updateReadPosition(
        currentPage: Int? = nil,
        totalPages: Int? = nil,
        chapter: AidokuRunner.Chapter? = nil
    ) async {
        let effectiveTotalPages = totalPages ?? toolbarView.totalPages ?? 0
        let effectiveCurrentPage = currentPage ?? self.currentPage

        guard
            !AppSettings.general.incognitoMode.get(),
            effectiveTotalPages > 0 // ensure chapter pages are loaded
        else {
            return
        }

        let currentPage = effectiveCurrentPage
        let chapter = chapter ?? self.chapter

        let chapterId = ChapterIdentifier(sourceKey: manga.sourceKey, mangaKey: manga.key, chapterKey: chapter.key)
        let (completed, progress) = await CoreDataManager.shared.container.performBackgroundTask { @Sendable context in
            CoreDataManager.shared.getProgress(
                chapterId: chapterId,
                context: context
            )
        }
        let hasHistory = completed || progress != nil

        // don't add history if there is none and we're at the first page
        if currentPage == 1 && !hasHistory {
            return
        }

        await HistoryManager.shared.setProgress(
            chapterId: chapterId,
            chapter: chapter,
            progress: currentPage,
            totalPages: totalPages,
            scrollPosition: currentPosition,
            completed: completed
        )
        await saveReadingSession(chapter: chapter)
    }

    private func saveReadingSession(chapter: AidokuRunner.Chapter? = nil) async {
        guard let sessionStartDate else { return }
        let pagesRead = sessionReadPages.count
        if pagesRead > 0 && sessionLastInteraction != nil {
            let chapter = chapter ?? self.chapter
            await HistoryManager.shared.addSession(
                chapterId: .init(sourceKey: manga.sourceKey, mangaKey: manga.key, chapterKey: chapter.key),
                data: .init(startDate: sessionStartDate, endDate: .now, pagesRead: pagesRead)
            )
        }
        self.sessionStartDate = nil
    }

    func loadChapterList() async {
        let updatedManga = try? await source?.getMangaUpdate(
            manga: manga,
            needsDetails: false,
            needsChapters: true
        )
        chapterList = updatedManga?.chapters ?? []
    }

    func loadCurrentChapter() {
        if chapterList.isEmpty {
            Task {
                await loadChapterList()
            }
        }

        if let forceStartPage {
            currentPage = forceStartPage
            self.forceStartPage = nil
        } else {
            let (completed, startPage) = CoreDataManager.shared.getProgress(
                chapterId: .init(
                    sourceKey: manga.sourceKey,
                    mangaKey: manga.key,
                    chapterKey: chapter.key
                )
            )
            if !completed, let startPage {
                currentPage = startPage
            } else {
                currentPage = -1
            }
        }
        reader?.setChapter(chapter, startPage: currentPage)
        AutomaticDownloads.whileReading(chapter, in: chapterList, of: manga)
    }

    func loadNavbarTitle() {
        let volume: String? =
            if chapter.chapterNumber != nil, let volumeNum = chapter.volumeNumber {
                String(format: NSLocalizedString("VOLUME_X"), volumeNum)
            } else {
                nil
            }

        let title =
            if let chapterNum = chapter.chapterNumber {
                String(format: NSLocalizedString("CHAPTER_X"), chapterNum)
            } else if let volumeNum = chapter.volumeNumber {
                String(format: NSLocalizedString("VOLUME_X"), volumeNum)
            } else {
                chapter.title ?? ""
            }

        titleButton.configuration?.attributedTitle = AttributedString(
            [volume, title].compactMap { $0 }.joined(separator: " · "),
            attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15, weight: .semibold)])
        )
        let size = titleButton.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        titleButton.frame.size = CGSize(width: min(size.width, UIDevice.current.userInterfaceIdiom == .pad ? 420 : 210), height: 44)
        navigationItem.titleView = titleButton
        // re-apply theme title colors, since setTitle recreates the title view
        updateTextThemeOverride()
    }

    func showLoadFailAlert() {
        let alert = UIAlertController(
            title: NSLocalizedString("FAILED_CHAPTER_LOAD"),
            message: NSLocalizedString("FAILED_CHAPTER_LOAD_INFO"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: NSLocalizedString("OK"), style: .cancel))
        present(alert, animated: true)
    }

    /// Panneau des réglages les plus utiles. Un roman garde la page complète.
    @objc func openReaderPanel() {
        guard !(reader is ReaderTextViewController), !(reader is ReaderPagedTextViewController) else { return openReaderSettings() }
        (reader as? ReaderWebtoonViewController)?.stopAutoScroll()
        let panel = UIHostingController(rootView: ReaderPanelView(
            manga: manga,
            isWebtoon: reader is ReaderWebtoonViewController,
            isStrip: reader is ReaderStripViewController
        ) { [weak self] in
            self?.dismiss(animated: true) { self?.openReaderSettings() }
        })
        panel.view.backgroundColor = .secondarySystemBackground
        panel.sheetPresentationController?.detents = [.medium(), .large()]
        panel.sheetPresentationController?.prefersGrabberVisible = true
        present(panel, animated: true)
    }

    @objc func openReaderSettings() {
        (reader as? ReaderWebtoonViewController)?.stopAutoScroll()

        let currentReader: Reader
        switch reader {
            case is ReaderTextViewController, is ReaderPagedTextViewController:
                currentReader = .text
            case is ReaderPagedViewController:
                currentReader = .paged
            case is ReaderWebtoonViewController:
                currentReader = .scroll
            default:
                currentReader = .paged
        }
        let vc = UIHostingController(
            rootView: ReaderSettingsView(
                mangaId: manga.identifier,
                reader: currentReader,
                chapterLanguage: chapter.language ?? source?.languages.first
            )
        )
        if currentReader == .text {
            vc.overrideUserInterfaceStyle = ReaderTextTheme.getInterfaceStyleOverride()
        }
        present(vc, animated: true)
    }

    @objc func openWebView() {
        guard let url = chapter.url, url.scheme == "http" || url.scheme == "https" else { return }
        (reader as? ReaderWebtoonViewController)?.stopAutoScroll()
        present(SFSafariViewController(url: url), animated: true)
    }

    @objc func openChapterList() {
        (reader as? ReaderWebtoonViewController)?.stopAutoScroll()

        var view = ReaderChapterListView(
            chapterList: chapterList,
            chapter: chapter,
            manga: manga.identifier
        )
        view.chapterSet = { [weak self] chapter in
            guard let self else { return }
            if chapter != self.chapter {
                self.setChapter(chapter)
                self.loadCurrentChapter()
            }
        }
        present(UIHostingController(rootView: view), animated: true)
    }

    @objc func close() {
        translationController.close()
        CloudSync.shared.readerDidClose()
        Task {
            await temporaryPageStore.removeAll()
        }
        dismiss(animated: true)
    }

    @objc func sliderMoved(_ sender: ReaderSliderView) {
        reader?.sliderMoved(value: sender.currentValue)
    }
    @objc func sliderStopped(_ sender: ReaderSliderView) {
        reader?.sliderStopped(value: sender.currentValue)
    }
}

// MARK: - Yomibulle
extension ReaderViewController {
    private func item(for tool: ReaderTool) -> UIBarButtonItem {
        switch tool {
            case .translate: return translationController.button
            case .dialogues: return translationController.dialoguesButton
            case .again: return translationController.againButton
            case .translation: return translationController.settingsButton
            default: break
        }
        if let item = toolItems[tool] { return item }
        let item = UIBarButtonItem(primaryAction: UIAction { [weak self] _ in self?.run(tool) })
        item.image = UIImage(systemName: tool.symbol)
        item.accessibilityLabel = tool.title
        toolItems[tool] = item
        return item
    }

    private var isPagedReader: Bool { reader is ReaderPagedViewController }
    /// La flèche de gauche avance.
    private var turnsLeft: Bool { readingMode.isLeftward && (isPagedReader || reader is ReaderStripViewController) }

    private func run(_ tool: ReaderTool) {
        let isWebtoon = reader is ReaderWebtoonViewController
        switch tool {
            case .bookmark: toggleBookmark()
            case .chapters: openChapterList()
            // la flèche de gauche avance dans un manga
            case .previous: turnsLeft ? nextChapter() : previousChapter()
            case .next: turnsLeft ? previousChapter() : nextChapter()
            case .settings: openReaderPanel()
            case .mode: ReaderChoices.mode(manga)
            case .layout: ReaderChoices.layout(manga)
            case .zones: ReaderChoices.zones(isWebtoon: isWebtoon)
            case .crop: ReaderPreference.set(!UserDefaults.standard.bool(forKey: "Reader.cropBorders"), "Reader.cropBorders")
            case .autoScroll: toggleAutoScroll()
            case .light: openLight()
            case .web: openWebView()
            case .translate, .dialogues, .again, .translation: break
        }
        updateChapterButtons()
    }

    private func moreMenu() -> [UIMenuElement] {
        func action(_ tool: ReaderTool, title: String? = nil) -> UIAction {
            UIAction(title: title ?? tool.title, image: item(for: tool).image ?? UIImage(systemName: tool.symbol)) { [weak self] _ in self?.run(tool) }
        }
        let isMarked = ChapterBookmarks.shared.contains(chapterIdentifier)
        var first = [action(.chapters), action(.bookmark, title: isMarked ? "Retirer le marque-page" : nil), action(.light)]
        if chapter.url != nil { first.append(action(.web)) }
        return [
            UIMenu(options: .displayInline, children: first),
            UIMenu(options: .displayInline, children: [
                UIAction(title: "Barre d'outils", image: UIImage(systemName: "dock.rectangle")) { [weak self] _ in self?.openBarSettings() },
                action(.settings)
            ])
        ]
    }

    private func openBarSettings() {
        (reader as? ReaderWebtoonViewController)?.stopAutoScroll()
        let view = NavigationStack {
            ReaderBarSettingsView().toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("OK") { [weak self] in self?.dismiss(animated: true) } }
            }
        }
        present(UIHostingController(rootView: view), animated: true)
    }

    func refreshBar() { bottomBar.refresh() }

    private func updateButtons() {
        let layout = ReaderBar.layout
        // la traduction regroupée ou non change aussi le menu du bouton
        guard layout != shownLayout else { return refreshBar() }
        shownLayout = layout
        bottomBar.build(layout)
        bottomBarHeight?.constant = bottomBar.height
        updateChapterButtons()
        updateBarInsets()
    }

    /// La barre agrandit la zone sûre : les boutons flottants et les messages restent au-dessus.
    private func updateBarInsets() {
        let margin: CGFloat = (view.window?.safeAreaInsets.bottom ?? 0) < 1 ? 8 : 0
        let bottom = bottomBar.alpha > 0 ? bottomBar.height + 6 + margin : 0
        if additionalSafeAreaInsets.bottom != bottom { additionalSafeAreaInsets.bottom = bottom }
    }

    private func updateChapterButtons() {
        item(for: .web).isEnabled = chapter.url != nil
        let isMarked = ChapterBookmarks.shared.contains(chapterIdentifier)
        item(for: .bookmark).image = UIImage(systemName: isMarked ? "bookmark.fill" : "bookmark")
        item(for: .bookmark).accessibilityLabel = isMarked ? "Retirer le marque-page" : "Marque-page"
        item(for: .previous).accessibilityLabel = turnsLeft ? "Chapitre suivant" : "Chapitre précédent"
        item(for: .next).accessibilityLabel = turnsLeft ? "Chapitre précédent" : "Chapitre suivant"
        item(for: .layout).isHidden = !isPagedReader
        item(for: .crop).image = UIImage(systemName: UserDefaults.standard.bool(forKey: "Reader.cropBorders") ? "crop.rotate" : "crop")
        item(for: .autoScroll).image = UIImage(systemName: isScrollingAlone ? "pause.circle" : "play.circle")
        refreshBar()
    }

    private var chapterIdentifier: ChapterIdentifier {
        .init(sourceKey: manga.sourceKey, mangaKey: manga.key, chapterKey: chapter.key)
    }

    private func toggleBookmark() { ChapterBookmarks.shared.toggle(chapterIdentifier) }

    private func openLight() {
        (reader as? ReaderWebtoonViewController)?.stopAutoScroll()
        present(UIHostingController(rootView: ReaderFilterSheet()), animated: true)
    }

    private func comfortDidChange() {
        filter.update()
        ReaderComfort.updateScreen()
        updateButtons()
        updateTapZone()
        updateVerticalSlider()
        // format selon les tags activé ou coupé
        let mode = readingMode
        let key = "Reader.readingMode.\(manga.identifier)"
        let own = UserDefaults.standard.string(forKey: key)
        guard own == nil || own == "default" || own == "auto" else { return }
        setReadingMode(own)
        if readingMode != mode { reader?.setChapter(chapter, startPage: currentPage) }
    }

    private func updateVerticalSlider() {
        let isShown = reader is ReaderWebtoonViewController && !statusBarHidden && ReaderComfort.isOn(ReaderComfort.sliderKey)
        guard verticalSlider.isHidden == isShown else { return }
        if isShown {
            verticalSlider.alpha = 0
            verticalSlider.isHidden = false
        }
        UIView.animate(withDuration: 0.2) {
            self.verticalSlider.alpha = isShown ? 1 : 0
        } completion: { _ in
            self.verticalSlider.isHidden = self.verticalSlider.alpha == 0
        }
    }

    @objc private func verticalSliderMoved() {
        toolbarView.sliderView.currentValue = verticalSlider.value
        reader?.sliderMoved(value: verticalSlider.value)
    }

    @objc private func verticalSliderStopped() {
        reader?.sliderStopped(value: verticalSlider.value)
    }
}

// MARK: - Reading Mode
extension ReaderViewController {
    func setReadingMode(_ mode: String?) {
        // aucun format choisi à la main : les tags décident d'abord
        let isAutomatic = mode == nil || mode == "default" || mode == "auto"
        let tagged = isAutomatic ? ReaderComfort.format(for: manga) : nil
        switch tagged == nil ? mode : "tags" {
            case "tags": readingMode = tagged ?? .rtl
            case "rtl": readingMode = .rtl
            case "ltr": readingMode = .ltr
            case "vertical": readingMode = .vertical
            case "scroll", "webtoon": readingMode = .webtoon
            case "continuous": readingMode = .continuous
            case "horizontal-rtl": readingMode = .horizontalRtl
            case "horizontal-ltr": readingMode = .horizontalLtr
            case "default":
                let defaultMode = UserDefaults.standard.string(forKey: "Reader.readingMode")
                if defaultMode == "default" {
                    setReadingMode("auto")
                } else {
                    setReadingMode(defaultMode)
                }
                return
            default: // auto
                // use given default reading mode
                if let defaultReadingMode {
                    readingMode = defaultReadingMode
                } else if CoreDataManager.shared.hasManga(mangaId: manga.identifier) {
                    // fall back to stored manga viewer
                    let sourceMode = CoreDataManager.shared.getMangaSourceReadingMode(mangaId: manga.identifier)
                    if let mode = ReadingMode(rawValue: sourceMode) {
                        readingMode = mode
                    } else {
                        readingMode = .rtl
                    }
                } else {
                    // fall back to rtl reading mode
                    readingMode = .rtl
                }
        }

        if !(reader is ReaderTextViewController) {
            switch readingMode {
                case .ltr, .rtl, .vertical:
                    setReader(.paged)
                case .webtoon, .continuous:
                    setReader(.scroll)
                case .horizontalRtl, .horizontalLtr:
                    setReader(.strip)
            }
        }
    }

    func setReader(_ type: Reader) {
        let pageController: ReaderReaderDelegate?
        switch type {
            case .paged:
                if readingMode == .rtl {
                    toolbarView.sliderView.direction = .backward
                } else {
                    toolbarView.sliderView.direction = .forward
                }
                if !(reader is ReaderPagedViewController) {
                    pageController = ReaderPagedViewController(source: source, manga: manga, temporaryPageStore: temporaryPageStore)
                } else {
                    pageController = nil
                }
            case .scroll:
                toolbarView.sliderView.direction = .forward
                if !(reader is ReaderWebtoonViewController) {
                    pageController = ReaderWebtoonViewController(source: source, manga: manga, temporaryPageStore: temporaryPageStore)
                } else {
                    pageController = nil
                }
            case .strip:
                toolbarView.sliderView.direction = readingMode == .horizontalRtl ? .backward : .forward
                if !(reader is ReaderStripViewController) {
                    pageController = ReaderStripViewController(source: source, manga: manga, temporaryPageStore: temporaryPageStore)
                } else {
                    pageController = nil
                }
            case .text:
                // Text always reads left-to-right, regardless of manga setting
                toolbarView.sliderView.direction = .forward

                // Check user preference for text reader style
                let textReaderStyle = UserDefaults.standard.string(forKey: "Reader.textReaderStyle") ?? "paged"
                if textReaderStyle == "paged" {
                    // Kindle-like paginated experience
                    if !(reader is ReaderPagedTextViewController) {
                        pageController = ReaderPagedTextViewController(source: source, manga: manga)
                    } else {
                        pageController = nil
                    }
                } else {
                    // Original scroll-based text reader
                    if !(reader is ReaderTextViewController) {
                        pageController = ReaderTextViewController(source: source, manga: manga)
                    } else {
                        pageController = nil
                    }
                }
        }
        if let pageController {
            if let webtoonReader = reader as? ReaderWebtoonViewController {
                webtoonReader.stopAutoScroll()
            }
            reader?.remove()
            pageController.delegate = self
            // la bande a besoin de son sens avant de se mettre en page
            if let strip = pageController as? ReaderStripViewController { strip.readingMode = readingMode }
            reader = pageController
            // the reader's view isn't guaranteed to start at this view's size (e.g. on iPhone Duo, or when
            // switching reading modes in split view), and autoresizing would keep any difference
            pageController.view.frame = view.bounds
            pageController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            add(child: pageController, below: filter.bottom)
        }
        reader?.readingMode = readingMode
        configureDictionaryOverlayInteractionMode()
        configureDictionaryOverlayTapHandler()
        updateAutoScrollButton()
        disableSwipeGestures()
        updateTextThemeOverride()
        translationController.update()
        updateVerticalSlider()
        toolbarView.updatePageLabels()
        updateChapterButtons()
        if !isPagedReader, !(reader is ReaderStripViewController) { stopPageTimer() }
    }

    func updateTextThemeOverride() {
        let theme = ReaderTextTheme.getCurrent()
        let isTextReader = reader is ReaderTextViewController || reader is ReaderPagedTextViewController
        let styleOverride: UIUserInterfaceStyle = isTextReader ? ReaderTextTheme.getInterfaceStyleOverride() : .unspecified
        navigationController?.overrideUserInterfaceStyle = styleOverride
        // presented sheets don't inherit the override
        presentedViewController?.overrideUserInterfaceStyle = styleOverride
        let themed = isTextReader && (theme != .default || styleOverride != .unspecified)

        // the bar appearance objects don't follow the trait override,
        // so the theme colors are written into them directly
        let backgroundColor = ReaderTextTheme.getCurrentBackground()
        let textColor = ReaderTextTheme.getCurrentText()
        let titleColor = themed ? textColor : nil
        if let navigationBar = navigationController?.navigationBar {
            func applyTheme(_ appearance: UINavigationBarAppearance) {
                if themed {
                    if #available(iOS 26.0, *), reader is ReaderTextViewController {
                        // text scrolls under the bar, so keep it transparent
                        appearance.configureWithTransparentBackground()
                    } else {
                        // nothing extends under the bar, so match the page color
                        appearance.backgroundEffect = nil
                        appearance.backgroundColor = backgroundColor
                        appearance.shadowColor = .clear
                    }
                    appearance.titleTextAttributes[.foregroundColor] = textColor
                } else {
                    appearance.configureWithDefaultBackground()
                    appearance.titleTextAttributes.removeValue(forKey: .foregroundColor)
                }
            }
            let standard = navigationBar.standardAppearance
            applyTheme(standard)
            navigationBar.standardAppearance = standard
            if let compact = navigationBar.compactAppearance {
                applyTheme(compact)
                navigationBar.compactAppearance = compact
            }
            if let scrollEdge = navigationBar.scrollEdgeAppearance {
                applyTheme(scrollEdge)
                navigationBar.scrollEdgeAppearance = scrollEdge
            }
        }
        titleButton.configuration?.baseForegroundColor = titleColor ?? .label
    }
}

// MARK: - Auto Scroll
extension ReaderViewController {
    private var showsAutoScroll: Bool {
        (reader is ReaderWebtoonViewController || reader is ReaderPagedViewController || reader is ReaderStripViewController) && UserDefaults.standard.bool(forKey: "Reader.autoScroll")
    }

    var isScrollingAlone: Bool { pageTimer != nil || (reader as? ReaderWebtoonViewController)?.isAutoScrolling == true }

    @objc func toggleAutoScroll() {
        if let webtoonReader = reader as? ReaderWebtoonViewController {
            webtoonReader.toggleAutoScroll()
        } else if pageTimer != nil {
            stopPageTimer()
        } else if reader is ReaderPagedViewController || reader is ReaderStripViewController {
            let seconds = max(UserDefaults.standard.integer(forKey: ReaderComfort.pageSecondsKey), 3)
            pageTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(seconds), repeats: true) { [weak self] _ in
                Task { @MainActor in
                    // une fenêtre ouverte par-dessus met en pause
                    guard let self, self.presentedViewController == nil else { return }
                    self.nextPage()
                }
            }
            scrollingAloneDidChange()
        }
    }

    private func stopPageTimer() {
        guard pageTimer != nil else { return }
        pageTimer?.invalidate()
        pageTimer = nil
        scrollingAloneDidChange()
    }

    /// Bouton à jour, et arrêt prévu au bout du temps choisi.
    private func scrollingAloneDidChange() {
        updateAutoScrollButtonIcon()
        updateChapterButtons()
        let minutes = UserDefaults.standard.integer(forKey: ReaderComfort.stopAfterKey)
        guard isScrollingAlone, minutes > 0 else {
            stopTimer?.invalidate()
            stopTimer = nil
            return
        }
        guard stopTimer == nil else { return }
        stopTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes * 60), repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.stopTimer = nil
                (self?.reader as? ReaderWebtoonViewController)?.stopAutoScroll()
                self?.stopPageTimer()
            }
        }
    }

    private func updateAutoScrollButton() {
        let webtoonReader = reader as? ReaderWebtoonViewController
        let visible = showsAutoScroll

        if !visible {
            webtoonReader?.stopAutoScroll()
        }

        webtoonReader?.onAutoScrollStateChange = { [weak self] _ in
            self?.scrollingAloneDidChange()
        }
        webtoonReader?.onContentScrollingChange = { [weak self] isScrolling in
            self?.setAutoScrollButtonDimmed(isScrolling)
        }

        autoScrollButton.isHidden = !visible
        updateAutoScrollButtonPosition(visible: visible)
        updateAutoScrollButtonIcon()
    }

    private func updateAutoScrollButtonPosition(
        visible: Bool,
        animated: Bool = false
    ) {
        let position = AppSettings.reader.autoScrollPosition.get()
        let isRightAligned = position == .right

        let applyPosition = {
            self.autoScrollButtonLeadingConstraint.isActive = !isRightAligned
            self.autoScrollButtonTrailingConstraint.isActive = isRightAligned

            // when auto scroll button is on the right, the description button needs to be shifted to the left of it
            self.descriptionTrailingConstraint.isActive = !visible || !isRightAligned
            self.descriptionTrailingToAutoScrollConstraint.isActive = visible && isRightAligned
        }

        guard animated else {
            applyPosition()
            return
        }

        view.layoutIfNeeded()
        applyPosition()

        UIView.animate(
            withDuration: 0.2,
            delay: 0,
            options: [.beginFromCurrentState, .curveEaseInOut]
        ) {
            self.view.layoutIfNeeded()
        }
    }

    private func updateAutoScrollButtonIcon() {
        let isAutoScrolling = isScrollingAlone
        autoScrollButton.configuration?.image = UIImage(systemName: isAutoScrolling ? "pause.fill" : "play.fill")
    }

    @objc private func autoScrollButtonTouchDown() {
        isInteractingWithAutoScrollButton = true
        setAutoScrollButtonDimmed(false)
    }

    @objc private func autoScrollButtonTouchEnded() {
        isInteractingWithAutoScrollButton = false
        let isScrolling = (reader as? ReaderWebtoonViewController)?.isContentScrolling ?? false
        setAutoScrollButtonDimmed(isScrolling)
    }

    private func setAutoScrollButtonDimmed(_ dimmed: Bool) {
        let alpha: CGFloat = dimmed && !isInteractingWithAutoScrollButton ? 0.5 : 1

        guard autoScrollButton.alpha != alpha else { return }

        UIView.animate(
            withDuration: 0.2,
            delay: 0,
            options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut]
        ) {
            self.autoScrollButton.alpha = alpha
        }
    }
}

// MARK: - Reader Holding Delegate
extension ReaderViewController: @MainActor ReaderHoldingDelegate {
    var barsHidden: Bool { statusBarHidden }

    private func areDuplicates(_ a: AidokuRunner.Chapter, _ b: AidokuRunner.Chapter) -> Bool {
        a.chapterNumber == b.chapterNumber
            && a.volumeNumber == b.volumeNumber
            && (!(a.chapterNumber == nil && a.volumeNumber == nil) || a.title == b.title)
    }

    private func isValidScanlatorMatch(for next: AidokuRunner.Chapter, current: Set<String>) -> Bool {
        let nextScanlators = Set(next.scanlators ?? [])
        return current.isEmpty ? nextScanlators.isEmpty : !current.isDisjoint(with: nextScanlators)
    }

    private func findBestChapterMatch(from index: Int, step: Int) -> AidokuRunner.Chapter {
        let firstCandidate = chapterList[index]
        let currentScanlators = Set(chapter.scanlators ?? [])

        var i = index
        while i >= 0 && i < chapterList.count {
            let next = chapterList[i]
            guard areDuplicates(next, firstCandidate) else { break }

            let identifier = ChapterIdentifier(sourceKey: manga.sourceKey, mangaKey: manga.key, chapterKey: next.key)
            let isReadable = !next.locked || DownloadManager.shared.getDownloadStatus(for: identifier) == .finished

            if isReadable && isValidScanlatorMatch(for: next, current: currentScanlators) {
                return next
            }
            i += step
        }

        return firstCandidate
    }

    func getNextChapter() -> AidokuRunner.Chapter? {
        unread(after: nextChapterInOrder())
    }

    private func isReadable(_ chapter: AidokuRunner.Chapter) -> Bool {
        let identifier = ChapterIdentifier(sourceKey: manga.sourceKey, mangaKey: manga.key, chapterKey: chapter.key)
        return !chapter.locked || DownloadManager.shared.getDownloadStatus(for: identifier) == .finished
    }

    /// Le premier chapitre pas encore lu à partir de celui-là. Tous lus : on suit l'ordre normal.
    private func unread(after next: AidokuRunner.Chapter?) -> AidokuRunner.Chapter? {
        guard
            ReaderComfort.isOn(ReaderComfort.skipKey),
            let next, readChapters.contains(next.key),
            let index = chapterList.firstIndex(of: next)
        else { return next }
        // un chapitre lu dans une autre version compte aussi comme lu
        let read = chapterList.filter { readChapters.contains($0.key) }
        return chapterList[..<index].last { new in
            isReadable(new) && !areDuplicates(new, chapter) && !read.contains { areDuplicates($0, new) }
        } ?? next
    }

    private func nextChapterInOrder() -> AidokuRunner.Chapter? {
        guard
            var index = chapterList.firstIndex(of: chapter)
        else {
            return nil
        }

        let skipDuplicates = UserDefaults.standard.bool(forKey: "Reader.skipDuplicateChapters")
        let markDuplicates = UserDefaults.standard.bool(forKey: "Reader.markDuplicateChapters")

        index -= 1
        var nextChapterInList: AidokuRunner.Chapter?

        while index >= 0 {
            let new = chapterList[index]
            let identifier = ChapterIdentifier(sourceKey: manga.sourceKey, mangaKey: manga.key, chapterKey: new.key)

            let readable = !new.locked
                || DownloadManager.shared.getDownloadStatus(for: identifier) == .finished

            if readable {
                let isDuplicate = areDuplicates(new, chapter)

                if nextChapterInList == nil {
                    nextChapterInList = new
                }
                if markDuplicates && isDuplicate {
                    chaptersToMark.append(new)
                }
                if !isDuplicate {
                    return skipDuplicates ? findBestChapterMatch(from: index, step: -1) : nextChapterInList
                } else if !skipDuplicates && !markDuplicates {
                    return new
                }
            }
            index -= 1
        }
        return nil
    }

    /// Next chapter to translate ahead. Unlike `getNextChapter`, it doesn't mark anything.
    var chapterToPrepare: AidokuRunner.Chapter? {
        guard let index = chapterList.firstIndex(of: chapter) else { return nil }
        return unread(after: chapterList[..<index].last { isReadable($0) && !areDuplicates($0, chapter) })
    }

    func getPreviousChapter() -> AidokuRunner.Chapter? {
        guard
            var index = chapterList.firstIndex(of: chapter)
        else {
            return nil
        }
        // find previous non-duplicate chapter
        let markDuplicates = UserDefaults.standard.bool(forKey: "Reader.markDuplicateChapters")

        index += 1
        while index < chapterList.count {
            let new = chapterList[index]
            let identifier = ChapterIdentifier(sourceKey: manga.sourceKey, mangaKey: manga.key, chapterKey: new.key)

            let readable = !new.locked
                || DownloadManager.shared.getDownloadStatus(for: identifier) == .finished

            if readable {
                let isDuplicate = areDuplicates(new, chapter)
                if !isDuplicate {
                    return findBestChapterMatch(from: index, step: 1)
                }
                if markDuplicates {
                    chaptersToMark.append(new)
                }
            }
            index += 1
        }
        return nil
    }

    func setChapter(_ chapter: AidokuRunner.Chapter) {
        guard chapter != self.chapter else { return }

        // store current history data since it will change when new chapter loads
        let currentPage = currentPage
        let totalPages = toolbarView.totalPages
        let oldChapter = self.chapter
        Task {
            await updateReadPosition(currentPage: currentPage, totalPages: totalPages, chapter: oldChapter)
            sessionReadPages = [self.currentPage]
            sessionStartDate = Date.now
            sessionLastInteraction = nil
        }

        self.chapter = chapter
        self.chaptersToMark = [chapter]
        configureBarToggleTapGestures()
        configureDictionaryLookupGesture()
        configureDictionaryOverlayInteractionMode()
        loadNavbarTitle()
        updateChapterButtons()
        AutomaticDownloads.whileReading(chapter, in: chapterList, of: manga)
    }

    func setCurrentPage(_ page: Int, position: Double? = nil) {
        setCurrentPages(page...page, position: position)
    }

    func setCurrentPages(_ pages: ClosedRange<Int>) {
        setCurrentPages(pages, position: nil)
    }

    private func setCurrentPages(_ pages: ClosedRange<Int>, position: Double? = nil) {
        guard let totalPages = toolbarView.totalPages else { return }

        updateDescriptionButton(pages: pages)
        updateAutoScrollButton()
        translationController.currentPagesDidChange(pages)

        sessionLastInteraction = Date.now
        for page in pages {
            guard page >= 1 && page <= totalPages else { continue }
            sessionReadPages.insert(page)
        }

        let page = max(1, min(pages.lowerBound, totalPages))
        currentPage = page
        currentPosition = position
        toolbarView.currentPage = page
        toolbarView.updateSliderPosition()
        verticalSlider.move(to: totalPages > 1 ? CGFloat(page - 1) / CGFloat(totalPages - 1) : 0)
        // Mark as completed when reaching the last page
        // Exception: Don't mark for the pre-pagination placeholder (single text page before
        // ReaderPagedTextViewController has paginated it). Once paginated, even single-page
        // chapters should be marked as read.
        let isPrePaginationPlaceholder = totalPages == 1
            && self.pages.first?.isTextPage == true
            && !(reader is ReaderPagedTextViewController && (reader as? ReaderPagedTextViewController)?.hasPaginated == true)
        if totalPages > 0 && pages.upperBound >= totalPages && !isPrePaginationPlaceholder {
            setCompleted()
        }
    }

    private func updateDescriptionButton(pages: ClosedRange<Int>) {
        let pageItems = pages.compactMap { self.pages[safe: $0 - 1]?.toNew() }
        if pageItems.contains(where: { $0.hasDescription }) {
            descriptionButtonController.rootView = ReaderPageDescriptionButtonView(
                source: source,
                pages: pageItems
            )
            descriptionButtonController.view.isHidden = false
            UIView.animate(withDuration: CATransaction.animationDuration()) {
                self.descriptionButtonController.view.alpha = 1
            }
        } else {
            UIView.animate(withDuration: CATransaction.animationDuration()) {
                self.descriptionButtonController.view.alpha = 0
            } completion: { _ in
                self.descriptionButtonController.view.isHidden = true
            }
        }
    }

    func setPages(_ pages: [Page]) {
        // If already in a text reader with text pages, just update toolbar - don't trigger any switches
        if
            reader is ReaderPagedTextViewController || reader is ReaderTextViewController,
            pages.allSatisfy({ $0.isTextPage }),
            pages.count > 1
        {
            self.pages = pages
            toolbarView.totalPages = pages.count
            activityIndicator.stopAnimating()
            return
        }
        self.pages = pages
        toolbarView.totalPages = pages.count
        activityIndicator.stopAnimating()
        if pages.isEmpty {
            // no pages, show error
            showLoadFailAlert()
        } else if pages.count == 1 && pages[0].isTextPage {
            // single text page, should switch to text reader
            if !(reader is ReaderPagedTextViewController) && !(reader is ReaderTextViewController) {
                setReader(.text)
                setChapter(chapter)
                loadCurrentChapter()
            } else {
            }
        } else if reader is ReaderPagedTextViewController && pages.allSatisfy({ $0.isTextPage }) {
            // Already in paginated text reader with multiple text pages (from pagination)
            // Don't switch away - this is our internal page count update
            // Just update the toolbar, don't reload
        } else {
            // otherwise, make sure we're not in the text reader
            if reader is ReaderTextViewController || reader is ReaderPagedTextViewController {
                switch readingMode {
                    case .ltr, .rtl, .vertical:
                        setReader(.paged)
                    case .webtoon, .continuous:
                        setReader(.scroll)
                    case .horizontalRtl, .horizontalLtr:
                        setReader(.strip)
                }
                setChapter(chapter)
                loadCurrentChapter()
            }
        }
    }

    func displayPage(_ page: Int) {
        toolbarView.displayPage(page)
    }

    func setSliderOffset(_ offset: CGFloat) {
        toolbarView.sliderView.currentValue = offset
    }

    func setCompleted() {
        guard !AppSettings.general.incognitoMode.get() else { return }

        Task { [chaptersToMark] in
            await HistoryManager.shared.addHistory(
                mangaId: manga.identifier,
                chapters: chaptersToMark
            )
        }

        PageExchange.shared.didRead(manga.title, chapter.translationName)
        if AppSettings.downloads.deleteDownloadAfterReading.get() {
            chaptersToRemoveDownload.append(chapter)
        }
    }

    private func configureBarToggleTapGestures() {
        if let barToggleTapGesture {
            view.removeGestureRecognizer(barToggleTapGesture)
        }
        if let barToggleSecondaryTapGesture {
            view.removeGestureRecognizer(barToggleSecondaryTapGesture)
        }

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.delegate = self
        let singleTapLookupEnabled = isDictionarySingleTapLookupActiveForCurrentChapter
        configureNavigationBarDismissTapGesture(enabled: singleTapLookupEnabled)

        if !singleTapLookupEnabled, !UserDefaults.standard.bool(forKey: "Reader.disableDoubleTap") {
            let doubleTap = UITapGestureRecognizer(
                target: self,
                action: nil
            )
            doubleTap.numberOfTapsRequired = 2
            doubleTap.delegate = self
            view.addGestureRecognizer(doubleTap)
            tap.require(toFail: doubleTap)
            barToggleSecondaryTapGesture = doubleTap
        } else {
            barToggleSecondaryTapGesture = nil
        }

        view.addGestureRecognizer(tap)
        barToggleTapGesture = tap
    }

    private func configureNavigationBarDismissTapGesture(enabled: Bool) {
        guard let navigationBar = navigationController?.navigationBar else { return }

        if barDismissNavigationBarTapGesture == nil {
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleNavigationBarTapToDismissBars(_:)))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            navigationBar.addGestureRecognizer(tap)
            barDismissNavigationBarTapGesture = tap
        }
        barDismissNavigationBarTapGesture?.isEnabled = enabled
    }

    @objc private func handleNavigationBarTapToDismissBars(_ gestureRecognizer: UITapGestureRecognizer) {
        guard gestureRecognizer.state == .ended else { return }
        guard isDictionarySingleTapLookupActiveForCurrentChapter else { return }
        hideBars()
    }

    private func configureDictionaryLookupGesture() {
        if let gesture = dictionaryLongPressGesture {
            view.removeGestureRecognizer(gesture)
            dictionaryLongPressGesture = nil
        }
        clearDictionarySelectionHighlight()
        if #available(iOS 18.0, *) {
            dictionaryLongPressSelection = nil
        }

        guard
            isDictionaryLongPressLookupActiveForCurrentChapter,
            !AppSettings.dictionary.textOverlayMode.get()
        else {
            return
        }

        let gesture = UILongPressGestureRecognizer(target: self, action: #selector(handleDictionaryLongPress(_:)))
        gesture.minimumPressDuration = 0.25
        gesture.allowableMovement = 60
        gesture.cancelsTouchesInView = false
        view.addGestureRecognizer(gesture)
        dictionaryLongPressGesture = gesture
    }

    @objc private func handleDictionaryLongPress(_ gestureRecognizer: UILongPressGestureRecognizer) {
        guard
            #available(iOS 18.0, *),
            isDictionaryLongPressLookupActiveForCurrentChapter,
            !AppSettings.dictionary.textOverlayMode.get(),
            !dictionaryCoordinator.isPopupVisible,
            LookupEngine.shared.isReady
        else {
            return
        }

        let point = gestureRecognizer.location(in: view)
        switch gestureRecognizer.state {
            case .began, .changed:
                guard
                    let reader = reader as? ReaderDictionaryReader,
                    let result = reader.recognizedText(at: point)
                else {
                    dictionaryLongPressSelection = nil
                    clearDictionarySelectionHighlight()
                    return
                }
                if gestureRecognizer.state == .began { HoldFeedback.play(.light) }
                dictionaryLongPressSelection = result
                updateDictionarySelectionHighlight(text: result.text, charRects: result.charRects)

            case .ended:
                defer {
                    dictionaryLongPressSelection = nil
                    clearDictionarySelectionHighlight()
                }
                var selection = dictionaryLongPressSelection
                if selection == nil, let reader = reader as? ReaderDictionaryReader {
                    selection = reader.recognizedText(at: point)
                }
                if let selection {
                    _ = dictionaryCoordinator.performLookup(
                        text: selection.text,
                        contextText: selection.fullText,
                        anchorRect: selection.charRect,
                        charRects: selection.charRects,
                        page: currentPage
                    )
                }

            default:
                dictionaryLongPressSelection = nil
                clearDictionarySelectionHighlight()
        }
    }

    @available(iOS 18.0, *)
    private func updateDictionarySelectionHighlight(text: String, charRects: [CGRect]) {
        dictionaryCoordinator.updateSelectionHighlight(text: text, charRects: charRects)
    }

    private func clearDictionarySelectionHighlight() {
        if #available(iOS 18.0, *) {
            dictionaryCoordinator.clearSelectionHighlight()
        }
    }
}

// MARK: - Tap Zones
extension ReaderViewController {
    private enum ReaderControlTapZoneConstants {
        static let minimumTapZoneHeight: CGFloat = 44
    }

    func updateTapZone() {
        var enabledTapZone = UserDefaults.standard.string(forKey: "Reader.tapZones")
        if
            reader is ReaderWebtoonViewController,
            let own = UserDefaults.standard.string(forKey: ReaderComfort.webtoonZonesKey), own != ReaderComfort.sameZones
        {
            enabledTapZone = own
        }
        let tapZone: TapZone? = switch enabledTapZone {
            case "auto": switch reader {
                case is ReaderPagedViewController: .leftRight
                case is ReaderWebtoonViewController: .lShaped
                case is ReaderTextViewController: .lShaped
                case is ReaderPagedTextViewController: .leftRight  // Kindle-style tap zones
                default: .leftRight
            }
            case "left-right": .leftRight
            case "l-shaped": .lShaped
            case "kindle": .kindle
            case "edge": .edge
            default: nil
        }
        self.tapZone = tapZone
    }

    @objc func handleTap(_ gestureRecognizer: UITapGestureRecognizer) {
        let point = gestureRecognizer.location(in: view)
        let overlayModeEnabled = AppSettings.dictionary.textOverlayMode.get()
        let singleTapLookupEnabled = isDictionarySingleTapLookupActiveForCurrentChapter
        let singleTapOCRLookupEnabled = singleTapLookupEnabled && !overlayModeEnabled

        // dismiss dictionary popup if visible
        if #available(iOS 18.0, *), dictionaryCoordinator.isPopupVisible {
            dictionaryCoordinator.dismissAllPopups()
            return
        }

        // dismiss text overlay box if visible
        if
            #available(iOS 18.0, *),
            overlayModeEnabled,
            let reader = reader as? ReaderDictionaryReader,
            reader.dismissActiveDictionaryOverlay()
        {
            return
        }

        // toggle bars when tapping safe areas
        if singleTapLookupEnabled, isReaderControlToggleTapZone(point) {
            toggleBarVisibility()
            return
        }

        // check for dictionary lookup
        if
            #available(iOS 18.0, *),
            singleTapOCRLookupEnabled,
            let reader = reader as? ReaderDictionaryReader,
            LookupEngine.shared.isReady
        {
            if let result = reader.recognizedText(at: point) {
                if dictionaryCoordinator.performLookup(
                    text: result.text,
                    contextText: result.fullText,
                    anchorRect: result.charRect,
                    charRects: result.charRects,
                    page: currentPage
                ).openedPopup {
                    return
                }
            }
        }

        guard let reader, let tapZone else {
            toggleBarVisibility()
            return
        }

        let relativePoint = CGPoint(
            x: point.x / view.bounds.width,
            y: point.y / view.bounds.height
        )

        let type = tapZone.regions
            .first { $0.bounds.contains(relativePoint) }
            .map(\.type)

        if let type {
            // hide the bars when tapping regardless
            if let navigationController, navigationController.navigationBar.alpha > 0 {
                hideBars()
            }
            // handle page moving
            if UserDefaults.standard.bool(forKey: "Reader.invertTapZones") {
                switch type {
                    case .left: reader.moveRight()
                    case .right: reader.moveLeft()
                }
            } else {
                switch type {
                    case .left: reader.moveLeft()
                    case .right: reader.moveRight()
                }
            }
        } else {
            toggleBarVisibility()
        }
    }

    private func isReaderControlToggleTapZone(_ point: CGPoint) -> Bool {
        let topZoneHeight = readerControlTopTapZoneHeight
        if point.y <= topZoneHeight {
            return true
        }
        let bottomZoneMinY = view.bounds.height - readerControlBottomTapZoneHeight
        return point.y >= bottomZoneMinY
    }

    private var readerControlTopTapZoneHeight: CGFloat {
        view.safeAreaInsets.top + ReaderControlTapZoneConstants.minimumTapZoneHeight
    }

    private var readerControlBottomTapZoneHeight: CGFloat {
        view.safeAreaInsets.bottom + ReaderControlTapZoneConstants.minimumTapZoneHeight
    }
}

// MARK: - Apple Pencil Squeeze
extension ReaderViewController: UIPencilInteractionDelegate {
    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        // if pencil squeezing is disabled globally, ignore interaction (hig)
        guard UIPencilInteraction.preferredSqueezeAction != .ignore else { return }

        switch squeeze.phase {
            case .began:
                squeezeStartTime = Date()
                longSqueezeTimer = Timer.scheduledTimer(
                    withTimeInterval: longSqueezeThreshold,
                    repeats: false
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.longSqueezeTimer = nil
                        self?.openChapterList()
                    }
                }
            case .ended:
                guard let startTime = squeezeStartTime else { return }
                let duration = Date().timeIntervalSince(startTime)
                squeezeStartTime = nil
                longSqueezeTimer?.invalidate()
                longSqueezeTimer = nil

                if duration >= longSqueezeThreshold {
                    // long squeeze: chapter selector
                    squeezeTimer?.invalidate()
                    squeezeTimer = nil
                    return
                } else {
                    if let timer = squeezeTimer {
                        // double squeeze: previous page
                        timer.invalidate()
                        squeezeTimer = nil
                        previousPage()
                    } else {
                        // single squeeze: next page
                        squeezeTimer = Timer.scheduledTimer(
                            withTimeInterval: doubleSqueezeInterval,
                            repeats: false
                        ) { [weak self] _ in
                            Task { @MainActor in
                                self?.squeezeTimer = nil
                                self?.nextPage()
                            }
                        }
                    }
                }
            default:
                break
        }

    }

    private func nextPage() {
        switch readingMode {
            case .rtl, .horizontalRtl: reader?.moveLeft()
            default: reader?.moveRight()
        }
    }

    private func previousPage() {
        switch readingMode {
            case .rtl, .horizontalRtl: reader?.moveRight()
            default: reader?.moveLeft()
        }
    }
}

extension ReaderViewController {
    private func configureDictionaryOverlayInteractionMode() {
        guard #available(iOS 18.0, *), let reader = reader as? ReaderDictionaryReader else { return }

        let mode: DictionaryOverlayInteractionMode
        if !AppSettings.dictionary.textOverlayMode.get() {
            mode = .none
        } else if isDictionarySingleTapLookupActiveForCurrentChapter {
            mode = .singleTap
        } else if isDictionaryLongPressLookupActiveForCurrentChapter {
            mode = .longPress
        } else {
            mode = .none
        }

        reader.setDictionaryOverlayInteractionMode(mode)
    }

    private func configureDictionaryOverlayTapHandler() {
        guard #available(iOS 18.0, *), let reader = reader as? ReaderDictionaryReader else { return }
        reader.setDictionaryOverlayTapHandler { [weak self] text, contextText, rect, charRects in
            guard let self, AppSettings.dictionary.textOverlayMode.get() else { return }
            _ = dictionaryCoordinator.performLookup(
                text: text,
                contextText: contextText,
                anchorRect: rect,
                charRects: charRects,
                page: currentPage
            )
        }
    }
}

// MARK: - Bar Visibility
extension ReaderViewController {
    @objc func toggleBarVisibility() {
        guard let navigationController else { return }
        if !navigationController.navigationBar.isHidden {
            hideBars()
        } else {
            showBars()
        }
    }

    func showBars() {
        guard let navigationController else { return }

        if #available(iOS 27.0, *) {
            navigationController.navigationBar.isHidden = true
            navigationController.isNavigationBarHidden = false
        }

        UIView.animate(withDuration: CATransaction.animationDuration()) {
            self.statusBarHidden = false
            self.setNeedsStatusBarAppearanceUpdate()
            self.setNeedsUpdateOfHomeIndicatorAutoHidden()
        } completion: { _ in
            NotificationCenter.default.post(name: .readerShowingBars, object: nil)

            UIView.setAnimationsEnabled(false)
            navigationController.navigationBar.isHidden = false
            self.bottomBar.isHidden = false
            UIView.setAnimationsEnabled(true)
            UIView.animate(withDuration: CATransaction.animationDuration()) {
                navigationController.navigationBar.alpha = 1
                self.bottomBar.alpha = 1
                self.translationController.updateStatus()
                self.updateBarInsets()
                self.node.backgroundColor = ReaderComfort.pageColor
                self.node.layoutIfNeeded()
            }
        }
    }

    func hideBars() {
        guard let navigationController else { return }

        UIView.animate(withDuration: CATransaction.animationDuration()) {
            self.statusBarHidden = true
            self.setNeedsStatusBarAppearanceUpdate()
            self.setNeedsUpdateOfHomeIndicatorAutoHidden()
        } completion: { _ in
            NotificationCenter.default.post(name: .readerHidingBars, object: nil)

            UIView.animate(withDuration: CATransaction.animationDuration()) {
                navigationController.navigationBar.alpha = 0
                self.bottomBar.alpha = 0
                self.translationController.updateStatus()
                self.updateBarInsets()
                self.node.backgroundColor = ReaderComfort.pageColor
                self.node.layoutIfNeeded()
            } completion: { _ in
                // rouvertes entre-temps : on n'y touche plus
                guard self.bottomBar.alpha == 0 else { return }
                self.bottomBar.isHidden = true
                if #available(iOS 27.0, *) {
                    navigationController.isNavigationBarHidden = true
                } else {
                    navigationController.navigationBar.isHidden = true
                }
            }
        }
    }
}

// MARK: - UIGestureRecognizerDelegate
extension ReaderViewController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: pan.view)
        return velocity.y > velocity.x && (abs(velocity.x) < 40 || abs(velocity.y) > abs(velocity.x) * 3)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard
            gestureRecognizer === barDismissNavigationBarTapGesture
                || gestureRecognizer === barToggleTapGesture
                || gestureRecognizer === barToggleSecondaryTapGesture
        else {
            return true
        }
        // entre deux boutons de la barre du bas, un appui ne change pas de page
        if touch.view?.isDescendant(of: bottomBar) == true { return false }

        var view: UIView? = touch.view
        while let currentView = view {
            if currentView is UIControl {
                return false
            }
            view = currentView.superview
        }
        return true
    }
}

// MARK: - Keyboard Shortcuts
extension ReaderViewController {
    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        let commands = [
            UIKeyCommand(
                title: NSLocalizedString("TURN_PAGE_LEFT"),
                action: #selector(moveLeft),
                input: UIKeyCommand.inputLeftArrow
            ),
            UIKeyCommand(
                title: NSLocalizedString("TURN_PAGE_RIGHT"),
                action: #selector(moveRight),
                input: UIKeyCommand.inputRightArrow
            ),
            UIKeyCommand(
                title: NSLocalizedString("TOGGLE_PAGE_OFFSET"),
                action: #selector(toggleOffset),
                input: "o"
            ),
            UIKeyCommand(
                title: NSLocalizedString("CHAPTER_FORWARD"),
                action: #selector(nextChapter),
                input: ","
            ),
            UIKeyCommand(
                title: NSLocalizedString("CHAPTER_BACKWARD"),
                action: #selector(previousChapter),
                input: "."
            ),
            UIKeyCommand(
                title: NSLocalizedString("OPEN_CHAPTER_LIST"),
                action: #selector(openChapterList),
                input: "\t"
            ),
            UIKeyCommand(
                title: NSLocalizedString("TOGGLE_BARS"),
                action: #selector(toggleBarVisibility),
                input: " "
            ),
            UIKeyCommand(
                title: NSLocalizedString("CLOSE_READER"),
                action: #selector(close),
                input: UIKeyCommand.inputEscape
            )
        ]
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }

    @objc func moveLeft() {
        reader?.moveLeft()
    }

    @objc func moveRight() {
        reader?.moveRight()
    }

    @objc func toggleOffset() {
        reader?.toggleOffset()
    }

    @objc func nextChapter() {
        if let nextChapter = getNextChapter() {
            reader?.setChapter(nextChapter, startPage: 1)
            setChapter(nextChapter)
        }
    }

    @objc func previousChapter() {
        if let previousChaoter = getPreviousChapter() {
            reader?.setChapter(previousChaoter, startPage: 1)
            setChapter(previousChaoter)
        }
    }
}
