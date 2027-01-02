//
//  TabBarController.swift
//  Aidoku
//
//  Created by Skitty on 7/26/25.
//

import Combine
import SwiftUI
import SwiftUIIntrospect

class TabBarController: UITabBarController {
    private var originalFrame: CGRect = .zero
    private var shrunkFrame: CGRect = .zero
    private var cancellables: [AnyCancellable] = []

    private var settingsPath: NavigationCoordinator?
    private var previousSelectedIndex: Int?

    private weak var browseNavigationController: UINavigationController?
    private weak var historyNavigationController: UINavigationController?
    private var searchNavigationController: UINavigationController?
    private var controllers: [MainTab: UIViewController] = [:]
    /// Gardé même masqué, pour revenir dans le même état.
    private var searchTab: AnyObject?

    private let searchController = SearchViewController()

    override func viewDidLoad() {
        super.viewDidLoad()

        delegate = self

        let libraryViewController = NavigationController(rootViewController: LibraryViewController())
        let browseViewController = NavigationController(rootViewController: BrowseViewController())
        let searchViewController = NavigationController(rootViewController: searchController)
        searchNavigationController = searchViewController
        browseNavigationController = browseViewController

        let historyPath = NavigationCoordinator(rootViewController: nil)
        let historyHostingController = UIHostingController(rootView: HistoryView()
            .environmentObject(historyPath))
        historyPath.rootViewController = historyHostingController
        let historyViewController = NavigationController(rootViewController: historyHostingController)
        historyNavigationController = historyViewController

        let updatesPath = NavigationCoordinator(rootViewController: nil)
        let updatesHostingController = UIHostingController(rootView: UpdatesTab().environmentObject(updatesPath))
        updatesPath.rootViewController = updatesHostingController
        updatesHostingController.navigationItem.title = "Mises à jour"
        let updatesViewController = NavigationController(rootViewController: updatesHostingController)
        updatesViewController.navigationBar.prefersLargeTitles = true

        let settingsPath = NavigationCoordinator(rootViewController: nil)
        let settingsViewController: UIViewController
        if #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom != .pad {
            settingsViewController = UIHostingController(
                rootView: NavigationStack {
                    SettingsView()
                        .environmentObject(settingsPath)
                }.introspect(.navigationStack, on: .iOS(.v26, .v27)) { entity in
                    settingsPath.rootViewController = entity
                }
            )
        } else if UIDevice.current.userInterfaceIdiom == .pad {
            settingsViewController = SettingsSplitViewController(path: settingsPath)
        } else {
            // this breaks the zoom transitions from the toolbar buttons in the backups setting page on ios 18 / ipads
            let hosting = UIHostingController(rootView: SettingsView().environmentObject(settingsPath))
            let entity = NavigationController(rootViewController: hosting)
            entity.navigationBar.prefersLargeTitles = true
            settingsPath.rootViewController = entity
            settingsViewController = entity
        }
        self.settingsPath = settingsPath

        // boutons « Traduction » et « Synchronisation », à gauche des onglets
        for controller in [libraryViewController, browseViewController, historyViewController, searchViewController, updatesViewController] {
            controller.showsYomibulleBar = true
            if let root = controller.viewControllers.first { YomibulleBar.install(in: root) }
        }

        libraryViewController.navigationBar.prefersLargeTitles = true
        browseViewController.navigationBar.prefersLargeTitles = true
        historyViewController.navigationBar.prefersLargeTitles = true
        searchViewController.navigationBar.prefersLargeTitles = true

        controllers = [
            .library: libraryViewController,
            .updates: updatesViewController,
            .browse: browseViewController,
            .history: historyViewController,
            .settings: settingsViewController
        ]
        for tab in MainTab.allCases where tab != .search {
            controllers[tab]?.tabBarItem = UITabBarItem(title: tab.title, image: UIImage(systemName: tab.symbol), selectedImage: nil)
        }
        searchViewController.tabBarItem = UITabBarItem(tabBarSystemItem: .search, tag: 0)
        showTabs()
        NotificationCenter.default.publisher(for: MainTab.didChange)
            .sink { [weak self] _ in self?.showTabs() }
            .store(in: &cancellables)

        let updateCount = AppSettings.browse.updateCount.get()
        browseViewController.tabBarItem.badgeValue = updateCount > 0 ? String(updateCount) : nil

        NotificationCenter.default.publisher(for: .init(AppSettings.general.incognitoMode.key))
            .sink { [weak self] _ in
                self?.updateFrame(animated: true)
            }
            .store(in: &cancellables)
    }

    /// Onglets dans l'ordre choisi. Chaque écran garde son état.
    private func showTabs() {
        let shown = MainTab.shown
        if #available(iOS 26.0, *) {
            let known = Dictionary(tabs.map { ($0.identifier, $0) }) { first, _ in first }
            let selected = selectedTab?.identifier
            let fixedTabs = shown.compactMap { tab -> UITab? in
                guard let controller = controllers[tab] else { return nil }
                if let known = known[tab.rawValue] { return known }
                let item = UITab(title: tab.title, image: UIImage(systemName: tab.symbol), identifier: tab.rawValue) { _ in controller }
                item.allowsHiding = false
                item.preferredPlacement = .fixed
                return item
            }
            let searchItem = (searchTab as? UISearchTab) ?? {
                let searchTab = UISearchTab { [weak self] _ in self?.searchNavigationController ?? UIViewController() }
                searchTab.automaticallyActivatesSearch = true
                self.searchTab = searchTab
                return searchTab
            }()
            tabs = fixedTabs + (shown.contains(.search) ? [searchItem] : [])
            if let selected, let tab = tabs.first(where: { $0.identifier == selected }) { selectedTab = tab }
        } else {
            let selected = selectedViewController
            var list = shown.compactMap { controllers[$0] }
            if shown.contains(.search), let searchNavigationController { list.insert(searchNavigationController, at: max(list.count - 1, 0)) }
            viewControllers = list
            if let selected, list.contains(selected) { selectedViewController = selected }
        }
    }

    func updateFrame(animated: Bool = false) {
        if originalFrame == .zero {
            let bannerHeight = (UIApplication.shared.connectedScenes.first?.delegate as? SceneDelegate)?.totalBannerHeight ?? 0
            originalFrame = view.frame
            shrunkFrame = .init(
                x: originalFrame.origin.x,
                y: originalFrame.origin.y + bannerHeight,
                width: originalFrame.width,
                height: originalFrame.height - bannerHeight
            )
        }
        func commit() {
            if AppSettings.general.incognitoMode.get() {
                view.frame = shrunkFrame
            } else {
                view.frame = originalFrame
            }
        }
        if animated {
            UIView.animate(withDuration: CATransaction.animationDuration()) {
                commit()
            }
        } else {
            commit()
        }
    }
}

