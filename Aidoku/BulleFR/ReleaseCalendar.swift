//
//  ReleaseCalendar.swift
//  Yomibulle
//
//  Calendrier des sorties : chapitres parus, et prochains chapitres attendus d'après le rythme de chaque série.
//

import AidokuRunner
import CoreData
import SwiftUI

/// Rythme d'une série, déduit des dates de ses derniers chapitres.
struct ReleaseRhythm: Equatable {
    /// Jours entre deux sorties.
    let interval: Int
    /// Prochain jour attendu, aujourd'hui compris.
    let next: Date

    private static let kept = 10
    private static let longest = 60

    /// Rien si les dates manquent, si la série est finie, ou si elle semble arrêtée.
    init?(dates: [Date], status: AidokuRunner.PublishingStatus, today: Date = Date(), calendar: Calendar = .current) {
        guard ![.completed, .cancelled, .hiatus].contains(status) else { return nil }
        let today = calendar.startOfDay(for: today)
        // plusieurs chapitres le même jour comptent pour une sortie
        let days = Set(dates.map { calendar.startOfDay(for: $0) }).filter { $0 <= today }.sorted(by: >).prefix(Self.kept)
        guard days.count >= 3, let last = days.first else { return nil }
        let gaps = zip(days, days.dropFirst())
            .compactMap { calendar.dateComponents([.day], from: $1, to: $0).day }
            .sorted()
        // la valeur du milieu : une pause ou une rafale ne fausse pas le rythme
        let interval = max(1, gaps[gaps.count / 2])
        guard
            interval <= Self.longest,
            let silence = calendar.dateComponents([.day], from: last, to: today).day, silence <= max(interval * 4, 21),
            var next = calendar.date(byAdding: .day, value: interval, to: last)
        else { return nil }
        while next < today {
            guard let later = calendar.date(byAdding: .day, value: interval, to: next) else { return nil }
            next = later
        }
        self.interval = interval
        self.next = next
    }

    var text: String {
        switch interval {
            case 1: "tous les jours"
            case 6...8: "chaque semaine"
            case 13...15: "toutes les deux semaines"
            case 27...32: "chaque mois"
            default: "environ tous les \(interval) jours"
        }
    }

    static func of(_ id: MangaIdentifier, status: AidokuRunner.PublishingStatus) async -> ReleaseRhythm? {
        let dates = await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.getChapters(mangaId: id, context: context).compactMap(\.dateUploaded)
        }
        return .init(dates: dates, status: status)
    }

    /// « Prochain chapitre vers le 4 janvier ».
    var announcement: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(next) { return "Prochain chapitre attendu aujourd'hui" }
        if calendar.isDateInTomorrow(next) { return "Prochain chapitre attendu demain" }
        return "Prochain chapitre vers le \(next.formatted(.dateTime.day().month(.wide)))"
    }
}

struct ReleaseCalendarView: View {
    static let title = "Calendrier"

    /// Une classe : SwiftUI compare une simple référence, au lieu d'analyser toute la fiche de la série à la première ouverture.
    final class Release: Identifiable, @unchecked Sendable {
        let manga: AidokuRunner.Manga
        let chapters: [String]
        /// Rythme, pour un chapitre pas encore sorti.
        let rhythm: ReleaseRhythm?

        init(manga: AidokuRunner.Manga, chapters: [String], rhythm: ReleaseRhythm? = nil) {
            self.manga = manga
            self.chapters = chapters
            self.rhythm = rhythm
        }

        var id: String { "\(manga.identifier)\(rhythm == nil ? "" : "?")" }
    }

    @MainActor
    private final class Model: ObservableObject {
        @Published var releases: [Date: [Release]] = [:]
        @Published var isLoaded = false
    }

    @StateObject private var model = Model()
    @State private var month = Date()
    @State private var day = Calendar.current.startOfDay(for: Date())
    @EnvironmentObject private var path: NavigationCoordinator

    private var calendar: Calendar { .current }
    private var releases: [Date: [Release]] { model.releases }

