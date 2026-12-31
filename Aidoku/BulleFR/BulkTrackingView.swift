//
//  BulkTrackingView.swift
//  Yomibulle
//
//  Suivre plusieurs titres d'un coup : chaque titre est cherché, puis proposé avant d'être ajouté.
//

import AidokuRunner
import SwiftUI

struct BulkTrackingView: View {
    /// Services connectés où l'on choisit soi-même le titre.
    static var trackers: [Tracker] { TrackerManager.trackers.filter { !($0 is EnhancedTracker) && $0.isLoggedIn } }

    enum Step {
        case waiting
        case searching
        case found(isSure: Bool)
        case missing
        case adding
        case added
        case already
    }

    struct Row: Identifiable {
        let manga: AidokuRunner.Manga
        var step = Step.waiting
        var results: [TrackSearchItem] = []
        var chosen: TrackSearchItem?
        var isOn = false

        var id: MangaIdentifier { manga.identifier }
    }

    @State private var rows: [Row]
    @State private var tracker: Tracker?
    @State private var work: Task<Void, Never>?
    @State private var isAdding = false
    @State private var connected = Self.trackers
    @Environment(\.dismiss) private var dismiss

    init(manga: [AidokuRunner.Manga]) {
        _rows = State(initialValue: manga.map { Row(manga: $0) })
    }

    private var count: Int { rows.filter(\.isOn).count }

