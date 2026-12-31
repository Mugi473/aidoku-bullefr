//
//  MangaBackdrop.swift
//  Yomibulle
//
//  Couverture agrandie et assombrie derrière le haut de la fiche d'une série.
//

import AidokuRunner
import SwiftUI

/// Suivie par le fond seul : la liste des chapitres ne se redessine pas en défilant.
@MainActor
final class MangaBackdropPosition: ObservableObject {
    @Published var bottom: CGFloat = 0
}

struct MangaBackdrop: View {
    let source: AidokuRunner.Source?
    let cover: String
    @ObservedObject var position: MangaBackdropPosition
    @State private var height: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing
            if height > 0, position.bottom > 0, !cover.isEmpty {
                SourceImageView(
                    source: source,
                    imageUrl: cover,
                    width: width,
                    // tirée vers le bas, l'image s'étire au lieu de laisser un trou
                    height: max(height, position.bottom),
                    downsampleWidth: 700,
                    animation: nil
                )
                .clipped()
                .overlay(Color(uiColor: .systemBackground).opacity(0.55))
                .overlay {
                    LinearGradient(colors: [.clear, Color(uiColor: .systemBackground)], startPoint: .center, endPoint: .bottom)
                }
                .offset(y: min(0, position.bottom - height))
                .id(cover)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: position.bottom, initial: true) { _, bottom in
            // première position connue : haut de l'écran jusque sous la couverture
            if height == 0, bottom > 0 { height = bottom }
        }
    }
}
