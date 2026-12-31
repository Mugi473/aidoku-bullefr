//
//  ReaderBar.swift
//  Yomibulle
//
//  Barre du bas du lecteur : boutons ronds autour de la barre d'avancement, à composer soi-même.
//

import SwiftUI
import UIKit

enum ReaderTool: String, CaseIterable, Identifiable {
    case bookmark = "marque-page"
    case chapters = "chapitres"
    case previous = "precedent"
    case next = "suivant"
    case settings = "reglages"
    case translate = "traduire"
    case dialogues = "dialogues"
    case again = "refaire"
    case translation = "traduction"
    case mode = "mode"
    case layout = "disposition"
    case zones = "zones"
    case crop = "rogner"
    case autoScroll = "defilement"
    case light = "lumiere"
    case web = "site"

    var id: String { rawValue }

    var title: String {
        switch self {
            case .bookmark: "Marque-page"
            case .chapters: "Chapitres"
            case .previous: "Chapitre précédent"
            case .next: "Chapitre suivant"
            case .settings: "Réglages"
            case .translate: "Traduire en français"
            case .dialogues: "Dialogues de la page"
            case .again: "Refaire cette page"
            case .translation: "Réglages de traduction"
            case .mode: "Mode de lecture"
            case .layout: "Disposition de la page"
            case .zones: "Zones tactiles"
            case .crop: "Rogner les bordures"
            case .autoScroll: "Défilement automatique"
            case .light: "Luminosité et filtres"
            case .web: "Ouvrir le site"
        }
    }

    var symbol: String {
        switch self {
            case .bookmark: "bookmark"
            case .chapters: "list.bullet"
            case .previous: "chevron.left"
            case .next: "chevron.right"
            case .settings: "gearshape"
            case .translate: "character.bubble"
            case .dialogues: "text.bubble"
            case .again: "arrow.clockwise"
            case .translation: "globe"
            case .mode: "book.pages"
            case .layout: "book"
            case .zones: "hand.tap"
            case .crop: "crop"
            case .autoScroll: "play.circle"
            case .light: "sun.max"
            case .web: "safari"
        }
    }
}

@MainActor
enum ReaderBar {
    enum Style: String, CaseIterable, Identifiable {
        case classic = "classique"
        case compact = "compact"
        case custom = "perso"

        var id: String { rawValue }
        var title: String {
            switch self {
                case .classic: "Classique"
                case .compact: "Compact"
                case .custom: "Personnalisée"
            }
        }
    }

    struct Layout: Equatable {
        var left: [ReaderTool]
        var right: [ReaderTool]
    }

    static let styleKey = "Yomibulle.barre.style"
    static let customKey = "Yomibulle.barre.boutons"
    /// Boutons de traduction côte à côte, au lieu d'un seul avec un menu.
    static let separateKey = "Yomibulle.barre.traductionSeparee"
    /// Place de la barre d'avancement dans la liste enregistrée.
    static let slider = "barre"
    static var limit: Int { UIDevice.current.userInterfaceIdiom == .phone ? 9 : 12 }

    static var style: Style { UserDefaults.standard.string(forKey: styleKey).flatMap(Style.init) ?? .classic }
    static var isSeparate: Bool { UserDefaults.standard.bool(forKey: separateKey) }

    static var layout: Layout {
        let translation: [ReaderTool] = isSeparate ? [.translate, .dialogues, .again, .translation] : [.translate]
        return switch style {
            case .classic: Layout(left: [.bookmark, .previous], right: [.next] + translation + [.settings])
            case .compact: Layout(left: [.bookmark], right: translation + [.settings])
            case .custom: custom
        }
    }

    static var custom: Layout {
        get {
            guard let names = UserDefaults.standard.stringArray(forKey: customKey) else {
                return Layout(left: [.bookmark, .previous], right: [.next, .translate, .settings])
            }
            let parts = names.split(separator: slider, maxSplits: 1, omittingEmptySubsequences: false)
            var layout = Layout(
                left: (parts.first ?? []).compactMap(ReaderTool.init),
                right: (parts.count > 1 ? parts[1] : []).compactMap(ReaderTool.init)
            )
            // sans les réglages, plus moyen de revenir en arrière
            if !(layout.left + layout.right).contains(.settings) { layout.right.append(.settings) }
            return layout
        }
        set {
            UserDefaults.standard.set(newValue.left.map(\.rawValue) + [slider] + newValue.right.map(\.rawValue), forKey: customKey)
        }
    }
}

// MARK: - Barre

final class ReaderBottomBar: UIView {
    private static let size: CGFloat = 44
    private static let gap: CGFloat = 8

    /// État et action de chaque bouton, tenus par le lecteur.
    var source: ((ReaderTool) -> UIBarButtonItem)?
    /// Appui long sur « Traduire ».
    var openTranslationMenu: ((UIView) -> Void)?

    private let slider: UIView
    private let sliderBox = UIVisualEffectView()
    private var buttons: [(tool: ReaderTool, button: UIButton)] = []
    private var rows: UIStackView?
    private(set) var height: CGFloat = 44

