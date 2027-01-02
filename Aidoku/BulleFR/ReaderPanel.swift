//
//  ReaderPanel.swift
//  Yomibulle
//
//  Réglages du lecteur : un panneau en bas, et de petites fenêtres pour choisir.
//

import AidokuRunner
import SwiftUI
import UIKit

// MARK: - Fenêtre de choix

struct ReaderChoice {
    struct Option: Identifiable {
        let id: String
        let title: String
        var subtitle: String?
        var symbol: String?
    }
    /// Interrupteur sous les choix.
    struct Switch: Identifiable {
        let id: String
        let title: String
    }

    let title: String
    let options: [Option]
    let selected: String
    var switches: [Switch] = []
    let onSelect: @MainActor (String) -> Void

    @MainActor
    func present() {
        guard let host = UIApplication.shared.appDelegate?.topViewController else { return }
        let controller = UIHostingController(rootView: ReaderChoiceView(choice: self) { [weak host] in host?.dismiss(animated: true) })
        controller.view.backgroundColor = .clear
        controller.modalPresentationStyle = .overFullScreen
        controller.modalTransitionStyle = .crossDissolve
        host.present(controller, animated: true)
    }
}

private struct ReaderChoiceView: View {
    let choice: ReaderChoice
    let close: () -> Void
    @State private var selected: String

