import CoreGraphics
import Foundation
import FramIQCore

public enum SpotFinder {
    /// Small reddish spots on the skin. Moles and scars are not suggested, because they belong to the person.
    public static func suggest(in pixels: PixelGrid, map: FaceMap) -> [RetouchSpot] {
        map.parts.flatMap { part -> [RetouchSpot] in
            guard let skin = GrayGrid(part.skin) else { return [] }
            let w = Double(pixels.width), h = Double(pixels.height), faceHeight = part.height * h
            // On smaller faces noise and spots look the same.
            guard faceHeight >= 200 else { return [] }
            let left = Int(part.area.x * w), top = Int(part.area.y * h), width = part.skin.width, height = part.skin.height
            var red = [Float](repeating: 0, count: width * height), light = red
            for y in 0..<height {
                for x in 0..<width {
                    let c = pixels.color(left + x, top + y)
                    red[y * width + x] = Float((c.r - c.g) / max(c.luminance, 0.05))
                    light[y * width + x] = Float(c.luminance)
                }
            }
            let fine = max(1, Int(faceHeight * 0.004)), coarse = max(4, Int(faceHeight * 0.03))
            let redNear = blurred(red, width, height, radius: fine), redFar = blurred(red, width, height, radius: coarse)
            let lightNear = blurred(light, width, height, radius: fine), lightFar = blurred(light, width, height, radius: coarse)
            func isSkin(_ x: Double, _ y: Double) -> Bool {
                let x = (x - Double(left)) / Double(width), y = (y - Double(top)) / Double(height)
                return (0..<1).contains(x) && (0..<1).contains(y) && skin.value(x: x, y: y) > 0.75
            }
            var marked = (0..<width * height).map { i -> Bool in
                guard skin.value(x: Double(i % width) / Double(width), y: Double(i / width) / Double(height)) > 0.8 else { return false }
                let darker = Double((lightFar[i] - lightNear[i]) / max(lightFar[i], 0.05))
                return redNear[i] - redFar[i] > 0.085 && darker > 0 && darker < 0.22
            }

            var found: [(spot: RetouchSpot, weight: Int)] = []
            for start in marked.indices where marked[start] {
                var area = [start], next = 0
                marked[start] = false
                while next < area.count {
                    let i = area[next], x = i % width, y = i / width
                    next += 1
                    for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < width && ny < height && marked[ny * width + nx] {
                        marked[ny * width + nx] = false
                        area.append(ny * width + nx)
                    }
                }
                let xs = area.map { $0 % width }, ys = area.map { $0 / width }
                let spanX = xs.max()! - xs.min()! + 1, spanY = ys.max()! - ys.min()! + 1, size = Double(max(spanX, spanY)) / faceHeight
                // Round and small. Long shapes are wrinkles, hair or shadows.
                guard size > 0.008, size < 0.05, Double(max(spanX, spanY)) / Double(min(spanX, spanY)) < 1.8, Double(area.count) > Double(spanX * spanY) * 0.45 else { continue }
                let x = Double(left) + Double(xs.reduce(0, +)) / Double(area.count), y = Double(top) + Double(ys.reduce(0, +)) / Double(area.count)
                let radius = Double(max(spanX, spanY)) / 2 * 1.5 + 1
                // Next to eyes, lips, hair and the edge of the face, redness is normal.
                guard (0..<12).allSatisfy({ i in let angle = Double(i) / 12 * 2 * .pi; return isSkin(x + cos(angle) * radius * 2.5, y + sin(angle) * radius * 2.5) }) else { continue }
                if let spot = spot(x: x / w, y: y / h, radius: radius / max(w, h), in: pixels, isAllowed: isSkin) { found.append((spot, area.count)) }
            }
            return found.sorted { $0.weight > $1.weight }.prefix(12).map(\.spot)
        }
    }

