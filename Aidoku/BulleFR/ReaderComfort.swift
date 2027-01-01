//
//  ReaderComfort.swift
//  Yomibulle
//
//  Réglages de lecture ajoutés à Aidoku : format selon les tags, double page en grand, page qui se tourne, filtres…
//

import AidokuRunner
import SwiftUI
import UIKit

enum ReaderComfort {
    static let formatKey = "Yomibulle.formatSelonTags"
    static let awakeKey = "Yomibulle.ecranAllume"
    static let holdKey = "Yomibulle.defilementAppuye"
    static let webtoonZonesKey = "Yomibulle.zonesWebtoon"
    static let sameZones = "="
    static let curlKey = "Yomibulle.pageTournee"
    static let chainKey = "Yomibulle.chapitresEnchaines"
    static let skipKey = "Yomibulle.sauteLus"
    static let sliderKey = "Yomibulle.barreVerticale"
    static let wideKey = "Yomibulle.doublePage"
    static let dimKey = "Yomibulle.filtreSombre"
    static let warmKey = "Yomibulle.filtreChaud"
    static let grayKey = "Yomibulle.filtreGris"
    static let invertKey = "Yomibulle.filtreInverse"
    /// Défilement automatique en mode page, et arrêt au bout d'un moment.
    static let pageSecondsKey = "Yomibulle.pageToutesLes"
    static let stopAfterKey = "Yomibulle.defilementArret"
    private static let colorKey = "Yomibulle.couleurFond"
    static let blackKey = "Yomibulle.noirPur"

    /// Un réglage qui change l'écran du lecteur tout de suite.
    static let didChange = Notification.Name("Yomibulle.lectureDidChange")

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            formatKey: true, awakeKey: true, holdKey: true, webtoonZonesKey: sameZones, curlKey: false, chainKey: false,
            skipKey: false, sliderKey: true, wideKey: Wide.right.rawValue, dimKey: 0.0, warmKey: 0.0, grayKey: false, invertKey: false, blackKey: true,
            pageSecondsKey: 10, stopAfterKey: 0
        ])
    }

    /// Fond d'une page, quand elle ne doit pas laisser voir celle d'en dessous.
    static var pageColor: UIColor {
        switch UserDefaults.standard.string(forKey: "Reader.backgroundColor") {
            case "system": .systemBackground
            case "white": .white
            case "custom": customColor
            default: .black
        }
    }

    /// Couleur de fond choisie librement.
    static var customColor: UIColor {
        get {
            let parts = UserDefaults.standard.array(forKey: colorKey) as? [Double] ?? []
            guard parts.count == 3 else { return UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1) }
            return UIColor(red: parts[0], green: parts[1], blue: parts[2], alpha: 1)
        }
        set {
            var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            guard newValue.getRed(&r, green: &g, blue: &b, alpha: &a) else { return }
            UserDefaults.standard.set([Double(r), Double(g), Double(b)], forKey: colorKey)
        }
    }

    static func isOn(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }

    // MARK: Écran allumé

    @MainActor private(set) static var isReading = false {
        didSet { updateScreen() }
    }

    @MainActor static func readerDidOpen() { isReading = true }
    @MainActor static func readerDidClose() { isReading = false }

    /// À rappeler après toute tâche qui avait gardé l'écran allumé.
    @MainActor static func updateScreen() {
        UIApplication.shared.isIdleTimerDisabled = (isReading && isOn(awakeKey)) || ChapterTranslator.shared.needsScreen
    }

    // MARK: Double page

    enum Wide: String, CaseIterable, Identifiable {
        case off = "non"
        case right = "droite"
        case left = "gauche"

        var id: String { rawValue }
        var title: String {
            switch self {
                case .off: "Non"
                case .right: "Oui, vers la droite"
                case .left: "Oui, vers la gauche"
            }
        }
        var angle: CGFloat { self == .left ? -.pi / 2 : .pi / 2 }
    }

    static var wide: Wide { UserDefaults.standard.string(forKey: wideKey).flatMap(Wide.init) ?? .right }

    /// Une double page tient deux fois mieux couchée. L'écran déjà couché la montre en grand telle quelle.
    static func rotates(_ image: CGSize, in bounds: CGSize) -> Bool {
        wide != .off && image.width > image.height * 1.1 && bounds.height > bounds.width
    }

    // MARK: Format selon les tags

    /// Rien si les tags ne disent pas de quoi il s'agit.
    static func format(for tags: [String]) -> ReadingMode? {
        let names = Set(tags.map {
            $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        })
        func has(_ words: Set<String>) -> Bool { !names.isDisjoint(with: words) }
        if has(["webtoon", "webtoons", "manhwa", "manwha", "manhua", "long strip", "longstrip"]) {
            return .webtoon
        }
        if has(["comic", "comics", "american comics", "us comics", "bd", "bande dessinee", "bandes dessinees", "franco belge", "marvel", "dc comics"]) {
            return .ltr
        }
        if has([
            "manga", "mangas", "shonen", "shounen", "shonen ai", "shounen ai", "shojo", "shoujo", "shojo ai", "shoujo ai", "seinen", "josei", "kodomo",
            "doujinshi", "4 koma", "yonkoma", "japonais", "japan"
        ]) {
            return .rtl
        }
        return nil
    }

    /// Choix automatique, quand aucun format n'a été choisi à la main pour ce titre.
    @MainActor static func format(for manga: AidokuRunner.Manga) -> ReadingMode? {
        guard isOn(formatKey) else { return nil }
        var tags = manga.tags ?? []
        if tags.isEmpty { tags = CoreDataManager.shared.getManga(mangaId: manga.identifier)?.tags ?? [] }
        let found = format(for: tags)
        // un manhwa rangé en « seinen » reste un webtoon si la source le dit
        return found != nil && manga.viewer == .webtoon ? .webtoon : found
    }
}

