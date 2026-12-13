import Foundation
import MLX
import MLXNN

// MARK: - Nanbeige 4.3 Configuration

public struct NanbeigeConfig: Decodable, Sendable {
    public let modelType: String
    public let hiddenSize: Int
    public let intermediateSize: Int
    public let numHiddenLayers: Int
    public let numLoops: Int
    public let numAttentionHeads: Int
    public let numKeyValueHeads: Int
    public let headDim: Int
    public let vocabSize: Int
    public let rmsNormEps: Float
    public let ropeTheta: Float
    public let skipLoopFinalNorm: Bool
    public let maxPositionEmbeddings: Int

    public var totalVisits: Int { numHiddenLayers * numLoops }

    private enum CodingKeys: String, CodingKey {
        case modelType = "model_type"
        case hiddenSize = "hidden_size"
        case intermediateSize = "intermediate_size"
        case numHiddenLayers = "num_hidden_layers"
        case numLoops = "num_loops"
        case numAttentionHeads = "num_attention_heads"
        case numKeyValueHeads = "num_key_value_heads"
        case headDim = "head_dim"
        case vocabSize = "vocab_size"
        case rmsNormEps = "rms_norm_eps"
        case ropeTheta = "rope_theta"
        case skipLoopFinalNorm = "skip_loop_final_norm"
        case maxPositionEmbeddings = "max_position_embeddings"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        modelType = try c.decodeIfPresent(String.self, forKey: .modelType) ?? "nanbeige"
        hiddenSize = try c.decode(Int.self, forKey: .hiddenSize)
        intermediateSize = try c.decode(Int.self, forKey: .intermediateSize)
        numHiddenLayers = try c.decode(Int.self, forKey: .numHiddenLayers)
        numLoops = max(1, try c.decodeIfPresent(Int.self, forKey: .numLoops) ?? 1)
        numAttentionHeads = try c.decode(Int.self, forKey: .numAttentionHeads)
        numKeyValueHeads = try c.decode(Int.self, forKey: .numKeyValueHeads)
        headDim = try c.decodeIfPresent(Int.self, forKey: .headDim) ?? (hiddenSize / numAttentionHeads)
        vocabSize = try c.decode(Int.self, forKey: .vocabSize)
        rmsNormEps = try c.decodeIfPresent(Float.self, forKey: .rmsNormEps) ?? 1e-5
        ropeTheta = try c.decodeIfPresent(Float.self, forKey: .ropeTheta) ?? 120_000_000.0
        skipLoopFinalNorm = try c.decodeIfPresent(Bool.self, forKey: .skipLoopFinalNorm) ?? false
        maxPositionEmbeddings = try c.decodeIfPresent(Int.self, forKey: .maxPositionEmbeddings) ?? 524_288
    }

    public static func load(from url: URL) throws -> NanbeigeConfig {
        try JSONDecoder().decode(NanbeigeConfig.self, from: Data(contentsOf: url))
    }

    /// Returns `true` when `directory/config.json` declares `model_type == "nanbeige"`.
    public static func isNanbeigeDirectory(_ directory: URL) -> Bool {
        let url = directory.appending(path: "config.json")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mt = obj["model_type"] as? String else {
            return false
        }
        return mt.lowercased() == "nanbeige"
    }
}

// MARK: - Quantized Linear & Embedding Primitives

private struct NanbeigeQLinear {
    let weight: MLXArray
    let scales: MLXArray
    let biases: MLXArray?
    let groupSize: Int
    let bits: Int

    init(weights: [String: MLXArray], prefix: String, inDim: Int) throws {
        guard let w = weights["\(prefix).weight"],
              let s = weights["\(prefix).scales"] else {
            throw NanbeigeModelError.missingTensor(prefix)
        }
        let b = weights["\(prefix).biases"]
        guard s.ndim == 2, w.ndim == 2, s.dim(1) > 0, inDim % s.dim(1) == 0 else {
            throw NanbeigeModelError.invalidTensorShape(prefix)
        }
        self.weight = w
        self.scales = s
        self.biases = b
        self.groupSize = inDim / s.dim(1)
        self.bits = (w.dim(1) * 32) / inDim
    }

    @inline(__always)
    func callAsFunction(_ x: MLXArray) -> MLXArray {
        quantizedMM(
            x, weight, scales: scales, biases: biases,
            transpose: true, groupSize: groupSize, bits: bits, mode: .affine
        )
    }

    var allArrays: [MLXArray] {
        biases.map { [weight, scales, $0] } ?? [weight, scales]
    }
}

