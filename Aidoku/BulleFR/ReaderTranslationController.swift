//
//  ReaderTranslationController.swift
//  Aidoku FR
//
//  Le bouton Traduire du lecteur, le message d'avancement et le choix des pages à préparer.
//

import AidokuRunner
import SwiftUI
import UIKit

@MainActor
final class ReaderTranslationController: NSObject {
    /// Lecteur ouvert en ce moment.
    private(set) static weak var active: ReaderTranslationController?

    private static let pagesAhead = 3

    private weak var reader: ReaderViewController?
    private let store: ReaderTemporaryPageStore
    private var currentPages = 1...1
    private let status = UIButton(configuration: .filled())

    private(set) lazy var button: UIBarButtonItem = {
        let button = UIBarButtonItem(
            title: nil,
            image: UIImage(systemName: "character.bubble"),
            primaryAction: UIAction { [weak self] _ in self?.toggle() },
            menu: UIMenu(children: [
                UIAction(title: "Refaire cette page", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
                    self?.translateAgain()
                },
                UIAction(title: "Réglages de traduction", image: UIImage(systemName: "gearshape")) { [weak self] _ in
                    self?.openSettings()
                }
            ])
        )
        // avec une action principale, UIKit ignore sinon l'image donnée au bouton
        button.image = UIImage(systemName: "character.bubble")
        return button
    }()

    init(reader: ReaderViewController, store: ReaderTemporaryPageStore) {
        self.reader = reader
        self.store = store
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .translationDidChange, object: nil)
    }

    deinit {
        // lecteur fermé d'un geste : même ménage qu'avec le bouton
        Task { @MainActor in
            if Self.active == nil { TranslationCenter.shared.endSession() }
        }
    }

    private var key: String { "BulleFR.translate.\(reader?.manga.identifier.description ?? "")" }

    /// Choix gardé pour chaque série.
    private(set) var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    private var isSupported: Bool { reader?.reader is ReaderPagedViewController }

    var isTranslating: Bool { isOn && isSupported }
}

// MARK: - Vie du lecteur
extension ReaderTranslationController {
    func attach() {
        guard let reader else { return }
        Self.active = self
        status.configuration?.cornerStyle = .capsule
        status.configuration?.baseBackgroundColor = UIColor.black.withAlphaComponent(0.78)
        status.configuration?.baseForegroundColor = .white
        status.configuration?.imagePadding = 8
        status.configuration?.titleLineBreakMode = .byTruncatingTail
        status.configuration?.contentInsets = .init(top: 8, leading: 14, bottom: 8, trailing: 14)
        status.translatesAutoresizingMaskIntoConstraints = false
        status.isHidden = true
        status.addAction(UIAction { [weak self] _ in self?.statusTapped() }, for: .touchUpInside)
        reader.view.addSubview(status)
        NSLayoutConstraint.activate([
            status.centerXAnchor.constraint(equalTo: reader.view.centerXAnchor),
            status.topAnchor.constraint(equalTo: reader.view.safeAreaLayoutGuide.topAnchor, constant: 10),
            status.widthAnchor.constraint(lessThanOrEqualTo: reader.view.widthAnchor, constant: -40)
        ])
        update()
    }

    func close() {
        guard Self.active === self else { return }
        Self.active = nil
        TranslationCenter.shared.endSession()
    }

    func currentPagesDidChange(_ pages: ClosedRange<Int>) {
        currentPages = pages
        update()
    }

    /// Prépare la page affichée puis les suivantes, et met l'écran à jour.
    func update() {
        button.isHidden = !isSupported
        button.image = UIImage(systemName: isOn ? "character.bubble.fill" : "character.bubble")
        button.accessibilityLabel = isOn ? "Voir l'original" : "Traduire en français"
        if isTranslating, let pages = reader?.pages, !pages.isEmpty {
            let positions = Dictionary(pages.enumerated().map { ($1.translationID, $0 + 1) }, uniquingKeysWith: { first, _ in first })
            TranslationCenter.shared.reprioritize { job in
                // une page absente de la liste est une moitié de page large, ou une page du chapitre voisin
                guard let position = positions[job.id] else { return 5 }
                return self.priority(position)
            }
            let last = min(currentPages.upperBound + Self.pagesAhead, pages.count)
            if currentPages.lowerBound >= 1, currentPages.lowerBound <= last {
                TranslationCenter.shared.enqueue((currentPages.lowerBound...last).compactMap { position in
                    job(for: pages[position - 1], position: position, priority: priority(position) ?? 5)
                })
            }
        }
        updateStatus()
    }

    private func priority(_ position: Int) -> Int? {
        if currentPages.contains(position) { return 0 }
        let distance = position - currentPages.upperBound
        if distance > 0 { return distance <= Self.pagesAhead ? distance : nil }
        return position == currentPages.lowerBound - 1 ? 4 : nil
    }

