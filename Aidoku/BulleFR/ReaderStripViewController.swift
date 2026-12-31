//
//  ReaderStripViewController.swift
//  Yomibulle
//
//  « Horizontal en continu » : les pages se suivent côte à côte, d'un chapitre à l'autre, dans les deux sens.
//

import AidokuRunner
import Nuke
import UIKit

final class ReaderStripViewController: BaseObservingViewController {
    /// Un chapitre et ses pages, puis le passage au suivant.
    fileprivate struct Part {
        let chapter: AidokuRunner.Chapter
        let pages: [Page]
        let next: AidokuRunner.Chapter?
        var ratios: [CGFloat?]
    }

    weak var delegate: ReaderHoldingDelegate?
    var readingMode: ReadingMode = .horizontalRtl {
        didSet {
            guard readingMode != oldValue, isViewLoaded else { return }
            let place = place
            layout.isLeftward = isLeftward
            relayout(keeping: place)
        }
    }

    private let viewModel: ReaderPagedViewModel
    private let store: ReaderTemporaryPageStore
    private var chapter: AidokuRunner.Chapter?
    private var parts: [Part] = []
    private var isAppending = false
    private var isPrepending = false
    private var shownPage: Int?
    /// Augmente à chaque ouverture directe d'un chapitre : un chargement commencé avant est ignoré.
    private var generation = 0

    private let layout = StripLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private let zoomView = ZoomableScrollView(frame: .zero)

    private var isLeftward: Bool { readingMode == .horizontalRtl }
    private static let usualRatio: CGFloat = 0.7

