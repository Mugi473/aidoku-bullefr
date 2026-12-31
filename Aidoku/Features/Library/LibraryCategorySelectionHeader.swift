//
//  LibraryCategorySelectionHeader.swift
//  Aidoku
//
//  Created by Skitty on 2/25/26.
//  Yomibulle : une barre arrondie en verre, avec une pastille par catégorie et son nombre de séries.
//

import UIKit

protocol LibraryCategorySelectionHeaderDelegate: AnyObject {
    func optionSelected(_ indexPath: IndexPath)
}

class LibraryCategorySelectionHeader: UICollectionReusableView {
    private static let barHeight: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 38 : 44
    private static let top: CGFloat = 4
    /// Le bandeau de mise à jour s'ajoute sous les catégories.
    static func height(showsTabs: Bool, showsBanner: Bool, showsSearch: Bool) -> CGFloat {
        let rows = (showsTabs ? [barHeight] : []) + (showsBanner ? [LibraryRefreshBanner.height] : []) + (showsSearch ? [searchHeight] : [])
        return top + rows.reduce(0, +) + CGFloat(max(0, rows.count - 1)) * 8 + 12
    }

    weak var delegate: LibraryCategorySelectionHeaderDelegate?

    struct Section: Equatable {
        var title: String?
        var options: [String] = []
        /// Nombre de séries de chaque onglet, s'il est connu.
        var counts: [Int?] = []
    }
    var options: [Section] = [] {
        didSet { if options != oldValue { updateTabs() } }
    }
    var lockedOptions: [IndexPath] = [] {
        didSet { if lockedOptions != oldValue { updateTabs() } }
    }
    /// Onglets qui existent sans être affichés.
    var hiddenOptions: [IndexPath] = [] {
        didSet { if hiddenOptions != oldValue { updateTabs() } }
    }

    let banner = LibraryRefreshBanner()
    var showsBanner = false { didSet { placeRows() } }

    private static let searchHeight: CGFloat = 32
    /// Titre cherché dans la bibliothèque, à chercher aussi dans les sources.
    var searchText = "" { didSet { placeRows() } }
    var onSearch: ((String) -> Void)?
    private let searchButton = UIButton(type: .system)
    private var searchTop: NSLayoutConstraint?
    var showsTabs = true {
        didSet { placeRows() }
    }

    private func placeRows() {
        bar.isHidden = !showsTabs
        banner.isHidden = !showsBanner
        searchButton.isHidden = searchText.isEmpty
        searchButton.setTitle("Rechercher « \(searchText) » dans les sources", for: .normal)
        var y = Self.top + (showsTabs ? Self.barHeight + 8 : 0)
        bannerTop?.constant = y
        if showsBanner { y += LibraryRefreshBanner.height + 8 }
        searchTop?.constant = y
    }

    private var bannerTop: NSLayoutConstraint?

    private let bar = UIVisualEffectView()
    private let scrollView = UIScrollView()
    private let stackView = UIStackView()
    private let highlight = UIView()
    private var tabs: [(path: IndexPath, button: UIButton)] = []