    init(choice: ReaderChoice, close: @escaping () -> Void) {
        self.choice = choice
        self.close = close
        _selected = State(initialValue: choice.selected)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea().onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 0) {
                Text(choice.title).font(.title3.weight(.semibold)).padding(.horizontal, 24).padding(.vertical, 18)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(choice.options) { row($0) }
                        ForEach(choice.switches) { ReaderSwitch(key: $0.id, title: $0.title).padding(.horizontal, 24).padding(.vertical, 10) }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .fixedSize(horizontal: false, vertical: choice.options.count + choice.switches.count < 9)
                HStack {
                    Spacer()
                    Button(choice.switches.isEmpty ? "Annuler" : "Fermer", action: close).font(.body.weight(.medium))
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
            }
            .frame(maxWidth: 420)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24))
            .padding(24)
        }
    }

    private func row(_ option: ReaderChoice.Option) -> some View {
        Button {
            selected = option.id
            choice.onSelect(option.id)
            // avec des interrupteurs, la fenêtre reste ouverte
            if choice.switches.isEmpty { close() }
        } label: {
            HStack(spacing: 18) {
                Image(systemName: selected == option.id ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.title)
                    if let subtitle = option.subtitle { Text(subtitle).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                if let symbol = option.symbol { Image(systemName: symbol).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected == option.id ? .isSelected : [])
    }
}

/// Interrupteur lié à une préférence, qui prévient le lecteur.
private struct ReaderSwitch: View {
    let key: String
    let title: String
    @State private var isOn: Bool

    init(key: String, title: String) {
        self.key = key
        self.title = title
        _isOn = State(initialValue: UserDefaults.standard.bool(forKey: key))
    }

    var body: some View {
        Toggle(title, isOn: $isOn).onChange(of: isOn) { ReaderPreference.set(isOn, key) }
    }
}

enum ReaderPreference {
    static func set(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: .init(key), object: value)
        if key.hasPrefix("Yomibulle.") { NotificationCenter.default.post(name: ReaderComfort.didChange, object: nil) }
    }

    static func string(_ key: String) -> String { UserDefaults.standard.string(forKey: key) ?? "" }
}

// MARK: - Choix du lecteur

@MainActor
enum ReaderChoices {
    static func title(_ mode: ReadingMode) -> String {
        switch mode {
            case .rtl: "Pagination (de droite à gauche)"
            case .ltr: "Pagination (de gauche à droite)"
            case .vertical: "Pagination (verticale)"
            case .webtoon: "Webtoon"
            case .continuous: "Vertical en continu"
            case .horizontalLtr: "Horizontal en continu (de gauche à droite)"
            case .horizontalRtl: "Horizontal en continu (de droite à gauche)"
        }
    }

    private static func symbol(_ mode: ReadingMode) -> String {
        switch mode {
            case .rtl: "arrow.left"
            case .ltr: "arrow.right"
            case .vertical: "arrow.down"
            case .webtoon: "arrow.down.to.line"
            case .continuous: "arrow.down.square"
            case .horizontalLtr: "arrow.right.to.line"
            case .horizontalRtl: "arrow.left.to.line"
        }
    }

    private static let modes: [(name: String, mode: ReadingMode)] = [
        ("ltr", .ltr), ("rtl", .rtl), ("vertical", .vertical), ("continuous", .continuous), ("webtoon", .webtoon),
        ("horizontal-ltr", .horizontalLtr), ("horizontal-rtl", .horizontalRtl)
    ]

    private static func modeKey(_ manga: AidokuRunner.Manga) -> String { "Reader.readingMode.\(manga.identifier)" }

    static func modeTitle(_ manga: AidokuRunner.Manga) -> String {
        ReadingMode(ReaderPreference.string(modeKey(manga))).map(title) ?? "Par défaut : \(title(.automatic(for: manga)))"
    }

    static func mode(_ manga: AidokuRunner.Manga) {
        let current = ReaderPreference.string(modeKey(manga))
        ReaderChoice(
            title: "Mode de lecture",
            options: [.init(id: "default", title: "Par défaut", subtitle: title(.automatic(for: manga)), symbol: "gearshape")]
                + modes.map { .init(id: $0.name, title: title($0.mode), symbol: symbol($0.mode)) },
            selected: modes.contains { $0.name == current } ? current : "default"
        ) { ReaderPreference.set($0, modeKey(manga)) }
        .present()
    }

    static let layouts = [("single", "Page simple"), ("double", "Double page"), ("auto", "Automatique")]

    static func layout(_ manga: AidokuRunner.Manga) {
        ReaderChoice(
            title: "Disposition de la page",
            options: layouts.map { .init(id: $0.0, title: $0.1) },
            selected: ReaderPreference.string("Reader.pagedPageLayout"),
            switches: [
                .init(id: "Reader.pagedPageOffset.\(manga.identifier)", title: "Décaler d'une page"),
                .init(id: "Reader.splitWideImages", title: "Couper les doubles pages en deux"),
                .init(id: "Reader.reverseSplitOrder", title: "Inverser les deux moitiés")
            ]
        ) { ReaderPreference.set($0, "Reader.pagedPageLayout") }
        .present()
    }

    static let wides = ReaderComfort.Wide.allCases.map { ($0.rawValue, $0.title) }

    static func wide() {
        ReaderChoice(title: "Double page en grand", options: wides.map { .init(id: $0.0, title: $0.1) }, selected: ReaderComfort.wide.rawValue) {
            ReaderPreference.set($0, ReaderComfort.wideKey)
        }
        .present()
    }

    static let animations = [("glisse", "Glissement"), ("tourne", "Page tournée"), ("aucune", "Aucune")]

    static var animation: String {
        if ReaderComfort.isOn(ReaderComfort.curlKey) { return "tourne" }
        return UserDefaults.standard.bool(forKey: "Reader.animatePageTransitions") ? "glisse" : "aucune"
    }

    static func chooseAnimation() {
        ReaderChoice(title: "Animation des pages", options: animations.map { .init(id: $0.0, title: $0.1) }, selected: animation) {
            ReaderPreference.set($0 != "aucune", "Reader.animatePageTransitions")
            ReaderPreference.set($0 == "tourne", ReaderComfort.curlKey)
        }
        .present()
    }

    static let rotations = [("device", "Suit l'appareil"), ("portrait", "Portrait"), ("landscape", "Paysage")]

    static func rotation() {
        ReaderChoice(
            title: "Rotation",
            options: rotations.map { .init(id: $0.0, title: $0.1) },
            selected: ReaderPreference.string("Reader.orientation")
        ) { ReaderPreference.set($0, "Reader.orientation") }
        .present()
    }

    static func zonesTitle(isWebtoon: Bool) -> String {
        let own = ReaderPreference.string(ReaderComfort.webtoonZonesKey)
        if isWebtoon, own != ReaderComfort.sameZones { return DefaultTapZones(rawValue: own)?.title ?? "" }
        return DefaultTapZones(rawValue: ReaderPreference.string("Reader.tapZones"))?.title ?? ""
    }

    /// Webtoons et pages gardent chacun leurs zones.
    static func zones(isWebtoon: Bool) {
        let key = isWebtoon ? ReaderComfort.webtoonZonesKey : "Reader.tapZones"
        ReaderChoice(
            title: isWebtoon ? "Zones tactiles des webtoons" : "Zones tactiles",
            options: (isWebtoon ? [.init(id: ReaderComfort.sameZones, title: "Comme en mode page")] : [])
                + DefaultTapZones.allCases.map { .init(id: $0.rawValue, title: $0.title) },
            selected: ReaderPreference.string(key),
            switches: [.init(id: "Reader.invertTapZones", title: "Inverser gauche et droite")]
        ) { ReaderPreference.set($0, key) }
        .present()
    }

    static let backgrounds = [
        ("black", "Noir"), ("white", "Blanc"), ("system", "Comme le système"), ("auto", "Selon la page"), ("custom", "Couleur au choix")
    ]

    static func background() {
        ReaderChoice(
            title: "Couleur d'arrière-plan",
            options: backgrounds.map { .init(id: $0.0, title: $0.1) },
            selected: ReaderPreference.string("Reader.backgroundColor")
        ) { ReaderPreference.set($0, "Reader.backgroundColor") }
        .present()
    }
}

// MARK: - Panneau

struct ReaderPanelView: View {
    let manga: AidokuRunner.Manga
    let isWebtoon: Bool
    var isStrip = false
    let openAll: () -> Void

    @AppStorage("Reader.backgroundColor") private var background = "black"
    @AppStorage("Reader.pagedPageLayout") private var layout = "single"
    @AppStorage("Reader.orientation") private var orientation = "device"
    @AppStorage("Reader.pillarbox") private var isPadded = false
    @AppStorage("Reader.pillarboxAmount") private var padding = 15.0
    @AppStorage("Reader.cropBorders") private var crops = false
    @AppStorage("Reader.autoScroll") private var scrolls = false
    @AppStorage("Reader.autoScrollSpeed") private var speed = 5
    @AppStorage(ReaderComfort.pageSecondsKey) private var seconds = 10
    @AppStorage(ReaderComfort.stopAfterKey) private var stopAfter = 0
    @AppStorage(ReaderBar.styleKey) private var bar = ReaderBar.Style.classic.rawValue
    @State private var color = Color(uiColor: ReaderComfort.customColor)
    /// Relit les lignes qui n'ont pas de préférence à elles seules.
    @State private var version = 0

    var body: some View {
        let _ = version
        NavigationStack {
            List {
                Group {
                    row("Mode de lecture", ReaderChoices.modeTitle(manga), "book.pages") { ReaderChoices.mode(manga) }
                    if !isWebtoon, !isStrip {
                        row("Disposition de la page", name(layout, ReaderChoices.layouts), "book") { ReaderChoices.layout(manga) }
                        row("Double page en grand", ReaderComfort.wide.title, "rectangle.portrait.rotate") { ReaderChoices.wide() }
                        row("Animation des pages", name(ReaderChoices.animation, ReaderChoices.animations), "book.closed") {
                            ReaderChoices.chooseAnimation()
                        }
                    }
                    if UIDevice.current.userInterfaceIdiom == .phone {
                        row("Rotation", name(orientation, ReaderChoices.rotations), "rotate.right") { ReaderChoices.rotation() }
                    }
                    row("Zones tactiles", ReaderChoices.zonesTitle(isWebtoon: isWebtoon), "hand.tap") { ReaderChoices.zones(isWebtoon: isWebtoon) }
                    row("Couleur d'arrière-plan", name(background, ReaderChoices.backgrounds), "moon") { ReaderChoices.background() }
                    if background == "custom" {
                        ColorPicker(selection: $color, supportsOpacity: false) { label("Couleur choisie", nil, "paintpalette") }
                            .onChange(of: color) {
                                ReaderComfort.customColor = UIColor(color)
                                ReaderPreference.set("custom", "Reader.backgroundColor")
                            }
                    }
                    if isWebtoon { paddingRow }
                    Toggle(isOn: $crops) { label("Rogner les bordures", nil, "crop") }
                        .onChange(of: crops) { post("Reader.cropBorders") }
                    autoScrollRows
                    NavigationLink { ReaderBarSettingsView() } label: {
                        label("Barre d'outils", ReaderBar.Style(rawValue: bar)?.title, "dock.rectangle")
                    }
                    NavigationLink {
                        List { ReaderFilterSection() }.navigationTitle("Luminosité et filtres").navigationBarTitleDisplayMode(.inline)
                    } label: { label("Luminosité et filtres", nil, "sun.max") }
                    NavigationLink { ReaderComfortView() } label: { label("Confort de lecture", nil, "sofa") }
                    row("Tous les réglages", nil, "gearshape", action: openAll)
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            // le verre du système laisserait voir la page derrière le texte
            .background(Color(uiColor: .secondarySystemBackground))
            .toolbar(.hidden, for: .navigationBar)
        }
        .onReceive(NotificationCenter.default.publisher(for: ReaderComfort.didChange)) { _ in version += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .init("Reader.readingMode.\(manga.identifier)"))) { _ in version += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .readerTapZones)) { _ in version += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .init("Reader.animatePageTransitions"))) { _ in version += 1 }
    }

    private var paddingRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            label("Remplissage latéral", nil, "rectangle.portrait.arrowtriangle.2.inward")
            HStack {
                Slider(value: Binding { isPadded ? padding : 0 } set: { value in
                    padding = value
                    isPadded = value > 0
                }, in: 0...80, step: 5) { Text("Remplissage latéral") } onEditingChanged: { isEditing in
                    guard !isEditing else { return }
                    // le lecteur ouvert prend la valeur dans la notification
                    NotificationCenter.default.post(name: .init("Reader.pillarboxAmount"), object: padding)
                    NotificationCenter.default.post(name: .init("Reader.pillarbox"), object: isPadded)
                }
                Text("\(Int(isPadded ? padding : 0)) %").monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
            }
            .padding(.leading, 42)
        }
    }

    @ViewBuilder private var autoScrollRows: some View {
        Toggle(isOn: $scrolls) {
            label("Défilement automatique", isWebtoon ? "Un bouton lecture en bas de l'écran" : isStrip ? "Avance tout seul, un écran à la fois" : "Tourne les pages tout seul", "play.circle")
        }
        .onChange(of: scrolls) { post("Reader.autoScroll") }
        if scrolls {
            Group {
                if isWebtoon {
                    Stepper("Vitesse : \(speed)", value: $speed, in: 1...10)
                } else {
                    Stepper(isStrip ? "Un écran toutes les \(seconds) s" : "Une page toutes les \(seconds) s", value: $seconds, in: 3...60)
                }
                Picker("S'arrêter après", selection: $stopAfter) {
                    Text("Jamais").tag(0)
                    ForEach([5, 10, 15, 30, 45, 60], id: \.self) { Text("\($0) min").tag($0) }
                }
            }
            .padding(.leading, 42)
        }
    }

    private func post(_ key: String) { NotificationCenter.default.post(name: .init(key), object: nil) }

    private func name(_ id: String, _ list: [(String, String)]) -> String { list.first { $0.0 == id }?.1 ?? "" }

    private func row(_ title: String, _ value: String?, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { label(title, value, symbol).contentShape(Rectangle()) }.buttonStyle(.plain)
    }

    private func label(_ title: String, _ value: String?, _ symbol: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.secondary).frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if let value { Text(value).font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
    }
}
