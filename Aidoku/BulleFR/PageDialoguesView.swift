//
//  PageDialoguesView.swift
//  Yomibulle
//
//  Panneau « Dialogues de la page » : relire et corriger chaque bulle, comme dans BulleFR sur PC.
//

import SwiftUI

extension Notification.Name {
    static let translationPagesDidChange = Notification.Name("BulleFR.translationPagesDidChange")
}

struct PageDialogues {
    struct Bubble: Identifiable {
        let id = UUID()
        var english: String
        var french: String
        var font: String
        var detectedFont: String
        var isItalic: Bool
        var warning: String
        /// Place du texte dans l'image, en pixels.
        var box: CGRect
    }

    var service: String
    var fonts: [(id: String, name: String)]
    var bubbles: [Bubble]

    init(_ value: [String: Any]) {
        service = value["service"] as? String ?? ""
        fonts = (value["polices"] as? [[String]] ?? []).compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }
        bubbles = (value["bulles"] as? [[String: Any]] ?? []).map {
            Bubble(
                english: $0["en"] as? String ?? "",
                french: $0["fr"] as? String ?? "",
                font: $0["police"] as? String ?? "",
                detectedFont: $0["reconnue"] as? String ?? "",
                isItalic: $0["ital"] as? Bool ?? false,
                warning: $0["alerte"] as? String ?? "",
                box: ($0["boite"] as? [Double]).flatMap { $0.count == 4 ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil } ?? .zero
            )
        }
    }
}