private struct NanbeigeQEmbedding {
    let weight: MLXArray
    let scales: MLXArray?
    let biases: MLXArray?
    let groupSize: Int
    let bits: Int

    init(weights: [String: MLXArray], prefix: String, hiddenSize: Int) throws {
        guard let w = weights["\(prefix).weight"] else {
            throw NanbeigeModelError.missingTensor(prefix)
        }
        self.weight = w
        if let s = weights["\(prefix).scales"] {
            self.scales = s
            self.biases = weights["\(prefix).biases"]
            self.groupSize = hiddenSize / max(1, s.dim(1))
            self.bits = (w.dim(1) * 32) / hiddenSize
        } else {
            self.scales = nil
            self.biases = nil
            self.groupSize = 64
            self.bits = 16
        }
    }

    func lookup(_ ids: MLXArray) -> MLXArray {
        if let scales {
            let wRows = weight[ids]
            let sRows = scales[ids]
            let bRows = biases.map { $0[ids] }
            return dequantized(
                wRows, scales: sRows, biases: bRows,
                groupSize: groupSize, bits: bits, mode: .affine
            )
        }
        return weight[ids]
    }

    var allArrays: [MLXArray] {
        var out = [weight]
        if let scales { out.append(scales) }
        if let biases { out.append(biases) }
        return out
    }
}

public enum NanbeigeModelError: Error, LocalizedError, Sendable {
    case missingWeightsFile(String)
    case missingTensor(String)
    case invalidTensorShape(String)

    public var errorDescription: String? {
        switch self {
        case .missingWeightsFile(let name): "Missing Nanbeige checkpoint file: \(name)"
        case .missingTensor(let key): "Missing expected Nanbeige weight tensor: \(key)"
        case .invalidTensorShape(let key): "Unexpected quantized shape for tensor: \(key)"
        }
    }
}

// MARK: - 44-Slot Step-Allocated KV Cache (22 Layers × 2 Loops)

public final class NanbeigeCache {
    public let cfg: NanbeigeConfig
    public let maxKVLen: Int
    private let step = 256
    private var keys: [MLXArray?]
    private var values: [MLXArray?]
    private var offsets: [Int]
    public private(set) var seqLen: Int = 0

    init(_ cfg: NanbeigeConfig, maxKVLen: Int = 2048) {
        self.cfg = cfg
        self.maxKVLen = max(256, maxKVLen)
        let slots = cfg.totalVisits
        keys = Array(repeating: nil, count: slots)
        values = Array(repeating: nil, count: slots)
        offsets = Array(repeating: 0, count: slots)
    }

    @inline(__always)
    func offset(for slot: Int) -> Int {
        offsets[slot]
    }

    func update(slot: Int, k: MLXArray, v: MLXArray) -> (MLXArray, MLXArray) {
        let prev = offsets[slot]
        let t = k.dim(2)
        let needed = prev + t

        if keys[slot] == nil || needed > keys[slot]!.dim(2) {
            let b = k.dim(0)
            let nkv = k.dim(1)
            let hd = k.dim(3)
            let nSteps = (step + t - 1) / step
            let growBy = nSteps * step
            let newK = MLXArray.zeros([b, nkv, growBy, hd], dtype: k.dtype)
            let newV = MLXArray.zeros([b, nkv, growBy, hd], dtype: v.dtype)
            if let oldK = keys[slot], let oldV = values[slot] {
                let validOldK = prev == oldK.dim(2) ? oldK : oldK[0..., 0..., ..<prev, 0...]
                let validOldV = prev == oldV.dim(2) ? oldV : oldV[0..., 0..., ..<prev, 0...]
                keys[slot] = concatenated([validOldK, newK], axis: 2)
                values[slot] = concatenated([validOldV, newV], axis: 2)
            } else {
                keys[slot] = newK
                values[slot] = newV
            }
        }

        keys[slot]![0..., 0..., prev ..< needed, 0...] = k
        values[slot]![0..., 0..., prev ..< needed, 0...] = v
        offsets[slot] = needed

        if needed > maxKVLen {
            let drop = needed - maxKVLen
            let trimmedK = contiguous(keys[slot]![0..., 0..., drop ..< needed, 0...])
            let trimmedV = contiguous(values[slot]![0..., 0..., drop ..< needed, 0...])
            keys[slot] = trimmedK
            values[slot] = trimmedV
            offsets[slot] = maxKVLen
            return (trimmedK, trimmedV)
        }

        return (
            keys[slot]![0..., 0..., ..<needed, 0...],
            values[slot]![0..., 0..., ..<needed, 0...]
        )
    }

