//
//  BookTurn.swift
//  Yomibulle
//
//  Deux pages côte à côte : une seule feuille se soulève, pivote sur la reliure et se repose de l'autre côté, comme dans un livre.
//

import UIKit

/// La feuille en mouvement, dessinée à partir d'une image de l'écran avant et d'une image après.
final class BookLeafView: UIView {
    private struct Strip {
        let front: CALayer
        let back: CALayer
        let frontShade: CALayer
        let backShade: CALayer
    }

    /// La feuille part du côté droit pour se poser à gauche, ou l'inverse.
    private let startsRight: Bool
    private let leaf = CALayer()
    private var strips: [Strip] = []
    private let startShadow = CAGradientLayer()
    private let endShadow = CAGradientLayer()

    private static let count = 18
    /// Avance du bord libre sur la reliure : c'est ce qui courbe le papier.
    private static let bend: CGFloat = 0.32

    init(frame: CGRect, before: CGImage, after: CGImage, startsRight: Bool) {
        self.startsRight = startsRight
        super.init(frame: frame)
        clipsToBounds = true
        let half = bounds.width / 2, height = bounds.height
        let right = CGRect(x: half, y: 0, width: half, height: height), left = CGRect(x: 0, y: 0, width: half, height: height)
        let rightPart = CGRect(x: 0.5, y: 0, width: 0.5, height: 1), leftPart = CGRect(x: 0, y: 0, width: 0.5, height: 1)

        // en dessous : la page découverte d'un côté, l'ancienne page de l'autre
        for (image, isRight) in [(after, startsRight), (before, !startsRight)] {
            let page = CALayer()
            page.frame = isRight ? right : left
            page.contents = image
            page.contentsRect = isRight ? rightPart : leftPart
            layer.addSublayer(page)
        }
        for (shadow, isRight) in [(startShadow, startsRight), (endShadow, !startsRight)] {
            shadow.frame = isRight ? right : left
            shadow.colors = [UIColor.black.withAlphaComponent(0.55).cgColor, UIColor.clear.cgColor]
            shadow.startPoint = CGPoint(x: isRight ? 0 : 1, y: 0.5)
            shadow.endPoint = CGPoint(x: isRight ? 1 : 0, y: 0.5)
            layer.addSublayer(shadow)
        }

        leaf.frame = bounds
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / (bounds.width * 3.2)
        leaf.sublayerTransform = perspective
        layer.addSublayer(leaf)

        let count = Self.count, width = half / CGFloat(count)
        for index in 0..<count {
            // un léger recouvrement évite les traits entre deux bandes
            let extra: CGFloat = index == count - 1 ? 0 : 0.7
            func face(_ image: CGImage, isRight: Bool) -> (CALayer, CALayer) {
                let face = CALayer(), shade = CALayer()
                face.contents = image
                let share = (width + extra) / bounds.width, start = CGFloat(index) * width / bounds.width
                face.contentsRect = CGRect(x: isRight ? 0.5 + start : 0.5 - start - share, y: 0, width: share, height: 1)
                face.anchorPoint = CGPoint(x: isRight ? 0 : 1, y: 0.5)
                face.bounds = CGRect(x: 0, y: 0, width: width + extra, height: height)
                face.position = CGPoint(x: half, y: height / 2)
                face.isDoubleSided = false
                shade.frame = face.bounds
                shade.backgroundColor = UIColor.black.cgColor
                shade.isDoubleSided = false
                shade.opacity = 0
                face.addSublayer(shade)
                leaf.addSublayer(face)
                return (face, shade)
            }
            let (front, frontShade) = face(before, isRight: startsRight)
            let (back, backShade) = face(after, isRight: !startsRight)
            strips.append(Strip(front: front, back: back, frontShade: frontShade, backShade: backShade))
        }
        progress = 0
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 0 : posée au départ. 1 : posée de l'autre côté.
    var progress: CGFloat = 0 {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let side: CGFloat = startsRight ? 1 : -1
            let width = bounds.width / 2 / CGFloat(Self.count)
            var x: CGFloat = 0, z: CGFloat = 0
            for (index, strip) in strips.enumerated() {
                let outward = (CGFloat(index) + 0.5) / CGFloat(Self.count)
                let part = min(max(progress * (1 + Self.bend) - Self.bend * (1 - outward), 0), 1)
                let angle = .pi * part
                let place = CATransform3DMakeTranslation(x, 0, z)
                strip.front.transform = CATransform3DRotate(place, -side * angle, 0, 1, 0)
                strip.back.transform = CATransform3DRotate(place, side * (.pi - angle), 0, 1, 0)
                strip.frontShade.opacity = Float(0.38 * sin(angle))
                strip.backShade.opacity = Float(0.3 * sin(angle))
                x += side * cos(angle) * width
                z += sin(angle) * width
            }
            let lift = sin(.pi * min(max(progress, 0), 1))
            startShadow.opacity = Float(lift)
            endShadow.opacity = Float(lift * progress)
        }
    }
}