    /// Lint, hairs and crumbs on plain clothes. Buttons and prints have company or are larger.
    public static func lint(in pixels: PixelGrid, map: FaceMap) -> [RetouchSpot] {
        guard let clothes = map.clothes.flatMap(GrayGrid.init) else { return [] }
        let width = pixels.width, height = pixels.height, long = Double(max(width, height)), w = Double(width), h = Double(height)
        let light = (0..<width * height).map { Float(pixels.color($0 % width, $0 / width).luminance) }
        let near = max(3, Int(long * 0.005)), mean = blurred(light, width, height, radius: near)
        let spread = blurred(light.indices.map { abs(light[$0] - mean[$0]) }, width, height, radius: near * 3)
        func isCloth(_ x: Double, _ y: Double) -> Bool { (0..<w).contains(x) && (0..<h).contains(y) && clothes.value(x: x / w, y: y / h) > 0.8 }
        var marked = light.indices.map { i in
            let difference = abs(light[i] - mean[i])
            return difference > 0.07 && difference > spread[i] * 5 && isCloth(Double(i % width), Double(i / width))
        }
        var found: [(spot: RetouchSpot, contrast: Double)] = []
        for start in marked.indices where marked[start] {
            var area = [start], next = 0
            marked[start] = false
            while next < area.count, area.count < 2000 {
                let i = area[next], x = i % width, y = i / width
                next += 1
                for dy in -1...1 {
                    for dx in -1...1 where x + dx >= 0 && y + dy >= 0 && x + dx < width && y + dy < height && marked[(y + dy) * width + x + dx] {
                        marked[(y + dy) * width + x + dx] = false
                        area.append((y + dy) * width + x + dx)
                    }
                }
            }
            let xs = area.map { $0 % width }, ys = area.map { $0 / width }, size = Double(max(xs.max()! - xs.min()!, ys.max()! - ys.min()!) + 1)
            guard area.count >= 2, size < long * 0.012 else { continue }
            let x = Double(xs.min()! + xs.max()!) / 2, y = Double(ys.min()! + ys.max()!) / 2, radius = size / 2 + 2
            // Plain cloth all around, otherwise it is part of a seam or a print.
            let ring = (0..<16).map { i in let a = Double(i) / 16 * 2 * .pi; return (x + cos(a) * (radius * 1.6 + 2), y + sin(a) * (radius * 1.6 + 2)) }
            guard ring.allSatisfy({ isCloth($0.0, $0.1) }) else { continue }
            let around = ring.map { Double(light[Int($0.1) * width + Int($0.0)]) }, middle = around.reduce(0, +) / 16
            guard around.max()! - around.min()! < 0.09 else { continue }
            let contrast = area.map { abs(Double(light[$0]) - middle) }.reduce(0, +) / Double(area.count)
            if let spot = spot(x: x / w, y: y / h, radius: radius / long, in: pixels, isAllowed: isCloth) { found.append((spot, contrast)) }
        }
        // Many of the same kind in a small area are a pattern.
        let lonely = found.filter { one in found.count { hypot(($0.spot.x - one.spot.x) * w, ($0.spot.y - one.spot.y) * h) < long * 0.03 } <= 4 }
        return lonely.sorted { $0.contrast > $1.contrast }.prefix(60).map(\.spot)
    }

    /// Finds the best cover for a spot: close by, with the same light around it and without structure of its own.
    public static func spot(x: Double, y: Double, radius: Double, in pixels: PixelGrid, isAllowed: (_ x: Double, _ y: Double) -> Bool = { _, _ in true }) -> RetouchSpot? {
        let w = Double(pixels.width), h = Double(pixels.height), r = max(2, radius * max(w, h)), cx = x * w, cy = y * h
        guard (0...1).contains(x), (0...1).contains(y) else { return nil }
        let ring = (0..<16).map { i in let angle = Double(i) / 16 * 2 * .pi; return (cos(angle), sin(angle)) }
        func sample(_ x: Double, _ y: Double) -> SIMD3<Double> { let c = pixels.color(Int(x), Int(y)); return SIMD3(c.r, c.g, c.b) }
        func edge(_ x: Double, _ y: Double) -> [SIMD3<Double>] { ring.map { sample(x + $0.0 * r * 1.3, y + $0.1 * r * 1.3) } }
        let own = edge(cx, cy)
        var best: (cost: Double, x: Double, y: Double)?
        for distance in [2.6, 3.4, 4.4, 6.0] {
            for i in 0..<16 {
                let angle = Double(i) / 16 * 2 * .pi, px = cx + cos(angle) * r * distance, py = cy + sin(angle) * r * distance
                guard px - r * 1.4 >= 0, py - r * 1.4 >= 0, px + r * 1.4 < w, py + r * 1.4 < h, isAllowed(px, py) else { continue }
                let other = edge(px, py)
                let inside = [0.35, 0.8].flatMap { share in ring.map { sample(px + $0.0 * r * share, py + $0.1 * r * share) } }
                let mean = inside.reduce(SIMD3(), +) / Double(inside.count)
                let mismatch = zip(own, other).reduce(0) { $0 + squared($1.0 - $1.1) } / 16
                let structure = inside.reduce(0) { $0 + squared($1 - mean) } / Double(inside.count)
                let cost = mismatch + structure * 2 + distance * 0.0001
                if cost < best?.cost ?? .infinity { best = (cost, px, py) }
            }
        }
        return best.map { RetouchSpot(x: x, y: y, radius: radius, sourceX: $0.x / w, sourceY: $0.y / h) }
    }

    private static func squared(_ v: SIMD3<Double>) -> Double { (v * v).sum() }
}