    func finishStep(tokensAdded: Int) {
        seqLen = min(maxKVLen, seqLen + tokensAdded)
    }

    public func evalState() {
        var arrs: [MLXArray] = []
        arrs.reserveCapacity(keys.count * 2)
        for i in 0 ..< keys.count {
            if let k = keys[i] { arrs.append(k) }
            if let v = values[i] { arrs.append(v) }
        }
        if !arrs.isEmpty { eval(arrs) }
    }
}

// MARK: - Nanbeige 4.3 Looped Transformer Model

public final class NanbeigeModel {
    private struct Layer {
        let inputNorm: MLXArray
        let postAttnNorm: MLXArray
        let qProj: NanbeigeQLinear
        let kProj: NanbeigeQLinear
        let vProj: NanbeigeQLinear
        let oProj: NanbeigeQLinear
        let gateProj: NanbeigeQLinear
        let upProj: NanbeigeQLinear
        let downProj: NanbeigeQLinear

        var allArrays: [MLXArray] {
            [inputNorm, postAttnNorm]
                + qProj.allArrays + kProj.allArrays + vProj.allArrays + oProj.allArrays
                + gateProj.allArrays + upProj.allArrays + downProj.allArrays
        }
    }

    public let cfg: NanbeigeConfig
    private let embedTokens: NanbeigeQEmbedding
    private let layers: [Layer]
    private let finalNorm: MLXArray
    private let lmHead: NanbeigeQLinear
    private let attnScale: Float
    private let prefillChunkSize: Int

    public init(directory: URL, compactPrefill: Bool = true, progress: ((Int, Int) -> Void)? = nil) throws {
        cfg = try NanbeigeConfig.load(from: directory.appending(path: "config.json"))
        attnScale = Float(1.0 / Double(cfg.headDim).squareRoot())
        prefillChunkSize = compactPrefill ? 256 : 512

        // Support single-shard `model.safetensors` or multi-shard `model-*.safetensors`.
        let fm = FileManager.default
        let singleFile = directory.appending(path: "model.safetensors")
        var weights: [String: MLXArray] = [:]
        if fm.fileExists(atPath: singleFile.path) {
            weights = try loadArrays(url: singleFile)
        } else {
            let shardURLs = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "safetensors" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard !shardURLs.isEmpty else {
                throw NanbeigeModelError.missingWeightsFile("model.safetensors")
            }
            for shard in shardURLs {
                try Task.checkCancellation()
                for (k, v) in try loadArrays(url: shard) {
                    weights[k] = v
                }
            }
        }

        embedTokens = try NanbeigeQEmbedding(weights: weights, prefix: "model.embed_tokens", hiddenSize: cfg.hiddenSize)
        guard let fn = weights["model.norm.weight"] else {
            throw NanbeigeModelError.missingTensor("model.norm.weight")
        }
        finalNorm = fn
        lmHead = try NanbeigeQLinear(weights: weights, prefix: "lm_head", inDim: cfg.hiddenSize)

        let qOutDim = cfg.numAttentionHeads * cfg.headDim
        var builtLayers: [Layer] = []
        builtLayers.reserveCapacity(cfg.numHiddenLayers)
        for i in 0 ..< cfg.numHiddenLayers {
            try Task.checkCancellation()
            let p = "model.layers.\(i)"
            guard let inNorm = weights["\(p).input_layernorm.weight"],
                  let postNorm = weights["\(p).post_attention_layernorm.weight"] else {
                throw NanbeigeModelError.missingTensor("\(p).layernorm")
            }
            let layer = Layer(
                inputNorm: inNorm,
                postAttnNorm: postNorm,
                qProj: try NanbeigeQLinear(weights: weights, prefix: "\(p).self_attn.q_proj", inDim: cfg.hiddenSize),
                kProj: try NanbeigeQLinear(weights: weights, prefix: "\(p).self_attn.k_proj", inDim: cfg.hiddenSize),
                vProj: try NanbeigeQLinear(weights: weights, prefix: "\(p).self_attn.v_proj", inDim: cfg.hiddenSize),
                oProj: try NanbeigeQLinear(weights: weights, prefix: "\(p).self_attn.o_proj", inDim: qOutDim),
                gateProj: try NanbeigeQLinear(weights: weights, prefix: "\(p).mlp.gate_proj", inDim: cfg.hiddenSize),
                upProj: try NanbeigeQLinear(weights: weights, prefix: "\(p).mlp.up_proj", inDim: cfg.hiddenSize),
                downProj: try NanbeigeQLinear(weights: weights, prefix: "\(p).mlp.down_proj", inDim: cfg.intermediateSize)
            )
            eval(layer.allArrays)
            builtLayers.append(layer)
            progress?(i + 1, cfg.numHiddenLayers)
        }
        layers = builtLayers
        eval(embedTokens.allArrays + lmHead.allArrays + [finalNorm])
        MLX.Memory.clearCache()
    }

