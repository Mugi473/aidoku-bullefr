//
//  PrivacyCover.swift
//  Yomibulle
//
//  Écran noir dans le multitâche, pour ne pas montrer la bibliothèque ni la page en cours.
//

import UIKit

@MainActor
final class PrivacyCover {
    nonisolated static let key = "Yomibulle.ecranNoir"
    private var window: UIWindow?

    static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    var isShown: Bool { window != nil }

    /// Une fenêtre à part : elle passe aussi devant le lecteur, les feuilles et les alertes.
    func show(in scene: UIScene) {
        guard Self.isOn, window == nil, let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = CoverViewController()
        window.isHidden = false
        self.window = window
    }

    func hide() {
        window?.isHidden = true
        window = nil
    }

    private final class CoverViewController: UIViewController {
        override var prefersStatusBarHidden: Bool { true }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            let icon = UIImageView(image: UIImage(systemName: "lock.shield.fill"))
            icon.tintColor = .white
            icon.contentMode = .scaleAspectFit
            icon.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(icon)
            NSLayoutConstraint.activate([
                icon.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                icon.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 44),
                icon.heightAnchor.constraint(equalToConstant: 48)
            ])
        }
    }
}
