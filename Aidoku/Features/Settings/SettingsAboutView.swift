//
//  SettingsAboutView.swift
//  Aidoku
//
//  Created by Skitty on 9/19/25.
//

import SwiftUI

struct SettingsAboutView: View {
    var body: some View {
        List {
            Section {
                LabeledContent(NSLocalizedString("VERSION"), value: YomibulleVersion.name)
            } footer: {
                Text("Le même numéro sur iPad, iPhone et PC.")
            }

            Section {
                SettingView(setting: .init(title: "Page GitHub de Yomibulle", value: .link(.init(url: YomibulleVersion.page))))
                SettingView(setting: .init(title: "Aidoku, l'app d'origine", value: .link(.init(url: YomibulleVersion.origin))))
                LabeledContent("Version d'Aidoku reprise", value: YomibulleVersion.aidoku)
            } footer: {
                Text("Yomibulle est dérivée d'Aidoku. C'est un logiciel libre, sous licence GPL 3. Elle n'est ni faite ni soutenue par l'équipe d'Aidoku.")
            }

            Section("Moteurs libres") {
                engine("Lecture des bulles", "comic-text-detector (GPL 3), PP-OCR (Apache 2)")
                engine("Traduction hors ligne", "Bergamot et modèle de Mozilla (MPL 2), llama.cpp (MIT)")
                engine("Polices de BD", "Libres, OFL et Apache 2")
            }
        }
        .navigationTitle(NSLocalizedString("ABOUT"))
    }

    private func engine(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
    }
}
