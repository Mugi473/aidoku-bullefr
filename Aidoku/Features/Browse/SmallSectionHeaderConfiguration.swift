//
//  SmallSectionHeaderConfiguration.swift
//  Aidoku (iOS)
//
//  Created by Skitty on 12/31/22.
//

import UIKit

struct SmallSectionHeaderConfiguration: UIContentConfiguration {

    var title: String?
    /// Yomibulle : bouton à droite du titre.
    var buttonTitle: String?
    var isBusy = false
    var onButton: (() -> Void)?

    func makeContentView() -> UIView & UIContentView {
        SmallSectionHeaderContentView(self)
    }

    func updated(for state: UIConfigurationState) -> Self {
        self
    }
}

class SmallSectionHeaderContentView: UIView, UIContentView {

    var configuration: UIContentConfiguration {
        didSet {
            configure()
        }
    }

    let titleLabel = UILabel()
    private lazy var button = UIButton(configuration: .plain(), primaryAction: UIAction { [weak self] _ in
        (self?.configuration as? SmallSectionHeaderConfiguration)?.onButton?()
    })

    init(_ configuration: UIContentConfiguration) {
        self.configuration = configuration
        super.init(frame: .zero)

        titleLabel.font = .systemFont(ofSize: 16, weight: .medium)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)
        button.configuration?.contentInsets = .init(top: 6, leading: 12, bottom: 6, trailing: 4)
        button.configuration?.imagePadding = 6
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: layoutMarginsGuide.trailingAnchor, constant: -12),
            button.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        configure()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure() {
        guard let configuration = configuration as? SmallSectionHeaderConfiguration else { return }
        titleLabel.text = configuration.title
        button.isHidden = configuration.buttonTitle == nil
        button.isEnabled = !configuration.isBusy
        button.configuration?.showsActivityIndicator = configuration.isBusy
        button.configuration?.attributedTitle = AttributedString(
            configuration.buttonTitle ?? "",
            attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15, weight: .medium)])
        )
    }
}
