import Foundation
import RegentsCore

/// Fast, allocation-light token sampler for `Inkling-2-Mini`'s 200,058-token vocabulary.
/// Implements exact Keskar repetition penalty, temperature scaling, linear-time Top-K
/// candidate extraction, and Top-P nucleus sampling.
public enum InklingSampler {
    public static func sample(
        logits: [Float], recentTokens: [Int], parameters: InferenceParameters,
        randomUnit: () -> Double = { Double.random(in: 0..<1) }
    ) -> Int {
        guard !logits.isEmpty else { return 0 }

        var working = logits
        let repPenalty = Float(parameters.repetitionPenalty)
        if repPenalty > 1.0001 && !recentTokens.isEmpty {
            let window = recentTokens.suffix(64)
            var seen = Set<Int>()
            seen.reserveCapacity(window.count)
            for tok in window where tok >= 0 && tok < working.count && seen.insert(tok).inserted {
                let v = working[tok]
                working[tok] = v > 0 ? (v / repPenalty) : (v * repPenalty)
            }
        }

        if parameters.temperature <= 0.0001 {
            var bestIdx = 0
            var bestVal = -Float.infinity
            for i in working.indices where working[i] > bestVal {
                bestVal = working[i]; bestIdx = i
            }
            return bestIdx
        }

        let effectiveK = parameters.topK > 0 ? min(parameters.topK, working.count) : min(256, working.count)
        let topCandidates = topKCandidates(in: working, k: max(1, effectiveK))
        guard let first = topCandidates.first else { return 0 }
        if topCandidates.count == 1 { return first.index }

        let invTemp = Float(1.0 / max(parameters.temperature, 1e-4))
        let maxScaled = first.value * invTemp

        var probs: [(index: Int, prob: Double)] = []
        probs.reserveCapacity(topCandidates.count)
        var sumExp = 0.0
        for item in topCandidates {
            let e = exp(Double(item.value * invTemp - maxScaled))
            probs.append((item.index, e))
            sumExp += e
        }
        guard sumExp > 0 else { return first.index }

        let topP = min(max(parameters.topP, 0.01), 1.0)
        var cumulative = 0.0
        var nucleus: [(index: Int, prob: Double)] = []
        nucleus.reserveCapacity(probs.count)
        for item in probs {
            let p = item.prob / sumExp
            nucleus.append((item.index, p))
            cumulative += p
            if cumulative >= topP && !nucleus.isEmpty { break }
        }

        let draw = randomUnit() * nucleus.reduce(0.0) { $0 + $1.prob }
        var running = 0.0
        for item in nucleus {
            running += item.prob
            if draw <= running { return item.index }
        }
        return nucleus.last?.index ?? first.index
    }

    private static func topKCandidates(in logits: [Float], k: Int) -> [(index: Int, value: Float)] {
        var top: [(index: Int, value: Float)] = []
        top.reserveCapacity(k + 1)
        var floorVal = -Float.infinity

        for i in logits.indices {
            let v = logits[i]
            if top.count < k {
                insertDescending(&top, (i, v))
                if top.count == k { floorVal = top[k - 1].value }
            } else if v > floorVal {
                top.removeLast()
                insertDescending(&top, (i, v))
                floorVal = top[k - 1].value
            }
        }
        return top
    }

    private static func insertDescending(_ array: inout [(index: Int, value: Float)], _ element: (index: Int, value: Float)) {
        var lo = 0, hi = array.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if array[mid].value >= element.value { lo = mid + 1 } else { hi = mid }
        }
        array.insert(element, at: lo)
    }
}
