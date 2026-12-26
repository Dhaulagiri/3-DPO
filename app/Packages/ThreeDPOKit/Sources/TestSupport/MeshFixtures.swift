import Core
import simd

/// Generated meshes for tests. Tests that need geometry make it here or with the toolkit's own
/// generator; no model from anywhere else belongs in the repository.
public enum MeshFixtures {
    /// A box sitting on the bed, centred in X and Y, as a CAD part: six flat faces in the order
    /// left (−X), right (+X), front (−Y), back (+Y), bottom (−Z), top (+Z), and twelve edges.
    /// - Parameter place: Moves it that far from there.
    public static func box(size: [Double], front: PartSide? = nil, at place: SIMD3<Float> = .zero) -> ViewportMesh {
        mesh(size: size, isCAD: true, front: front, at: place)
    }

    /// The same box as a plain mesh: one face 0 over every triangle, and no edges.
    public static func plainBox(size: [Double]) -> ViewportMesh {
        mesh(size: size, isCAD: false)
    }

    /// The same box in two colours: its top is on the second body, as a lid let into it would be.
    public static func box(size: [Double], bodies: [ViewportMesh.Body]) -> ViewportMesh {
        mesh(size: size, isCAD: true, bodies: bodies)
    }

    /// The toolkit's own meshes of the small designs in several colours that its tests build
    /// (tests/coloured_designs.py): a white block with a red dot let into its top, whose top is face
    /// 8; a cream tag with a black name and an orange rim, whose top is face 69; and a green post with
    /// black eyes and a cream stripe up its front.
    public static let dottedBlock = toolkits("dot")
    public static let nameTag = toolkits("name-tag")
    public static let post = toolkits("post")

    private static func toolkits(_ name: String) -> ViewportMesh {
        // Part of this module, so a missing one is a mistake in the package.
        try! ViewportMesh(contentsOf: Fixtures.folder.appending(components: "meshes", "\(name).pkvm"))
    }

    private static func mesh(size: [Double], isCAD: Bool, bodies: [ViewportMesh.Body] = [], front: PartSide? = nil, at place: SIMD3<Float> = .zero) -> ViewportMesh {
        let half = SIMD3<Float>(Float(size[0]) / 2, Float(size[1]) / 2, Float(size[2]) / 2)
        let centre = place + SIMD3<Float>(0, 0, half.z)
        func unit(_ axis: Int) -> SIMD3<Float> {
            var vector = SIMD3<Float>.zero
            vector[axis] = 1
            return vector
        }

        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        var faces: [ViewportMesh.Face] = []
        for axis in 0..<3 {
            for sign in [Float(-1), 1] {
                // u × v points along the outward normal, so the corners run counter-clockwise
                // seen from outside.
                let (u, v) = sign > 0 ? ((axis + 1) % 3, (axis + 2) % 3) : ((axis + 2) % 3, (axis + 1) % 3)
                let normal = unit(axis) * sign
                let base = UInt32(positions.count)
                for (a, b) in [(Float(-1), Float(-1)), (1, -1), (1, 1), (-1, 1)] {
                    positions.append(centre + (normal + unit(u) * a + unit(v) * b) * half)
                    normals.append(normal)
                }
                indices += [base, base + 1, base + 2, base, base + 2, base + 3]
                faces.append(ViewportMesh.Face(index: faces.count, triStart: faces.count * 2, triCount: 2, type: "plane",
                                               area: Double(4 * half[u] * half[v])))
            }
        }

        var edgePoints: [SIMD3<Float>] = []
        var edges: [ViewportMesh.Edge] = []
        for axis in 0..<3 {
            let (u, v) = ((axis + 1) % 3, (axis + 2) % 3)
            for a in [Float(-1), 1] {
                for b in [Float(-1), 1] {
                    let corner = unit(u) * a + unit(v) * b
                    edges.append(ViewportMesh.Edge(index: edges.count, pointStart: edgePoints.count, pointCount: 2,
                                                   faces: [u * 2 + (a > 0 ? 1 : 0), v * 2 + (b > 0 ? 1 : 0)].sorted()))
                    edgePoints.append(centre + (corner - unit(axis)) * half)
                    edgePoints.append(centre + (corner + unit(axis)) * half)
                }
            }
        }

        if !isCAD {
            faces = [ViewportMesh.Face(index: 0, triStart: 0, triCount: 12, type: "mesh",
                                       area: Double(8 * (half.x * half.y + half.y * half.z + half.x * half.z)))]
            edgePoints = []
            edges = []
        }
        if !bodies.isEmpty {
            for face in faces.indices { faces[face].body = face == faces.count - 1 ? bodies.count - 1 : 0 }
        }
        // The arrays above are consistent by construction, so this cannot throw.
        return try! ViewportMesh(positions: positions, normals: normals, indices: indices, faces: faces,
                                 edgePoints: edgePoints, edges: edges, bodies: bodies, front: front, isCAD: isCAD)
    }
}
