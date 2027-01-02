//
//  CloudSettingsView.swift
//  Yomibulle
//
//  Réglages de la synchronisation, et boutons « Synchronisation » et « Traduction » toujours visibles.
//

import SwiftUI
import UniformTypeIdentifiers

struct CloudSettingsView: View {
    /// Ajoute la synchronisation d'origine d'Aidoku en bas de page.
    var showsOriginal = false
    @ObservedObject private var sync = CloudSync.shared
    @ObservedObject private var library = LibrarySync.shared
    @AppStorage(CloudOptions.pagesKey) private var sharesPages = true
    @AppStorage(CloudOptions.libraryKey) private var sharesLibrary = true
    @AppStorage(CloudOptions.convertedKey) private var sendsConverted = true
    @AppStorage(HomeRelay.onKey) private var usesComputer = true
    @State private var isChoosing = false
    @State private var confirmsUpload = false
    @State private var confirmsForget = false

    var body: some View {
        List {
            Section {
                if let place = CloudFolder.place {
                    LabeledContent("Dossier") { Text(place.path).multilineTextAlignment(.trailing) }
                    if !place.isCloud {
                        Label("Ce dossier n'est pas dans iCloud Drive : tes autres appareils ne le verront pas.", systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    LabeledContent("État") {
                        HStack(spacing: 6) {
                            Image(systemName: sync.status.symbol).accessibilityHidden(true)
                            Text(sync.status.title)
                        }
                    }
                    switch sync.transfer {
                        case .sent(let left):
                            LabeledContent("Envoi vers iCloud", value: left == 0 ? "Terminé" : "Terminé, encore \(left) page\(left > 1 ? "s" : "")")
                        case .waiting:
                            LabeledContent("Envoi vers iCloud") {
                                HStack(spacing: 8) {
                                    ProgressView()
                                    Text("En attente")
                                }
                            }
                        case .blocked(let reason):
                            Label(reason, systemImage: "exclamationmark.icloud").foregroundStyle(.orange)
                        case nil: EmptyView()
                    }
                    if let date = sync.lastDate {
                        LabeledContent("Dernière synchro", value: date.formatted(date: .abbreviated, time: .shortened))
                    }
                    Button("Synchroniser maintenant", systemImage: "arrow.triangle.2.circlepath") { Task { await sync.sync(isAsked: true) } }
                        .disabled(sync.status == .running)
                    Button("Changer de dossier", systemImage: "folder") { isChoosing = true }
                } else {
                    Button("Choisir un dossier iCloud Drive", systemImage: "folder.badge.plus") { isChoosing = true }
                }
            } footer: {
                Text("Choisis le même dossier sur l'iPad et l'iPhone. L'avance part dès que tu quittes un chapitre, et arrive toute seule quand l'app est ouverte. iCloud peut mettre un moment à la transmettre.")
            }
            if CloudFolder.name != nil {
                Section {
                    LabeledContent("Cet appareil", value: UIDevice.current.model)
                    ForEach(sync.devices) { device in
                        VStack(alignment: .leading, spacing: 2) {
                            LabeledContent(device.name, value: device.date.map { "envoi " + $0.formatted(.relative(presentation: .named)) } ?? "")
                            if device.isLate { Text("Une version plus récente arrive d'iCloud…").font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                    if sync.devices.isEmpty, sync.status == .done {
                        Label("Aucun autre appareil dans ce dossier. Vérifie que l'emplacement affiché est le même sur les deux.", systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                } header: {
                    Text("Appareils reliés")
                }
                Section {
                    Toggle("Passer par le PC à la maison", isOn: $usesComputer)
                    if usesComputer {
                        LabeledContent("PC", value: sync.relayDate.map { "échange " + $0.formatted(.relative(presentation: .named)) } ?? "Hors de portée")
                    }
                } footer: {
                    Text("Sur le même Wi-Fi, avec Yomibulle ouvert sur le PC relié, l'avance, la bibliothèque et les pages traduites passent d'un appareil à l'autre en quelques secondes. Ailleurs, iCloud s'en charge.")
                }
            }
            if CloudFolder.name != nil {
                Section {
                    Toggle("Bibliothèque et catégories", isOn: $sharesLibrary)
                        .onChange(of: sharesLibrary) { if sharesLibrary { Task { await sync.sync() } } }
                    Toggle("Pages traduites", isOn: $sharesPages)
                } header: {
                    Text("Aussi partagés")
                } footer: {
                    if library.missing.isEmpty {
                        Text("Un chapitre traduit sur un appareil s'ouvre en français sur l'autre. Les pages partagées depuis plus d'un mois sont retirées d'iCloud, sauf celles que tu as corrigées.")
                    } else {
                        Text("Séries en attente, car leur source n'est pas installée ici ou leur CBZ n'est pas encore dans iCloud : \(library.missing.joined(separator: ", ")).")
                    }
                }
                Section {
                    if let upload = sync.upload {
                        ProgressView(value: Double(upload.done), total: Double(upload.total)) {
                            Text("Envoi : \(upload.done) sur \(upload.total)")
                        }
                    } else {
                        Button("Déplacer mes CBZ dans iCloud", systemImage: "icloud.and.arrow.up") { confirmsUpload = true }
                            .confirmationDialog("Déplacer tous les CBZ de cet appareil dans iCloud ?", isPresented: $confirmsUpload, titleVisibility: .visible) {
                                Button("Déplacer") { Task { await sync.uploadLocalFiles() } }
                            } message: {
                                Text("Chaque fichier n'est retiré de l'appareil qu'une fois sa copie vérifiée.")
                            }
                    }
                    Toggle("Y envoyer les CBZ convertis", isOn: $sendsConverted)
                    if let message = sync.uploadMessage { Text(message).font(.footnote).foregroundStyle(.secondary) }
                } header: {
                    Text("CBZ dans iCloud")
                } footer: {
                    Text("Un dossier par série, avec ses CBZ dedans. Un chapitre se télécharge quand tu l'ouvres, et seuls les six derniers restent sur l'appareil. Pour supprimer un CBZ, efface-le dans l'app Fichiers.")
                }
                Section {
                    Button("Arrêter la synchronisation", role: .destructive) { confirmsForget = true }
                        .confirmationDialog("Arrêter la synchronisation sur cet appareil ?", isPresented: $confirmsForget, titleVisibility: .visible) {
                            Button("Arrêter", role: .destructive) { Task { await sync.forget() } }
                        } message: {
                            Text("Rien n'est effacé dans iCloud.")
                        }
                }
            }
            if showsOriginal {
                Section {
                    SettingView(setting: .init(
                        key: AppSettings.general.icloudSync.key,
                        title: String(format: NSLocalizedString("%@_EXPERIMENTAL"), NSLocalizedString("ICLOUD_SYNC")),
                        requires: AppSettings.flags.isiCloudAvailable.key,
                        value: .toggle(.init())
                    ))
                } header: {
                    Text("Synchronisation d'origine d'Aidoku")
                } footer: {
                    Text("Sans rapport avec ton dossier ci-dessus. Elle ne marche pas avec une app que tu signes toi-même.")
                }
            }
        }
        .refreshable { await sync.refresh() }
        .task { await sync.followTransfer() }
        .navigationTitle("Synchronisation iCloud")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { Task { await sync.choose(url) } }
        }
    }
}

extension CloudSettingsView {
    static func present(from host: UIViewController?) {
        guard let host else { return }
        let view = NavigationStack {
            CloudSettingsView()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("OK") { [weak host] in host?.dismiss(animated: true) }
                    }
                }
        }
        host.present(UIHostingController(rootView: view), animated: true)
    }
}

extension CloudSync.Status {
    var symbol: String {
        switch self {
            case .off: "icloud.slash"
            case .pending: "icloud"
            case .running: "arrow.triangle.2.circlepath.icloud"
            case .done: "checkmark.icloud"
            case .failed: "exclamationmark.icloud"
        }
    }

    var title: String {
        switch self {
            case .off: "Pas encore réglée"
            case .pending: "À synchroniser"
            case .running: "En cours…"
            case .done: "À jour"
            case .failed(let message): message
        }
    }
}

extension CloudSync {
    /// Page tirée vers le bas : synchronise, et attend la fin 20 secondes au plus. La synchro continue ensuite seule.
    func refresh() async {
        guard CloudFolder.isChosen else { return }
        Task { await sync(isAsked: true) }
        let end = Date().addingTimeInterval(20)
        repeat { try? await Task.sleep(nanoseconds: 300_000_000) } while status == .running && Date() < end && !Task.isCancelled
    }

    /// Un appui sur le bouton : synchronise, ou ouvre les réglages s'il manque quelque chose.
    func tap() {
        let host = UIApplication.shared.appDelegate?.topViewController
        switch status {
            case .off, .failed: CloudSettingsView.present(from: host)
            case .running: break
            case .pending, .done: Task { await sync() }
        }
    }
}

/// Les deux boutons, à gauche des onglets sur tous les écrans, sauf les réglages et la lecture.
@MainActor
enum YomibulleBar {
    private static let tag = 8318

    static func items() -> [UIBarButtonItem] {
        let translation = TranslationSettingsView.barButton()
        translation.tag = tag
        let sync = UIBarButtonItem(primaryAction: UIAction { _ in CloudSync.shared.tap() })
        sync.tag = tag + 1
        sync.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { completion in
                // demandé à chaque ouverture du menu, donc à chaque appui long
                HoldFeedback.play()
                let status = CloudSync.shared.status
                completion([
                    UIAction(title: "Synchroniser", subtitle: status.title, image: UIImage(systemName: status.symbol)) { _ in
                        if status == .off { CloudSync.shared.tap() } else { Task { await CloudSync.shared.sync() } }
                    },
                    UIAction(title: "Réglages iCloud", image: UIImage(systemName: "gear")) { _ in
                        CloudSettingsView.present(from: UIApplication.shared.appDelegate?.topViewController)
                    }
                ])
            }
        ])
        update(sync)
        NotificationCenter.default.addObserver(forName: .cloudStatusDidChange, object: nil, queue: .main) { [weak sync] _ in
            MainActor.assumeIsolated { if let sync { update(sync) } }
        }
        return [translation, sync]
    }

    private static func update(_ item: UIBarButtonItem) {
        let status = CloudSync.shared.status
        item.image = UIImage(systemName: status.symbol)
        item.accessibilityLabel = "Synchronisation : \(status.title)"
        if case .failed = status { item.tintColor = .systemOrange } else { item.tintColor = nil }
    }

    static func isInstalled(in item: UINavigationItem) -> Bool {
        item.leftBarButtonItems?.contains { $0.tag == tag } == true
    }

    /// Ajoute les boutons après le bouton retour. La page d'un manga et la bibliothèque gèrent les leurs.
    static func install(in controller: UIViewController) {
        guard
            !(controller is MangaViewController), !(controller is LibraryViewController),
            // le titre a besoin de la place sur iPhone
            controller.title != LibraryRefreshView.title, controller.title != ReleaseCalendarView.title,
            !isInstalled(in: controller.navigationItem)
        else { return }
        controller.navigationItem.leftItemsSupplementBackButton = true
        controller.navigationItem.leftBarButtonItems = (controller.navigationItem.leftBarButtonItems ?? []) + items()
    }
}

/// Les mêmes boutons, pour les écrans SwiftUI.
struct YomibulleBarButtons: View {
    @ObservedObject private var sync = CloudSync.shared

    var body: some View {
        Button {
            TranslationSettingsView.present(from: UIApplication.shared.appDelegate?.topViewController)
        } label: {
            Label("Réglages de traduction", systemImage: "character.bubble")
        }
        // un appui synchronise, un appui long ouvre le même menu que dans la bibliothèque
        Menu {
            Section(sync.status.title) {
                Button("Synchroniser", systemImage: sync.status.symbol) {
                    if sync.status == .off { sync.tap() } else { Task { await sync.sync() } }
                }
                // affiché à l'ouverture du menu, donc à l'appui long
                .onAppear { HoldFeedback.play() }
                Button("Réglages iCloud", systemImage: "gear") {
                    CloudSettingsView.present(from: UIApplication.shared.appDelegate?.topViewController)
                }
            }
        } label: {
            Label("Synchronisation : \(sync.status.title)", systemImage: sync.status.symbol)
        } primaryAction: {
            sync.tap()
        }
    }
}