/// Fait tourner une feuille, d'un appui ou en suivant le doigt.
@MainActor
final class BookTurner: NSObject {
    private(set) var leaf: BookLeafView?
    private var link: CADisplayLink?
    private var start: (time: CFTimeInterval, progress: CGFloat) = (0, 0)
    private var end: (progress: CGFloat, duration: CFTimeInterval) = (1, 0)
    private var completion: ((Bool) -> Void)?

    private static func picture(of view: UIView, updated: Bool) -> CGImage? {
        let format = UIGraphicsImageRendererFormat.preferred()
        format.preferredRange = .standard
        format.opaque = true
        return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { context in
            ReaderComfort.pageColor.setFill()
            context.fill(view.bounds)
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: updated)
        }.cgImage
    }

    /// Photographie l'écran, passe à la suite dessous, et pose la feuille par-dessus. Faux si l'image manque : la page change alors sans effet.
    func prepare(over view: UIView, startsRight: Bool, change: () -> Void) -> Bool {
        stop()
        guard let before = Self.picture(of: view, updated: false) else {
            change()
            return false
        }
        // cache le changement de page
        let cover = UIView(frame: view.frame)
        cover.layer.contents = before
        view.superview?.addSubview(cover)
        change()
        view.layoutIfNeeded()
        let after = Self.picture(of: view, updated: true)
        cover.removeFromSuperview()
        guard let after else { return false }
        let leaf = BookLeafView(frame: view.frame, before: before, after: after, startsRight: startsRight)
        view.superview?.insertSubview(leaf, aboveSubview: view)
        self.leaf = leaf
        return true
    }

    func follow(_ progress: CGFloat) {
        guard link == nil else { return }
        leaf?.progress = min(max(progress, 0), 1)
    }

    /// Termine le mouvement ; la feuille reste jusqu'à ce que `completion` ait remis la bonne page dessous.
    func finish(turned: Bool, completion: @escaping (Bool) -> Void) {
        guard let leaf else { return completion(turned) }
        let goal: CGFloat = turned ? 1 : 0
        self.completion = completion
        start = (CACurrentMediaTime(), leaf.progress)
        end = (goal, max(0.18, 0.6 * abs(goal - leaf.progress)))
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = .init(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step() {
        let time = min(max((CACurrentMediaTime() - start.time) / end.duration, 0), 1)
        // depuis l'arrêt, un départ doux ; après le doigt, la feuille ne fait que ralentir
        let eased = start.progress == 0 ? time * time * (3 - 2 * time) : 1 - (1 - time) * (1 - time)
        leaf?.progress = start.progress + (end.progress - start.progress) * eased
        if time >= 1 { stop() }
    }

    /// Arrive au bout tout de suite, s'il reste un mouvement en cours.
    func stop() {
        link?.invalidate()
        link = nil
        let done = completion
        completion = nil
        done?(end.progress == 1)
        leaf?.removeFromSuperview()
        leaf = nil
    }
}