    var body: some View {
        // une simple colonne : une liste avec des fiches de séries pouvait rester vide à sa première ouverture
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 10) {
                    header
                    grid
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 40).onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) * 1.5 else { return }
                    move(value.translation.width < 0 ? 1 : -1)
                })
                HStack(spacing: 14) {
                    Label { Text("Sorti") } icon: { dot(false) }
                    Label { Text("Attendu") } icon: { dot(true) }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)

                Text(day.formatted(.dateTime.weekday(.wide).day().month(.wide)).capitalized)
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                dayList
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Aujourd'hui") {
                withAnimation {
                    month = Date()
                    day = calendar.startOfDay(for: Date())
                }
            }
        }
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .updateLibrary)) { _ in Task { await load() } }
    }

    private var dayList: some View {
        let list = releases[day] ?? []
        return VStack(alignment: .leading, spacing: 0) {
            if list.isEmpty {
                Text(model.isLoaded ? "Aucun chapitre ce jour-là." : "Chargement…").foregroundStyle(.secondary).padding(14)
            }
            ForEach(list) { release in
                Button { open(release.manga) } label: {
                    HStack {
                        row(release)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if release.id != list.last?.id { Divider().padding(.leading, 66) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
    }

    private func open(_ manga: AidokuRunner.Manga) {
        path.push(MangaViewController(manga: manga, parent: path.rootViewController))
    }

    private var header: some View {
        HStack {
            Button { move(-1) } label: { Image(systemName: "chevron.left").padding(8) }.accessibilityLabel("Mois précédent")
            Spacer()
            Text(month.formatted(.dateTime.month(.wide).year()).capitalized).font(.headline)
            Spacer()
            Button { move(1) } label: { Image(systemName: "chevron.right").padding(8) }.accessibilityLabel("Mois suivant")
        }
        .buttonStyle(.borderless)
    }

    /// Des rangées toutes simples : une grille paresseuse dans une liste se remesure sans fin.
    private var grid: some View {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let first = calendar.firstWeekday - 1
        let days = days
        return VStack(spacing: 4) {
            HStack(spacing: 2) {
                ForEach(0..<7, id: \.self) { index in
                    Text(symbols[(index + first) % 7]).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            ForEach(Array(stride(from: 0, to: days.count, by: 7)), id: \.self) { start in
                HStack(spacing: 2) {
                    ForEach(start..<start + 7, id: \.self) { index in
                        if let date = days[safe: index] ?? nil {
                            cell(date)
                        } else {
                            Color.clear.frame(maxWidth: .infinity).frame(height: 46)
                        }
                    }
                }
            }
        }
    }

    /// Jours du mois, avec des cases vides avant le premier.
    private var days: [Date?] {
        guard
            let start = calendar.dateInterval(of: .month, for: month)?.start,
            let count = calendar.range(of: .day, in: .month, for: month)?.count
        else { return [] }
        let blank = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
        return Array(repeating: nil, count: blank) + (0..<count).map { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    private func cell(_ date: Date) -> some View {
        let list = releases[date] ?? []
        let isChosen = date == day
        return Button { day = date } label: {
            VStack(spacing: 4) {
                Text("\(calendar.component(.day, from: date))")
                    .font(.callout.weight(calendar.isDateInToday(date) ? .bold : .regular))
                    .foregroundStyle(isChosen ? Color.white : calendar.isDateInToday(date) ? .accentColor : .primary)
                    .frame(width: 32, height: 32)
                    .background { if isChosen { Circle().fill(.tint) } }
                HStack(spacing: 3) {
                    if list.contains(where: { $0.rhythm == nil }) { dot(false) }
                    if list.contains(where: { $0.rhythm != nil }) { dot(true) }
                }
                .frame(height: 6)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(calendar.component(.day, from: date)), \(list.count) série\(list.count > 1 ? "s" : "")")
    }

    @ViewBuilder private func dot(_ isExpected: Bool) -> some View {
        if isExpected {
            Circle().strokeBorder(.tint, lineWidth: 1.5).frame(width: 6, height: 6)
        } else {
            Circle().fill(.tint).frame(width: 6, height: 6)
        }
    }

    private func row(_ release: Release) -> some View {
        HStack(spacing: 12) {
            MangaCoverView(
                source: SourceManager.shared.store.source(for: release.manga.sourceKey),
                coverImage: release.manga.cover ?? "", width: 40, height: 60
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(release.manga.title).lineLimit(2)
                if let rhythm = release.rhythm {
                    Label("Attendu, \(rhythm.text)", systemImage: "clock").font(.footnote).foregroundStyle(.secondary)
                } else {
                    ForEach(release.chapters.prefix(3), id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                    if release.chapters.count > 3 { Text("et \(release.chapters.count - 3) autres").font(.footnote).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private func move(_ step: Int) {
        guard let next = calendar.date(byAdding: .month, value: step, to: month) else { return }
        withAnimation { month = next }
    }

    private func load() async {
        model.releases = await Self.releases()
        model.isLoaded = true
    }

    /// Une année en arrière, et deux mois de prévisions.
    static func releases(today: Date = Date()) async -> [Date: [Release]] {
        let calendar = Calendar.current
        let oldest = calendar.date(byAdding: .year, value: -1, to: today) ?? .distantPast
        let furthest = calendar.date(byAdding: .month, value: 2, to: today) ?? today
        return await CoreDataManager.shared.container.performBackgroundTask { context in
            var result: [Date: [Release]] = [:]
            for item in CoreDataManager.shared.getLibraryManga(context: context) {
                guard let manga = item.manga?.toNewManga() else { continue }
                let chapters = CoreDataManager.shared.getChapters(mangaId: manga.identifier, context: context)
                var days: [Date: [(number: Float, title: String)]] = [:]
                for chapter in chapters {
                    guard let date = chapter.dateUploaded, date >= oldest else { continue }
                    let new = chapter.toNewChapter()
                    days[calendar.startOfDay(for: date), default: []].append((new.chapterNumber ?? 0, new.formattedTitle()))
                }
                for (day, titles) in days {
                    var seen: Set<String> = []
                    let names = titles.sorted { $0.number > $1.number }.map(\.title).filter { seen.insert($0).inserted }
                    result[day, default: []].append(.init(manga: manga, chapters: names))
                }
                guard let rhythm = ReleaseRhythm(dates: chapters.compactMap(\.dateUploaded), status: manga.status, today: today) else { continue }
                var next = rhythm.next
                while next <= furthest {
                    // déjà sorti ce jour-là : plus rien à attendre
                    if days[next] == nil { result[next, default: []].append(.init(manga: manga, chapters: [], rhythm: rhythm)) }
                    guard let later = calendar.date(byAdding: .day, value: rhythm.interval, to: next) else { break }
                    next = later
                }
            }
            return result.mapValues { list in
                list.sorted {
                    ($0.rhythm == nil ? 0 : 1, $0.manga.title.lowercased()) < ($1.rhythm == nil ? 0 : 1, $1.manga.title.lowercased())
                }
            }
        }
    }
}
