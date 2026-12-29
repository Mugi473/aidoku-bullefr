//
//  AppIconSettingsView.swift
//  Yomibulle
//
//  Choix de l'icône sur l'écran d'accueil.
//

import SwiftUI
import UIKit

enum AppIcon: String, CaseIterable, Identifiable {
    case planche
    case livre
    case lune

    var id: String { rawValue }

    /// Nom dans le catalogue. Rien pour l'icône principale.
    var name: String? {
        switch self {
            case .planche: nil
            case .livre: "AppIconLivre"
            case .lune: "AppIconLune"
        }
    }

    var title: String {
        switch self {
            case .planche: "Planche"
            case .livre: "Livre-bulle"
            case .lune: "Lune"
        }
    }

    var subtitle: String {
        switch self {
            case .planche: "Les cases d'un manga dessinent un Y"
            case .livre: "Un livre ouvert en forme de bulle"
            case .lune: "Une bulle se lève au-dessus d'un livre"
        }
    }

    var image: UIImage? {
        switch self {
            case .planche: UIImage(named: "IconePlanche")
            case .livre: UIImage(named: "IconeLivre")
            case .lune: UIImage(named: "IconeLune")
        }
    }

    @MainActor static var current: AppIcon {
        allCases.first { $0.name == UIApplication.shared.alternateIconName } ?? .planche
    }
}

struct AppIconSettingsView: View {
    @State private var current = AppIcon.current
    @State private var hasFailed = false

    var body: some View {
        List {
            Section {
                ForEach(AppIcon.allCases) { icon in
                    Button { choose(icon) } label: { row(icon) }
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(icon == current ? .isSelected : [])
                }
            } footer: {
                Text("iOS affiche un message pour confirmer le changement. Chaque icône a aussi une version sombre et une version teintée.")
            }
        }
        .navigationTitle("Icône de l'application")
        .navigationBarTitleDisplayMode(.inline)
        .alert("L'icône n'a pas pu être changée", isPresented: $hasFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Réessaie dans un instant.")
        }
    }

    private func row(_ icon: AppIcon) -> some View {
        HStack(spacing: 16) {
            if let image = icon.image {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.1))
                    }
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(icon.title).font(.headline)
                Text(icon.subtitle).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if icon == current {
                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    private func choose(_ icon: AppIcon) {
        guard icon != current else { return }
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(icon.name)
                current = icon
            } catch {
                hasFailed = true
            }
        }
    }
}
