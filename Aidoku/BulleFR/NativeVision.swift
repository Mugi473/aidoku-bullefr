//
//  NativeVision.swift
//  Yomibulle
//
//  Trouver et lire les bulles avec Core ML : puce IA, puis carte graphique ou processeur si besoin.
//  Le moteur envoie les pixels par son serveur local et reçoit les nombres bruts. En cas d'échec, il calcule lui-même.
//

import Accelerate
import BulleMoteur
import CoreML

enum NativeVision {
    private static let side = 1024
    private static let lineHeight = 48
    private static let widths = [320, 960]
    private static let loadLock = NSLock()
    /// Un verrou par modèle : une page peut chercher ses bulles pendant qu'une autre lit les siennes.
    private static let detectorLock = NSLock()
    private static let readerLock = NSLock()
    private static let noteLock = NSLock()
    private static var detector: MLModel?
    /// Pour l'essai automatique.
    private(set) static var calls = 0
    private(set) static var failures: [String] = []
    private static var readers: [Int: MLModel] = [:]

    static func install() {
        BulleVision { kind, data, length, outLength in
            guard let data, let outLength else { return nil }
            let input = UnsafeBufferPointer(start: data, count: Int(length))
            guard let output = autoreleasepool(invoking: { NativeVision.answer(Int(kind), input) }) else { return nil }
            // rendu au moteur, qui le libère
            guard let copy = malloc(max(1, output.count)) else { return nil }
            output.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress { memcpy(copy, base, bytes.count) }
            }
            outLength.pointee = output.count
            return copy.assumingMemoryBound(to: UInt8.self)
        }
    }

    /// Charge les modèles sans attendre la première page : la toute première fois, iOS les prépare pour la puce.
    static func warmUp() {
        DispatchQueue.global(qos: .utility).async { _ = answer(0, UnsafeBufferPointer(start: nil, count: 0)) }
    }

    private static func answer(_ kind: Int, _ input: UnsafeBufferPointer<UInt8>) -> Data? {
        do {
            if kind > 0 { noteLock.withLock { calls += 1 } }
            switch kind {
                case 0:
                    try loadModels()
                    return Data([1])
                case 1: return try detect(input)
                case 2: return try read(input)
                default: return nil
            }
        } catch {
            noteLock.withLock { failures = failures.suffix(4) + ["\(error)"] }
            LogManager.logger.error("Lecture native des bulles : \(error)")
            return nil
        }
    }

    private struct Failure: Error {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    private static func load(_ name: String) throws -> MLModel {
        guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") else { throw Failure("modèle absent : \(name)") }
        let configuration = MLModelConfiguration()
        #if targetEnvironment(simulator)
        configuration.computeUnits = .cpuOnly
        #else
        configuration.computeUnits = .all
        #endif
        return try MLModel(contentsOf: url, configuration: configuration)
    }

    private static func loadModels() throws {
        loadLock.lock()
        defer { loadLock.unlock() }
        if detector == nil { detector = try load("Detecteur") }
        for width in widths where readers[width] == nil { readers[width] = try load("Lecteur\(width)") }
    }

    /// Un canal de pixels vers des nombres : valeur × échelle + décalage.
    private static func fill(
        _ target: UnsafeMutablePointer<Float>,
        from source: UnsafePointer<UInt8>,
        count: Int,
        scale: Float,
        offset: Float
    ) {
        var scale = scale
        var offset = offset
        vDSP_vfltu8(source, 4, target, 1, vDSP_Length(count))
        vDSP_vsmsa(target, 1, &scale, &offset, target, 1, vDSP_Length(count))
    }

    private static func run(_ model: MLModel, _ name: String, _ array: MLMultiArray) throws -> MLFeatureProvider {
        try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [name: array]))
    }

    /// Valeurs d'une sortie, dans l'ordre, sans les trous que la puce laisse parfois entre les lignes.
    private static func values(_ output: MLFeatureProvider, _ name: String) throws -> [Float] {
        guard let array = output.featureValue(for: name)?.multiArrayValue else { throw Failure("sortie absente : \(name)") }
        return MLShapedArray<Float>(converting: array).scalars
    }

    /// Entrée : une image RVBA de 1024 × 1024. Sortie : nombre de blocs, blocs (7 nombres), masque du texte (un octet par pixel).
    private static func detect(_ input: UnsafeBufferPointer<UInt8>) throws -> Data {
        let count = side * side
        guard input.count == count * 4, let pixels = input.baseAddress else { throw Failure("image de taille inattendue") }
        try loadModels()
        guard let detector else { throw Failure("modèle absent") }
        let array = try MLMultiArray(shape: [1, 3, NSNumber(value: side), NSNumber(value: side)], dataType: .float32)
        array.withUnsafeMutableBytes { bytes, _ in
            guard let base = bytes.bindMemory(to: Float.self).baseAddress else { return }
            for channel in 0..<3 {
                fill(base + channel * count, from: pixels + channel, count: count, scale: 1 / 255, offset: 0)
            }
        }
        let output = try detectorLock.withLock { try run(detector, "images", array) }
        let blocks = try values(output, "blocs")
        var mask = try values(output, "masque")
        guard mask.count == count, blocks.count % 7 == 0 else { throw Failure("résultat de taille inattendue") }

        var kept: [Float] = [0]
        for start in stride(from: 0, to: blocks.count, by: 7)
        where blocks[start + 4] * max(blocks[start + 5], blocks[start + 6]) >= 0.2 {
            kept.append(contentsOf: blocks[start..<start + 7])
        }
        kept[0] = Float((kept.count - 1) / 7)

        var low: Float = 0
        var high: Float = 1
        var scale: Float = 255
        var bytes = [UInt8](repeating: 0, count: count)
        mask.withUnsafeMutableBufferPointer { mask in
            guard let base = mask.baseAddress else { return }
            vDSP_vclip(base, 1, &low, &high, base, 1, vDSP_Length(count))
            vDSP_vsmul(base, 1, &scale, base, 1, vDSP_Length(count))
            vDSP_vfixru8(base, 1, &bytes, 1, vDSP_Length(count))
        }

        var data = kept.withUnsafeBytes { Data($0) }
        data.append(contentsOf: bytes)
        return data
    }

    /// Entrée : nombre de lignes, puis pour chacune sa largeur et ses pixels RVBA sur 48 de haut.
    /// Sortie, pour chaque ligne : nombre de pas, puis à chaque pas le caractère, sa probabilité, et la plus forte de toutes.
    private static func read(_ input: UnsafeBufferPointer<UInt8>) throws -> Data {
        guard let pixels = input.baseAddress else { throw Failure("texte absent") }
        try loadModels()
        let raw = UnsafeRawBufferPointer(input)
        func number(at offset: Int) throws -> Int {
            guard offset + 4 <= raw.count else { throw Failure("texte coupé") }
            return Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
        let lines = try number(at: 0)
        var offset = 4
        var inputs: [(width: Int, provider: MLFeatureProvider)] = []
        for _ in 0..<lines {
            let width = try number(at: offset)
            offset += 4
            let size = width * lineHeight * 4
            guard
                size > 0, offset + size <= input.count,
                let modelWidth = widths.first(where: { $0 >= width })
            else { throw Failure("ligne de taille inattendue") }
            let array = try MLMultiArray(shape: [1, 3, NSNumber(value: lineHeight), NSNumber(value: modelWidth)], dataType: .float32)
            array.withUnsafeMutableBytes { bytes, _ in
                guard let base = bytes.bindMemory(to: Float.self).baseAddress else { return }
                bytes.initializeMemory(as: UInt8.self, repeating: 0)
                for channel in 0..<3 {
                    // le modèle attend bleu, vert, rouge
                    for row in 0..<lineHeight {
                        fill(
                            base + channel * lineHeight * modelWidth + row * modelWidth,
                            from: pixels + offset + row * width * 4 + (2 - channel),
                            count: width,
                            scale: 1 / 127.5,
                            offset: -1
                        )
                    }
                }
            }
            offset += size
            inputs.append((modelWidth, try MLDictionaryFeatureProvider(dictionary: ["x": array])))
        }

        // les lignes de même largeur partent ensemble : la puce les enchaîne sans attendre
        var outputs = [MLFeatureProvider?](repeating: nil, count: inputs.count)
        for width in widths {
            let positions = inputs.indices.filter { inputs[$0].width == width }
            guard !positions.isEmpty else { continue }
            guard let model = readers[width] else { throw Failure("modèle absent") }
            let batch = MLArrayBatchProvider(array: positions.map { inputs[$0].provider })
            let answers = try readerLock.withLock { try model.predictions(fromBatch: batch) }
            for (index, position) in positions.enumerated() { outputs[position] = answers.features(at: index) }
        }

        var result: [Float] = []
        for output in outputs {
            guard let output else { throw Failure("ligne sans réponse") }
            let ranks = try values(output, "rang")
            let confidences = try values(output, "confiance")
            let highest = try values(output, "maximum")
            guard ranks.count == confidences.count, ranks.count == highest.count else { throw Failure("lecture de taille inattendue") }
            result.append(Float(ranks.count))
            for step in ranks.indices {
                result.append(ranks[step])
                result.append(confidences[step])
                result.append(highest[step])
            }
        }
        return result.withUnsafeBytes { Data($0) }
    }
}
