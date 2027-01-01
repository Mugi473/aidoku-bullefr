//
//  NavigationController.swift
//  Aidoku (iOS)
//
//  Created by axiel7 on 11/02/2024.
//

import UIKit

class NavigationController: UINavigationController {
    /// Boutons « Traduction » et « Synchronisation » sur tous les écrans de cet onglet.
    var showsYomibulleBar = false

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        // un écran SwiftUI peut refaire sa barre : les boutons sont remis s'ils manquent
        if showsYomibulleBar, let topViewController { YomibulleBar.install(in: topViewController) }
    }

    override func pushViewController(_ viewController: UIViewController, animated: Bool) {
        super.pushViewController(viewController, animated: animated)
        if showsYomibulleBar { YomibulleBar.install(in: viewController) }
    }

    // This is a workaround to fix an iOS bug that occurs when mixing UIKit with SwiftUI,
    // that causes the current TabBarItem title to be lost when navigating inside SwiftUI views.
    // See: https://stackoverflow.com/questions/62662313/uitabbar-containing-swiftui-view
    private var storedTabBarItem: UITabBarItem?
    override var tabBarItem: UITabBarItem! {
        get { storedTabBarItem ?? super.tabBarItem }
        set { storedTabBarItem = newValue }
    }

    // fix for incognito mode banner status bar text being the wrong color sometimes on ios 26+
    override var preferredStatusBarStyle: UIStatusBarStyle {
        if AppSettings.general.incognitoMode.get() {
            traitCollection.userInterfaceStyle == .light ? .darkContent : .lightContent
        } else {
            .default
        }
    }

    override var isToolbarHidden: Bool {
        didSet {
            (tabBarController as? TabBarController)?.updateLibraryRefreshAccessoryPosition()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        (tabBarController as? TabBarController)?.updateLibraryRefreshAccessoryPosition()
    }
}
