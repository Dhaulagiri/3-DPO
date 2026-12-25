import Foundation

/// A part's shape as a 3MF file, made from its STL.
///
/// 3MF keeps the size in millimetres and each corner once, where an STL repeats it for every
/// triangle that meets there. It holds one object, the whole part, with nothing a slicer would
/// take for settings.
public enum ThreeMF {
    public struct NotAMesh: LocalizedError {
        public var errorDescription: String? { "The part’s shape could not be read, so no 3MF file was made." }
    }

    /// The 3MF file for an STL, binary or text.
    public static func file(fromSTL stl: Data) throws -> Data {
        let corners = try STLCorners.read(stl)
        return Zip.stored([
            ("[Content_Types].xml", Data(contentTypes.utf8)),
            ("_rels/.rels", Data(relationships.utf8)),
            ("3D/3dmodel.model", Data(model(corners).utf8)),
        ])
    }

    private static let contentTypes = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
         <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
         <Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/>
        </Types>
        """

    private static let relationships = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
         <Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>
        </Relationships>
        """

    /// Every corner once, and the triangles by their corners' numbers. A triangle that has lost a
    /// side, two of its corners at one place, is left out: 3MF does not allow it.
    private static func model(_ corners: [SIMD3<Float>]) -> String {
        var number: [SIMD3<Float>: Int] = [:]
        var vertices = ""
        var triangles = ""
        func index(_ corner: SIMD3<Float>) -> Int {
            if let known = number[corner] { return known }
            let next = number.count
            number[corner] = next
            vertices += "     <vertex x=\"\(corner.x)\" y=\"\(corner.y)\" z=\"\(corner.z)\"/>\n"
            return next
        }
        for start in stride(from: 0, to: corners.count, by: 3) {
            let v = (index(corners[start]), index(corners[start + 1]), index(corners[start + 2]))
            guard v.0 != v.1, v.1 != v.2, v.0 != v.2 else { continue }
            triangles += "     <triangle v1=\"\(v.0)\" v2=\"\(v.1)\" v3=\"\(v.2)\"/>\n"
        }
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <model unit="millimeter" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">
             <resources>
              <object id="1" type="model">
               <mesh>
                <vertices>
            \(vertices)    </vertices>
                <triangles>
            \(triangles)    </triangles>
               </mesh>
              </object>
             </resources>
             <build>
              <item objectid="1"/>
             </build>
            </model>

            """
    }
}

/// The corners of an STL's triangles, three for each, in the file's order.
enum STLCorners {
    static func read(_ data: Data) throws -> [SIMD3<Float>] {
        let bytes = [UInt8](data)
        let corners = try binary(bytes) ?? text(bytes)
        guard !corners.isEmpty, corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { throw ThreeMF.NotAMesh() }
        return corners
    }

    /// `nil` when the file is not a binary STL: its size does not match the count of triangles it
    /// gives. A text STL may begin with the same five letters, so these are not looked at.
    private static func binary(_ bytes: [UInt8]) throws -> [SIMD3<Float>]? {
        guard bytes.count >= 84 else { return nil }
        let count = Int(word(bytes, at: 80))
        guard bytes.count == 84 + 50 * count else { return nil }
        var corners: [SIMD3<Float>] = []
        corners.reserveCapacity(3 * count)
        for triangle in 0..<count {
            // Past the normal, which the 3MF does not keep.
            let start = 84 + 50 * triangle + 12
            for corner in 0..<3 {
                let at = start + 12 * corner
                corners.append(SIMD3(float(bytes, at: at), float(bytes, at: at + 4), float(bytes, at: at + 8)))
            }
        }
        return corners
    }

    private static func text(_ bytes: [UInt8]) throws -> [SIMD3<Float>] {
        guard let text = String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .ascii) else { throw ThreeMF.NotAMesh() }
        var corners: [SIMD3<Float>] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: \.isWhitespace)
            guard words.first?.lowercased() == "vertex" else { continue }
            let numbers = words.dropFirst().compactMap { Float($0) }
            guard words.count == 4, numbers.count == 3 else { throw ThreeMF.NotAMesh() }
            corners.append(SIMD3(numbers[0], numbers[1], numbers[2]))
        }
        guard corners.count.isMultiple(of: 3) else { throw ThreeMF.NotAMesh() }
        return corners
    }

    private static func word(_ bytes: [UInt8], at start: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(bytes[start + $1]) << (8 * $1) }
    }

    private static func float(_ bytes: [UInt8], at start: Int) -> Float { Float(bitPattern: word(bytes, at: start)) }
}

/// A ZIP archive whose files are stored as they are, uncompressed: all a 3MF needs, and readable
/// by every program that reads one.
enum Zip {
    static func stored(_ files: [(name: String, data: Data)]) -> Data {
        var archive = Data()
        var directory = Data()
        for file in files {
            let name = Data(file.name.utf8)
            let crc = crc32(file.data)
            let offset = UInt32(archive.count)
            // Version 2.0, no flags, stored, and 1 January 1980 for its time, so the same part
            // always makes the same file.
            let common: [Field] = [.short(20), .short(0), .short(0), .short(0), .short(0x21),
                                   .word(crc), .word(UInt32(file.data.count)), .word(UInt32(file.data.count)),
                                   .short(UInt16(name.count)), .short(0)]
            archive.append(fields([.word(0x0403_4b50)] + common))
            archive.append(name)
            archive.append(file.data)
            directory.append(fields([.word(0x0201_4b50), .short(20)] + common + [.short(0), .short(0), .short(0), .word(0), .word(offset)]))
            directory.append(name)
        }
        let start = UInt32(archive.count)
        archive.append(directory)
        archive.append(fields([.word(0x0605_4b50), .short(0), .short(0), .short(UInt16(files.count)), .short(UInt16(files.count)),
                               .word(UInt32(directory.count)), .word(start), .short(0)]))
        return archive
    }

    private enum Field {
        case short(UInt16), word(UInt32)
    }

    private static func fields(_ list: [Field]) -> Data {
        var data = Data()
        for field in list {
            switch field {
            case .short(let value): withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
            case .word(let value): withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
            }
        }
        return data
    }

    private static let table: [UInt32] = (0..<256).map { n in
        (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }

    static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
    }
}
