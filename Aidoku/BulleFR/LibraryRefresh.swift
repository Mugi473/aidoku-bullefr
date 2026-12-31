//
//  LibraryRefresh.swift
//  Yomibulle
//
//  Mise à jour de la bibliothèque : bandeau d'avancement et récapitulatif, série par série.
//

import AidokuRunner
import Combine
import SwiftUI
import UIKit

@MainActor
final class LibraryRefresh: ObservableObject {
    static let shared = LibraryRefresh()

    enum State: Equatable, Sendable {
        case waiting
        case running
        case done(new: Int)
        case failed(String)
        /// La source n'est pas installée, ou le titre vient de Tachimanga et n'est pas encore relié.
        case noSource
    }

    struct Item: Identifiable, Equatable, Sendable {
        let info: MangaInfo
        var state: State
        var unread: Int
        var id: MangaIdentifier { info.id }
        var title: String { info.title ?? "" }
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var isRunning = false

    private var index: [MangaIdentifier: Int] = [:]

    var total: Int { items.count { $0.state != .noSource } }
    var finished: Int {
        items.count {
            switch $0.state {
                case .done, .failed: true
                default: false
            }
        }
    }
    var current: Item? { items.first { $0.state == .running } }

    func start(_ items: [Item]) {
        index = Dictionary(items.enumerated().map { ($1.id, $0) }) { first, _ in first }
        self.items = items
        isRunning = !items.isEmpty
    }

    func set(_ state: State, for id: MangaIdentifier) {
        guard let position = index[id] else { return }
        items[position].state = state
        if case .done(let new) = state { items[position].unread += new }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        // annulé en route : ce qui n'est pas passé n'est plus en attente
        items.removeAll { $0.state == .waiting || $0.state == .running }
        index = Dictionary(items.enumerated().map { ($1.id, $0) }) { first, _ in first }
    }
}

// MARK: - Bandeau

/// Sous les catégories, pendant une mise à jour. Un appui ouvre le récapitulatif.
final class LibraryRefreshBanner: UIControl {
    static let height: CGFloat = 44

    var onOpen: (() -> Void)?

    private let spinner = UIActivityIndicatorView(style: .medium)
    private let titleLabel = UILabel()
    private let countLabel = UILabel()
    private let cancelButton = UIButton(type: .system)
    private let progress = UIView()
    private var fraction: CGFloat = 0
    private var cancellables: [AnyCancellable] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = Self.height / 2
        clipsToBounds = true
        titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        countLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        cancelButton.setTitle("Annuler", for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        cancelButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        cancelButton.addAction(UIAction { _ in Task { await MangaManager.shared.cancelLibraryRefresh() } }, for: .touchUpInside)
        progress.backgroundColor = .tintColor
        progress.isUserInteractionEnabled = false
        spinner.startAnimating()
        spinner.hidesWhenStopped = false
        spinner.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = UIStackView(arrangedSubviews: [spinner, titleLabel, countLabel, cancelButton])
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in [spinner, titleLabel, countLabel] { view.isUserInteractionEnabled = false }
        addSubview(stack)
        addSubview(progress)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        addTarget(self, action: #selector(open), for: .touchUpInside)
        LibraryRefresh.shared.$items
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }
            .store(in: &cancellables)
        update()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func open() { onOpen?() }

    // un appui sur le texte compte comme un appui sur le bandeau
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let view = super.hitTest(point, with: event) else { return nil }
        return view === cancelButton ? view : self
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        progress.frame = CGRect(x: 0, y: bounds.height - 3, width: bounds.width * fraction, height: 3)
    }

    private func update() {
        let refresh = LibraryRefresh.shared
        titleLabel.text = "Mise à jour en cours" + (refresh.current.map { " : \($0.title)" } ?? "")
        countLabel.text = "\(min(refresh.finished + 1, refresh.total))/\(refresh.total)"
        fraction = refresh.total > 0 ? CGFloat(refresh.finished) / CGFloat(refresh.total) : 0
        accessibilityLabel = "\(titleLabel.text ?? ""), \(countLabel.text ?? "")"
        setNeedsLayout()
    }
}

// MARK: - Récapitulatif

struct LibraryRefreshView: View {
    static let title = "Récapitulatif"