    private func job(for page: Page, position: Int, priority: Int, again: Bool = false) -> TranslationCenter.Job? {
        guard let reader, page.type == .imagePage, !page.isTextPage else { return nil }
        let isCurrentChapter = page.chapterId == reader.chapter.key
        let store = store
        return .init(
            id: page.translationID,
            series: reader.manga.title,
            chapter: chapterName(page.chapterId),
            index: position,
            total: isCurrentChapter ? reader.pages.count : 0,
            mode: reader.readingMode == .ltr ? "c" : "m",
            priority: priority,
            again: again,
            load: { await page.originalData(store: store) }
        )
    }

    private func chapterName(_ key: String) -> String {
        guard let reader else { return key }
        let chapter = reader.chapter.key == key ? reader.chapter : reader.chapterList.first { $0.key == key }
        // numéros alignés : le moteur s'en sert pour retrouver le chapitre d'avant
        if let number = chapter?.chapterNumber { return "Chapitre " + String(format: "%05.1f", number) }
        if let volume = chapter?.volumeNumber { return "Tome " + String(format: "%05.1f", volume) }
        return chapter?.title ?? key
    }

    /// Demande venue d'une page déjà affichée ou préchargée par Aidoku.
    func request(_ page: Page) {
        guard isTranslating, let reader else { return }
        let id = page.translationID
        if let index = reader.pages.firstIndex(where: { $0.translationID == id }) {
            guard let priority = priority(index + 1) else { return }
            TranslationCenter.shared.enqueue([job(for: page, position: index + 1, priority: priority)].compactMap { $0 })
        } else {
            TranslationCenter.shared.enqueue([job(for: page, position: page.index + 1, priority: 5)].compactMap { $0 })
        }
    }
}

// MARK: - Commandes
extension ReaderTranslationController {
    func toggle() {
        isOn.toggle()
        if !isOn { TranslationCenter.shared.stop() }
        update()
        NotificationCenter.default.post(name: .translationDidChange, object: nil)
    }

    func translateAgain() {
        guard let pages = reader?.pages, !pages.isEmpty else { return }
        if !isOn { isOn = true }
        TranslationCenter.shared.enqueue(currentPages.compactMap { position in
            guard position >= 1, position <= pages.count else { return nil }
            return job(for: pages[position - 1], position: position, priority: 0, again: true)
        })
        update()
    }

    func openSettings() {
        guard let reader else { return }
        let view = NavigationStack {
            TranslationSettingsView(series: reader.manga.title)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("OK") { [weak reader] in reader?.dismiss(animated: true) }
                    }
                }
        }
        reader.present(UIHostingController(rootView: view), animated: true)
    }

    private func statusTapped() {
        guard let reader, let error = currentError else { return }
        let alert = UIAlertController(title: "Traduction interrompue", message: error.message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Réessayer", style: .default) { [weak self] _ in
            TranslationCenter.shared.retry(offline: TranslationCenter.shared.isOffline)
            self?.update()
        })
        if error.kind != "page", !TranslationCenter.shared.isOffline {
            alert.addAction(UIAlertAction(title: "Continuer hors ligne", style: .default) { [weak self] _ in
                TranslationCenter.shared.retry(offline: true)
                self?.update()
            })
        }
        alert.addAction(UIAlertAction(title: "Réglages de traduction", style: .default) { [weak self] _ in self?.openSettings() })
        alert.addAction(UIAlertAction(title: "Fermer", style: .cancel))
        reader.present(alert, animated: true)
    }
}

// MARK: - Message d'avancement
extension ReaderTranslationController {
    @objc private func changed(_ notification: Notification) {
        if notification.object == nil {
            // réglages modifiés ou nouvel essai : la file repart
            if Self.active === self { update() }
        } else {
            updateStatus()
        }
    }

    private var currentStates: [TranslationCenter.State] {
        guard let pages = reader?.pages else { return [] }
        return currentPages.compactMap { position in
            guard position >= 1, position <= pages.count else { return nil }
            return TranslationCenter.shared.state(of: pages[position - 1].translationID)
        }
    }

    private var currentError: TranslationError? {
        for case .failed(let error) in currentStates { return error }
        return nil
    }

    var statusText: String? { status.isHidden ? nil : status.configuration?.title }

    private func updateStatus() {
        let isBusy = currentStates.contains {
            switch $0 {
                case .waiting, .running: true
                default: false
            }
        }
        guard isTranslating, currentError != nil || isBusy else {
            status.isHidden = true
            return
        }
        let text = currentError == nil ? "Traduction…" : "Traduction interrompue, touche ici"
        status.configuration?.showsActivityIndicator = currentError == nil
        status.configuration?.image = currentError == nil ? nil : UIImage(systemName: "exclamationmark.triangle.fill")
        status.configuration?.attributedTitle = AttributedString(
            text,
            attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 14, weight: .medium)])
        )
        status.isUserInteractionEnabled = currentError != nil
        status.isHidden = false
    }
}
