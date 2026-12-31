//
//  ReaderToolbarView.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 8/15/22.
//  Yomibulle : la barre d'avancement avec la page en cours et le total de chaque côté.
//

import UIKit

class ReaderToolbarView: UIView {
    var currentPageValue: Int? {
        didSet {
            if oldValue != currentPageValue {
                let feedbackGenerator = UISelectionFeedbackGenerator()
                feedbackGenerator.selectionChanged()
            }
        }
    }
    var currentPage: Int? {
        didSet { updatePageLabels() }
    }
    var totalPages: Int? {
        didSet { updatePageLabels() }
    }

    let sliderView = ReaderSliderView()
    private let leftLabel = UILabel()
    private let rightLabel = UILabel()

    init() {
        super.init(frame: .zero)
        for label in [leftLabel, rightLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
            label.textAlignment = .center
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            label.widthAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
        }
        sliderView.semanticContentAttribute = .playback // for rtl languages
        let stack = UIStackView(arrangedSubviews: [leftLabel, sliderView, rightLabel])
        stack.semanticContentAttribute = .playback
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func displayPage(_ page: Int) {
        guard let totalPages else { return }
        let page = min(max(page, 1), max(totalPages, 1))
        show(page, of: totalPages)
        currentPageValue = page
    }

    func updatePageLabels() {
        guard let currentPage, let totalPages else {
            leftLabel.text = nil
            rightLabel.text = nil
            return
        }
        show(min(max(currentPage, 1), max(totalPages, 1)), of: totalPages)
    }

    /// Un manga se lit de droite à gauche : la page en cours est du côté du départ.
    private func show(_ page: Int, of total: Int) {
        let isForward = sliderView.direction == .forward
        leftLabel.text = String(isForward ? page : total)
        rightLabel.text = String(isForward ? total : page)
        accessibilityLabel = String(format: NSLocalizedString("%i_OF_%i"), page, total)
    }

    func updateSliderPosition() {
        guard let currentPage = currentPage, let totalPages = totalPages else { return }
        sliderView.move(toValue: CGFloat(currentPage - 1) / max(CGFloat(totalPages - 1), 1))
    }
}