    init(slider: UIView) {
        self.slider = slider
        super.init(frame: .zero)
        if #available(iOS 26.0, *) {
            sliderBox.effect = UIGlassEffect(style: .regular)
            sliderBox.cornerConfiguration = .capsule()
        } else {
            sliderBox.effect = UIBlurEffect(style: .systemMaterial)
            sliderBox.layer.cornerRadius = Self.size / 2
            sliderBox.clipsToBounds = true
        }
        slider.translatesAutoresizingMaskIntoConstraints = false
        sliderBox.contentView.addSubview(slider)
        NSLayoutConstraint.activate([
            slider.leadingAnchor.constraint(equalTo: sliderBox.contentView.leadingAnchor),
            slider.trailingAnchor.constraint(equalTo: sliderBox.contentView.trailingAnchor),
            slider.topAnchor.constraint(equalTo: sliderBox.contentView.topAnchor),
            slider.bottomAnchor.constraint(equalTo: sliderBox.contentView.bottomAnchor),
            sliderBox.heightAnchor.constraint(equalToConstant: Self.size)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func build(_ layout: ReaderBar.Layout) {
        rows?.removeFromSuperview()
        buttons = []
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        let around: Set<ReaderTool> = [.previous, .next]
        let all = layout.left + layout.right
        // sur iPhone, deux lignes dès que la barre d'avancement serait trop courte
        let isDouble = isPhone && all.count > 3

        let main = row()
        var lines: [UIView] = [main]
        if isDouble {
            let top = row()
            for tool in layout.left where !around.contains(tool) { top.addArrangedSubview(button(tool)) }
            let space = UIView()
            space.setContentHuggingPriority(.init(1), for: .horizontal)
            space.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            top.addArrangedSubview(space)
            for tool in layout.right where !around.contains(tool) { top.addArrangedSubview(button(tool)) }
            if all.contains(where: { !around.contains($0) }) { lines.insert(top, at: 0) }
        }
        for tool in layout.left where !isDouble || around.contains(tool) { main.addArrangedSubview(button(tool)) }
        main.addArrangedSubview(sliderBox)
        for tool in layout.right where !isDouble || around.contains(tool) { main.addArrangedSubview(button(tool)) }

        let rows = UIStackView(arrangedSubviews: lines)
        rows.axis = .vertical
        rows.spacing = Self.gap
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor),
            rows.topAnchor.constraint(equalTo: topAnchor),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        self.rows = rows
        height = CGFloat(lines.count) * Self.size + CGFloat(lines.count - 1) * Self.gap
        refresh()
    }

    /// Reprend l'image et l'état de chaque bouton.
    func refresh() {
        for (tool, button) in buttons {
            guard let item = source?(tool) else { continue }
            if button.configuration?.image != item.image { button.configuration?.image = item.image }
            // rien n'est réécrit sans raison : la barre se rafraîchit à chaque page traduite, même sous le doigt
            if button.isHidden != item.isHidden { button.isHidden = item.isHidden }
            if button.isEnabled != item.isEnabled { button.isEnabled = item.isEnabled }
            button.accessibilityLabel = item.accessibilityLabel ?? tool.title
        }
    }

    @objc private func holdTranslate(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let view = gesture.view else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        openTranslationMenu?(view)
    }

    private func row() -> UIStackView {
        let row = UIStackView()
        row.spacing = Self.gap
        row.alignment = .fill
        row.heightAnchor.constraint(equalToConstant: Self.size).isActive = true
        return row
    }

    private func button(_ tool: ReaderTool) -> UIButton {
        var configuration: UIButton.Configuration
        if #available(iOS 26.0, *) {
            configuration = .glass()
        } else {
            configuration = .filled()
            configuration.baseBackgroundColor = .secondarySystemBackground
        }
        configuration.baseForegroundColor = .label
        configuration.cornerStyle = .capsule
        configuration.contentInsets = .zero
        configuration.preferredSymbolConfigurationForImage = .init(pointSize: 17, weight: .regular)
        let button = UIButton(configuration: configuration)
        button.addAction(UIAction { [weak self] _ in
            guard let item = self?.source?(tool) else { return }
            if let action = item.primaryAction {
                action.performWithSender(item, target: nil)
            } else if let action = item.action {
                UIApplication.shared.sendAction(action, to: item.target, from: item, for: nil)
            }
        }, for: .touchUpInside)
        if tool == .translate {
            let press = UILongPressGestureRecognizer(target: self, action: #selector(holdTranslate))
            press.name = "traducteurs"
            press.minimumPressDuration = 0.4
            press.allowableMovement = 30
            button.addGestureRecognizer(press)
            button.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: "Choisir le traducteur") { [weak self, weak button] _ in
                    guard let button else { return false }
                    self?.openTranslationMenu?(button)
                    return true
                }
            ]
        }
        button.widthAnchor.constraint(equalToConstant: Self.size).isActive = true
        buttons.append((tool, button))
        return button
    }
}

// MARK: - Réglage de la barre

struct ReaderBarSettingsView: View {
    private enum Slot: Hashable, Identifiable {
        case tool(ReaderTool)
        case slider