    public func makeCache(maxKVLen: Int = 2048) -> NanbeigeCache {
        NanbeigeCache(cfg, maxKVLen: maxKVLen)
    }

    /// Runs prefill (chunked when `inputIDs.count > prefillChunkSize`) or single-token decode,
    /// returning `[1, 1, vocabSize]` logits (or `[1, 1]` Int32 argMax token when `greedy == true`).
    public func forwardLast(_ inputIDs: [Int], cache: NanbeigeCache, greedy: Bool = false) throws -> MLXArray {
        precondition(!inputIDs.isEmpty, "NanbeigeModel.forwardLast requires at least 1 token")
        var pos = 0
        var lastHidden: MLXArray?
        while pos < inputIDs.count {
            try Task.checkCancellation()
            let end = min(pos + prefillChunkSize, inputIDs.count)
            let chunk = Array(inputIDs[pos ..< end])
            let isFinalChunk = (end == inputIDs.count)
            let h = runForwardChunk(chunk, cache: cache)
            if isFinalChunk {
                let t = chunk.count
                lastHidden = h[0..., (t - 1) ..< t, 0...]
            } else {
                // Materialize KV cache between prefill chunks to bound activation peak on 8 GB iPhones.
                cache.evalState()
                MLX.Memory.clearCache()
            }
            pos = end
        }
        let logits = lmHead(lastHidden!)
        if greedy {
            return argMax(logits, axis: -1).asType(.int32)
        }
        return logits
    }

    private func runForwardChunk(_ ids: [Int], cache: NanbeigeCache) -> MLXArray {
        let t = ids.count
        let idArray = MLXArray(ids.map(Int32.init), [1, t])
        var x = embedTokens.lookup(idArray) // [1, T, H]
        let maskMode: MLXFast.ScaledDotProductAttentionMaskMode = t > 1 ? .causal : .none
        let nH = cfg.numAttentionHeads
        let nKV = cfg.numKeyValueHeads
        let hD = cfg.headDim
        let eps = cfg.rmsNormEps
        let ropeBase = cfg.ropeTheta
        let numLayers = cfg.numHiddenLayers

        for loopIdx in 0 ..< cfg.numLoops {
            for layerIdx in 0 ..< numLayers {
                let ly = layers[layerIdx]
                let slot = loopIdx * numLayers + layerIdx
                let ropeOffset = cache.offset(for: slot)

                let r1 = MLXFast.rmsNorm(x, weight: ly.inputNorm, eps: eps)
                var q = ly.qProj(r1).reshaped(1, t, nH, hD).transposed(0, 2, 1, 3)
                var k = ly.kProj(r1).reshaped(1, t, nKV, hD).transposed(0, 2, 1, 3)
                let v = ly.vProj(r1).reshaped(1, t, nKV, hD).transposed(0, 2, 1, 3)

                q = MLXFast.RoPE(q, dimensions: hD, traditional: false, base: ropeBase, scale: 1.0, offset: ropeOffset)
                k = MLXFast.RoPE(k, dimensions: hD, traditional: false, base: ropeBase, scale: 1.0, offset: ropeOffset)

                let (cachedK, cachedV) = cache.update(slot: slot, k: k, v: v)
                let attn = MLXFast.scaledDotProductAttention(
                    queries: q, keys: cachedK, values: cachedV,
                    scale: attnScale, mask: maskMode
                )
                let attnFlat = attn.transposed(0, 2, 1, 3).reshaped(1, t, nH * hD)
                x = x + ly.oProj(attnFlat)

                let r2 = MLXFast.rmsNorm(x, weight: ly.postAttnNorm, eps: eps)
                let gate = ly.gateProj(r2)
                let up = ly.upProj(r2)
                x = x + ly.downProj(silu(gate) * up)
            }
            if !cfg.skipLoopFinalNorm {
                x = MLXFast.rmsNorm(x, weight: finalNorm, eps: eps)
            }
        }
        if cfg.skipLoopFinalNorm {
            x = MLXFast.rmsNorm(x, weight: finalNorm, eps: eps)
        }
        cache.finishStep(tokensAdded: t)
        return x
    }
}
