//
//  SettingsSplit.swift
//  Yomibulle
//
//  Paramètres de l'iPad en deux colonnes, comme l'app Réglages : les rubriques à gauche,
//  leur contenu à droite. Chaque colonne défile seule. L'iPhone garde ses pages.
//

import AidokuRunner
import SwiftUI
import UIKit

/// Rubrique ouverte à droite, et façon d'en ouvrir une autre.
@MainActor
final class SettingsSplitState: ObservableObject {
    @Published fileprivate(set) var selected: String?
    fileprivate var show: ((Setting, PageSetting, Setting?) -> Void)?

    func open(_ setting: Setting, _ page: PageSetting, scrollTo: Setting? = nil) {
        selected = setting.title
        show?(setting, page, scrollTo)
    }
}

/// Absent sur iPhone : une rubrique s'ouvre alors par-dessus le menu.
private struct SettingsSplitKey: EnvironmentKey {
    static var defaultValue: SettingsSplitState? { nil }
}

extension EnvironmentValues {
    var settingsSplit: SettingsSplitState? {
        get { self[SettingsSplitKey.self] }
        set { self[SettingsSplitKey.self] = newValue }
    }
}

/// Ligne d'une rubrique dans la colonne de gauche.
struct SettingsSplitRow: View {
    @ObservedObject var state: SettingsSplitState
    let setting: Setting
    let page: PageSetting
    let open: () -> Void

    var body: some View {
        let isSelected = state.selected == setting.title
        Button(action: open) {
            HStack(spacing: 15) {
                if let icon = page.icon {
                    SettingHeaderView.iconView(source: nil, icon: SettingHeaderView.Icon.from(icon), size: 29)
                }
                Text(setting.title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .listRowBackground(isSelected ? Color(uiColor: .systemGray4) : nil)
    }
}

final class SettingsSplitViewController: UISplitViewController, UISplitViewControllerDelegate {
    private let state: SettingsSplitState
    private let path: NavigationCoordinator
    private let menu: NavigationController

    init(path: NavigationCoordinator) {
        let state = SettingsSplitState()
        self.state = state
        self.path = path
        menu = NavigationController(rootViewController: UIHostingController(
            rootView: SettingsView().environmentObject(path).environment(\.settingsSplit, state)
        ))
        super.init(style: .doubleColumn)
        delegate = self
        preferredDisplayMode = .oneBesideSecondary
        preferredSplitBehavior = .tile
        displayModeButtonVisibility = .never
        presentsWithGesture = false
        minimumPrimaryColumnWidth = 280
        maximumPrimaryColumnWidth = 400
        preferredPrimaryColumnWidthFraction = 0.33
        menu.navigationBar.prefersLargeTitles = true
        setViewController(menu, for: .primary)
        state.show = { [weak self] in self?.open($0, $1, scrollTo: $2) }
        // la première rubrique est déjà ouverte, comme dans Réglages
        openPage(at: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Ouvre la rubrique de ce rang dans le menu.
    func openPage(at index: Int) {
        let pages = SettingsView.settings.flatMap { group -> [(Setting, PageSetting)] in
            guard case let .group(content) = group.value else { return [] }
            return content.items.compactMap { item in
                guard case let .page(page) = item.value else { return nil }
                return (item, page)
            }
        }
        guard pages.indices.contains(index) else { return }
        state.open(pages[index].0, pages[index].1)
    }

    private func open(_ setting: Setting, _ page: PageSetting, scrollTo: Setting?) {
        let content = SettingsView(page: .init(setting: setting, value: page, scrollTo: scrollTo)).environmentObject(path)
        let controller = UIHostingController(rootView: content)
        controller.navigationItem.largeTitleDisplayMode = .never
        let detail = NavigationController(rootViewController: controller)
        // les pages ouvertes depuis une rubrique restent à droite
        path.rootViewController = detail
        setViewController(detail, for: .secondary)
        if viewIfLoaded?.window != nil { show(.secondary) }
    }

    /// Nouvel appui sur l'onglet : retour au début de la rubrique, ou au menu en petite fenêtre.
    func popToRoot() {
        if isCollapsed {
            show(.primary)
        } else {
            path.navigationController?.popToRootViewController(animated: true)
        }
    }

    /// Ce qui est à l'écran, pour poser une fenêtre par-dessus.
    var detail: UINavigationController? { viewController(for: .secondary) as? UINavigationController }

    /// Fenêtre étroite : le menu d'abord, comme sur l'iPhone.
    func splitViewController(
        _ svc: UISplitViewController,
        topColumnForCollapsingToProposedTopColumn proposedTopColumn: UISplitViewController.Column
    ) -> UISplitViewController.Column { .primary }
}