@MainActor
final class PageDialoguesModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case ready
        case message(String)
    }

    @Published var phase = Phase.loading
    @Published var bubbles: [PageDialogues.Bubble] = []
    @Published var service = ""
    @Published var fonts: [(id: String, name: String)] = []
    @Published var positions: [Int] = []
    @Published var position = 0
    @Published var busyBubble: UUID?
    @Published var notice = ""
    @Published var isAdding = false
    @Published var versions: [UUID: [String]] = [:]

    private weak var controller: ReaderTranslationController?
    private var job: TranslationCenter.Job?
    private var revision = -1
    private var opening: Task<Void, Never>?
    private var typing: [UUID: Task<Void, Never>] = [:]
    private var last: Task<Void, Never>?
    /// Textes tapés dont la correction n'est pas encore revenue du moteur.
    private var pending: Set<UUID> = []

    init(controller: ReaderTranslationController) {
        self.controller = controller
        #if targetEnvironment(simulator)
        Self.current = self
        #endif
    }

    #if targetEnvironment(simulator)
    static weak var current: PageDialoguesModel?
    #endif

    func pagesDidChange() {
        let pages = controller?.visiblePages ?? []
        positions = pages.map(\.position)
        if !positions.contains(position) { position = positions.first ?? 0 }
        select(position)
    }

    func select(_ position: Int) {
        self.position = position
        let next = controller?.visiblePages.first { $0.position == position }?.job
        guard next?.id != job?.id || phase != .ready else { return }
        job = next
        revision = -1
        refresh()
    }

    /// Une page a changé d'état : on (r)ouvre la nôtre si la nouveauté ne vient pas de nous.
    func stateDidChange(_ id: String?) {
        guard id == nil || id == job?.id else { return }
        refresh()
    }

    private func refresh() {
        guard let job else { return phase = .message("Aucune page à afficher.") }
        let center = TranslationCenter.shared
        switch center.state(of: job.id) {
            case .translated:
                let current = center.revisions[job.id] ?? 0
                guard current != revision else { return }
                revision = current
                open(job)
            case .empty: phase = .message("Aucun dialogue trouvé sur cette page.")
            case .failed(let error): phase = .message(error.message)
            case .waiting, .running, nil:
                revision = -1
                phase = .loading
        }
    }

    private func open(_ job: TranslationCenter.Job) {
        opening?.cancel()
        phase = .loading
        notice = ""
        versions = [:]
        opening = Task {
            do {
                let page = try await load(job)
                guard !Task.isCancelled, self.job?.id == job.id else { return }
                service = page.service
                fonts = page.fonts
                bubbles = page.bubbles
                phase = bubbles.isEmpty ? .message("Aucun dialogue sur cette page.") : .ready
            } catch {
                guard !Task.isCancelled else { return }
                phase = .message((error as? TranslationError)?.message ?? "Le moteur n'a pas répondu.")
            }
        }
    }

    private func load(_ job: TranslationCenter.Job) async throws -> PageDialogues {
        let center = TranslationCenter.shared
        let isEmpty = if case .empty = center.state(of: job.id) { true } else { false }
        guard let bubbles = isEmpty ? "" : await center.bubbles(for: job.id), let data = await job.load() else {
            throw TranslationError(kind: "page", message: "Les dialogues de cette page ne sont pas gardés. Touche « Refaire cette page ».")
        }
        return try await TranslationEngine.shared.openPage(.init(
            data: data,
            type: data.imageMimeType,
            series: job.series,
            chapter: job.chapter,
            index: job.index,
            total: job.total,
            mode: job.mode,
            relay: nil,
            again: false
        ), bubbles: bubbles)
    }

    // MARK: Corrections

    /// Les corrections passent l'une après l'autre, dans l'ordre où elles sont faites.
    private func inOrder(_ work: @escaping () async -> Void) {
        let previous = last
        last = Task {
            await previous?.value
            await work()
        }
    }

    func type(_ id: UUID, french: Bool) {
        let key = id
        typing[key]?.cancel()
        typing[key] = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            typing[key] = nil
            guard let bubble = bubbles.first(where: { $0.id == id }) else { return }
            pending.insert(id)
            change(id, french ? "fr" : "en", value: french ? bubble.french : bubble.english, keepsText: true)
        }
    }

    func change(_ id: UUID, _ operation: String, value: String? = nil, keepsText: Bool = false) {
        guard let job else { return }
        let isSlow = operation == "retraduire"
        inOrder { [self] in
            defer { if keepsText { pending.remove(id) } }
            guard self.job?.id == job.id, let index = bubbles.firstIndex(where: { $0.id == id }) else { return }
            if isSlow { busyBubble = id }
            defer { if isSlow { busyBubble = nil } }
            do {
                // l'anglais corrigé doit être pris en compte avant de retraduire
                if isSlow { _ = try await perform(job, "en", index, bubbles[index].english) }
                let result = try await perform(job, operation, index, value)
                revision = (TranslationCenter.shared.revisions[job.id] ?? 0) + 1
                try await TranslationCenter.shared.saveCorrection(result, for: job.id, series: job.series)
                notice = result.message
                guard self.job?.id == job.id else { return }
                if operation == "original" {
                    bubbles.remove(at: index)
                    versions[id] = nil
                }
                update(from: result.dialogues, keeping: keepsText ? id : nil)
                if bubbles.isEmpty { phase = .message("Toutes les bulles de cette page sont en version originale.") }
            } catch {
                notice = (error as? TranslationError)?.message ?? "La correction n'a pas pu être faite. Réessaie."
            }
        }
    }

    private func update(from page: PageDialogues, keeping id: UUID?) {
        guard page.bubbles.count == bubbles.count else { return }
        for (index, new) in page.bubbles.enumerated() {
            // ne rien écraser pendant la saisie
            if bubbles[index].id != id, typing[bubbles[index].id] == nil, !pending.contains(bubbles[index].id) {
                bubbles[index].english = new.english
                bubbles[index].french = new.french
            }
            bubbles[index].font = new.font
            bubbles[index].detectedFont = new.detectedFont
            bubbles[index].isItalic = new.isItalic
            bubbles[index].warning = new.warning
        }
    }

    /// Si le système a arrêté la page web entre-temps, on la rouvre une fois.
    private func perform(_ job: TranslationCenter.Job, _ operation: String, _ index: Int, _ value: Any?) async throws -> TranslationEngine.Change {
        do {
            return try await TranslationEngine.shared.change(operation, bubble: index, value: value)
        } catch let error as TranslationError where error.kind == "page" {
            _ = try await load(job)
            return try await TranslationEngine.shared.change(operation, bubble: index, value: value)
        }
    }

    /// Une page peut recevoir une bulle dès qu'elle est traduite, même si aucun dialogue n'y a été trouvé.
    var canAdd: Bool {
        guard let job else { return false }
        return switch TranslationCenter.shared.state(of: job.id) {
            case .translated, .empty: true
            default: false
        }
    }

    /// Image à montrer pour entourer le texte oublié : la page telle qu'elle est affichée.
    func pageImage() async -> UIImage? {
        guard let job else { return nil }
        if case .translated(let url) = TranslationCenter.shared.state(of: job.id) {
            return await Task.detached { UIImage(contentsOfFile: url.path) }.value
        }
        guard let data = await job.load() else { return nil }
        return UIImage(data: data)
    }

    func add(_ region: CGRect) {
        guard let job else { return }
        inOrder { [self] in
            guard self.job?.id == job.id else { return }
            isAdding = true
            defer { isAdding = false }
            do {
                // une page sans dialogue n'est pas encore ouverte dans le moteur
                if phase != .ready { _ = try await load(job) }
                let value = ["x": region.minX, "y": region.minY, "w": region.width, "h": region.height].mapValues { Double($0) }
                let result = try await perform(job, "ajouter", 0, value)
                try await TranslationCenter.shared.saveCorrection(result, for: job.id, series: job.series)
                notice = result.message
            } catch {
                notice = (error as? TranslationError)?.message ?? "La bulle n'a pas pu être ajoutée. Réessaie."
            }
        }
    }

    func findVersions(_ id: UUID) {
        guard let job else { return }
        inOrder { [self] in
            guard self.job?.id == job.id, let index = bubbles.firstIndex(where: { $0.id == id }) else { return }
            busyBubble = id
            defer { busyBubble = nil }
            do {
                let found = try await TranslationEngine.shared.versions(bubble: index)
                versions[id] = found
                notice = found.isEmpty ? "Aucune autre version proposée." : ""
            } catch {
                notice = (error as? TranslationError)?.message ?? "Aucune autre version proposée."
            }
        }
    }

    func use(_ version: String, for id: UUID) {
        guard let index = bubbles.firstIndex(where: { $0.id == id }) else { return }
        bubbles[index].french = version
        versions[id] = nil
        change(id, "fr", value: version)
    }

    func close() {
        opening?.cancel()
        let pending = last
        Task {
            await pending?.value
            TranslationEngine.shared.closePage()
        }
    }
}

