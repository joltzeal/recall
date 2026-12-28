import Foundation

/// Compare horizontal and vertical strips with a cover beside a split pair.
/// Transposing all ratios lets both orientations use the same sizing rules.
struct CollectionMosaicLayout {
    static let preferredAspect: CGFloat = 1.24
    let aspect: CGFloat
    private let vertical: Bool
    private let split: Bool
    private let weights: [CGFloat]

    init(aspects: [CGFloat], target: CGFloat = Self.preferredAspect) {
        let ratios = aspects.prefix(3).map { $0.isFinite ? min(4, max(0.25, $0)) : 1 }
        var best = Self(weights: ratios, vertical: false, split: false)
        for vertical in [false, true] {
            let weights = vertical ? ratios.map { 1 / $0 } : ratios
            for split in [false, true] where !split || weights.count == 3 {
                let candidate = Self(weights: weights, vertical: vertical, split: split)
                if abs(log(candidate.aspect / target)) < abs(log(best.aspect / target)) {
                    best = candidate
                }
            }
        }
        self = best
    }

    private init(weights: [CGFloat], vertical: Bool, split: Bool) {
        self.vertical = vertical
        self.weights = weights
        self.split = split
        let ratio = split ? weights[0] + 1 / (1 / weights[1] + 1 / weights[2]) : weights.reduce(0, +)
        aspect = weights.isEmpty ? 1 : vertical ? 1 / ratio : ratio
    }

    var cardAspect: CGFloat { min(2, max(0.72, aspect)) }

    func frames(in size: CGSize) -> [CGRect] {
        guard !weights.isEmpty else { return [] }
        let width = vertical ? size.height : size.width
        let height = vertical ? size.width : size.height
        let gap = min(2, min(width, height) / 6)
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            vertical ? CGRect(x: y, y: x, width: h, height: w) : CGRect(x: x, y: y, width: w, height: h)
        }
        if split {
            let side = 1 / (1 / weights[1] + 1 / weights[2])
            let main = (width - gap) * min(0.72, max(0.4, weights[0] / (weights[0] + side)))
            let top = (height - gap) * min(0.7, max(0.3, side / weights[1]))
            let rest = width - main - gap
            return [rect(0, 0, main, height), rect(main + gap, 0, rest, top),
                    rect(main + gap, top + gap, rest, height - top - gap)]
        }
        let usable = width - gap * CGFloat(weights.count - 1)
        let sum = weights.reduce(0, +)
        let shares = weights.map { max(0.22, $0 / sum) }
        let total = shares.reduce(0, +)
        var x: CGFloat = 0
        return shares.map { share in
            let length = usable * share / total
            defer { x += length + gap }
            return rect(x, 0, length, height)
        }
    }
}
