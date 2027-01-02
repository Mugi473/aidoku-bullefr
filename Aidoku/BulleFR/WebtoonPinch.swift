//
//  WebtoonPinch.swift
//  Yomibulle
//
//  Sur iPad, pincer un webtoon change la largeur de la bande, comme Ctrl + molette sur PC. Ce qui est au milieu de l'écran n'y bouge pas.
//  Le double appui grossit toujours ; une fois grossi, pincer règle ce grossissement. Sur iPhone, rien ne change.
//

import UIKit

@MainActor
final class WebtoonPinch: NSObject, UIGestureRecognizerDelegate {
    private unowned let reader: ReaderWebtoonViewController
    private lazy var gesture = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
    private var startWidth: CGFloat = 1

    /// Plus étroit, le texte ne se lit plus : la même limite que sur PC.
    private static let minimumWidth: CGFloat = 300

    init(_ reader: ReaderWebtoonViewController) {
        self.reader = reader
        super.init()
    }

    func install() {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        gesture.delegate = self
        reader.scrollView.addGestureRecognizer(gesture)
        update(scale: 1)
    }

    /// Page grossie par un double appui : le geste du système reprend la main.
    func update(scale: CGFloat) {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        let isZoomed = scale > 1.01
        gesture.isEnabled = !isZoomed
        reader.scrollView.pinchGestureRecognizer?.isEnabled = isZoomed
    }

    /// Part de l'écran prise par la bande, de 0 à 1.
    var width: CGFloat {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "Reader.pillarbox"), isForThisOrientation else { return 1 }
        return (100 - CGFloat(defaults.double(forKey: "Reader.pillarboxAmount"))) / 100
    }

    private var isForThisOrientation: Bool {
        let size = reader.view.bounds.size
        return switch UserDefaults.standard.string(forKey: "Reader.pillarboxOrientation") {
            case "portrait": size.height >= size.width
            case "landscape": size.height < size.width
            default: true
        }
    }

    func setWidth(_ wanted: CGFloat) {
        let screen = reader.view.bounds.width
        guard screen > 0 else { return }
        var new = min(1, max(wanted, min(1, Self.minimumWidth / screen)))
        // presque toute la largeur : toute la largeur
        if new > 0.97 { new = 1 }
        guard abs(new - width) >= 0.004 || (new == 1 && width != 1) else { return }

        let isNarrow = new < 1
        let amount = Double((1 - new) * 100)
        let defaults = UserDefaults.standard
        if !isForThisOrientation { defaults.set("both", forKey: "Reader.pillarboxOrientation") }
        // écrit tout de suite : les pages créées ensuite lisent ces réglages
        defaults.set(isNarrow, forKey: "Reader.pillarbox")
        if isNarrow { defaults.set(amount, forKey: "Reader.pillarboxAmount") }
        let orientation = defaults.string(forKey: "Reader.pillarboxOrientation")

        let collection = reader.collectionNode
        reader.resize {
            for section in 0..<collection.numberOfSections {
                for item in 0..<collection.numberOfItems(inSection: section) {
                    let node = collection.nodeForItem(at: IndexPath(item: item, section: section))
                    if let page = node as? ReaderWebtoonPageNode {
                        page.pillarbox = isNarrow
                        page.pillarboxAmount = CGFloat(amount)
                        page.pillarboxOrientation = orientation
                    } else if let transition = node as? ReaderWebtoonTransitionNode {
                        transition.pillarbox = isNarrow
                        transition.pillarboxAmount = CGFloat(amount)
                        transition.pillarboxOrientation = orientation
                    }
                    node?.invalidateCalculatedLayout()
                }
            }
            collection.relayoutItems()
        }
    }

    @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
            case .began:
                startWidth = width
                reader.isZooming = true
                // deux doigts qui s'écartent ne doivent pas aussi faire défiler
                reader.scrollView.panGestureRecognizer.isEnabled = false
            case .changed:
                setWidth(startWidth * gesture.scale)
            case .ended, .cancelled, .failed:
                reader.isZooming = false
                reader.scrollView.panGestureRecognizer.isEnabled = true
            default:
                break
        }
    }

    /// Un doigt posé avant l'autre a déjà commencé à faire défiler.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        other === reader.scrollView.panGestureRecognizer
    }
}
