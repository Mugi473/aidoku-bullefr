//
//  LibraryCategorySelectionHeader.swift
//  Aidoku
//
//  Created by Skitty on 2/25/26.
//  Yomibulle : les catégories sont des onglets, avec le nombre de séries de chacune.
//

import UIKit

protocol LibraryCategorySelectionHeaderDelegate: AnyObject {
    func optionSelected(_ indexPath: IndexPath)
}

class LibraryCategorySelectionHeader: UICollectionReusableView {
    static let height: CGFloat = 46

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

    private let scrollView = UIScrollView()
    private let stackView = UIStackView()
    private let line = UIView()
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
        // les couvertures passent dessous en défilant
        backgroundColor = .systemBackground
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.scrollsToTop = false
        stackView.axis = .horizontal
        stackView.spacing = 4
        line.backgroundColor = .separator
        addSubview(scrollView)
        scrollView.addSubview(stackView)
        addSubview(line)
    }

    func constrain() {
        for view in [scrollView, stackView, line] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 8),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -8),
            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stackView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 0.5)
        ])
    }

    private func updateTabs() {
        for tab in tabs { tab.button.removeFromSuperview() }
        tabs = options.enumerated().flatMap { section, content in
            content.options.enumerated().map { row, title in
                let path = IndexPath(row: row, section: section)
                let button = CategoryTab(
                    title: title,
                    count: content.counts[safe: row] ?? nil,
                    icon: lockedOptions.contains(path) ? "lock.fill" : nil
                )
                button.addAction(UIAction { [weak self] _ in self?.setSelectedOption(path) }, for: .touchUpInside)
                stackView.addArrangedSubview(button)
                return (path, button)
            }
        }
        showSelection(animated: false)
    }

    private func showSelection(animated: Bool) {
        for tab in tabs { tab.button.isSelected = tab.path == selected }
        guard let button = tabs.first(where: { $0.path == selected })?.button else { return }
        layoutIfNeeded()
        scrollView.scrollRectToVisible(button.frame.insetBy(dx: -40, dy: 0), animated: animated)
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

/// Nom, nombre de séries et trait sous l'onglet choisi.
private final class CategoryTab: UIButton {
    private let mark = UIView()

    init(title: String, count: Int?, icon: String?) {
        super.init(frame: .zero)
        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = .init(top: 8, leading: 10, bottom: 8, trailing: 10)
        configuration.imagePadding = 5
        if let icon {
            configuration.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 11))
        }
        configurationUpdateHandler = { [weak self] button in
            let color: UIColor = button.isSelected ? .tintColor : .secondaryLabel
            var name = AttributedString(title)
            name.font = .systemFont(ofSize: 15, weight: button.isSelected ? .semibold : .medium)
            name.foregroundColor = color
            if let count {
                var number = AttributedString("  \(count)")
                number.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                number.foregroundColor = button.isSelected ? color : .tertiaryLabel
                name += number
            }
            button.configuration?.attributedTitle = name
            button.configuration?.baseForegroundColor = color
            button.configuration?.background.backgroundColor = .clear
            self?.mark.isHidden = !button.isSelected
        }
        self.configuration = configuration
        titleLabel?.numberOfLines = 1
        accessibilityLabel = count.map { "\(title), \($0) séries" } ?? title

        mark.backgroundColor = .tintColor
        mark.layer.cornerRadius = 1.5
        mark.isUserInteractionEnabled = false
        mark.translatesAutoresizingMaskIntoConstraints = false
        addSubview(mark)
        NSLayoutConstraint.activate([
            mark.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            mark.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            mark.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            mark.heightAnchor.constraint(equalToConstant: 3)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
