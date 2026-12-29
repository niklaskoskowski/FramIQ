import Foundation
import FramIQCore

/// Fills a hole in a small picture with parts of its surroundings (PatchMatch, several sizes from coarse to fine).
/// The result is not a color but the place each pixel is copied from, so the same fill works at every resolution.
struct PatchFiller {
    typealias Pixel = SIMD4<Float>
    /// Where a pixel comes from, relative to itself. `covers` is false outside the hole and its border.
    struct Field { var width: Int, height: Int; var offsets: [SIMD2<Int32>]; var covers: [Bool] }

    private static let radius = 3
    private struct Level { var width: Int, height: Int; var pixels: [Pixel]; var hole: [Bool]; var blocked: [Bool] }

    /// - Parameters:
    ///   - hole: what has to be filled.
    ///   - blocked: what must not be copied, at least the hole.
    ///   - guide: how the filled picture should look. Then only parts are searched that look like it.
    static func fill(_ pixels: [Pixel], width: Int, height: Int, hole: [Bool], blocked: [Bool], guide: [Pixel]? = nil) -> Field? {
        guard hole.contains(true), width > radius * 2, height > radius * 2 else { return nil }
        var levels = [Level(width: width, height: height, pixels: pixels, hole: hole, blocked: blocked)]
        guard sources(of: levels[0]).count >= 64 else { return nil }
        // Smaller and smaller, until the hole is only a few pixels wide.
        while let last = levels.last, min(last.width, last.height) > 24, depth(of: last) > 1 {
            let next = half(last)
            guard sources(of: next).count >= 64 else { break }
            levels.append(next)
        }
        if let guide {
            var guides = [Level(width: width, height: height, pixels: guide, hole: [Bool](repeating: false, count: hole.count), blocked: blocked)]
            while guides.count < levels.count { guides.append(half(guides[guides.count - 1])) }
            return follow(guides.map(\.pixels), levels)
        }
        // The result depends on the first guess. Several are tried, and the one that fits its surroundings best is kept.
        let attempts = Attempts(), starts = levels
        DispatchQueue.concurrentPerform(iterations: 6) { index in
            // Half of them start from colors at a small size, the others from repetitions of the surroundings, where thin lines are still visible.
            let isGuided = index >= 3, count = isGuided ? min(starts.count, index - 2) : max(1, starts.count - index % 2)
            attempts.add(fill(Array(starts.prefix(count)), isGuided: isGuided, random: Random(seed: UInt64(index + 1))), index)
        }
        return attempts.best
    }

    private final class Attempts: @unchecked Sendable {
        private let lock = NSLock()
        private var found: (field: Field, cost: Float, index: Int)?
        func add(_ result: (field: Field, cost: Float), _ index: Int) {
            lock.withLock { if found.map({ (result.cost, index) < ($0.cost, $0.index) }) ?? true { found = (result.field, result.cost, index) } }
        }
        var best: Field? { lock.withLock { found?.field } }
    }

    private static func follow(_ guides: [[Pixel]], _ levels: [Level]) -> Field {
        var random = Random(seed: 1), field: [Int32] = [], colors: [Pixel] = []
        for index in levels.indices.reversed() {
            var level = levels[index]
            // The guide counts as much as the real surroundings.
            let solver = Solver(level, trustsHole: true)
            colors = level.pixels
            for i in colors.indices where level.hole[i] { colors[i] = guides[index][i] }
            field = index == levels.count - 1 ? solver.targets.map { _ in solver.sources[random.next(solver.sources.count)] } : solver.enlarged(field, from: levels[index + 1], random: &random)
            _ = solver.match(&field, colors: colors, sweeps: index == levels.count - 1 ? 8 : 4, random: &random, isLast: false)
            level.pixels = colors
            if index == 0 {
                // Parts that fit together matter more than an exact copy of the guide.
                for _ in 0..<2 {
                    let voted = solver.vote(field, over: colors, costs: nil)
                    for i in colors.indices where level.hole[i] { colors[i] = (voted[i] + colors[i]) / 2 }
                    _ = solver.match(&field, colors: colors, sweeps: 2, random: &random, isLast: true)
                }
                solver.calm(&field, colors: colors)
            }
        }
        return Solver(levels[0]).result(field)
    }

