//
//  PageTranslation.swift
//  Aidoku FR
//
//  Affiche la version française d'une page à la place de l'originale, qui reste gardée à côté.
//

import AidokuRunner
import Nuke
import UIKit

extension Page {
    var translationID: String {
        var id = [sourceId, chapterId, String(index), zipURL ?? "", imageURL ?? ""].joined(separator: "|")
        if let image { id += "|img\(ObjectIdentifier(image).hashValue)" }
        return id
    }

    /// Image d'origine, avant le rognage et l'agrandissement d'Aidoku.
    func originalData(store: ReaderTemporaryPageStore) async -> Data? {
        let data: Data?
        if let image {
            data = await Task.detached { image.pngData() }.value
        } else if let zipURL, let archive = URL(string: zipURL), let path = imageURL {
            let file = await store.storeArchiveEntry(from: archive, path: path)
            data = file.flatMap { try? Data(contentsOf: $0) }
        } else if let imageURL, let url = URL(string: imageURL) {
            data = await Self.download(url: url, context: context, sourceKey: sourceId)
        } else if let base64 {
            data = Data(base64Encoded: base64)
        } else {
            data = nil
        }
        guard let data else { return nil }
        if data.isCommonImage { return data }
        // format que la page web ne lit pas toujours (HEIC, AVIF, JPEG XL)
        return await Task.detached { UIImage(data: data)?.jpegData(compressionQuality: 0.95) }.value
    }

    private static func download(url: URL, context: PageContext?, sourceKey: String) async -> Data? {
        if url.isFileURL { return try? Data(contentsOf: url) }
        var request = await ReaderPageView.imageRequest(url: url, context: context, sourceKey: sourceKey)
        // certaines sources livrent des pages brouillées : leur propre traitement doit passer avant
        request.processors = request.processors.filter { $0 is PageInterceptorProcessor }
        if request.processors.isEmpty {
            return try? await ImagePipeline.shared.data(for: request).0
        }
        let image = try? await ImagePipeline.shared.image(for: request)
        return await Task.detached { image?.pngData() }.value
    }
}

@MainActor
final class PageTranslation: NSObject {
    private weak var view: ReaderPageView?
    private var page: Page?
    private var skipProcessing = false
    private var isAnimated = false
    private var shown: String?
    private var size = CGSize.zero
    /// Page telle qu'Aidoku l'affiche sans traduction.
    private(set) var original: UIImage?

    init(view: ReaderPageView) {
        self.view = view
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .translationDidChange, object: nil)
    }

    func willLoad(_ page: Page, skipProcessing: Bool) {
        self.page = page
        self.skipProcessing = skipProcessing
        original = nil
        shown = nil
    }

    func didShow(_ image: UIImage?, isAnimated: Bool) {
        original = image
        self.isAnimated = isAnimated
        shown = nil
        refresh()
    }

    /// Le panneau des dialogues rétrécit la page : l'image doit être recalée.
    func layoutDidChange(to newSize: CGSize) {
        guard size != newSize else { return }
        let isFirst = size == .zero
        size = newSize
        if !isFirst, view?.imageView.image != nil { view?.fixImageSize() }
    }

    @objc private func changed(_ notification: Notification) {
        if let id = notification.object as? String, id != page?.translationID { return }
        refresh()
    }

    private func refresh() {
        guard
            let view, let page, let original, !isAnimated, view.imageView.image != nil,
            let controller = ReaderTranslationController.active
        else { return }
        guard controller.isTranslating else {
            if shown != nil {
                shown = nil
                display(original)
            }
            return
        }
        switch TranslationCenter.shared.state(of: page.translationID) {
            case .translated(let url): show(url, for: page)
            case nil: controller.request(page)
            default: break
        }
    }

    private func show(_ url: URL, for page: Page) {
        let version = "\(url.path)#\(TranslationCenter.shared.revisions[page.translationID] ?? 0)"
        guard shown != version else { return }
        shown = version
        let skipProcessing = skipProcessing
        Task {
            guard let image = await Self.load(url, skipProcessing: skipProcessing) else { return }
            guard
                self.page == page, shown == version, original != nil, view?.imageView.image != nil,
                ReaderTranslationController.active?.isTranslating == true
            else { return }
            display(image)
        }
    }

    private func display(_ image: UIImage) {
        guard let view else { return }
        view.imageView.image = image
        view.fixImageSize()
    }

    /// Mêmes réglages d'image que pour la page d'origine.
    private static func load(_ url: URL, skipProcessing: Bool) async -> UIImage? {
        let downsample = DownsampleProcessor(width: UIScreen.main.bounds.width)
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = try? Data(contentsOf: url), var image = UIImage(data: data) else { return nil }
            if !skipProcessing {
                if UserDefaults.standard.bool(forKey: "Reader.cropBorders") {
                    image = CropBordersProcessor().process(image) ?? image
                }
                if UserDefaults.standard.bool(forKey: "Reader.downsampleImages") {
                    image = downsample.process(image) ?? image
                } else if UserDefaults.standard.bool(forKey: "Reader.upscaleImages") {
                    image = UpscaleProcessor().process(image) ?? image
                }
            }
            return image.preparingForDisplay() ?? image
        }.value
    }
}