    init(source: AidokuRunner.Source?, manga: AidokuRunner.Manga, temporaryPageStore: ReaderTemporaryPageStore) {
        viewModel = ReaderPagedViewModel(source: source, manga: manga, temporaryPageStore: temporaryPageStore)
        store = temporaryPageStore
        super.init()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func configure() {
        layout.isLeftward = isLeftward
        layout.width = { [weak self] path in self?.width(at: path) ?? 0 }
        collectionView.backgroundColor = .clear
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.showsVerticalScrollIndicator = false
        collectionView.alwaysBounceHorizontal = true
        collectionView.scrollsToTop = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(StripPageCell.self, forCellWithReuseIdentifier: "page")
        collectionView.register(StripInfoCell.self, forCellWithReuseIdentifier: "passage")
        zoomView.maximumZoomScale = 4
        zoomView.addSubview(collectionView)
        zoomView.zoomView = collectionView
        zoomView.doubleTapEnabled = !UserDefaults.standard.bool(forKey: "Reader.disableDoubleTap")
        // agrandie, la page se déplace au doigt au lieu de défiler
        zoomView.onZoomScaleChanged = { [weak self] scale in self?.collectionView.isScrollEnabled = scale <= 1.01 }
        view.addSubview(zoomView)
    }

    override func observe() {
        addObserver(forName: "Reader.disableDoubleTap") { [weak self] _ in
            self?.zoomView.doubleTapEnabled = !UserDefaults.standard.bool(forKey: "Reader.disableDoubleTap")
        }
        for key in ["Reader.cropBorders", "Reader.downsampleImages", "Reader.upscaleImages"] {
            addObserver(forName: key) { [weak self] _ in self?.collectionView.reloadData() }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard zoomView.frame.size != view.bounds.size else { return }
        let place = place
        zoomView.setZoomScale(1, animated: false)
        zoomView.frame = view.bounds
        collectionView.frame = zoomView.bounds
        zoomView.contentSize = view.bounds.size
        relayout(keeping: place)
    }
}

// MARK: - Position
private extension ReaderStripViewController {
    /// Page au milieu de l'écran, et point de cette page qui s'y trouve (0 : son début, 1 : sa fin).
    struct Place {
        var path: IndexPath
        var part: CGFloat
    }

    var place: Place? {
        guard !parts.isEmpty, collectionView.bounds.width > 0 else { return nil }
        let middle = collectionView.contentOffset.x + collectionView.bounds.width / 2
        guard let (path, frame) = layout.item(nearest: middle) else { return nil }
        let start = min(max((middle - frame.minX) / max(frame.width, 1), 0), 1)
        return .init(path: path, part: isLeftward ? 1 - start : start)
    }

    func relayout(keeping place: Place?) {
        layout.invalidateLayout()
        collectionView.layoutIfNeeded()
        if let place { show(place, animated: false) }
    }

    func show(_ place: Place, animated: Bool) {
        guard let frame = layout.frame(at: place.path) else { return }
        let point = frame.minX + frame.width * (isLeftward ? 1 - place.part : place.part)
        scroll(to: point - collectionView.bounds.width / 2, animated: animated)
    }

    func scroll(to x: CGFloat, animated: Bool) {
        let last = max(0, layout.collectionViewContentSize.width - collectionView.bounds.width)
        let offset = CGPoint(x: min(max(x, 0), last), y: 0)
        if animated {
            collectionView.setContentOffset(offset, animated: true)
        } else if abs(offset.x - collectionView.contentOffset.x) > 0.5 {
            // sans couper l'élan d'un défilement en cours
            collectionView.contentOffset = offset
        }
    }

    /// Début de la page au bord où commence la lecture. Une page plus étroite que l'écran est centrée.
    func show(page: Int, of part: Int) {
        guard let count = parts[safe: part]?.pages.count, count > 0 else { return }
        let path = IndexPath(item: min(max(page, 1), count) - 1, section: part)
        guard let frame = layout.frame(at: path) else { return }
        let width = collectionView.bounds.width
        let x = frame.width < width ? frame.midX - width / 2 : isLeftward ? frame.maxX - width : frame.minX
        scroll(to: x, animated: false)
        report()
    }

    func width(at path: IndexPath) -> CGFloat {
        let size = collectionView.bounds.size
        guard let part = parts[safe: path.section] else { return 0 }
        guard path.item < part.pages.count else { return min(size.width, 420) }
        return (size.height * (part.ratios[path.item] ?? Self.usualRatio)).rounded()
    }

    /// Une image arrivée change la largeur de sa page : ce que l'on regarde ne bouge pas.
    func setRatio(_ ratio: CGFloat, for page: Page) {
        for (section, part) in parts.enumerated() where part.chapter.key == page.chapterId {
            guard let item = part.pages.firstIndex(where: { $0.translationID == page.translationID }) else { continue }
            if let old = part.ratios[item], abs(old - ratio) < 0.003 { return }
            let place = place
            parts[section].ratios[item] = ratio
            relayout(keeping: place)
        }
    }

    /// Prévient le lecteur de la page regardée, et du chapitre quand il change.
    func report() {
        guard let place, let part = parts[safe: place.path.section], !part.pages.isEmpty else { return }
        if part.chapter != chapter {
            chapter = part.chapter
            shownPage = nil
            viewModel.chapter = part.chapter
            viewModel.pages = part.pages
            delegate?.setChapter(part.chapter)
            delegate?.setPages(part.pages)
            completeNext()
        }
        let isAfter = place.path.item >= part.pages.count
        var page = min(place.path.item + 1, part.pages.count)
        // au bout de la bande, la dernière page est lue même si elle n'atteint pas le milieu
        let edge = isLeftward
            ? collectionView.contentOffset.x <= 1
            : collectionView.contentOffset.x >= layout.collectionViewContentSize.width - collectionView.bounds.width - 1
        if edge, place.path.section == parts.count - 1, !isAfter { page = part.pages.count }
        guard page != shownPage else { return }
        shownPage = page
        delegate?.setCurrentPage(page, position: nil)
        preload(around: place.path)
    }

    /// Les pages qui arrivent sont chargées d'avance, pour connaître leur largeur avant de les voir.
    func preload(around path: IndexPath) {
        let count = max(2, UserDefaults.standard.integer(forKey: "Reader.pagesToPreload"))
        guard let part = parts[safe: path.section] else { return }
        let source = viewModel.source?.key ?? viewModel.manga.sourceKey
        for page in part.pages.dropFirst(path.item + 1).prefix(count) {
            guard page.zipURL == nil, let address = page.imageURL, let url = URL(string: address), !url.isFileURL else { continue }
            Task {
                let request = await ReaderPageView.imageRequest(url: url, context: page.context, sourceKey: source)
                _ = try? await ImagePipeline.shared.image(for: request)
            }
        }
    }
}

// MARK: - Chapitres voisins
private extension ReaderStripViewController {
    func part(_ chapter: AidokuRunner.Chapter, _ pages: [Page], next: AidokuRunner.Chapter?) -> Part {
        .init(chapter: chapter, pages: pages, next: next, ratios: Array(repeating: nil, count: pages.count))
    }

    func loadNeighbours() {
        guard let place else { return }
        if place.path.section == parts.count - 1, let last = parts.last, place.path.item >= last.pages.count - 3 { append() }
        if place.path.section == 0, place.path.item <= 1 { prepend() }
    }

    func append() {
        guard !isAppending, let last = parts.last, last.chapter == chapter, let next = last.next else { return }
        guard !parts.contains(where: { $0.chapter == next }) else { return }
        isAppending = true
        let generation = generation
        Task {
            defer { isAppending = false }
            let pages = await viewModel.preload(chapter: next).filter { $0.type == .imagePage && !$0.isTextPage }
            guard generation == self.generation, !pages.isEmpty, parts.last?.chapter == last.chapter else { return }
            let place = place
            // le lecteur ne connaît que le suivant du chapitre ouvert : celui-ci sera demandé en y arrivant
            parts.append(part(next, pages, next: nil))
            collectionView.reloadData()
            relayout(keeping: place)
        }
    }

    func prepend() {
        guard !isPrepending, let first = parts.first, first.chapter == chapter, let previous = delegate?.getPreviousChapter() else { return }
        guard !parts.contains(where: { $0.chapter == previous }) else { return }
        isPrepending = true
        let generation = generation
        Task {
            defer { isPrepending = false }
            let pages = await viewModel.preload(chapter: previous).filter { $0.type == .imagePage && !$0.isTextPage }
            guard generation == self.generation, !pages.isEmpty, parts.first?.chapter == first.chapter, var place else { return }
            parts.insert(part(previous, pages, next: first.chapter), at: 0)
            place.path.section += 1
            collectionView.reloadData()
            relayout(keeping: place)
        }
    }

    /// Une fois dans un nouveau chapitre, son suivant est connu.
    func completeNext() {
        guard let index = parts.firstIndex(where: { $0.chapter == chapter }), parts[index].next == nil else { return }
        guard let next = delegate?.getNextChapter() else { return }
        let old = parts[index]
        parts[index] = Part(chapter: old.chapter, pages: old.pages, next: next, ratios: old.ratios)
        let path = IndexPath(item: old.pages.count, section: index)
        (collectionView.cellForItem(at: path) as? StripInfoCell)?.show(old.chapter, next)
    }
}

// MARK: - Lecteur
extension ReaderStripViewController: ReaderReaderDelegate {
    func moveLeft() { turn(-1) }
    func moveRight() { turn(1) }

    private func turn(_ side: CGFloat) {
        let isAnimated = UserDefaults.standard.bool(forKey: "Reader.animatePageTransitions")
        scroll(to: collectionView.contentOffset.x + side * collectionView.bounds.width * 0.85, animated: isAnimated)
        if !isAnimated { settle() }
    }

    private var section: Int? { parts.firstIndex { $0.chapter == chapter } }

    private func page(for value: CGFloat) -> Int {
        let count = section.map { parts[$0].pages.count } ?? 1
        return Int((value * CGFloat(max(count - 1, 0))).rounded()) + 1
    }

    func sliderMoved(value: CGFloat) { delegate?.displayPage(page(for: value)) }

    func sliderStopped(value: CGFloat) {
        guard let section else { return }
        show(page: page(for: value), of: section)
        settle()
    }

    func setChapter(_ chapter: AidokuRunner.Chapter, startPage: Int) {
        self.chapter = chapter
        generation += 1
        let generation = generation
        shownPage = nil
        Task {
            let all = await viewModel.preload(chapter: chapter)
            guard generation == self.generation else { return }
            viewModel.chapter = chapter
            viewModel.pages = all
            delegate?.setPages(all)
            let pages = all.filter { $0.type == .imagePage && !$0.isTextPage }
            guard !pages.isEmpty else { return }
            parts = [part(chapter, pages, next: delegate?.getNextChapter())]
            zoomView.setZoomScale(1, animated: false)
            collectionView.reloadData()
            relayout(keeping: nil)
            show(page: startPage, of: 0)
            loadNeighbours()
        }
    }

    /// Le défilement s'est arrêté.
    fileprivate func settle() {
        report()
        completeNext()
        loadNeighbours()
    }
}

// MARK: - Liste
extension ReaderStripViewController: UICollectionViewDataSource, UICollectionViewDelegate {
    func numberOfSections(in collectionView: UICollectionView) -> Int { parts.count }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { parts[section].pages.count + 1 }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        let part = parts[path.section]
        guard path.item < part.pages.count else {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "passage", for: path)
            (cell as? StripInfoCell)?.show(part.chapter, part.next)
            return cell
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "page", for: path)
        let page = part.pages[path.item]
        (cell as? StripPageCell)?.show(page, source: viewModel.source?.key ?? viewModel.manga.sourceKey, store: store) { [weak self] ratio in
            self?.setRatio(ratio, for: page)
        }
        return cell
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === collectionView, scrollView.isDragging || scrollView.isDecelerating else { return }
        report()
        loadNeighbours()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { settle() }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if UserDefaults.standard.bool(forKey: "Reader.hideBarsOnSwipe") { delegate?.hideBars() }
        if !decelerate { settle() }
    }
}