    private static func fill(_ levels: [Level], isGuided: Bool, random: Random) -> (field: Field, cost: Float) {
        var random = random, field: [Int32] = [], colors: [Pixel] = []
        for index in levels.indices.reversed() {
            let level = levels[index], isCoarsest = index == levels.count - 1
            let solver = Solver(level)
            if isCoarsest, isGuided {
                (field, colors) = solver.guided()
            } else if isCoarsest {
                colors = diffused(level)
                field = solver.targets.map { _ in solver.sources[random.next(solver.sources.count)] }
            } else {
                field = solver.enlarged(field, from: levels[index + 1], random: &random)
                colors = solver.vote(field, over: level.pixels, costs: nil)
            }
            let rounds = isCoarsest ? isGuided ? 4 : 12 : max(2, 6 - (levels.count - 1 - index))
            for round in 0..<rounds {
                let costs = solver.match(&field, colors: colors, sweeps: isCoarsest ? 4 : 2, random: &random, isLast: index == 0 && round == rounds - 1)
                colors = solver.vote(field, over: colors, costs: costs)
            }
        }
        let solver = Solver(levels[0]), cost = solver.misfit(field, colors: colors)
        solver.calm(&field, colors: colors)
        return (solver.result(field), cost)
    }

    /// The same result every time, so a photo looks the same tomorrow and in the export.
    struct Random {
        private var state: UInt64
        init(seed: UInt64) { state = 0x9E37_79B9_7F4A_7C15 &* seed }
        mutating func next(_ limit: Int) -> Int {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Int(state % UInt64(max(limit, 1)))
        }
    }

    // MARK: Sizes

    /// How many pixels the innermost place of the hole is away from its border.
    private static func depth(of level: Level) -> Int { Int(distances(level.hole, level.width, level.height).max() ?? 0) }

    /// Steps to the nearest pixel outside of the area, diagonal steps count as one.
    static func distances(_ area: [Bool], _ width: Int, _ height: Int) -> [Int32] {
        var result = area.map { $0 ? Int32.max / 2 : 0 }
        func relax(_ i: Int, _ x: Int, _ y: Int, _ neighbors: [(Int, Int)]) {
            for (dx, dy) in neighbors where x + dx >= 0 && x + dx < width && y + dy >= 0 && y + dy < height { result[i] = min(result[i], result[(y + dy) * width + x + dx] + 1) }
        }
        for y in 0..<height { for x in 0..<width where result[y * width + x] > 0 { relax(y * width + x, x, y, [(-1, 0), (-1, -1), (0, -1), (1, -1)]) } }
        for y in (0..<height).reversed() { for x in (0..<width).reversed() where result[y * width + x] > 0 { relax(y * width + x, x, y, [(1, 0), (1, 1), (0, 1), (-1, 1)]) } }
        return result
    }