struct PageDialoguesView: View {
    @StateObject private var model: PageDialoguesModel
    private let isPanel: Bool
    private let onClose: () -> Void

    init(controller: ReaderTranslationController, isPanel: Bool, onClose: @escaping () -> Void) {
        _model = StateObject(wrappedValue: PageDialoguesModel(controller: controller))
        self.isPanel = isPanel
        self.onClose = onClose
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch model.phase {
                case .loading:
                    ProgressView("Lecture des dialogues…").frame(maxWidth: .infinity, maxHeight: .infinity)
                case .message(let text):
                    Text(text)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .ready:
                    list
            }
        }
        .background {
            if isPanel { Rectangle().fill(.regularMaterial) }
        }
        .clipShape(RoundedRectangle(cornerRadius: isPanel ? 24 : 0, style: .continuous))
        .onAppear { model.pagesDidChange() }
        .onDisappear {
            model.close()
            onClose()
        }
        .onReceive(NotificationCenter.default.publisher(for: .translationPagesDidChange)) { _ in model.pagesDidChange() }
        .onReceive(NotificationCenter.default.publisher(for: .translationDidChange)) { model.stateDidChange($0.object as? String) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Dialogues de la page").font(.headline)
                    if model.phase == .ready {
                        Text("Traduit avec \(model.service)").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Fermer")
            }
            if model.positions.count > 1 {
                Picker("Page", selection: Binding(get: { model.position }, set: { model.select($0) })) {
                    ForEach(model.positions, id: \.self) { Text("Page \($0)").tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if model.canAdd {
                HStack(spacing: 10) {
                    Button("Ajouter une bulle oubliée", systemImage: "plus.bubble") {
                        Task {
                            guard let image = await model.pageImage() else { return }
                            BubblePickerViewController.present(image) { model.add($0) }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isAdding)
                    if model.isAdding { ProgressView().controlSize(.small) }
                }
            }
            if !model.notice.isEmpty {
                Text(model.notice).font(.footnote).foregroundStyle(.orange)
            }
        }
        .padding(16)
        .padding(.top, isPanel ? 0 : 8)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach($model.bubbles) { $bubble in
                    BubbleCard(bubble: $bubble, model: model)
                }
            }
            .padding(12)
        }
        .scrollDismissesKeyboard(.interactively)
    }
}

private struct BubbleCard: View {
    @Binding var bubble: PageDialogues.Bubble
    @ObservedObject var model: PageDialoguesModel

