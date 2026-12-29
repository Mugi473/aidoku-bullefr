//
//  DownloadedModels.swift
//  Yomibulle
//
//  Modèles de traduction à télécharger : fichiers, téléchargement, désinstallation, et calcul avec llama.cpp.
//

import Foundation
import llama

enum LocalModel: String, CaseIterable, Identifiable {
    case translateGemma = "ia:translategemma"
    case gemma4 = "ia:gemma4"

    var id: String { rawValue }

    var name: String {
        switch self {
            case .translateGemma: "TranslateGemma 4B"
            case .gemma4: "Gemma 4 E2B"
        }
    }

    var detail: String {
        switch self {
            case .translateGemma: "Spécialisé en traduction. Bon sur les expressions."
            case .gemma4: "Ton familier, mais traduit parfois mot à mot."
        }
    }

    /// Taille annoncée, en octets.
    var size: Int64 {
        switch self {
            case .translateGemma: 2_490_000_000
            case .gemma4: 3_350_000_000
        }
    }

    var url: URL {
        #if targetEnvironment(simulator)
        if let test = ProcessInfo.processInfo.environment["AIDOKU_FR_MODELE"].flatMap(URL.init) { return test }
        #endif
        return switch self {
            case .translateGemma:
                URL(string: "https://huggingface.co/42ailab/TranslateGemma-4B-GGUF/resolve/main/translategemma-4b-it-Q4_K_M.gguf")!
            case .gemma4:
                URL(string: "https://huggingface.co/google/gemma-4-E2B-it-qat-q4_0-gguf/resolve/main/gemma-4-E2B_q4_0-it.gguf")!
        }
    }

    fileprivate var context: UInt32 { self == .translateGemma ? 2048 : 4096 }

    fileprivate func prompt(_ lines: String) -> String {
        switch self {
            case .translateGemma:
                // consigne avec laquelle ce modèle a été entraîné
                """
                <start_of_turn>user
                You are a professional English (en) to French (fr) translator. Your goal is to accurately convey the meaning and nuances of the original English text while adhering to French grammar, vocabulary, and cultural sensitivities.
                Produce only the French translation, without any additional explanations or commentary. Please translate the following English text into French:


                \(lines)<end_of_turn>
                <start_of_turn>model

                """
            case .gemma4:
                """
                <|turn>system
                Tu es traducteur de mangas, de l'anglais vers le français. Écris un français parlé et naturel, comme dans une édition publiée. Rends les expressions par leur équivalent, jamais mot à mot. Garde un tutoiement ou un vouvoiement cohérent. Reste aussi court que l'anglais. Réponds uniquement par les répliques traduites, une par ligne, avec le même numéro.<turn|>
                <|turn>user
                \(lines)<turn|>
                <|turn>model

                """
        }
    }
}

// MARK: - Fichiers et téléchargement
@MainActor
final class LocalModelStore: NSObject, ObservableObject {
    static let shared = LocalModelStore()

    @Published private(set) var progress: [LocalModel: Double] = [:]
    @Published private(set) var problems: [LocalModel: String] = [:]
    @Published private(set) var installed: Set<LocalModel> = []

    private var tasks: [LocalModel: URLSessionDownloadTask] = [:]

    private lazy var session: URLSession = {
        // le téléchargement continue quand l'app passe en arrière-plan
        let configuration = URLSessionConfiguration.background(withIdentifier: "yomibulle.modeles")
        configuration.sessionSendsLaunchEvents = false
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    nonisolated private static let folder: URL = {
        var url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Modeles", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }()

    /// Il faut 8 Go de mémoire : en dessous, iOS fermerait l'app.
    static var isSupported: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        ProcessInfo.processInfo.physicalMemory > 7_000_000_000
        #endif
    }

    override private init() {
        super.init()
        refresh()
    }

    private func refresh() {
        installed = Set(LocalModel.allCases.filter { FileManager.default.fileExists(atPath: file($0).path) })
    }

    nonisolated private static func file(_ model: LocalModel) -> URL {
        folder.appendingPathComponent(model.rawValue.replacingOccurrences(of: ":", with: "-") + ".gguf")
    }

    func file(_ model: LocalModel) -> URL { Self.file(model) }

    func isInstalled(_ model: LocalModel) -> Bool { Self.isSupported && installed.contains(model) }

    /// Reprend le suivi d'un téléchargement commencé avant la fermeture de l'app.
    func resume() async {
        for case let task as URLSessionDownloadTask in await session.allTasks {
            guard let model = task.taskDescription.flatMap(LocalModel.init), tasks[model] == nil else { continue }
            tasks[model] = task
            progress[model] = task.progress.fractionCompleted
        }
    }

    func download(_ model: LocalModel) {
        guard tasks[model] == nil, !installed.contains(model) else { return }
        problems[model] = nil
        let free = (try? Self.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? .max
        // le fichier existe deux fois un court instant
        guard free > model.size + 1_000_000_000 else {
            problems[model] = "Pas assez de place libre."
            return
        }
        let task = session.downloadTask(with: model.url)
        task.taskDescription = model.rawValue
        tasks[model] = task
        progress[model] = 0
        task.resume()
    }

    func cancel(_ model: LocalModel) {
        tasks.removeValue(forKey: model)?.cancel()
        progress[model] = nil
    }

    func remove(_ model: LocalModel) async {
        await LocalModelRunner.shared.unload()
        try? FileManager.default.removeItem(at: file(model))
        refresh()
    }

    fileprivate func finish(_ model: LocalModel, problem: String?) {
        // un arrêt demandé n'est pas une erreur
        if tasks.removeValue(forKey: model) != nil, let problem { problems[model] = problem }
        progress[model] = nil
        refresh()
    }

    fileprivate func advance(_ model: LocalModel, to value: Double) {
        guard tasks[model] != nil, value - (progress[model] ?? 0) >= 0.002 else { return }
        progress[model] = value
    }
}

extension LocalModelStore: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let model = downloadTask.taskDescription.flatMap(LocalModel.init) else { return }
        // le fichier disparaît dès la fin de cette fonction : il est vérifié et rangé ici
        let isValid: Bool = {
            guard
                (downloadTask.response as? HTTPURLResponse)?.statusCode == 200,
                let handle = try? FileHandle(forReadingFrom: location)
            else { return false }
            defer { try? handle.close() }
            return (try? handle.read(upToCount: 4)) == Data("GGUF".utf8)
        }()
        var problem: String?
        if isValid {
            let target = Self.file(model)
            try? FileManager.default.removeItem(at: target)
            do {
                try FileManager.default.moveItem(at: location, to: target)
            } catch {
                problem = "Le fichier n'a pas pu être rangé."
            }
        } else {
            problem = "Le fichier reçu n'est pas le bon. Réessaie plus tard."
        }
        Task { @MainActor [problem] in self.finish(model, problem: problem) }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let model = downloadTask.taskDescription.flatMap(LocalModel.init) else { return }
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : model.size
        let value = min(1, Double(totalBytesWritten) / Double(total))
        Task { @MainActor in self.advance(model, to: value) }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let model = task.taskDescription.flatMap(LocalModel.init) else { return }
        let isCancelled = (error as NSError).code == NSURLErrorCancelled
        Task { @MainActor in
            self.finish(model, problem: isCancelled ? nil : "Téléchargement interrompu. Vérifie la connexion et réessaie.")
        }
    }
}