// MARK: - Cellules
private final class StripPageCell: UICollectionViewCell {
    private var pageView: ReaderPageView?
    private var work: Task<Void, Never>?
    private lazy var retry: UIButton = {
        let button = UIButton(configuration: .borderless())
        button.configuration?.title = NSLocalizedString("RELOAD")
        button.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            button.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
        return button
    }()

    func show(_ page: Page, source: String, store: ReaderTemporaryPageStore, onRatio: @escaping (CGFloat) -> Void) {
        clear()
        let view = ReaderPageView(temporaryPageStore: store)
        view.allowsRotation = false
        view.translatesAutoresizingMaskIntoConstraints = false
        contentView.insertSubview(view, at: 0)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: contentView.topAnchor),
            view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
        ])
        pageView = view
        work = Task { [weak self, weak view] in
            let isLoaded = await view?.setPage(page, sourceId: source) == true
            guard !Task.isCancelled, let self, let view, self.pageView === view else { return }
            if isLoaded, let size = view.imageView.image?.size, size.height > 0 {
                onRatio(size.width / size.height)
            } else {
                self.retry.isHidden = false
                self.retry.removeTarget(nil, action: nil, for: .allEvents)
                self.retry.addAction(UIAction(identifier: .init("retry")) { [weak self] _ in
                    self?.show(page, source: source, store: store, onRatio: onRatio)
                }, for: .touchUpInside)
            }
        }
    }

    private func clear() {
        work?.cancel()
        work = nil
        pageView?.removeFromSuperview()
        pageView = nil
        retry.isHidden = true
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        clear()
    }
}

