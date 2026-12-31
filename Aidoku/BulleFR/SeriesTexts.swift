//
//  SeriesTexts.swift
//  Yomibulle
//
//  Fiche d'une série en français : résumé et titres de chapitres.
//

import AidokuRunner
import NaturalLanguage
import SwiftUI

@MainActor
final class SeriesTexts: ObservableObject {
    static let shared = SeriesTexts()
    static let onKey = "Yomibulle.ficheEnFrancais"
    static var isOn: Bool { UserDefaults.standard.object(forKey: onKey) as? Bool ?? true }

    /// Texte anglais, puis français.
    @Published private(set) var known: [String: String] = [:]
    private var pending: Set<String> = []
    private var last: Task<Void, Never>?
    private static let most = 6000

    private static let file = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("fiches-en-francais.json")

    private init() {
        if let data = try? Data(contentsOf: Self.file) { known = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:] }
    }

    func french(_ text: String?) -> String? {
        guard Self.isOn, let text else { return nil }
        return known[text]
    }

    func translated(_ chapter: AidokuRunner.Chapter) -> AidokuRunner.Chapter {
        guard let title = french(chapter.title) else { return chapter }
        var chapter = chapter
        chapter.title = title
        return chapter
    }

    nonisolated static func isEnglish(_ text: String) -> Bool {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(600)))
        return recognizer.dominantLanguage == .english
    }

    /// Une traduction après l'autre. Rien n'est demandé deux fois.
    func load(_ manga: AidokuRunner.Manga) async {
        guard Self.isOn else { return }
        let description = manga.description.flatMap { !$0.isEmpty && Self.isEnglish($0) ? $0 : nil }
        // un titre est trop court pour reconnaître sa langue : la source la donne, ou l'ensemble des titres
        let chapters = manga.chapters ?? []
        let titles = chapters.compactMap { chapter in
            chapter.title.flatMap { title in title.contains(where: \.isLetter) && [nil, "en"].contains(chapter.language) ? title : nil }
        }
        let isEnglish = chapters.contains { $0.language == "en" } || Self.isEnglish(titles.prefix(40).joined(separator: ". "))
        var seen: Set<String> = []
        let wanted = ([description].compactMap { $0 } + (isEnglish ? titles : []))
            .filter { known[$0] == nil && !pending.contains($0) && seen.insert($0).inserted }
        guard !wanted.isEmpty else { return }
        pending.formUnion(wanted)
        let previous = last
        let work = Task {
            await previous?.value
            for start in stride(from: 0, to: wanted.count, by: 40) {
                let group = Array(wanted[start..<min(start + 40, wanted.count)])
                guard let french = await translate(group, series: manga.title) else { break }
                for (text, result) in zip(group, french) where !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { known[text] = result }
            }
            pending.subtract(wanted)
            save()
        }
        last = work
        await work.value
    }

    /// Le traducteur d'Apple d'abord : il est sur l'appareil, gratuit et rapide.
    private func translate(_ texts: [String], series: String) async -> [String]? {
        // ligne par ligne, pour garder les paragraphes
        let lines = texts.map { $0.components(separatedBy: "\n") }
        let flat = lines.flatMap { $0 }
        let filled = flat.indices.filter { flat[$0].contains(where: \.isLetter) }
        guard !filled.isEmpty else { return texts }
        let list = filled.map { flat[$0] }
        var result = await DeviceTranslators.texts(list)
        if result == nil {
            let engine = TranslationEngine.shared
            if engine.known.isEmpty { _ = try? await engine.translators() }
            let model = QualityMode.model
            result = try? await engine.texts(list, series: series, model: QualityMode.isPaid(model) || model == DeviceTranslators.appleID ? "" : model)
            if result == nil, !model.isEmpty { result = try? await engine.texts(list, series: series, model: "") }
            if ReaderTranslationController.active == nil, !ChapterTranslator.shared.isRunning { engine.releaseWhenIdle() }
        }
        guard let result, result.count == list.count else { return nil }
        var french = flat
        for (place, text) in zip(filled, result) where !text.isEmpty { french[place] = text }
        var start = 0
        return lines.map { group in
            defer { start += group.count }
            return french[start..<start + group.count].joined(separator: "\n")
        }
    }

    private func save() {
        if known.count > Self.most { known = Dictionary(uniqueKeysWithValues: known.shuffled().prefix(Self.most * 3 / 4).map { ($0.key, $0.value) }) }
        try? JSONEncoder().encode(known).write(to: Self.file, options: .atomic)
    }

    func forget() {
        known = [:]
        try? FileManager.default.removeItem(at: Self.file)
    }
}

struct SeriesTextsSection: View {
    @AppStorage(SeriesTexts.onKey) private var isOn = true

    var body: some View {
        Section {
            Toggle("Résumé et titres en français", isOn: $isOn)
        } header: {
            Text("Fiche d'une série")
        } footer: {
            Text("Traduits par Apple, sur l'appareil. S'il n'est pas disponible, un traducteur gratuit prend la suite.")
        }
    }
}

/// Résumé d'une série, en français avec retour à l'original.
struct SeriesDescription: View {
    let text: String
    @Binding var isExpanded: Bool
    @ObservedObject private var texts = SeriesTexts.shared
    @AppStorage(SeriesTexts.onKey) private var isOn = true
    @State private var showsOriginal = false

    var body: some View {
        let french = isOn ? texts.known[text] : nil
        VStack(alignment: .leading, spacing: 6) {
            ExpandableTextView(text: showsOriginal ? text : french ?? text, expanded: $isExpanded)
                .id(french == nil || showsOriginal)
                .fixedSize(horizontal: false, vertical: true)
            if french != nil {
                Button(showsOriginal ? "Voir en français" : "Voir l'original") { showsOriginal.toggle() }
                    .font(.footnote)
                    .buttonStyle(.borderless)
            }
        }
    }
}
