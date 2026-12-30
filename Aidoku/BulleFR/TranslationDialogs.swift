//
//  TranslationDialogs.swift
//  Yomibulle
//
//  Convertisseur en CBZ et lecture du QR code affiché par le PC.
//

import AVFoundation
import UIKit
import VisionKit

final class ConverterViewController: UIViewController {
    private let spinner = UIActivityIndicatorView(style: .large)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        edgesForExtendedLayout = []
        UIApplication.shared.isIdleTimerDisabled = true
        spinner.center = view.center
        spinner.autoresizingMask = [
            .flexibleTopMargin, .flexibleBottomMargin, .flexibleLeftMargin, .flexibleRightMargin
        ]
        spinner.startAnimating()
        view.addSubview(spinner)

        let engine = TranslationEngine.shared
        engine.keepAlive()
        engine.dialogHost = self
        Task {
            do {
                try await engine.prepare()
                guard engine.dialogHost === self, let webView = engine.webView else { return }
                webView.frame = view.bounds
                webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                webView.isUserInteractionEnabled = true
                webView.alpha = 0
                view.addSubview(webView)
                try await engine.openConverter()
                spinner.stopAnimating()
                webView.alpha = 1
            } catch {
                show((error as? TranslationError)?.message ?? "Le moteur de traduction n'a pas répondu.")
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        let engine = TranslationEngine.shared
        // une alerte ou le choix des fichiers par-dessus ne ferme pas la fenêtre
        guard engine.dialogHost === self, isBeingDismissed || navigationController?.isBeingDismissed == true || view.window == nil && presentedViewController == nil else { return }
        engine.dialogHost = nil
        UIApplication.shared.isIdleTimerDisabled = ChapterTranslator.shared.isRunning
        engine.closeDialog()
        if let webView = engine.webView {
            webView.alpha = 1
            engine.hide(webView)
        }
        if ReaderTranslationController.active == nil { engine.releaseWhenIdle() }
    }

    func engineDidStop() {
        show("Le moteur s'est arrêté, sans doute par manque de mémoire. Ferme cette fenêtre et réessaie.")
    }

    private func show(_ message: String) {
        spinner.stopAnimating()
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in self?.dismiss(animated: true) })
        present(alert, animated: true)
    }
}

extension ConverterViewController {
    /// Convertisseur PDF, CBR, EPUB… vers CBZ.
    static func present(from host: UIViewController?) {
        let controller = ConverterViewController()
        controller.navigationItem.title = "Convertir en CBZ"
        controller.navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done,
            primaryAction: UIAction { [weak controller] _ in controller?.dismiss(animated: true) }
        )
        let navigation = UINavigationController(rootViewController: controller)
        // un glissement involontaire arrêterait la conversion
        navigation.isModalInPresentation = true
        host?.present(navigation, animated: true)
    }
}

/// Scanner du code « Relier un appareil » affiché par BulleFR sur le PC.
final class ComputerCodeScanner: NSObject, DataScannerViewControllerDelegate {
    private var onFound: ((String) -> Void)?
    private static var current: ComputerCodeScanner?

    /// Renvoie faux si l'appareil ne peut pas scanner : il reste alors le code à coller.
    @MainActor
    static func present(from host: UIViewController, onFound: @escaping (String) -> Void) async -> Bool {
        guard
            DataScannerViewController.isSupported,
            await AVCaptureDevice.requestAccess(for: .video),
            DataScannerViewController.isAvailable
        else { return false }
        let delegate = ComputerCodeScanner()
        delegate.onFound = onFound
        current = delegate
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            isHighlightingEnabled: true
        )
        scanner.delegate = delegate
        scanner.navigationItem.title = "Code affiché par le PC"
        scanner.navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak scanner] _ in
                scanner?.stopScanning()
                scanner?.dismiss(animated: true)
            }
        )
        host.present(UINavigationController(rootViewController: scanner), animated: true) {
            try? scanner.startScanning()
        }
        return true
    }

    func dataScanner(_ scanner: DataScannerViewController, didAdd added: [RecognizedItem], allItems: [RecognizedItem]) {
        for case .barcode(let barcode) in added {
            guard let code = barcode.payloadStringValue, code.hasPrefix("bullefr://"), let onFound else { continue }
            self.onFound = nil
            scanner.stopScanning()
            scanner.dismiss(animated: true) {
                Self.current = nil
                onFound(code)
            }
            return
        }
    }
}