    private static func half(_ level: Level) -> Level {
        let width = (level.width + 1) / 2, height = (level.height + 1) / 2
        var pixels = [Pixel](repeating: .zero, count: width * height), hole = [Bool](repeating: false, count: width * height), blocked = hole
        for y in 0..<height {
            for x in 0..<width {
                var known = Pixel.zero, all = Pixel.zero, knownCount: Float = 0, count: Float = 0
                for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] where x * 2 + dx < level.width && y * 2 + dy < level.height {
                    let i = (y * 2 + dy) * level.width + x * 2 + dx
                    all += level.pixels[i]; count += 1
                    if level.hole[i] { hole[y * width + x] = true } else { known += level.pixels[i]; knownCount += 1 }
                    if level.blocked[i] { blocked[y * width + x] = true }
                }
                pixels[y * width + x] = knownCount > 0 ? known / knownCount : all / count
            }
        }
        return Level(width: width, height: height, pixels: pixels, hole: hole, blocked: blocked)
    }

    /// Centers of patches that are complete and contain nothing blocked.
    private static func sources(of level: Level) -> [Int32] {
        let isFree = clear(level.blocked, level.width, level.height)
        return isFree.indices.filter { isFree[$0] }.map(Int32.init)
    }

    private static func clear(_ blocked: [Bool], _ width: Int, _ height: Int) -> [Bool] {
        let far = distances(blocked.map { !$0 }, width, height)
        return far.indices.map { i in
            let x = i % width, y = i / width
            return x >= radius && y >= radius && x < width - radius && y < height - radius && far[i] > radius
        }
    }

    /// First guess for the hole: the colors around it, spread inwards.
    private static func diffused(_ level: Level) -> [Pixel] {
        var pixels = level.pixels
        let depth = distances(level.hole, level.width, level.height), w = level.width, h = level.height
        let order = level.hole.indices.filter { level.hole[$0] }.sorted { depth[$0] < depth[$1] }
        for i in order {
            var sum = Pixel.zero, count: Float = 0
            for dy in -1...1 {
                for dx in -1...1 {
                    let x = i % w + dx, y = i / w + dy
                    guard x >= 0, y >= 0, x < w, y < h, depth[y * w + x] < depth[i] else { continue }
                    sum += pixels[y * w + x]; count += 1
                }
            }
            if count > 0 { pixels[i] = sum / count }
        }
        return pixels
    }

    // MARK: One size

    private struct Solver {
        let width: Int, height: Int
        let pixels: [Pixel], hole: [Bool]
        let isSource: [Bool]
        let sources: [Int32]
        /// Every pixel whose patch touches the hole, row by row, and its place in that list.
        let targets: [Int32], place: [Int32]
        /// How much a pixel counts in a comparison: known ones fully, guessed ones less the deeper they lie.
        let trust: [Float]
        /// Up to this distance every place is equally welcome. Otherwise large fills would repeat a narrow strip next to the hole.
        let reach: Float, distanceCost: Float

        init(_ level: Level, trustsHole: Bool = false) {
            (width, height, pixels, hole) = (level.width, level.height, level.pixels, level.hole)
            isSource = PatchFiller.clear(level.blocked, level.width, level.height)
            sources = isSource.indices.filter { [isSource] in isSource[$0] }.map(Int32.init)
            let near = PatchFiller.distances(level.hole.map { !$0 }, level.width, level.height)
            targets = near.indices.filter { near[$0] <= Int32(radius) }.map(Int32.init)
            var place = [Int32](repeating: -1, count: near.count)
            for (n, t) in targets.enumerated() { place[Int(t)] = Int32(n) }
            self.place = place
            let depth = PatchFiller.distances(level.hole, level.width, level.height)
            trust = depth.map { trustsHole ? 1 : powf(1.3, -Float($0)) }
            reach = Float(depth.max() ?? 0) * 3 + 6
            distanceCost = 0.05 / Float(level.width + level.height)
        }

        /// Difference between the patch around a target and the one around a source. Stops as soon as it is worse than `limit`.
        @inline(__always)
        private func cost(_ t: Int, _ s: Int, limit: Float, _ colors: UnsafePointer<Pixel>, _ known: UnsafePointer<Pixel>, _ trust: UnsafePointer<Float>) -> Float {
            let tx = t % width, ty = t / width
            let left = max(-radius, -tx), right = min(radius, width - 1 - tx), top = max(-radius, -ty), bottom = min(radius, height - 1 - ty)
            var weight: Float = 0
            for dy in top...bottom { for dx in left...right { weight += trust[t + dy * width + dx] } }
            // Places close by have the same light and belong to the same thing, so farther ones must fit better.
            let far = max(0, Float(abs(s % width - tx) + abs(s / width - ty)) - reach) * distanceCost
            let end = (limit - far) * weight
            var sum: Float = 0
            for dy in top...bottom {
                for dx in left...right {
                    let i = dy * width + dx, d = colors[t + i] - known[s + i]
                    sum += (d * d).sum() * trust[t + i]
                }
                if sum > end { return .infinity }
            }
            return sum / weight + far
        }

        func result(_ field: [Int32]) -> Field {
            var offsets = [SIMD2<Int32>](repeating: .zero, count: width * height), covers = [Bool](repeating: false, count: width * height)
            for (n, target) in targets.enumerated() {
                let t = Int(target), s = Int(field[n])
                offsets[t] = SIMD2(Int32(s % width - t % width), Int32(s / width - t / width))
                covers[t] = true
            }
            return Field(width: width, height: height, offsets: offsets, covers: covers)
        }

        /// How visible the fill is: the average difference between the patches and what they are copied from.
        func misfit(_ field: [Int32], colors: [Pixel]) -> Float {
            let even = [Float](repeating: 1, count: trust.count)
            return colors.withUnsafeBufferPointer { colors in pixels.withUnsafeBufferPointer { known in even.withUnsafeBufferPointer { even in
                field.indices.reduce(Float(0)) { $0 + cost(Int(targets[$1]), Int(field[$1]), limit: .infinity, colors.baseAddress!, known.baseAddress!, even.baseAddress!).squareRoot() }
            } } } / Float(max(field.count, 1))
        }

        /// Improves the sources of all targets: neighbors try each other's sources, then random places closer and closer to the best one.
        func match(_ field: inout [Int32], colors: [Pixel], sweeps: Int, random: inout Random, isLast: Bool) -> [Float] {
            var costs = [Float](repeating: .infinity, count: targets.count)
            colors.withUnsafeBufferPointer { colors in pixels.withUnsafeBufferPointer { known in trust.withUnsafeBufferPointer { trust in field.withUnsafeMutableBufferPointer { field in
                let colors = colors.baseAddress!, known = known.baseAddress!, trust = trust.baseAddress!
                for n in field.indices { costs[n] = cost(Int(targets[n]), Int(field[n]), limit: .infinity, colors, known, trust) }
                for sweep in 0..<sweeps {
                    let isForward = sweep % 2 == 0, step = isForward ? -1 : 1
                    for k in field.indices {
                        let n = isForward ? k : field.count - 1 - k, t = Int(targets[n]), tx = t % width, ty = t / width
                        var best = Int(field[n]), lowest = costs[n]
                        func attempt(_ x: Int, _ y: Int) {
                            guard x >= 0, y >= 0, x < width, y < height else { return }
                            let s = y * width + x
                            guard s != best, isSource[s] else { return }
                            let value = cost(t, s, limit: lowest, colors, known, trust)
                            if value < lowest { (best, lowest) = (s, value) }
                        }
                        if tx + step >= 0, tx + step < width, place[t + step] >= 0 { let s = Int(field[Int(place[t + step])]); attempt(s % width - step, s / width) }
                        if ty + step >= 0, ty + step < height, place[t + step * width] >= 0 { let s = Int(field[Int(place[t + step * width])]); attempt(s % width, s / width - step) }
                        var reach = isLast ? 8 : max(width, height)
                        while reach >= 1 {
                            attempt(best % width + random.next(reach * 2 + 1) - reach, best / width + random.next(reach * 2 + 1) - reach)
                            reach /= 2
                        }
                        (field[n], costs[n]) = (Int32(best), lowest)
                    }
                }
            } } } }
            return costs
        }

        /// First guess that keeps lines and patterns: how far do the surroundings of the hole have to be moved to look like themselves?
        /// The hole is then filled from the border inwards with only those moves.
        func guided() -> (field: [Int32], colors: [Pixel]) {
            let outside = PatchFiller.distances(hole.map { !$0 }, width, height), depth = PatchFiller.distances(hole, width, height)
            let deepest = Int(depth.max() ?? 1), ring = outside.indices.filter { outside[$0] > 0 && outside[$0] <= Int32(max(6, deepest)) }
            let step = max(1, ring.count / 500), samples = stride(from: 0, to: ring.count, by: step).map { ring[$0] }
            let range = min(max(width, height) / 2, max(24, deepest * 5)), least = max(4, deepest / 2)
            var moves: [(x: Int, y: Int, cost: Float)] = []
            for y in -range...range {
                for x in -range...range where max(abs(x), abs(y)) >= least {
                    var sum: Float = 0, count: Float = 0
                    for i in samples {
                        let sx = i % width + x, sy = i / width + y
                        guard sx >= 0, sy >= 0, sx < width, sy < height, !hole[sy * width + sx] else { continue }
                        let d = pixels[i] - pixels[sy * width + sx]
                        sum += min((d * d).sum(), 0.03)
                        count += 1
                    }
                    if count > Float(samples.count) * 0.25 { moves.append((x, y, sum / count)) }
                }
            }
            moves.sort { ($0.cost, $0.y, $0.x) < ($1.cost, $1.y, $1.x) }
            var chosen: [(x: Int, y: Int, cost: Float)] = []
            for move in moves where chosen.count < 60 {
                if !chosen.contains(where: { max(abs($0.x - move.x), abs($0.y - move.y)) <= 2 }) { chosen.append(move) }
            }

            var colors = pixels, isKnown = hole.map { !$0 }, field = targets.map { _ in sources[0] }
            func difference(_ t: Int, _ s: Int) -> Float {
                let tx = t % width, ty = t / width
                var sum: Float = 0, count: Float = 0
                for dy in max(-4, -ty)...min(4, height - 1 - ty) {
                    for dx in max(-4, -tx)...min(4, width - 1 - tx) where isKnown[t + dy * width + dx] {
                        let x = s % width + dx, y = s / width + dy
                        guard x >= 0, y >= 0, x < width, y < height, !hole[y * width + x] else { continue }
                        let d = colors[t + dy * width + dx] - pixels[y * width + x]
                        sum += (d * d).sum(); count += 1
                    }
                }
                return count > 0 ? sum / count : .infinity
            }
            for n in targets.indices.sorted(by: { (depth[Int(targets[$0])], $0) < (depth[Int(targets[$1])], $1) }) {
                let t = Int(targets[n]), tx = t % width, ty = t / width
                var best: Int?, lowest = Float.infinity
                for move in chosen {
                    let x = tx + move.x, y = ty + move.y
                    guard x >= 0, y >= 0, x < width, y < height, isSource[y * width + x] else { continue }
                    let value = difference(t, y * width + x) + move.cost * 0.1
                    if value < lowest { (best, lowest) = (y * width + x, value) }
                }
                let source = best ?? Int(sources[n % sources.count])
                field[n] = Int32(source)
                if hole[t] { colors[t] = pixels[source]; isKnown[t] = true }
            }
            return (field, colors)
        }

        /// New colors for the hole: what all patches over a pixel suggest, the best fitting ones most of all.
        func vote(_ field: [Int32], over colors: [Pixel], costs: [Float]?) -> [Pixel] {
            var result = colors
            let spread = costs.map { costs -> Float in let sorted = costs.sorted(); return max(sorted[sorted.count * 3 / 4], 1e-5) } ?? 1
            for t in targets where hole[Int(t)] {
                let t = Int(t), tx = t % width, ty = t / width
                var sum = Pixel.zero, weight: Float = 0
                for dy in max(-radius, -ty)...min(radius, height - 1 - ty) {
                    for dx in max(-radius, -tx)...min(radius, width - 1 - tx) {
                        let i = dy * width + dx, n = Int(place[t + i])
                        guard n >= 0 else { continue }
                        let w = trust[t + i] * expf(-(costs?[n] ?? 0) / (2 * spread))
                        sum += pixels[Int(field[n]) - i] * w
                        weight += w
                    }
                }
                if weight > 0 { result[t] = sum / weight }
            }
            return result
        }

        func enlarged(_ field: [Int32], from small: Level, random: inout Random) -> [Int32] {
            let old = Solver(small)
            return targets.map { t in
                let x = Int(t) % width, y = Int(t) / width, n = old.place[(y / 2) * small.width + x / 2]
                if n >= 0 {
                    let s = Int(field[Int(n)]), sx = s % small.width * 2 + x % 2, sy = s / small.width * 2 + y % 2
                    // Rounding may lead slightly into the border.
                    for d in [0, -1, 1, -2, 2] {
                        for e in [0, -1, 1, -2, 2] where sx + d >= 0 && sx + d < width && sy + e >= 0 && sy + e < height && isSource[(sy + e) * width + sx + d] { return Int32((sy + e) * width + sx + d) }
                    }
                }
                return sources[random.next(sources.count)]
            }
        }

        /// Joins small islands with their surroundings where that costs next to nothing, so fewer seams remain.
        func calm(_ field: inout [Int32], colors: [Pixel]) {
            for _ in 0..<6 {
                var changes = 0
                for n in field.indices {
                    let t = Int(targets[n]), tx = t % width, ty = t / width
                    func offset(_ i: Int) -> Int { Int(field[Int(place[i])]) - i }
                    var around: [Int] = []
                    for dy in -2...2 {
                        for dx in -2...2 where (dx, dy) != (0, 0) && tx + dx >= 0 && tx + dx < width && ty + dy >= 0 && ty + dy < height {
                            if place[t + dy * width + dx] >= 0 { around.append(offset(t + dy * width + dx)) }
                        }
                    }
                    let own = offset(t)
                    func share(_ o: Int) -> Int { around.reduce(0) { $0 + ($1 == o ? 1 : 0) } }
                    func difference(_ o: Int) -> Float { let d = pixels[t + o] - colors[t]; return (d * d).sum() }
                    var best = own, lowest = difference(own) - 0.0012 * Float(share(own))
                    for o in Set(around).sorted() where o != own && t + o >= 0 && t + o < isSource.count && isSource[t + o] && abs((t + o) % width - tx) < width {
                        let value = difference(o) - 0.0012 * Float(share(o))
                        if value < lowest { (best, lowest) = (o, value) }
                    }
                    if best != own { field[n] = Int32(t + best); changes += 1 }
                }
                if changes == 0 { break }
            }
        }
    }
}
