@testable import Core
import Foundation
import Testing

@Suite struct ThreeMFFiles {
    /// A tetrahedron, 10 mm along each axis, as an STL repeats its corners: three to a triangle.
    static let triangles: [[SIMD3<Float>]] = {
        let o = SIMD3<Float>(0, 0, 0), x = SIMD3<Float>(10, 0, 0), y = SIMD3<Float>(0, 10, 0), z = SIMD3<Float>(0, 0, 10)
        return [[o, y, x], [o, x, z], [o, z, y], [x, y, z]]
    }()

    static func binarySTL(_ triangles: [[SIMD3<Float>]]) -> Data {
        var data = Data("made for a test".utf8)
        data.append(Data(count: 80 - data.count))
        func word(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        word(UInt32(triangles.count))
        for triangle in triangles {
            for _ in 0..<3 { word(0) }
            for corner in triangle { for axis in 0..<3 { word(corner[axis].bitPattern) } }
            data.append(contentsOf: [0, 0])
        }
        return data
    }

    static func textSTL(_ triangles: [[SIMD3<Float>]]) -> Data {
        let facets = triangles.map { triangle in
            "facet normal 0 0 0\n outer loop\n" + triangle.map { "  vertex \($0.x) \($0.y) \($0.z)\n" }.joined() + " endloop\nendfacet\n"
        }
        return Data(("solid part\n" + facets.joined() + "endsolid part\n").utf8)
    }

    /// The files of a stored ZIP, read from its central directory.
    static func unzip(_ archive: Data) throws -> [String: Data] {
        let bytes = [UInt8](archive)
        func short(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func word(_ at: Int) -> Int { short(at) | short(at + 2) << 16 }
        let end = bytes.count - 22
        #expect(word(end) == 0x0605_4b50)
        var entry = word(end + 16)
        var files: [String: Data] = [:]
        for _ in 0..<short(end + 10) {
            #expect(word(entry) == 0x0201_4b50)
            #expect(short(entry + 10) == 0, "stored, not compressed")
            let size = word(entry + 24), nameLength = short(entry + 28), local = word(entry + 42)
            let name = String(decoding: bytes[(entry + 46)..<(entry + 46 + nameLength)], as: UTF8.self)
            #expect(word(local) == 0x0403_4b50)
            let start = local + 30 + short(local + 26) + short(local + 28)
            let data = Data(bytes[start..<(start + size)])
            #expect(UInt32(word(entry + 16)) == Zip.crc32(data))
            files[name] = data
            entry += 46 + nameLength + short(entry + 30) + short(entry + 32)
        }
        return files
    }

    static func model(_ file: Data) throws -> String {
        let files = try unzip(file)
        #expect(Set(files.keys) == ["[Content_Types].xml", "_rels/.rels", "3D/3dmodel.model"])
        return String(decoding: try #require(files["3D/3dmodel.model"]), as: UTF8.self)
    }

    static func count(_ element: String, in model: String) -> Int { model.components(separatedBy: "<\(element) ").count - 1 }

    @Test func eachCornerIsWrittenOnce() throws {
        let model = try Self.model(ThreeMF.file(fromSTL: Self.binarySTL(Self.triangles)))
        #expect(Self.count("vertex", in: model) == 4)
        #expect(Self.count("triangle", in: model) == 4)
        #expect(model.contains("unit=\"millimeter\""))
        #expect(model.contains("<vertex x=\"10.0\" y=\"0.0\" z=\"0.0\"/>"))
        #expect(model.contains("<triangle v1=\"0\" v2=\"1\" v3=\"2\"/>"))
    }

    @Test func aTextSTLMakesTheSameFile() throws {
        #expect(try ThreeMF.file(fromSTL: Self.textSTL(Self.triangles)) == ThreeMF.file(fromSTL: Self.binarySTL(Self.triangles)))
    }

    @Test func aTriangleWithoutAreaIsLeftOut() throws {
        let flat = [SIMD3<Float>(1, 1, 1), SIMD3<Float>(1, 1, 1), SIMD3<Float>(2, 2, 2)]
        let model = try Self.model(ThreeMF.file(fromSTL: Self.binarySTL(Self.triangles + [flat])))
        #expect(Self.count("triangle", in: model) == 4)
    }

    @Test func somethingElseIsRefused() {
        #expect(throws: ThreeMF.NotAMesh.self) { try ThreeMF.file(fromSTL: Data("not a mesh".utf8)) }
        #expect(throws: ThreeMF.NotAMesh.self) { try ThreeMF.file(fromSTL: Self.binarySTL([])) }
        #expect(throws: ThreeMF.NotAMesh.self) { try ThreeMF.file(fromSTL: Self.binarySTL([[SIMD3(.nan, 0, 0), .zero, .one]])) }
    }

    @Test func theChecksumIsTheUsualOne() {
        #expect(Zip.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
    }
}
