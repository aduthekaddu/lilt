/// Finds the lines that two texts share, in order.
///
/// An exact comparison takes time that grows with the product of both lengths. So a long text is first cut at lines that both have,
/// and only the pieces between them are compared exactly. A piece that is still too long has no line in common with its other side,
/// so no line that stays is ever taken for one that goes and comes back.
enum LineMatch {
    static let largestPiece = 250_000

    static func pairs<Line: Hashable>(_ old: [Line], _ new: [Line], largestPiece: Int = largestPiece) -> [(old: Int, new: Int)] {
        var pairs: [(old: Int, new: Int)] = []
        var pieces = [(old: old.indices, new: new.indices)]
        while var piece = pieces.popLast() {
            // The lines before and after all changes need no comparing.
            while let left = piece.old.first, let right = piece.new.first, old[left] == new[right] {
                pairs.append((left, right))
                piece = (piece.old.dropFirst(), piece.new.dropFirst())
            }
            while let left = piece.old.last, let right = piece.new.last, old[left] == new[right] {
                pairs.append((left, right))
                piece = (piece.old.dropLast(), piece.new.dropLast())
            }
            guard !piece.old.isEmpty, !piece.new.isEmpty else { continue }
            if piece.old.count * piece.new.count <= largestPiece {
                pairs += exact(old[piece.old], new[piece.new])
                continue
            }
            let shared = cuts(old[piece.old], new[piece.new])
            guard !shared.isEmpty else { continue }
            pairs += shared
            var start = (old: piece.old.lowerBound, new: piece.new.lowerBound)
            for cut in shared + [(piece.old.upperBound, piece.new.upperBound)] {
                pieces.append((start.old..<cut.old, start.new..<cut.new))
                start = (cut.old + 1, cut.new + 1)
            }
        }
        return pairs.sorted { $0.old < $1.old }
    }

    private static func exact<Line: Hashable>(_ old: ArraySlice<Line>, _ new: ArraySlice<Line>) -> [(old: Int, new: Int)] {
        var gone = Set<Int>(), came = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): gone.insert(old.startIndex + offset)
            case .insert(let offset, _, _): came.insert(new.startIndex + offset)
            }
        }
        return Array(zip(old.indices.lazy.filter { !gone.contains($0) }, new.indices.lazy.filter { !came.contains($0) }))
    }

    /// Lines to cut at: those that each side has once. Where there are none, the first of one side goes with the first of the other.
    private static func cuts<Line: Hashable>(_ old: ArraySlice<Line>, _ new: ArraySlice<Line>) -> [(old: Int, new: Int)] {
        let left = Dictionary(grouping: old.indices) { old[$0] }, right = Dictionary(grouping: new.indices) { new[$0] }
        let single = left.compactMap { line, places in places.count == 1 && right[line]?.count == 1 ? (old: places[0], new: right[line]![0]) : nil }
        let shared = !single.isEmpty ? single : left.flatMap { line, places in zip(places, right[line] ?? []).map { (old: $0, new: $1) } }
        return inOrder(shared.sorted { $0.old < $1.old })
    }

    /// The longest run of pairs whose new lines are in order too.
    private static func inOrder(_ pairs: [(old: Int, new: Int)]) -> [(old: Int, new: Int)] {
        // `ends[n]` is the pair with the smallest new line that ends a run of n + 1.
        var ends: [Int] = [], before = [Int?](repeating: nil, count: pairs.count)
        for (index, pair) in pairs.enumerated() {
            var (low, high) = (0, ends.count)
            while low < high {
                let middle = (low + high) / 2
                if pairs[ends[middle]].new < pair.new { low = middle + 1 } else { high = middle }
            }
            before[index] = low == 0 ? nil : ends[low - 1]
            if low == ends.count { ends.append(index) } else { ends[low] = index }
        }
        var run: [(old: Int, new: Int)] = [], next = ends.last
        while let index = next {
            run.append(pairs[index])
            next = before[index]
        }
        return run.reversed()
    }
}