    private var isBusy: Bool { model.busyBubble == bubble.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            field("Texte anglais", $bubble.english, french: false)
                .foregroundStyle(.secondary)
            field("Texte français", $bubble.french, french: true)
                .fontWeight(.semibold)
            if !bubble.warning.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text(bubble.warning).font(.footnote).foregroundStyle(.orange)
                    Spacer()
                    Button("C'est bon") { model.change(bubble.id, "vu") }.font(.footnote)
                }
            }
            ForEach(model.versions[bubble.id] ?? [], id: \.self) { version in
                Button { model.use(version, for: bubble.id) } label: {
                    Text(version).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack(spacing: 8) {
                Button("Retraduire") { model.change(bubble.id, "retraduire") }
                Button("Autres versions") { model.findVersions(bubble.id) }
                if isBusy { ProgressView().controlSize(.small) }
            }
            HStack(spacing: 8) {
                Button("A−") { model.change(bubble.id, "moins") }.accessibilityLabel("Texte plus petit")
                Button("A+") { model.change(bubble.id, "plus") }.accessibilityLabel("Texte plus grand")
                Button { model.change(bubble.id, "italique") } label: { Image(systemName: "italic") }
                    .tint(bubble.isItalic ? Color.accentColor : nil)
                    .accessibilityLabel("Italique")
                fontMenu
            }
            Button("Garder l'original") { model.change(bubble.id, "original") }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .lineLimit(1)
        .disabled(isBusy)
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground).opacity(0.8), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func field(_ label: String, _ text: Binding<String>, french: Bool) -> some View {
        TextField(label, text: Binding(
            get: { text.wrappedValue },
            set: { new in
                guard new != text.wrappedValue else { return }
                text.wrappedValue = new
                model.type(bubble.id, french: french)
            }
        ), axis: .vertical)
        .lineLimit(1...6)
        .font(.subheadline)
        .padding(10)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .environment(\.locale, Locale(identifier: french ? "fr" : "en"))
        .autocorrectionDisabled(!french)
    }

    private var fontMenu: some View {
        Menu {
            Button("Automatique : \(bubble.detectedFont)") { model.change(bubble.id, "police", value: "") }
            ForEach(model.fonts, id: \.id) { font in
                Button {
                    model.change(bubble.id, "police", value: font.id)
                } label: {
                    if font.id == bubble.font {
                        Label(font.name, systemImage: "checkmark")
                    } else {
                        Text(font.name)
                    }
                }
            }
        } label: {
            Text(model.fonts.first { $0.id == bubble.font }?.name ?? bubble.detectedFont).frame(maxWidth: .infinity)
        }
    }
}