// MARK: - Filtres

/// Posé sur la page, sous les boutons : l'assombrit, la réchauffe, la passe en gris ou l'inverse.
@MainActor
final class ReaderFilter {
    private let gray = UIView()
    /// Le lecteur se place sous ce calque.
    var bottom: UIView { gray }
    private let invert = UIView()
    private let warm = UIView()
    private let dim = UIView()

    init() {
        // un calque de mélange agit sur tout ce qui est dessous
        gray.layer.compositingFilter = "saturationBlendMode"
        gray.backgroundColor = .gray
        invert.layer.compositingFilter = "differenceBlendMode"
        invert.backgroundColor = .white
        warm.layer.compositingFilter = "multiplyBlendMode"
        dim.backgroundColor = .black
    }

    /// Les calques se posent directement dans la vue du lecteur : un mélange ne traverse pas une vue intermédiaire.
    func install(in host: UIView, below top: UIView) {
        for view in [gray, invert, warm, dim] {
            view.isUserInteractionEnabled = false
            view.frame = host.bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.insertSubview(view, belowSubview: top)
        }
        update()
    }

    func update() {
        let defaults = UserDefaults.standard
        let heat = min(max(defaults.double(forKey: ReaderComfort.warmKey), 0), 1)
        gray.isHidden = !defaults.bool(forKey: ReaderComfort.grayKey)
        invert.isHidden = !defaults.bool(forKey: ReaderComfort.invertKey)
        warm.isHidden = heat < 0.01
        warm.backgroundColor = UIColor(red: 1, green: 1 - 0.28 * heat, blue: 1 - 0.65 * heat, alpha: 1)
        dim.alpha = min(max(defaults.double(forKey: ReaderComfort.dimKey), 0), 0.85)
        dim.isHidden = dim.alpha < 0.01
    }
}

// MARK: - Barre verticale

/// Avance dans un chapitre de webtoon, le long du bord droit.
final class ReaderVerticalSlider: UIControl {
    private let track = UIView()
    private let fill = UIView()
    private let thumb = UIView()
    private(set) var value: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        track.backgroundColor = UIColor.gray.withAlphaComponent(0.5)
        fill.backgroundColor = .tintColor
        thumb.backgroundColor = .white
        thumb.layer.shadowColor = UIColor.black.cgColor
        thumb.layer.shadowOpacity = 0.35
        thumb.layer.shadowRadius = 3
        thumb.layer.shadowOffset = .init(width: 0, height: 1)
        for view in [track, fill, thumb] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        accessibilityLabel = "Avancement dans le chapitre"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var range: ClosedRange<CGFloat> { 12...max(12, bounds.height - 12) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let y = range.lowerBound + (range.upperBound - range.lowerBound) * value
        track.frame = CGRect(x: bounds.midX - 2, y: 0, width: 4, height: bounds.height)
        fill.frame = CGRect(x: bounds.midX - 2, y: 0, width: 4, height: y)
        thumb.frame = CGRect(x: bounds.midX - 11, y: y - 11, width: 22, height: 22)
        track.layer.cornerRadius = 2
        fill.layer.cornerRadius = 2
        thumb.layer.cornerRadius = 11
    }

    func move(to value: CGFloat) {
        guard !isTracking else { return }
        self.value = min(max(value, 0), 1)
        setNeedsLayout()
    }

    private func follow(_ touch: UITouch) {
        value = min(max((touch.location(in: self).y - range.lowerBound) / max(1, range.upperBound - range.lowerBound), 0), 1)
        setNeedsLayout()
        sendActions(for: .valueChanged)
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        follow(touch)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        follow(touch)
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) { sendActions(for: .editingDidEnd) }
    override func cancelTracking(with event: UIEvent?) { sendActions(for: .editingDidEnd) }
}

