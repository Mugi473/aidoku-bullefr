//
//  StorageView.swift
//  Yomibulle
//
//  Ce qui prend de la place dans l'app, et de quoi en libérer.
//

import Nuke
import SwiftUI

struct StorageView: View {
    enum Kind: String, CaseIterable, Identifiable {
        case downloads, local, translations, models, images, cloud, backups, other
        var id: String { rawValue }

        var title: String {
            switch self {
                case .downloads: "Chapitres téléchargés"
                case .local: "Fichiers locaux"
                case .translations: "Pages traduites"
                case .models: "Modèles de traduction"
                case .images: "Images gardées en cache"
                case .cloud: "Chapitres iCloud gardés ici"
                case .backups: "Sauvegardes"
                case .other: "Bibliothèque, sources et réglages"
            }
        }

        var symbol: String {
            switch self {
                case .downloads: "arrow.down.circle.fill"
                case .local: "folder.fill"
                case .translations: "character.bubble.fill"
                case .models: "cpu.fill"
                case .images: "photo.fill"
                case .cloud: "icloud.fill"
                case .backups: "externaldrive.fill"
                case .other: "ellipsis.circle.fill"
            }
        }

        var color: Color {
            switch self {
                case .downloads: .blue
                case .local: .orange
                case .translations: .purple
                case .models: .pink
                case .images: .green
                case .cloud: .cyan
                case .backups: .yellow
                case .other: .gray
            }
        }

        /// Question posée avant de vider. Rien si ce n'est pas proposé.
        var question: String? {
            switch self {
                case .translations: "Effacer les pages traduites de cet appareil ? Celles que tu as corrigées à la main restent."
                case .images: "Vider les images gardées en cache ? Elles se rechargent quand tu en as besoin."
                case .cloud: "Effacer les copies gardées ici ? Tes fichiers restent dans iCloud."
                default: nil
            }
        }
    }

    @State private var sizes: [Kind: Int64] = [:]
    @State private var free: Int64 = 0
    @State private var asked: Kind?
    @State private var isWorking = false
    @ObservedObject private var models = LocalModelStore.shared
    @EnvironmentObject private var path: NavigationCoordinator

    private var total: Int64 { sizes.values.reduce(0, +) }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(Self.text(total)).font(.title2.weight(.semibold))
                        Spacer()
                        Text("\(Self.text(free)) libres").font(.footnote).foregroundStyle(.secondary)
                    }
                    bar
                }
                .padding(.vertical, 4)
            }
            Section {
                ForEach(Kind.allCases.sorted { sizes[$0] ?? 0 > sizes[$1] ?? 0 }) { row($0) }
            } footer: {
                Text("Touche une ligne pour voir le détail ou libérer de la place.")
            }
            PageExchangeSection()
            RememberedTextsSection()
        }
        .overlay { if isWorking { ProgressView() } }
        .disabled(isWorking)
        .navigationTitle("Stockage")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(asked?.question ?? "", isPresented: Binding { asked != nil } set: { if !$0 { asked = nil } }, titleVisibility: .visible) {
            Button("Effacer", role: .destructive) { if let asked { clear(asked) } }
        }
        // au retour d'une page de détail aussi
        .onAppear { Task { await load() } }
    }

    private var bar: some View {
        GeometryReader { proxy in
            HStack(spacing: 2) {
                ForEach(Kind.allCases) { kind in
                    let part = CGFloat(sizes[kind] ?? 0) / CGFloat(max(total, 1))
                    if part > 0.004 { Rectangle().fill(kind.color).frame(width: max(2, (proxy.size.width - 14) * part)) }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 14)
        .background(Color(uiColor: .tertiarySystemFill))
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }

    @ViewBuilder private func row(_ kind: Kind) -> some View {
        let isEmpty = (sizes[kind] ?? 0) == 0
        switch kind {
            case .downloads: NavigationLink { DownloadsView().environmentObject(path) } label: { label(kind) }.disabled(isEmpty)
            case .local: NavigationLink { LocalStorageView() } label: { label(kind) }.disabled(isEmpty)
            case .models: NavigationLink { modelList } label: { label(kind) }.disabled(isEmpty)
            case .backups: NavigationLink { BackupsView().environmentObject(path) } label: { label(kind) }
            case .other: label(kind)
            default: Button { asked = kind } label: { label(kind) }.disabled(isEmpty)
        }
    }

    private func label(_ kind: Kind) -> some View {
        HStack(spacing: 12) {
            Image(systemName: kind.symbol).foregroundStyle(kind.color).frame(width: 26)
            Text(kind.title).foregroundStyle(Color.primary)
            Spacer()
            Text(sizes[kind].map(Self.text) ?? "…").foregroundStyle(Color.secondary).monospacedDigit()
        }
    }

    private var modelList: some View {
        List {
            ForEach(LocalModel.allCases.filter(models.installed.contains)) { model in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.name)
                        Text(Self.text(Self.size(models.file(model)))).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Désinstaller", role: .destructive) { Task { await models.remove(model) } }.buttonStyle(.borderless)
                }
            }
        }
        .navigationTitle("Modèles de traduction")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: Tailles

    static func text(_ size: Int64) -> String { ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }

    nonisolated static func size(_ url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        func one(_ url: URL) -> Int64 {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return 0 }
            return Int64(values.totalFileAllocatedSize ?? 0)
        }
        var total = one(url)
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))
        while let file = files?.nextObject() as? URL { total += one(file) }
        return total
    }

    static func measure() async -> [Kind: Int64] {
        await Task.detached(priority: .userInitiated) {
            let files = FileManager.default
            let documents = files.documentDirectory
            let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let caches = files.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            var sizes: [Kind: Int64] = [
                .downloads: size(documents.appendingPathComponent("Downloads")),
                .local: size(documents.appendingPathComponent("Local")),
                .translations: size(support.appendingPathComponent("Traductions")) + size(PageReserve.folder),
                .models: size(support.appendingPathComponent("Modeles")),
                .cloud: size(caches.appendingPathComponent("Nuage")),
                .backups: size(documents.appendingPathComponent("Backups"))
            ]
            sizes[.images] = max(0, size(caches) - (sizes[.cloud] ?? 0)) + size(files.temporaryDirectory)
            let known = [Kind.downloads, .local, .translations, .models, .backups].reduce(0) { $0 + (sizes[$1] ?? 0) }
            sizes[.other] = max(0, size(documents) + size(support) - known)
            return sizes
        }.value
    }

    private func load() async {
        sizes = await Self.measure()
        let values = try? FileManager.default.documentDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        free = values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    private func clear(_ kind: Kind) {
        isWorking = true
        Task {
            await Self.clear(kind)
            await load()
            isWorking = false
        }
    }

    static func clear(_ kind: Kind) async {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        switch kind {
            case .translations:
                await TranslationCenter.shared.store.removeAll(keepsCorrections: true)
                await PageExchange.shared.didEraseAll()
                ChapterTranslator.shared.forgetAll()
                TranslationCenter.shared.settingsDidChange()
            case .images:
                URLCache.shared.removeAllCachedResponses()
                (ImagePipeline.shared.configuration.dataCache as? DataCache)?.removeAll()
                (ImagePipeline.shared.configuration.imageCache as? Nuke.ImageCache)?.removeAll()
                // l'écriture sur le disque se fait un peu plus tard
                (ImagePipeline.shared.configuration.dataCache as? DataCache)?.flush()
            case .cloud: try? FileManager.default.removeItem(at: caches.appendingPathComponent("Nuage"))
            default: break
        }
    }
}

