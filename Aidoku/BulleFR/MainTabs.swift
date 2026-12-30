//
//  MainTabs.swift
//  Yomibulle
//
//  Onglets de l'app au choix, et noir pur dans les fenêtres.
//

import SwiftUI
import UIKit

enum MainTab: String, CaseIterable, Identifiable {
    case library = "bibliotheque"
    case updates = "mises-a-jour"
    case browse = "parcourir"
    case history = "historique"
    case settings = "reglages"

    var id: String { rawValue }

    var title: String {
        switch self {
            case .library: NSLocalizedString("LIBRARY")
            case .updates: "Mises à jour"
            case .browse: NSLocalizedString("BROWSE")
            case .history: NSLocalizedString("HISTORY")
            case .settings: NSLocalizedString("SETTINGS")
        }
    }

    var symbol: String {
        switch self {
            case .library: "books.vertical.fill"
            case .updates: "bell.fill"
            case .browse: "globe"
            case .history: "clock.fill"
            case .settings: "gear"
        }
    }

    /// La bibliothèque et les réglages restent toujours là.
    var isRequired: Bool { self == .library || self == .settings }

    static let key = "Yomibulle.onglets"
    static let didChange = Notification.Name("Yomibulle.ongletsDidChange")
    static let start: [MainTab] = [.library, .browse, .history, .settings]

    /// Un iPhone montre cinq onglets, recherche comprise.
    @MainActor static var limit: Int { UIDevice.current.userInterfaceIdiom == .phone ? 4 : allCases.count }

    @MainActor static var shown: [MainTab] {
        get {
            guard let names = UserDefaults.standard.stringArray(forKey: key) else { return start }
            var list: [MainTab] = []
            for tab in names.compactMap(MainTab.init) where !list.contains(tab) { list.append(tab) }
            for tab in allCases where tab.isRequired && !list.contains(tab) { list.append(tab) }
            return list.count > limit ? start : list
        }
        set { UserDefaults.standard.set(newValue.map(\.rawValue), forKey: key) }
    }
}

struct TabsSettingsView: View {
    @State private var shown = MainTab.shown
    @AppStorage(ReaderComfort.blackKey) private var isBlack = true

    var body: some View {
        List {
            Section {
                ForEach(shown) { tab in
                    Label(tab.title, systemImage: tab.symbol).deleteDisabled(tab.isRequired)
                }
                .onMove { shown.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { shown.remove(atOffsets: $0) }
            } header: {
                Text("Onglets affichés")
            } footer: {
                Text(
                    "Fais glisser pour changer l'ordre. La bibliothèque, les réglages et la recherche restent toujours là."
                        + (MainTab.limit < MainTab.allCases.count ? " Sur iPhone, retire un onglet pour en ajouter un autre." : "")
                )
            }
            let others = MainTab.allCases.filter { !shown.contains($0) }
            if !others.isEmpty {
                Section("Masqués") {
                    ForEach(others) { tab in
                        Button { shown.append(tab) } label: {
                            HStack {
                                Label(tab.title, systemImage: tab.symbol).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "plus.circle.fill").foregroundStyle(.green)
                            }
                        }
                        .disabled(shown.count >= MainTab.limit)
                    }
                }
            }
            if shown != MainTab.start {
                Button("Remettre comme au départ") { shown = MainTab.start }
            }
            Section {
                Toggle("Noir pur dans les fenêtres", isOn: $isBlack)
            } footer: {
                Text("En mode sombre, les fenêtres qui s'ouvrent par-dessus l'app ont un fond noir au lieu de gris.")
            }
        }
        .environment(\.editMode, .constant(.active))
        .animation(.default, value: shown)
        .navigationTitle("Onglets et noir pur")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: shown) {
            MainTab.shown = shown
            NotificationCenter.default.post(name: MainTab.didChange, object: nil)
        }
    }
}

// MARK: - Noir pur

extension UIViewController {
    /// iOS éclaircit le fond des fenêtres en mode sombre : on les garde au même noir que l'app.
    static let enablePureBlack: Void = {
        guard
            let original = class_getInstanceMethod(UIViewController.self, #selector(UIViewController.present(_:animated:completion:))),
            let replacement = class_getInstanceMethod(UIViewController.self, #selector(UIViewController.yomibullePresent(_:animated:completion:)))
        else { return }
        method_exchangeImplementations(original, replacement)
    }()

    @objc private func yomibullePresent(_ controller: UIViewController, animated: Bool, completion: (() -> Void)?) {
        if ReaderComfort.isOn(ReaderComfort.blackKey), !(controller is UIAlertController) {
            controller.traitOverrides.userInterfaceLevel = .base
        }
        // les deux méthodes sont échangées : ceci appelle celle d'iOS
        yomibullePresent(controller, animated: animated, completion: completion)
    }
}

/// L'onglet reste ouvert en permanence : la liste se relit quand des chapitres sont arrivés.
struct UpdatesTab: View {
    @State private var count: Int?

    var body: some View {
        MangaUpdatesView()
            .id(count)
            .onAppear {
                Task {
                    count = await CoreDataManager.shared.container.performBackgroundTask { @Sendable context in
                        CoreDataManager.shared.getUpdates(context: context).count
                    }
                }
            }
    }
}