    private var isSearching: Bool {
        rows.contains {
            switch $0.step {
                case .waiting, .searching: true
                default: false
            }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let tracker { list(tracker) } else { choice }
            }
            .navigationTitle(tracker?.name ?? "Suivre \(rows.count) titre\(rows.count > 1 ? "s" : "")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
                if tracker != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Suivre (\(count))") { add() }.disabled(count == 0 || isAdding)
                    }
                }
            }
        }
        .interactiveDismissDisabled(isAdding)
        .onDisappear { work?.cancel() }
        .task { if Self.trackers.count == 1 { search(on: Self.trackers[0]) } }
    }

    private var choice: some View {
        List {
            if connected.isEmpty {
                Section {
                    Text("Aucun service n'est connecté. Connecte par exemple AniList ou MyAnimeList, puis reviens ici.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("Sur quel service ?") { services }
            }
            Section {
                NavigationLink(connected.isEmpty ? "Connecter un service" : "Connecter un autre service") { SettingsTrackingView() }
            }
        }
        // au retour des réglages, un service vient peut-être d'être connecté
        .onAppear { connected = Self.trackers }
    }

    private var services: some View {
        ForEach(connected, id: \.id) { tracker in
            Button { search(on: tracker) } label: {
                HStack(spacing: 12) {
                    if let icon = tracker.icon {
                        Image(uiImage: icon).resizable().frame(width: 32, height: 32).clipShape(RoundedRectangle(cornerRadius: 7))
                    }
                    Text(tracker.name).foregroundStyle(.primary)
                }
            }
        }
    }

    private func list(_ tracker: Tracker) -> some View {
        List {
            Section {
                ForEach($rows) { $row in
                    HStack(spacing: 12) {
                        MangaCoverView(
                            source: SourceManager.shared.store.source(for: row.manga.sourceKey),
                            coverImage: row.manga.cover ?? "", width: 40, height: 60
                        )
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.manga.title).lineLimit(1)
                            state(row)
                            if row.results.count > 1, !isAdding { others($row) }
                        }
                        Spacer(minLength: 0)
                        switch row.step {
                            case .waiting: EmptyView()
                            case .searching, .adding: ProgressView()
                            case .added, .already: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            case .missing: Image(systemName: "questionmark.circle").foregroundStyle(.orange)
                            case .found: Toggle("Suivre", isOn: $row.isOn).labelsHidden().disabled(isAdding)
                        }
                    }
                }
            } footer: {
                Text("Un titre dont le nom correspond est déjà coché. Pour les autres, vérifie la proposition ou choisis-en une autre.")
            }
        }
    }

    @ViewBuilder private func state(_ row: Row) -> some View {
        Group {
            switch row.step {
                case .waiting: Text("En attente")
                case .searching: Text("Recherche…")
                case .found(let isSure):
                    Text(isSure ? row.chosen?.title ?? "" : "À vérifier : \(row.chosen?.title ?? "")").foregroundStyle(isSure ? Color.secondary : .orange)
                case .missing: Text("Rien trouvé")
                case .adding: Text("Ajout…")
                case .added: Text("Suivi")
                case .already: Text("Déjà suivi")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(2)
    }

    private func others(_ row: Binding<Row>) -> some View {
        Menu("Autre titre") {
            ForEach(row.wrappedValue.results.prefix(12), id: \.id) { item in
                Button(item.title ?? item.id) {
                    row.wrappedValue.chosen = item
                    row.wrappedValue.step = .found(isSure: true)
                    row.wrappedValue.isOn = true
                }
            }
        }
        .font(.footnote)
    }

    // MARK: Travail

    private func update(_ id: MangaIdentifier, _ change: (inout Row) -> Void) {
        if let index = rows.firstIndex(where: { $0.id == id }) { change(&rows[index]) }
    }

    /// Un titre après l'autre, sans se presser : ces services limitent le nombre de demandes par minute.
    private func search(on tracker: Tracker) {
        self.tracker = tracker
        work = Task {
            for manga in rows.map(\.manga) {
                let id = manga.identifier
                let isTracked = await CoreDataManager.shared.container.performBackgroundTask { context in
                    CoreDataManager.shared.hasTrack(trackerId: tracker.id, mangaId: id, context: context)
                }
                if isTracked {
                    update(id) { $0.step = .already }
                    continue
                }
                update(id) { $0.step = .searching }
                let results = await find(manga, on: tracker)
                guard !Task.isCancelled else { return }
                let exact = results.first { Self.isSame($0.title, manga.title) }
                update(id) {
                    $0.results = results
                    $0.chosen = exact ?? results.first
                    $0.step = results.isEmpty ? .missing : .found(isSure: exact != nil)
                    $0.isOn = exact != nil
                }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            }
        }
    }

    private func find(_ manga: AidokuRunner.Manga, on tracker: Tracker) async -> [TrackSearchItem] {
        for attempt in 0..<2 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: 20_000_000_000) }
            guard !Task.isCancelled else { return [] }
            do {
                return try await tracker.search(for: manga, includeNsfw: manga.contentRating != .safe)
            } catch {
                LogManager.logger.error("Suivi de plusieurs titres (\(tracker.id)) : \(error)")
            }
        }
        return []
    }

    private func add() {
        guard let tracker else { return }
        isAdding = true
        let previous = work
        work = Task {
            // la recherche encore en cours s'arrête : seuls les titres cochés comptent
            previous?.cancel()
            for row in rows where row.isOn {
                guard let item = row.chosen, !Task.isCancelled else { continue }
                update(row.id) { $0.step = .adding }
                await TrackerManager.shared.register(tracker: tracker, manga: row.manga, item: item)
                let id = row.id
                let isAdded = await CoreDataManager.shared.container.performBackgroundTask { context in
                    CoreDataManager.shared.hasTrack(trackerId: tracker.id, mangaId: id, context: context)
                }
                update(row.id) {
                    $0.step = isAdded ? .added : .found(isSure: false)
                    $0.isOn = false
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            isAdding = false
            NotificationCenter.default.post(name: .updateTrackers, object: nil)
        }
    }

    /// Même titre, sans tenir compte de la casse, des accents et de la ponctuation.
    static func isSame(_ first: String?, _ second: String) -> Bool {
        func bare(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(String.init).joined()
        }
        guard let first else { return false }
        let name = bare(first)
        return !name.isEmpty && name == bare(second)
    }
}