        var id: String {
            switch self {
                case .tool(let tool): tool.rawValue
                case .slider: ReaderBar.slider
            }
        }
    }

    @AppStorage(ReaderBar.styleKey) private var style = ReaderBar.Style.classic.rawValue
    @AppStorage(ReaderBar.separateKey) private var isSeparate = false
    @State private var slots: [Slot] = Self.stored
    @State private var added: ReaderTool?

    private static var stored: [Slot] {
        let layout = ReaderBar.custom
        return layout.left.map(Slot.tool) + [.slider] + layout.right.map(Slot.tool)
    }

    private var tools: [ReaderTool] {
        slots.compactMap { if case .tool(let tool) = $0 { tool } else { nil } }
    }

    var body: some View {
        List {
            Section {
                Picker("Barre d'outils", selection: $style) {
                    ForEach(ReaderBar.Style.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(.init())
                .listRowSeparator(.hidden)
            }
            Section {
                preview
            }
            if style == ReaderBar.Style.custom.rawValue {
                Section {
                    ForEach(slots) { slot in
                        switch slot {
                            case .slider:
                                Label("Barre d'avancement", systemImage: "slider.horizontal.below.rectangle").deleteDisabled(true)
                            case .tool(let tool):
                                Label(tool.title, systemImage: tool.symbol).deleteDisabled(tool == .settings)
                        }
                    }
                    .onMove { slots.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { slots.remove(atOffsets: $0) }
                } header: {
                    Text("Dans la barre")
                } footer: {
                    Text("Fais glisser pour changer l'ordre : au-dessus de la barre d'avancement, un bouton va à gauche, en dessous il va à droite.")
                }
                Section("Boutons à ajouter") {
                    ForEach(ReaderTool.allCases.filter { !tools.contains($0) }) { tool in
                        Button {
                            if tools.count < ReaderBar.limit { slots.append(.tool(tool)) } else { added = tool }
                        } label: {
                            HStack {
                                Label(tool.title, systemImage: tool.symbol).foregroundStyle(.primary)
                                Spacer()
                                Text("Ajouter").foregroundStyle(.tint)
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                }
            } else {
                Section {
                    Picker("Traduction", selection: $isSeparate) {
                        Text("Un seul bouton").tag(false)
                        Text("Boutons séparés").tag(true)
                    }
                } footer: {
                    Text("Un seul bouton : un appui traduit, un appui long propose les versions déjà traduites, les traducteurs, les dialogues, « Refaire cette page » et les réglages de traduction.")
                }
            }
        }
        .environment(\.editMode, .constant(style == ReaderBar.Style.custom.rawValue ? .active : .inactive))
        .animation(.default, value: slots)
        .animation(.default, value: style)
        .confirmationDialog(
            "Remplacer quel bouton ?",
            isPresented: Binding { added != nil } set: { if !$0 { added = nil } },
            titleVisibility: .visible,
            presenting: added
        ) { new in
            ForEach(tools.filter { $0 != .settings }) { old in
                Button(old.title) {
                    if let index = slots.firstIndex(of: .tool(old)) { slots[index] = .tool(new) }
                }
            }
        }
        .navigationTitle("Barre d'outils du lecteur")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: slots) {
            let index = slots.firstIndex(of: .slider) ?? slots.count
            func names(_ part: ArraySlice<Slot>) -> [ReaderTool] {
                part.compactMap { if case .tool(let tool) = $0 { tool } else { nil } }
            }
            ReaderBar.custom = .init(left: names(slots[..<index]), right: names(slots[index...]))
            changed()
        }
        .onChange(of: style) { changed() }
        .onChange(of: isSeparate) { changed() }
    }

    private func changed() { NotificationCenter.default.post(name: ReaderComfort.didChange, object: nil) }

    /// Aperçu sur une ligne, comme sur iPad.
    private var preview: some View {
        // relu à chaque changement de style ou de liste
        let layout = style == ReaderBar.Style.custom.rawValue
            ? ReaderBar.Layout(
                left: Array(tools.prefix(slots.firstIndex(of: .slider) ?? 0)),
                right: Array(tools.dropFirst(slots.firstIndex(of: .slider) ?? 0))
            )
            : ReaderBar.layout
        return HStack(spacing: 5) {
            ForEach(layout.left) { circle($0) }
            Capsule().fill(Color(uiColor: .tertiarySystemFill)).frame(minWidth: 40, maxWidth: .infinity).frame(height: 32)
                .overlay { Capsule().fill(.tint).frame(height: 3).padding(.horizontal, 12) }
            ForEach(layout.right) { circle($0) }
        }
        .id("\(style)\(isSeparate)")
        .padding(.vertical, 6)
        .accessibilityHidden(true)
    }

    private func circle(_ tool: ReaderTool) -> some View {
        Image(systemName: tool.symbol)
            .font(.system(size: 12))
            .frame(minWidth: 20, maxWidth: 32)
            .frame(height: 32)
            .background(Color(uiColor: .tertiarySystemFill), in: Circle())
    }
}