// MARK: - Réglages

struct ReaderFilterSection: View {
    @AppStorage(ReaderComfort.dimKey) private var dim = 0.0
    @AppStorage(ReaderComfort.warmKey) private var warm = 0.0
    @AppStorage(ReaderComfort.grayKey) private var gray = false
    @AppStorage(ReaderComfort.invertKey) private var invert = false

    private var isUsed: Bool { dim > 0.01 || warm > 0.01 || gray || invert }

    var body: some View {
        Section("Luminosité et filtres") {
            slider("Assombrir", $dim, 0...0.85, "sun.min", "moon.fill")
            slider("Lumière chaude", $warm, 0...1, "sun.max", "flame.fill")
            Toggle("Noir et blanc", isOn: $gray)
            Toggle("Couleurs inversées", isOn: $invert)
            if isUsed {
                Button("Tout remettre à zéro") {
                    dim = 0
                    warm = 0
                    gray = false
                    invert = false
                }
            }
        }
        .onChange(of: [dim, warm, gray ? 1 : 0, invert ? 1 : 0]) {
            NotificationCenter.default.post(name: ReaderComfort.didChange, object: nil)
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ low: String, _ high: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            Slider(value: value, in: range) { Text(title) } minimumValueLabel: {
                Image(systemName: low).foregroundStyle(.secondary)
            } maximumValueLabel: {
                Image(systemName: high).foregroundStyle(.secondary)
            }
        }
    }
}

/// Réglages de lecture de Yomibulle, dans le lecteur et dans les réglages de l'app.
struct ReaderComfortSections: View {
    @AppStorage(ReaderComfort.formatKey) private var format = true
    @AppStorage(ReaderComfort.awakeKey) private var awake = true
    @AppStorage(ReaderComfort.holdKey) private var hold = true
    @AppStorage(ReaderComfort.webtoonZonesKey) private var zones = ReaderComfort.sameZones
    @AppStorage(ReaderComfort.curlKey) private var curl = false
    @AppStorage(ReaderComfort.chainKey) private var chain = false
    @AppStorage(ReaderComfort.skipKey) private var skip = false
    @AppStorage(ReaderComfort.sliderKey) private var slider = true
    @AppStorage(ReaderComfort.wideKey) private var wide = ReaderComfort.Wide.right.rawValue

    var body: some View {
        Section {
            Toggle("Format selon les tags", isOn: $format)
            Toggle("Écran toujours allumé", isOn: $awake)
            Toggle("Sauter les chapitres déjà lus", isOn: $skip)
            NavigationLink { ReaderBarSettingsView() } label: { Text("Barre d'outils du lecteur") }
        } header: {
            Text("Confort de lecture")
        } footer: {
            Text("Manga de droite à gauche, webtoon, manhwa et manhua en défilement, comics de gauche à droite. Un format choisi à la main pour un titre reste prioritaire.")
        }
        ReaderFilterSection()
        Section {
            Picker("Double page en grand", selection: $wide) {
                ForEach(ReaderComfort.Wide.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Toggle("Page qui se tourne", isOn: $curl)
            Toggle("Chapitres enchaînés", isOn: $chain)
        } header: {
            Text("Mangas et comics")
        } footer: {
            Text("Appareil debout, une double page pivote pour remplir l'écran. Chapitres enchaînés : la première page du suivant arrive juste après la dernière, sans page d'annonce.")
        }
        Section {
            Toggle("Défiler en gardant le doigt appuyé", isOn: $hold)
            Toggle("Barre d'avancement verticale", isOn: $slider)
            Picker("Zones à toucher", selection: $zones) {
                Text("Comme en mode page").tag(ReaderComfort.sameZones)
                ForEach(DefaultTapZones.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
            }
        } header: {
            Text("Webtoons")
        } footer: {
            Text("Doigt appuyé : descends pour accélérer, remonte pour ralentir. Ce geste remplace le menu Partager et Enregistrer d'une image de webtoon.")
        }
        .onChange(of: [format, awake, skip, curl, chain, hold, slider]) { changed() }
        .onChange(of: [wide, zones]) { changed() }
    }

    private func changed() { NotificationCenter.default.post(name: ReaderComfort.didChange, object: nil) }
}

struct ReaderComfortView: View {
    var body: some View {
        List { ReaderComfortSections() }
            .navigationTitle("Lecture")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// Seulement les filtres, depuis le bouton du lecteur : la page reste visible derrière.
struct ReaderFilterSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List { ReaderFilterSection() }
                .navigationTitle("Luminosité")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
        }
        .presentationDetents([.height(400), .large])
        .presentationBackgroundInteraction(.enabled)
    }
}