/// Phrases déjà traduites, resservies sans rien redemander.
private struct RememberedTextsSection: View {
    @State private var count: Int?
    @State private var isAsking = false

    var body: some View {
        Section {
            LabeledContent("Phrases gardées", value: count?.formatted() ?? "…")
            Button("Effacer les textes déjà traduits", role: .destructive) { isAsking = true }
                .disabled((count ?? 0) == 0)
                .confirmationDialog("Effacer les textes déjà traduits ?", isPresented: $isAsking, titleVisibility: .visible) {
                    Button("Effacer", role: .destructive) {
                        Task {
                            _ = try? await TranslationEngine.shared.setting("memoire")
                            await load()
                        }
                    }
                }
        } header: {
            Text("Textes gardés")
        } footer: {
            Text("Une phrase déjà traduite est reprise sans nouvelle demande. Les pages traduites ne changent pas.")
        }
        .task { await load() }
    }

    private func load() async {
        count = (try? await TranslationEngine.shared.setting("cles"))?["memoire"] as? Int
        if ReaderTranslationController.active == nil, !ChapterTranslator.shared.isRunning { TranslationEngine.shared.releaseWhenIdle() }
    }
}

/// Place prise par chaque série des fichiers locaux.
struct LocalStorageView: View {
    private struct Series: Identifiable {
        let id: String
        let size: Int64
        let count: Int
    }

    @State private var series: [Series] = []
    @State private var asked: Series?

    var body: some View {
        List {
            Section {
                ForEach(series) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.id)
                            Text("\(item.count) fichier\(item.count > 1 ? "s" : "")").font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(StorageView.text(item.size)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .swipeActions { Button("Supprimer", role: .destructive) { asked = item }.tint(.red) }
                }
            } footer: {
                Text("Glisse une série vers la gauche pour la supprimer de cet appareil. Les fichiers rangés dans iCloud ne sont pas touchés.")
            }
        }
        .navigationTitle("Fichiers locaux")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Supprimer « \(asked?.id ?? "") » de cet appareil ? Ses fichiers sont effacés pour de bon.",
            isPresented: Binding { asked != nil } set: { if !$0 { asked = nil } },
            titleVisibility: .visible
        ) {
            Button("Supprimer", role: .destructive) {
                guard let id = asked?.id else { return }
                Task {
                    let folder = FileManager.default.documentDirectory.appendingPathComponent("Local/\(id)", isDirectory: true)
                    for file in folder.contents where LocalFileManager.allowedFileExtensions.contains(file.pathExtension.lowercased()) {
                        try? FileManager.default.removeItem(at: file)
                    }
                    await LocalFileManager.shared.scanLocalFiles()
                    // une série qui n'a plus aucun chapitre disparaît, sauf si elle continue dans iCloud
                    if await LocalFileDataManager.shared.fetchChapters(mangaId: id.normalized).isEmpty {
                        await LocalFileManager.shared.removeManga(with: id.normalized)
                    }
                    await load()
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        series = await Task.detached {
            FileManager.default.documentDirectory.appendingPathComponent("Local", isDirectory: true).contents
                .filter(\.isDirectory)
                .map { folder in
                    let files = folder.contents.filter { LocalFileManager.allowedFileExtensions.contains($0.pathExtension.lowercased()) }
                    return Series(id: folder.lastPathComponent, size: StorageView.size(folder), count: files.count)
                }
                .filter { $0.count > 0 }
                .sorted { $0.size > $1.size }
        }.value
    }
}
