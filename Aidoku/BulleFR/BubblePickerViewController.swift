//
//  BubblePickerViewController.swift
//  Yomibulle
//
//  Entourer un texte que le moteur n'a pas trouvé. Un doigt dessine, deux doigts défilent ou agrandissent.
//

import UIKit

final class BubblePickerViewController: UIViewController {
    private let image: UIImage
    private let onPick: (CGRect) -> Void
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let selection = CAShapeLayer()
    private var start = CGPoint.zero
    /// En points de l'image affichée.
    private var region: CGRect? {
        didSet {
            selection.path = region.map { UIBezierPath(roundedRect: $0, cornerRadius: 6 / scrollView.zoomScale).cgPath }
            navigationItem.rightBarButtonItem?.isEnabled = region != nil
        }
    }

    static func present(_ image: UIImage, onPick: @escaping (CGRect) -> Void) {
        let picker = BubblePickerViewController(image, onPick: onPick)
        let navigation = UINavigationController(rootViewController: picker)
        // par-dessus, sans retirer ce qu'il y a dessous : sur iPhone, le panneau des dialogues se fermerait et emporterait cet écran
        navigation.modalPresentationStyle = .overFullScreen
        UIApplication.shared.appDelegate?.topViewController?.present(navigation, animated: true)
    }

    private init(_ image: UIImage, onPick: @escaping (CGRect) -> Void) {
        self.image = image
        self.onPick = onPick
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.title = "Entoure le texte"
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Ajouter",
            primaryAction: UIAction { [weak self] _ in self?.finish() }
        )
        navigationItem.rightBarButtonItem?.isEnabled = false

        let help = UILabel()
        help.text = "Un doigt pour entourer le texte oublié, deux doigts pour défiler ou agrandir."
        help.font = .preferredFont(forTextStyle: .footnote)
        help.textColor = .secondaryLabel
        help.textAlignment = .center
        help.numberOfLines = 0

        scrollView.delegate = self
        scrollView.maximumZoomScale = 5
        scrollView.panGestureRecognizer.minimumNumberOfTouches = 2
        scrollView.contentInsetAdjustmentBehavior = .never
        imageView.image = image
        imageView.isUserInteractionEnabled = true
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = "Page"
        scrollView.addSubview(imageView)

        selection.fillColor = UIColor.systemTeal.withAlphaComponent(0.2).cgColor
        selection.strokeColor = UIColor.systemTeal.cgColor
        selection.lineWidth = 3
        imageView.layer.addSublayer(selection)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(drawSelection))
        pan.maximumNumberOfTouches = 1
        imageView.addGestureRecognizer(pan)

        for item in [help, scrollView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            help.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            help.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            help.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            scrollView.topAnchor.constraint(equalTo: help.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = scrollView.bounds.size
        guard scrollView.zoomScale == 1, bounds.width > 0, image.size.width > 0, image.size.height > 0 else { return }
        // page entière, sauf une longue image de webtoon : elle prend la largeur et défile
        let fitting = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let isStrip = image.size.height > image.size.width * 2
        let scale = isStrip ? min(bounds.width, 700) / image.size.width : fitting
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        guard imageView.bounds.size != size else { return }
        region = nil
        imageView.frame = CGRect(origin: .zero, size: size)
        scrollView.contentSize = size
        center()
    }

    private func center() {
        let x = max(0, (scrollView.bounds.width - scrollView.contentSize.width) / 2)
        let y = max(0, (scrollView.bounds.height - scrollView.contentSize.height) / 2)
        scrollView.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    @objc private func drawSelection(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: imageView)
        if gesture.state == .began {
            let moved = gesture.translation(in: imageView)
            start = CGPoint(x: point.x - moved.x, y: point.y - moved.y)
        }
        let drawn = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y))
            .intersection(imageView.bounds)
        region = drawn.isNull || drawn.width < 8 || drawn.height < 8 ? nil : drawn
    }

    private func finish() {
        guard let region, let pixels = image.cgImage else { return }
        let scale = CGFloat(pixels.width) / imageView.bounds.width
        let picked = CGRect(x: region.minX * scale, y: region.minY * scale, width: region.width * scale, height: region.height * scale)
        dismiss(animated: true) { [onPick] in onPick(picked) }
    }
}

extension BubblePickerViewController: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        selection.lineWidth = 3 / scrollView.zoomScale
        center()
    }
}