// MARK: - Calcul
/// Garde un modèle en mémoire tant que l'on traduit. Une demande à la fois.
actor LocalModelRunner {
    static let shared = LocalModelRunner()

    struct Failure: Error {
        let reason: String
    }

    private var loaded: LocalModel?
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private static let start: Void = llama_backend_init()

    func unload() {
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        context = nil
        model = nil
        loaded = nil
    }

    private func load(_ wanted: LocalModel, at url: URL) throws {
        guard loaded != wanted else { return }
        unload()
        _ = Self.start
        var modelOptions = llama_model_default_params()
        #if targetEnvironment(simulator)
        modelOptions.n_gpu_layers = 0
        #else
        modelOptions.n_gpu_layers = 99
        #endif
        guard let model = llama_model_load_from_file(url.path, modelOptions) else { throw Failure(reason: "modèle illisible") }
        self.model = model
        var options = llama_context_default_params()
        options.n_ctx = wanted.context
        options.n_batch = 512
        let threads = Int32(max(2, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
        options.n_threads = threads
        options.n_threads_batch = threads
        guard let context = llama_init_from_model(model, options) else {
            unload()
            throw Failure(reason: "mémoire insuffisante")
        }
        self.context = context
        loaded = wanted
    }

    func generate(_ wanted: LocalModel, at url: URL, prompt lines: String, lines count: Int) throws -> String {
        try load(wanted, at: url)
        guard let model, let context, let vocabulary = llama_model_get_vocab(model) else { throw Failure(reason: "modèle absent") }
        llama_memory_clear(llama_get_memory(context), true)

        let prompt = wanted.prompt(lines)
        var tokens = [llama_token](repeating: 0, count: prompt.utf8.count + 16)
        let length = llama_tokenize(vocabulary, prompt, Int32(prompt.utf8.count), &tokens, Int32(tokens.count), true, true)
        guard length > 0 else { throw Failure(reason: "texte illisible") }
        let room = Int(wanted.context) - Int(length) - 8
        guard room > 32 else { throw Failure(reason: "texte trop long") }
        tokens = Array(tokens.prefix(Int(length)))

        for start in stride(from: 0, to: tokens.count, by: 512) {
            var part = Array(tokens[start..<min(start + 512, tokens.count)])
            let size = Int32(part.count)
            let status = part.withUnsafeMutableBufferPointer { llama_decode(context, llama_batch_get_one($0.baseAddress, size)) }
            guard status == 0 else { throw Failure(reason: "calcul interrompu") }
        }

        guard let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params()) else { throw Failure(reason: "choix impossible") }
        defer { llama_sampler_free(sampler) }
        llama_sampler_chain_add(sampler, llama_sampler_init_greedy())

        // un petit modèle peut tourner en rond : la réponse ne peut pas être beaucoup plus longue que l'anglais
        let limit = min(room, lines.utf8.count + 24 * count)
        var bytes: [UInt8] = []
        var piece = [CChar](repeating: 0, count: 256)
        for _ in 0..<limit {
            try Task.checkCancellation()
            var token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocabulary, token) { break }
            let size = llama_token_to_piece(vocabulary, token, &piece, Int32(piece.count), 0, false)
            if size > 0 { bytes.append(contentsOf: piece.prefix(Int(size)).map { UInt8(bitPattern: $0) }) }
            guard llama_decode(context, llama_batch_get_one(&token, 1)) == 0 else { throw Failure(reason: "calcul interrompu") }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
