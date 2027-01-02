//
//  SeriesPage.swift
//  Yomibulle
//
//  Boutons ajoutés à la fiche d'une série : traducteur activé ou non, état de la liaison avec le PC. Et la vibration des appuis longs.
//

import AidokuRunner
import Combine
import SwiftUI
import UIKit

// MARK: - Traducteur d'une série

/// Le même choix que le bouton Traduire du lecteur, gardé pour chaque série.
@MainActor
enum SeriesTranslation {
    static let buttonKey = "Yomibulle.ficheTraducteur"

    static func key(_ manga: AidokuRunner.Manga?) -> String { "BulleFR.translate.\(manga?.identifier.description ?? "")" }

    static func isOn(_ manga: AidokuRunner.Manga) -> Bool { UserDefaults.standard.bool(forKey: key(manga)) }

    static func set(_ isOn: Bool, _ manga: AidokuRunner.Manga) {
        UserDefaults.standard.set(isOn, forKey: key(manga))
        // ce que l'app préparait toute seule pour cette série s'arrête. Un chapitre demandé continue
        if !isOn { ChapterTranslator.shared.stopAutomatic(manga) }
    }
}

struct SeriesTranslationButton: View {
    let manga: AidokuRunner.Manga

    @AppStorage(SeriesTranslation.buttonKey) private var isShown = true
    @State private var isOn = false

    var body: some View {
        if isShown {
            Button {
                isOn.toggle()
                SeriesTranslation.set(isOn, manga)
            } label: {
                Image(systemName: isOn ? "character.bubble.fill" : "character.bubble")
            }
            .buttonStyle(MangaActionButtonStyle(selected: isOn))
            .accessibilityLabel("Traduire cette série")
            .accessibilityValue(isOn ? "Activé" : "Désactivé")
            .onAppear { isOn = SeriesTranslation.isOn(manga) }
            // changé depuis le lecteur
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main)) { _ in
                let value = SeriesTranslation.isOn(manga)
                if value != isOn { isOn = value }
            }
        }
    }
}

// MARK: - Liaison avec le PC

@MainActor
final class ComputerStatus: ObservableObject {
    static let shared = ComputerStatus()
    static let buttonKey = "Yomibulle.fichePC"

    enum State: Equatable {
        case unknown
        case unlinked
        case ready
        /// Le PC répond, mais pas Gemma.
        case withoutGemma
        case unreachable

        var title: String {
            switch self {
                case .unknown: "Recherche du PC…"
                case .unlinked: "Aucun PC relié"
                case .ready: "PC relié"
                case .withoutGemma: "PC relié, mais Gemma est arrêté"
                case .unreachable: "PC injoignable"
            }
        }

        var color: Color {
            switch self {
                case .ready: .green
                case .withoutGemma: .orange
                case .unreachable: .red
                case .unknown, .unlinked: .gray
            }
        }
    }

    @Published private(set) var state = State.unknown
    private var isChecking = false

    func refresh(isAsked: Bool = false) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        // un échange récent suffit : la question ferait attendre une traduction en cours
        if !isAsked, await HomeRelay.shared.isInTouch {
            if state != .ready { state = .ready }
            return
        }
        struct Answer: Decodable { let linked: Bool; let up: Bool; let ollama: Bool }
        let data = try? await TranslationEngine.shared.request("api/pc", method: "GET", timeout: 25)
        guard !Task.isCancelled else { return }
        let answer = data.flatMap { try? JSONDecoder().decode(Answer.self, from: $0) }
        let new: State = if let answer {
            !answer.linked ? .unlinked : !answer.up ? .unreachable : answer.ollama ? .ready : .withoutGemma
        } else {
            .unreachable
        }
        if new != state { state = new }
    }
}

struct ComputerStatusButton: View {
    @ObservedObject private var computer = ComputerStatus.shared
    @AppStorage(ComputerStatus.buttonKey) private var isShown = true

    var body: some View {
        if isShown {
            Menu {
                Section(computer.state.title) {
                    Button("Vérifier maintenant", systemImage: "arrow.clockwise") { Task { await computer.refresh(isAsked: true) } }
                    Button("Liaison avec le PC", systemImage: "gear") { Self.openSettings() }
                }
            } label: {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(minWidth: 30, maxWidth: 40)
                    .frame(height: 32)
                    .background(Color(UIColor.secondarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        Circle().fill(computer.state.color).frame(width: 9, height: 9).padding(3)
                    }
            }
            .accessibilityLabel("Liaison avec le PC")
            .accessibilityValue(computer.state.title)
            .task {
                while !Task.isCancelled {
                    await computer.refresh()
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                }
            }
        }
    }

    private static func openSettings() {
        guard let host = UIApplication.shared.appDelegate?.topViewController else { return }
        let view = NavigationStack {
            ComputerLinkView { Task { await ComputerStatus.shared.refresh(isAsked: true) } }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("OK") { [weak host] in host?.dismiss(animated: true) }
                    }
                }
        }
        host.present(UIHostingController(rootView: view), animated: true)
    }
}

// MARK: - Vibration

/// Petite vibration quand un appui long est pris en compte. Les menus d'iOS ont déjà la leur, et un iPad n'a pas de vibreur.
@MainActor
enum HoldFeedback {
    static let key = "Yomibulle.vibrationAppuiLong"

    static func play(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .medium) {
        guard UserDefaults.standard.object(forKey: key) as? Bool ?? true else { return }
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
}

// MARK: - Réglages

struct SeriesPageSettingsView: View {
    @AppStorage(SeriesTranslation.buttonKey) private var showsTranslation = true
    @AppStorage(ComputerStatus.buttonKey) private var showsComputer = true
    @AppStorage(HoldFeedback.key) private var vibrates = true

    var body: some View {
        List {
            Section {
                Toggle("Bouton du traducteur", isOn: $showsTranslation)
                Toggle("État de la liaison avec le PC", isOn: $showsComputer)
            } header: {
                Text("Fiche d'une série")
            } footer: {
                Text("Le bouton du traducteur est plein quand la série se traduit pendant la lecture. Éteins-le pour une série déjà en français.\n\nPoint vert : le PC est relié. Orange : Gemma est arrêté. Rouge : le PC ne répond pas.")
            }
            Section {
                Toggle("Vibration à l'appui long", isOn: $vibrates)
            } footer: {
                Text("L'iPad n'a pas de vibreur. Les menus d'iOS suivent le réglage de vibration de l'iPhone.")
            }
        }
        .navigationTitle("Fiche et vibration")
        .navigationBarTitleDisplayMode(.inline)
    }
}