private final class StripInfoCell: UICollectionViewCell {
    private let info = ReaderInfoPageView(type: .next)

    override init(frame: CGRect) {
        super.init(frame: frame)
        info.backgroundColor = .clear
        info.frame = contentView.bounds
        info.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(info)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ chapter: AidokuRunner.Chapter, _ next: AidokuRunner.Chapter?) {
        info.nextChapter = next
        info.currentChapter = chapter
    }
}

// MARK: - Mise en page
/// Une seule rangée. De droite à gauche, la première page est tout à droite.
private final class StripLayout: UICollectionViewLayout {
    var isLeftward = true
    var width: ((IndexPath) -> CGFloat)?

    private var attributes: [UICollectionViewLayoutAttributes] = []
    private var firsts: [Int] = []
    private var total: CGFloat = 0

    override var collectionViewContentSize: CGSize { .init(width: total, height: collectionView?.bounds.height ?? 0) }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        attributes = []
        firsts = []
        total = 0
        let height = collectionView.bounds.height
        for section in 0..<collectionView.numberOfSections {
            firsts.append(attributes.count)
            for item in 0..<collectionView.numberOfItems(inSection: section) {
                let path = IndexPath(item: item, section: section)
                let value = UICollectionViewLayoutAttributes(forCellWith: path)
                let width = width?(path) ?? 0
                value.frame = CGRect(x: total, y: 0, width: width, height: height)
                total += width
                attributes.append(value)
            }
        }
        guard isLeftward else { return }
        for value in attributes { value.frame.origin.x = total - value.frame.maxX }
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        attributes.filter { $0.frame.intersects(rect) }
    }

    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
        firsts[safe: path.section].flatMap { attributes[safe: $0 + path.item] }
    }

    override func shouldInvalidateLayout(forBoundsChange bounds: CGRect) -> Bool { bounds.size != collectionView?.bounds.size }

    func frame(at path: IndexPath) -> CGRect? { layoutAttributesForItem(at: path)?.frame }

    func item(nearest x: CGFloat) -> (IndexPath, CGRect)? {
        attributes.min { distance($0.frame, x) < distance($1.frame, x) }.map { ($0.indexPath, $0.frame) }
    }

    private func distance(_ frame: CGRect, _ x: CGFloat) -> CGFloat { max(frame.minX - x, x - frame.maxX, 0) }
}
