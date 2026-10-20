import CoreVideo
import Foundation

/// Outline of the black island in one captured frame, in capture pixels.
struct IslandBox {
    var minX: Int
    var minY: Int
    var maxX: Int
    var maxY: Int
    var pixelCount: Int
    /// Width of the dark run on the bottom row and a few rows above it; used to estimate the bottom corner radius.
    var bottomWidths: [Int]

    var width: Int { maxX - minX + 1 }
    var height: Int { maxY - minY + 1 }
}

/// Finds the island as the dark region connected to the top edge near a seed column.
/// The island is drawn in pure black, so a low per-channel threshold separates it from
/// the translucent menu bar and from dark (but not black) windows below it.
final class IslandDetector {
    let threshold: UInt8
    let seedX: Int
    private var visited: [UInt8] = []
    private var stack: [Int32] = []
    private var rowMin: [Int] = []
    private var rowMax: [Int] = []

    init(threshold: UInt8, seedX: Int) {
        self.threshold = threshold
        self.seedX = seedX
    }

    func detect(_ buffer: CVPixelBuffer) -> IslandBox? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let raw = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        return detect(base: raw.assumingMemoryBound(to: UInt8.self), width: CVPixelBufferGetWidth(buffer),
                      height: CVPixelBufferGetHeight(buffer), bytesPerRow: CVPixelBufferGetBytesPerRow(buffer))
    }

    func detect(base: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int) -> IslandBox? {
        let limit = threshold

        @inline(__always) func isDark(_ x: Int, _ y: Int) -> Bool {
            let p = base + y * bytesPerRow + x * 4
            return p[0] <= limit && p[1] <= limit && p[2] <= limit
        }

        var seed: (Int, Int)?
        search: for y in 0..<min(3, height) {
            for d in 0..<(width / 2) {
                for x in [seedX - d, seedX + d] where x >= 0 && x < width {
                    if isDark(x, y) { seed = (x, y); break search }
                }
            }
        }
        guard let (sx, sy) = seed else { return nil }

        let count = width * height
        if visited.count != count { visited = [UInt8](repeating: 0, count: count) } else {
            visited.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        }
        if rowMin.count != height {
            rowMin = [Int](repeating: Int.max, count: height)
            rowMax = [Int](repeating: Int.min, count: height)
        } else {
            for i in 0..<height { rowMin[i] = Int.max; rowMax[i] = Int.min }
        }

        var minX = sx, maxX = sx, minY = sy, maxY = sy, pixels = 0
        stack.removeAll(keepingCapacity: true)
        stack.append(Int32(sy * width + sx))
        visited[sy * width + sx] = 1
        while let index = stack.popLast() {
            let i = Int(index)
            let x = i % width, y = i / width
            pixels += 1
            if x < minX { minX = x }
            if x > maxX { maxX = x }
            if y < minY { minY = y }
            if y > maxY { maxY = y }
            if x < rowMin[y] { rowMin[y] = x }
            if x > rowMax[y] { rowMax[y] = x }
            if x > 0, visited[i - 1] == 0, isDark(x - 1, y) { visited[i - 1] = 1; stack.append(Int32(i - 1)) }
            if x + 1 < width, visited[i + 1] == 0, isDark(x + 1, y) { visited[i + 1] = 1; stack.append(Int32(i + 1)) }
            if y > 0, visited[i - width] == 0, isDark(x, y - 1) { visited[i - width] = 1; stack.append(Int32(i - width)) }
            if y + 1 < height, visited[i + width] == 0, isDark(x, y + 1) { visited[i + width] = 1; stack.append(Int32(i + width)) }
        }

        var widths: [Int] = []
        for offset in [0, 1, 2, 4, 8, 12] {
            let row = maxY - offset
            if row >= minY, rowMax[row] >= rowMin[row] { widths.append(rowMax[row] - rowMin[row] + 1) } else { widths.append(0) }
        }
        return IslandBox(minX: minX, minY: minY, maxX: maxX, maxY: maxY, pixelCount: pixels, bottomWidths: widths)
    }
}