    @ObservedObject private var refresh = LibraryRefresh.shared
    @EnvironmentObject private var path: NavigationCoordinator
    @State private var closed: Set<Group> = [.waiting, .done, .noSource]

    enum Group: String, CaseIterable, Identifiable {
        case running, waiting, done, failed, noSource

        var id: String { rawValue }
        var title: String {
            switch self {
                case .running: "En cours"
                case .waiting: "En attente"
                case .done: "Terminé"
                case .failed: "Échec"
                case .noSource: "Sans source"
            }
        }
        var symbol: String {
            switch self {
                case .running: "arrow.triangle.2.circlepath"
                case .waiting: "hourglass"
                case .done: "checkmark.circle"
                case .failed: "exclamationmark.circle"
                case .noSource: "link"
            }
        }

        func contains(_ state: LibraryRefresh.State) -> Bool {
            switch (self, state) {
                case (.running, .running), (.waiting, .waiting), (.done, .done), (.failed, .failed), (.noSource, .noSource): true
                default: false
            }
        }
    }

    var body: some View {
        List {
            ForEach(Group.allCases) { group in
                let items = refresh.items.filter { group.contains($0.state) }
                if !items.isEmpty {
                    header(group, items)
                    if !closed.contains(group) {
                        ForEach(items) { row($0) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .animation(.default, value: closed)
        .overlay {
            if refresh.items.isEmpty {
                UnavailableView(
                    "Aucune mise à jour",
                    systemImage: "arrow.clockwise",
                    description: Text("Lance une mise à jour de la bibliothèque pour voir ici ce qui a marché ou non.")
                )
            }
        }
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if refresh.isRunning {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Annuler") { Task { await MangaManager.shared.cancelLibraryRefresh() } }
                }
            }
        }
    }

    private func header(_ group: Group, _ items: [LibraryRefresh.Item]) -> some View {
        let isOpen = !closed.contains(group)
        return HStack(spacing: 16) {
            Image(systemName: group.symbol).frame(width: 26)
            Text("\(group.title) (\(items.count))").font(.headline).fontWeight(.medium)
            Spacer()
            if group == .failed, !refresh.isRunning {
                Button("Relancer les échecs", systemImage: "arrow.counterclockwise") {
                    let ids = items.map(\.id)
                    Task { await MangaManager.shared.backgroundRefreshLibrary(only: ids) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
            Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.footnote.weight(.semibold))
        }
        .foregroundStyle(isOpen ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { if isOpen { closed.insert(group) } else { closed.remove(group) } }
        .listRowSeparator(.hidden)
        .accessibilityAddTraits(.isButton)
    }

    private func row(_ item: LibraryRefresh.Item) -> some View {
        Button {
            path.push(MangaViewController(manga: item.info, parent: path.rootViewController))
        } label: {
            HStack(spacing: 14) {
                MangaCoverView(
                    source: SourceManager.shared.store.source(for: item.id.sourceKey),
                    coverImage: item.info.coverUrl?.absoluteString ?? "",
                    width: 48,
                    height: 48,
                    downsampleWidth: 100
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).lineLimit(1)
                    if let detail = detail(item) {
                        Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                if item.unread > 0 {
                    Text("\(item.unread)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(.tint, in: RoundedRectangle(cornerRadius: 7))
                }
            }
        }
        .foregroundStyle(.primary)
        .listRowSeparator(.hidden)
    }

    private func detail(_ item: LibraryRefresh.Item) -> String? {
        switch item.state {
            case .done(let new) where new > 0: new == 1 ? "1 nouveau chapitre" : "\(new) nouveaux chapitres"
            case .failed(let message): message
            case .noSource:
                item.id.sourceKey.hasPrefix(TachimangaBackup.prefix)
                    ? "Touche pour le relier à une source"
                    : "Source non installée"
            default: nil
        }
    }
}
