//
//  WebtoonTranslation.swift
//  Aidoku FR
//
//  Affiche la version traduite d'une image de webtoon, et garde l'originale pour y revenir.
//

import Gifu
import UIKit

/// Aidoku charge ses images hors du fil principal : tout passe donc d'abord par `imageDidChange`.
final class WebtoonTranslation: NSObject, @unchecked Sendable {
    private weak var node: ReaderWebtoonPageNode?
    private let page: Page

    @MainActor private var original: UIImage?
    @MainActor private var swapped: UIImage?
    @MainActor private var shown: String?

    init(node: ReaderWebtoonPageNode, page: Page) {
        self.node = node
        self.page = page
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .translationDidChange, object: nil)
    }

    func imageDidChange(_ image: UIImage?) {
        Task { @MainActor in
            // l'image vient de nous, ou a déjà été remplacée
            guard node?.image === image, image == nil || image !== swapped else { return }
            // une image animée reste telle quelle
            let isAnimated = image?.images != nil || node?.imageNode.animatedData != nil || node?.imageNode.imageView?.isAnimatingGIF == true
            original = isAnimated ? nil : image
            swapped = nil
            shown = nil
            refresh()
        }
    }

    @MainActor @objc private func changed(_ notification: Notification) {
        if let id = notification.object as? String, id != page.translationID { return }
        refresh()
    }

    @MainActor private func refresh() {
        guard let original, let controller = ReaderTranslationController.active else { return }
        guard controller.isTranslating else {
            guard shown != nil else { return }
            shown = nil
            swapped = original
            node?.replaceImage(original)
            return
        }
        switch TranslationCenter.shared.state(of: page.translationID) {
            case .translated(let url): show(url)
            case nil: controller.request(page)
            default: break
        }
    }

    @MainActor private func show(_ url: URL) {
        let version = "\(url.path)#\(TranslationCenter.shared.revisions[page.translationID] ?? 0)"
        guard shown != version else { return }
        shown = version
        Task { @MainActor in
            let image = await PageTranslation.load(url, skipProcessing: false)
            guard shown == version else { return }
            guard let image, original != nil, ReaderTranslationController.active?.isTranslating == true else {
                shown = nil
                return
            }
            swapped = image
            node?.replaceImage(image)
        }
    }
}