extension TabBarController {
    func search(for query: String) {
        // onglet masqué : la recherche s'ouvre dans Parcourir
        guard MainTab.shown.contains(.search) else {
            let controller = SearchViewController()
            let host = MainTab.shown.contains(.browse) ? browseNavigationController : selectedViewController as? UINavigationController
            guard let host = host ?? controllers[.library] as? UINavigationController else { return }
            selectedViewController = host
            // en une fois : un retour puis une ouverture dans le même instant que le changement d'onglet laissent parfois l'écran vide
            host.setViewControllers(Array(host.viewControllers.prefix(1)) + [controller], animated: false)
            controller.search(for: query)
            return
        }

        if #available(iOS 26.0, *) {
            selectedTab = tabs.last
        } else {
            selectedViewController = searchNavigationController
        }

        searchNavigationController?.popToRootViewController(animated: false)
        searchController.search(for: query)
    }

    /// Appelé par les écrans d'Aidoku. Yomibulle montre l'avancée de la bibliothèque ailleurs : il n'y a pas de bandeau à déplacer.
    func setTabBarHidden(_ hidden: Bool) {
        if #available(iOS 18.0, *) { isTabBarHidden = hidden }
    }

    override func viewDidLayoutSubviews() {
        updateFrame()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        originalFrame = .init(origin: self.originalFrame.origin, size: size)
        shrunkFrame = self.originalFrame
        coordinator.animate { _ in
            self.view.setNeedsLayout()
        } completion: { _ in
            let bannerHeight = (UIApplication.shared.connectedScenes.first?.delegate as? SceneDelegate)?.totalBannerHeight ?? 0
            self.shrunkFrame = .init(
                x: self.originalFrame.origin.x,
                y: self.originalFrame.origin.y + bannerHeight,
                width: self.originalFrame.width,
                height: self.originalFrame.height - bannerHeight
            )
            self.updateFrame(animated: true)
        }
    }
}

extension TabBarController: UITabBarControllerDelegate {
    @available(iOS 18.0, *)
    func tabBarController(_ tabBarController: UITabBarController, didSelectTab selectedTab: UITab, previousTab: UITab?) {
        checkForSettingsPop()
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        if #unavailable(iOS 18.0) {
            checkForSettingsPop()
        }
    }

    @available(iOS 18.0, *)
    func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
        if tab === tabBarController.selectedTab {
            checkForHistoryReselection()
        }
        return true
    }

    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
        if viewController === selectedViewController {
            checkForHistoryReselection()
        }
        return true
    }

    // when the history tab is selected while it's already showing the top of the history list,
    // let the history view know so that it can continue reading the last opened manga
    private func checkForHistoryReselection() {
        guard
            AppSettings.library.continueReadingOnReselect.get(),
            let historyNavigationController,
            selectedViewController === historyNavigationController,
            // if there's anything pushed on top, the default behavior pops back to the history list
            historyNavigationController.viewControllers.count == 1,
            // if the list isn't at the top, the default behavior scrolls it there
            let scrollView = historyNavigationController.topViewController?.view.firstScrollView(),
            scrollView.isScrolledToTop
        else { return }
        NotificationCenter.default.post(name: .historyTabReselected, object: nil)
    }

    private func checkForSettingsPop() {
        if selectedIndex == previousSelectedIndex, selectedViewController === controllers[.settings] {
            if let split = selectedViewController as? SettingsSplitViewController {
                split.popToRoot()
            } else {
                settingsPath?.navigationController?.popToRootViewController(animated: true)
            }
        }
        previousSelectedIndex = selectedIndex
    }
}

// MARK: - Keyboard Shortcuts
extension TabBarController {
    override var keyCommands: [UIKeyCommand]? {
        tabBar.items?.enumerated().map { index, item in
            UIKeyCommand(
                title: item.title ?? "Tab \(index + 1)",
                action: #selector(selectTab),
                input: "\(index + 1)",
                modifierFlags: .shiftOrCommand,
                alternates: [],
                attributes: [],
                state: .off
            )
        }
    }

    @objc private func selectTab(sender: UIKeyCommand) {
        guard
            let input = sender.input,
            let newIndex = Int(input),
            newIndex >= 1 && newIndex <= (tabBar.items?.count ?? 0)
        else { return }
        selectedIndex = newIndex - 1
    }

    override var canBecomeFirstResponder: Bool { true }
}