    private(set) var selected = IndexPath(row: 0, section: 0)

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
        constrain()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure() {
        if #available(iOS 26.0, *) {
            let glass = UIGlassEffect(style: .regular)
            glass.isInteractive = true
            bar.effect = glass
            bar.cornerConfiguration = .capsule()
        } else {
            bar.effect = UIBlurEffect(style: .systemMaterial)
            bar.layer.cornerRadius = Self.barHeight / 2
            bar.clipsToBounds = true
        }
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.scrollsToTop = false
        scrollView.layer.cornerRadius = Self.barHeight / 2
        scrollView.clipsToBounds = true
        stackView.axis = .horizontal
        stackView.spacing = 2
        highlight.backgroundColor = .tertiarySystemFill
        highlight.isUserInteractionEnabled = false
        addSubview(bar)
        banner.isHidden = true
        addSubview(banner)
        searchButton.isHidden = true
        searchButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        searchButton.titleLabel?.lineBreakMode = .byTruncatingMiddle
        searchButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onSearch?(self.searchText)
        }, for: .touchUpInside)
        addSubview(searchButton)
        bar.contentView.addSubview(scrollView)
        scrollView.addSubview(highlight)
        scrollView.addSubview(stackView)
    }

    func constrain() {
        for view in [bar, scrollView, stackView, banner, searchButton] as [UIView] { view.translatesAutoresizingMaskIntoConstraints = false }
        let content = bar.contentView
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: 16),
            // la barre s'arrête après la dernière catégorie, ou au bord de l'écran
            bar.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -16),
            bar.topAnchor.constraint(equalTo: topAnchor, constant: Self.top),
            bar.heightAnchor.constraint(equalToConstant: Self.barHeight),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: content.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 4),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -4),
            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 4),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -4),
            stackView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor, constant: -8)
        ])
        let top = banner.topAnchor.constraint(equalTo: topAnchor, constant: Self.top + Self.barHeight + 8)
        bannerTop = top
        let searchTop = searchButton.topAnchor.constraint(equalTo: topAnchor, constant: Self.top + Self.barHeight + 8)
        self.searchTop = searchTop
        NSLayoutConstraint.activate([
            searchTop,
            searchButton.heightAnchor.constraint(equalToConstant: Self.searchHeight),
            searchButton.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.centerXAnchor),
            searchButton.widthAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.widthAnchor, constant: -32)
        ])
        let wide = banner.widthAnchor.constraint(equalTo: safeAreaLayoutGuide.widthAnchor, constant: -32)
        wide.priority = .defaultHigh
        NSLayoutConstraint.activate([
            top, wide,
            banner.widthAnchor.constraint(lessThanOrEqualToConstant: 620),
            banner.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.centerXAnchor),
            banner.heightAnchor.constraint(equalToConstant: LibraryRefreshBanner.height)
        ])
        // au centre sur iPad, à gauche sur iPhone
        let side = UIDevice.current.userInterfaceIdiom == .pad
            ? bar.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.centerXAnchor)
            : bar.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 16)
        side.isActive = true
        let width = scrollView.frameLayoutGuide.widthAnchor.constraint(equalTo: scrollView.contentLayoutGuide.widthAnchor)
        // trop de catégories : la barre défile, les noms ne se resserrent pas
        width.priority = .init(200)
        width.isActive = true
    }

    // les couvertures restent touchables à côté de la barre
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let view = super.hitTest(point, with: event)
        return view === self ? nil : view
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeHighlight()
    }

    private func updateTabs() {
        for tab in tabs { tab.button.removeFromSuperview() }
        tabs = options.enumerated().flatMap { section, content in
            content.options.enumerated().compactMap { row, title -> (IndexPath, UIButton)? in
                let path = IndexPath(row: row, section: section)
                guard !hiddenOptions.contains(path) else { return nil }
                let button = CategoryTab(title: title, count: content.counts[safe: row] ?? nil, isLocked: lockedOptions.contains(path))
                button.addAction(UIAction { [weak self] _ in self?.setSelectedOption(path) }, for: .touchUpInside)
                stackView.addArrangedSubview(button)
                return (path, button)
            }
        }
        showSelection(animated: false)
    }

    private func placeHighlight() {
        guard let button = tabs.first(where: { $0.path == selected })?.button else { return highlight.isHidden = true }
        highlight.isHidden = false
        highlight.frame = stackView.convert(button.frame, to: scrollView)
        highlight.layer.cornerRadius = highlight.bounds.height / 2
    }

    private func showSelection(animated: Bool) {
        for tab in tabs { tab.button.isSelected = tab.path == selected }
        guard let button = tabs.first(where: { $0.path == selected })?.button else { return highlight.isHidden = true }
        layoutIfNeeded()
        if animated {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) { self.placeHighlight() }
        } else {
            placeHighlight()
        }
        scrollView.scrollRectToVisible(stackView.convert(button.frame, to: scrollView).insetBy(dx: -40, dy: 0), animated: animated)
    }

    func setSelectedOption(_ indexPath: IndexPath) {
        guard selected != indexPath else { return }
        selected = indexPath
        showSelection(animated: window != nil)
        delegate?.optionSelected(indexPath)
    }

    /// Onglet voisin, en faisant glisser la bibliothèque.
    func move(by offset: Int) {
        guard
            let index = tabs.firstIndex(where: { $0.path == selected }),
            let tab = tabs[safe: index + offset]
        else { return }
        setSelectedOption(tab.path)
    }
}

/// Nom de la catégorie et nombre de séries dans un petit badge.
private final class CategoryTab: UIButton {
    private let nameLabel = UILabel()
    private let countLabel = UILabel()
    private let badge = UIView()
    private let lock = UIImageView(image: UIImage(systemName: "lock.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11)))

    override var isSelected: Bool { didSet { updateColors() } }
    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }

    init(title: String, count: Int?, isLocked: Bool) {
        super.init(frame: .zero)
        nameLabel.text = title
        nameLabel.font = .systemFont(ofSize: 15, weight: .medium)
        countLabel.text = count.map(String.init)
        countLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        badge.backgroundColor = .quaternarySystemFill
        badge.layer.cornerRadius = 9
        badge.isHidden = count == nil
        lock.isHidden = !isLocked
        for label in [nameLabel, countLabel] { label.setContentCompressionResistancePriority(.required, for: .horizontal) }
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(countLabel)

        let stack = UIStackView(arrangedSubviews: [lock, nameLabel, badge])
        stack.alignment = .center
        stack.spacing = 5
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: count == nil ? -11 : -9),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            badge.heightAnchor.constraint(equalToConstant: 18),
            countLabel.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 5),
            countLabel.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -5),
            countLabel.centerYAnchor.constraint(equalTo: badge.centerYAnchor)
        ])
        accessibilityLabel = count.map { "\(title), \($0) séries" } ?? title
        updateColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func updateColors() {
        nameLabel.textColor = isSelected ? .label : .secondaryLabel
        lock.tintColor = nameLabel.textColor
        countLabel.textColor = .label
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }
}
