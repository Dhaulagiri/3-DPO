import Core
import simd

/// Sliced boxes, layer by layer, without a slicer: outside walls, a wall inside them, infill, and
/// closed layers at the bottom and the top.
public enum LayerFixtures {
    /// - Parameters:
    ///   - copies: Where each box stands on the bed, as `CopyPlacement.offsets` has it.
    ///   - topFrom: From this height up it is in the second filament, with a prime tower behind it.
    ///   - supportsTo: A support this high stands to the right of it.
    public static func box(
        size: [Double], copies: [SIMD2<Float>] = [.zero], topFrom: Double? = nil, supportsTo: Double? = nil,
        layerHeight: Double = 0.2, insideEvery: Int = 1, layersEvery: Int = 1
    ) -> PrintLayers {
        let half = SIMD2(Float(size[0]), Float(size[1])) / 2, bed = SIMD2<Float>(128, 128), width: Float = 0.42
        let count = max(1, Int((size[2] / layerHeight).rounded()))
        var layers: [PrintLayers.Layer] = [], lines: [PrintLayers.Line] = [], filament = 1
        for index in 0..<count {
            let z = Double(index + 1) * layerHeight
            var layer = PrintLayers.Layer(z: (z * 1000).rounded() / 1000)
            func add(_ points: [SIMD2<Float>], _ kind: PrintLayers.Kind) {
                guard index % layersEvery == 0, kind != .inside || index % insideEvery == 0 else { return }
                for (a, b) in zip(points, points.dropFirst()) {
                    lines.append(PrintLayers.Line(from: a, to: b, layer: index, width: width, height: Float(layerHeight) * Float(layersEvery), kind: kind, filament: filament))
                }
            }
            /// Back and forth over a rectangle, along x or y.
            func zigzag(_ centre: SIMD2<Float>, _ half: SIMD2<Float>, every step: Float, alongX: Bool) -> [SIMD2<Float>] {
                let across = alongX ? 1 : 0, along = alongX ? 0 : 1
                var points: [SIMD2<Float>] = [], side: Float = -1
                for at in stride(from: -half[across], through: half[across], by: step) {
                    for end in [side, -side] {
                        var point = centre
                        point[across] += at
                        point[along] += end * half[along]
                        points.append(point)
                    }
                    side = -side
                }
                return points
            }
            func ring(_ centre: SIMD2<Float>, _ half: SIMD2<Float>) -> [SIMD2<Float>] {
                [SIMD2(-1, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, 1), SIMD2(-1, -1)].map { centre + $0 * half }
            }
            if let topFrom, filament == 1, z > topFrom {
                filament = 2
                layer.changes = [2]
            }
            if topFrom != nil {
                add(zigzag(bed + SIMD2(0, half.y + 20), SIMD2(15, 6), every: 1.5, alongX: index.isMultiple(of: 2)), .tower)
            }
            if let supportsTo, z <= supportsTo {
                layer.supports = true
                add(zigzag(bed + SIMD2(half.x + 9, 0), SIMD2(5, min(half.y, 12)), every: 2.5, alongX: false), .support)
            }
            let isClosed = index < 3 || index >= count - 3
            for copy in copies {
                let centre = bed + copy
                add(ring(centre, half - width / 2), .wall)
                add(ring(centre, half - width * 1.5), .inside)
                add(zigzag(centre, half - width * 2, every: isClosed ? width : 4, alongX: index.isMultiple(of: 2)), isClosed ? .surface : .inside)
            }
            layers.append(layer)
        }
        return try! PrintLayers(layers: layers, lines: lines, insideEvery: insideEvery, layersEvery: layersEvery)
    }
}
