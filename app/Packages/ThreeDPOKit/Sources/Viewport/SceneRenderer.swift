import Core
import CoreGraphics
import Metal
import simd

public enum ViewportError: Error, Equatable {
    /// This Mac, or this process, has no Metal device.
    case noGraphicsDevice
    case outOfMemory
    /// An image side was below 1 or above 16,384 pixels.
    case imageSize
    /// The GPU gave up on a frame.
    case drawingFailed(String)
}

/// Draws a mesh: the bed grid, the faces in one indexed draw split around the highlighted face,
/// and the edges as screen-facing quads. The same code draws the window, the images and the ID
/// buffer, so they cannot disagree.
final class SceneRenderer: Sendable {
    static let colorFormat = MTLPixelFormat.bgra8Unorm_srgb
    static let depthFormat = MTLPixelFormat.depth32Float
    static let sampleCount = 4

    /// Made once: compiling the shaders takes longer than drawing.
    static let shared = Result { try SceneRenderer() }

    let device: MTLDevice
    let queue: MTLCommandQueue
    private let faces, lines, ids, backdrop, outline: MTLRenderPipelineState
    let lightPictures, beads: MTLRenderPipelineState
    let nearest: MTLDepthStencilState
    private let behind, unhidden, always: MTLDepthStencilState
    /// Stands in for the light's pictures of a part that has none. Nothing is ever drawn into it.
    nonisolated(unsafe) private let noPictures: MTLTexture

    /// What to draw and from where. `scale` is pixels per point, which sets the line width.
    struct Shot {
        var camera: OrbitCamera
        var lens: Lens
        var scale: Float
        var theme: ViewportTheme
        var highlight: Int?
        /// The filament colours of the mesh's bodies, where they are not the mesh's own any more.
        var bodyColours: [String?]?
        var showsBed: Bool
        /// The part is being turned, and need not be lit as finely as when it is looked at.
        var isMoving = false
        /// Drawn in place of the part, if the geometry has them.
        var layers: ViewportLayers?
    }

    /// Matches `Uniforms` in the shaders.
    struct Uniforms {
        var view: simd_float4x4
        var projection: simd_float4x4
        var color: SIMD4<Float> = .zero
        var viewport: SIMD2<Float> = .one
        var lineWidth: Float = 1
        var nearPlane: Float
        var roundCaps: Float = 0
        var lights: SIMD4<Float> = .zero
        var lightBounds: SIMD4<Float> = .zero
        /// The middle of the grid and how far it reaches; 0 for lines that do not fade.
        var fade: SIMD4<Float> = .zero
        var hatch: SIMD4<Float> = .zero
        var hatchWidth: Float = 0
        var lightStep: UInt32 = 1
        /// In the ID buffer: what the numbers of this copy's triangles start from.
        var firstTriangle: UInt32 = 0
    }

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw ViewportError.noGraphicsDevice
        }
        let library = try device.makeLibrary(source: viewportShaders + layerShaders, options: nil)
        func pipeline(_ vertex: String, _ fragment: String, format: MTLPixelFormat, samples: Int, blends: Bool = false) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            descriptor.depthAttachmentPixelFormat = Self.depthFormat
            descriptor.rasterSampleCount = samples
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = format
            if blends {
                color.isBlendingEnabled = true
                color.sourceRGBBlendFactor = .sourceAlpha
                color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                // Keep the target opaque, or the window behind shows through the soft line edges.
                color.sourceAlphaBlendFactor = .zero
                color.destinationAlphaBlendFactor = .one
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        func depth(_ compare: MTLCompareFunction, writes: Bool) throws -> MTLDepthStencilState {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = writes
            guard let state = device.makeDepthStencilState(descriptor: descriptor) else { throw ViewportError.outOfMemory }
            return state
        }
        self.device = device
        self.queue = queue
        faces = try pipeline("face_vertex", "face_fragment", format: Self.colorFormat, samples: Self.sampleCount)
        lines = try pipeline("line_vertex", "line_fragment", format: Self.colorFormat, samples: Self.sampleCount, blends: true)
        ids = try pipeline("id_vertex", "id_fragment", format: .r32Uint, samples: 1)
        backdrop = try pipeline("backdrop_vertex", "backdrop_fragment", format: Self.colorFormat, samples: Self.sampleCount)
        outline = try pipeline("outline_vertex", "outline_fragment", format: Self.colorFormat, samples: Self.sampleCount)
        beads = try pipeline("bead_vertex", "bead_fragment", format: Self.colorFormat, samples: Self.sampleCount)
        let light = MTLRenderPipelineDescriptor()
        light.vertexFunction = library.makeFunction(name: "light_vertex")
        light.depthAttachmentPixelFormat = .depth16Unorm
        lightPictures = try device.makeRenderPipelineState(descriptor: light)
        guard let empty = SoftLight.texture(side: 1, count: 1, device: device) else { throw ViewportError.outOfMemory }
        noPictures = empty
        always = try depth(.always, writes: false)
        nearest = try depth(.less, writes: true)
        behind = try depth(.greater, writes: false)
        unhidden = try depth(.lessEqual, writes: false)
    }

    // MARK: drawing

    func encode(_ geometry: MeshGeometry, _ shot: Shot, pixels: SIMD2<Float>, into encoder: MTLRenderCommandEncoder) {
        var uniforms = uniforms(geometry, shot.camera, shot.lens)
        let theme = shot.theme, colours = theme.palette, style = theme.style, lighting = style.lighting
        let edgeWidth = shot.scale * style.lineWidth, box = geometry.whole
        uniforms.viewport = pixels
        uniforms.lights = SIMD4(lighting.head, lighting.lamp, lighting.ambient, geometry.light.pictures == nil ? 0 : lighting.shadow)
        uniforms.lightBounds = SoftLight.bounds(of: geometry.mesh)
        uniforms.lightStep = shot.isMoving ? SoftLight.step(whileMoving: geometry.mesh) : 1

        func set(_ color: SIMD4<Float>) {
            uniforms.color = color
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        }
        func draw(_ segments: MeshGeometry.Lines, color: SIMD4<Float>, depth: MTLDepthStencilState, roundCaps: Bool = false) {
            guard let buffer = segments.buffer else { return }
            uniforms.roundCaps = roundCaps ? 1 : 0
            encoder.setRenderPipelineState(lines)
            encoder.setDepthStencilState(depth)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            set(color)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: segments.count)
        }

        encoder.setCullMode(.none)
        drawBackdrop(theme, pixels: pixels, into: encoder)
        // Metal's default is the other way round, which would light every face from behind.
        encoder.setFrontFacing(.counterClockwise)
        // The grid goes first and leaves no depth, so the part covers it from every side.
        if shot.showsBed {
            uniforms.lineWidth = shot.scale * style.gridWidth
            uniforms.fade = SIMD4(box.centre.x, box.centre.y, box.radius * 0.8, geometry.scene.radius * 0.98)
            draw(geometry.fineGrid, color: colours.grid * SIMD4(1, 1, 1, 0.4), depth: unhidden)
            draw(geometry.grid, color: colours.grid, depth: unhidden)
            uniforms.fade = .zero
        }
        if let layers = shot.layers, let lines = geometry.layers {
            return drawLayers(layers, lines, under: geometry.parts, shot, &uniforms, into: encoder)
        }
        let selected = shot.highlight.flatMap(geometry.mesh.face).map { $0.triStart..<$0.triStart + $0.triCount }
        let isColoured = !geometry.mesh.bodies.isEmpty
        let bodies = (shot.bodyColours ?? geometry.mesh.bodies.map(\.colour)).map { style.body($0) ?? colours.part }
        // A part in one piece takes the one colour given for it, if any.
        let whole = isColoured ? nil : shot.bodyColours?.first.flatMap { style.body($0) }
        func color(of body: Int?) -> SIMD4<Float> { body.flatMap { bodies.indices.contains($0) ? bodies[$0] : nil } ?? whole ?? colours.part }
        var runs: [(Range<Int>, SIMD4<Float>, isSelected: Bool)] = []
        for (triangles, body) in geometry.bodyRuns {
            guard let selected, selected.overlaps(triangles) else {
                runs.append((triangles, color(of: body), false))
                continue
            }
            runs += [(triangles.lowerBound..<selected.lowerBound, color(of: body), false), (selected, colours.highlight, true),
                     (selected.upperBound..<triangles.upperBound, color(of: body), false)]
        }
        // The part and its copies, and the other designs beside them, each a thing to draw.
        struct Thing {
            var mesh: ViewportMesh
            var positions, normals, indices: MTLBuffer
            var edges: MeshGeometry.Lines
            var runs: [(Range<Int>, SIMD4<Float>, isSelected: Bool)]
            var place: SIMD3<Float>
            /// Only the part has the light's pictures of itself, and only it can have a face selected.
            var isPart: Bool
            /// It lies on the part, and is drawn over it without an outline of its own.
            var isMark = false
        }
        var things = geometry.places.map {
            Thing(mesh: geometry.mesh, positions: geometry.positions, normals: geometry.normals, indices: geometry.indices,
                  edges: geometry.edges, runs: runs, place: $0, isPart: true)
        }
        for other in geometry.others {
            let whole = other.colours.first.flatMap { style.body($0) } ?? colours.part
            let plain = other.bodyRuns.map { triangles, body in
                (triangles, body.flatMap { other.colours.indices.contains($0) ? style.body(other.colours[$0]) : nil } ?? (body == nil ? whole : colours.part), isSelected: false)
            }
            things += other.places.map {
                Thing(mesh: other.mesh, positions: other.positions, normals: other.normals, indices: other.indices, edges: other.edges, runs: plain, place: $0, isPart: false, isMark: other.isMark)
            }
        }
        // The farthest first, so that a nearer one covers the lines of those behind it. The faint
        // edges of a part are what is hidden by the part itself, and not by a copy in front of it.
        let view = uniforms.view, shadow = uniforms.lights.w
        func distance(_ thing: Thing) -> Float { simd_distance_squared(thing.mesh.box.centre + thing.place, shot.camera.eye) }
        for thing in things.sorted(by: { $0.isMark == $1.isMark ? distance($0) > distance($1) : !$0.isMark }) {
            uniforms.view = view * Self.moved(by: thing.place)
            uniforms.lights.w = thing.isPart ? shadow : 0
            if style.outline > 0, !thing.isMark {
                uniforms.lineWidth = shot.scale * style.outline
                encoder.setRenderPipelineState(outline)
                encoder.setDepthStencilState(nearest)
                encoder.setCullMode(.front)
                encoder.setVertexBuffer(thing.positions, offset: 0, index: 0)
                encoder.setVertexBuffer(thing.normals, offset: 0, index: 2)
                set(colours.edge)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: thing.mesh.triangleCount * 3, indexType: .uint32,
                                              indexBuffer: thing.indices, indexBufferOffset: 0)
                encoder.setCullMode(.none)
                // At a sharp edge the faces are pushed apart, which leaves a notch in the outline at a
                // corner. A line as wide along the edge fills it, and the faces cover what is inside.
                uniforms.lineWidth *= 2
                draw(thing.edges, color: colours.edge, depth: always, roundCaps: true)
            }
            uniforms.lineWidth = edgeWidth

            encoder.setRenderPipelineState(faces)
            encoder.setFragmentTexture(thing.isPart ? geometry.light.pictures ?? noPictures : noPictures, index: 0)
            encoder.setFragmentBytes(SoftLight.directions(front: thing.mesh.front), length: SoftLight.directions.count * 16, index: 2)
            encoder.setDepthStencilState(nearest)
            encoder.setVertexBuffer(thing.positions, offset: 0, index: 0)
            encoder.setVertexBuffer(thing.normals, offset: 0, index: 2)
            let isColoured = thing.isPart && isColoured
            for (triangles, color, isSelected) in thing.runs where !triangles.isEmpty {
                let mark = style.selection
                uniforms.hatch = isColoured && isSelected ? SIMD4(colours.edge.x, colours.edge.y, colours.edge.z, mark.pitch * shot.scale) : .zero
                uniforms.hatchWidth = mark.hatch * shot.scale
                set(color)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: triangles.count * 3, indexType: .uint32,
                                              indexBuffer: thing.indices, indexBufferOffset: triangles.lowerBound * 12)
            }

            // Round caps on translucent lines would show as dots where segments overlap.
            if !thing.isMark { draw(thing.edges, color: colours.hiddenEdge, depth: behind) }
            draw(thing.edges, color: colours.edge, depth: unhidden, roundCaps: true)
            if isColoured, let highlight = shot.highlight {
                let round = geometry.lines(round: highlight, device: device)
                for (width, color) in [(style.selection.ground, SIMD4<Float>(1, 1, 1, 1)), (style.selection.line, colours.edge)] {
                    uniforms.lineWidth = shot.scale * width
                    draw(round, color: color, depth: unhidden, roundCaps: true)
                }
            }
        }
    }

    private static func moved(by offset: SIMD3<Float>) -> simd_float4x4 {
        var moved = matrix_identity_float4x4
        moved.columns.3 = SIMD4(offset, 1)
        return moved
    }

    /// The view's background, where there is no part as well as behind one.
    func drawBackdrop(_ theme: ViewportTheme, pixels: SIMD2<Float>, into encoder: MTLRenderCommandEncoder) {
        var colours = [theme.palette.background, theme.palette.glow, SIMD4(pixels.x, pixels.y, 0, 0)]
        encoder.setRenderPipelineState(backdrop)
        encoder.setDepthStencilState(always)
        encoder.setFragmentBytes(&colours, length: 48, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func uniforms(_ geometry: MeshGeometry, _ camera: OrbitCamera, _ lens: Lens) -> Uniforms {
        let clipping = camera.clipping(geometry.scene)
        return Uniforms(view: camera.viewMatrix, projection: lens.projection(near: clipping.near, far: clipping.far),
                        nearPlane: clipping.near)
    }

    /// The background alone.
    func emptyImage(_ theme: ViewportTheme, width: Int, height: Int) throws -> CGImage {
        let nothing = try ViewportMesh(positions: [], normals: [], indices: [], faces: [], isCAD: false)
        return try image(MeshGeometry(nothing, device: device), Shot(camera: OrbitCamera(), lens: Lens(width: Float(width), height: Float(height)),
                                                                     scale: 1, theme: theme, highlight: nil, showsBed: false), width: width, height: height)
    }

    // MARK: picking

    /// What is drawn at a pixel: a triangle of the mesh, and how far the copy it is on stands from
    /// the part. What the eye sees on a copy is what it would see on the part from `eye`.
    struct Seen {
        var triangle: Int
        var offset: SIMD3<Float>

        func eye(_ camera: OrbitCamera) -> SIMD3<Float> { camera.eye - offset }
    }

    /// The triangle drawn at the centre of a pixel, or `nil` for the background. `point` is that
    /// centre in clip space. Draws the triangle numbers into a 1 × 1 target that the pixel fills.
    func triangle(at point: SIMD2<Float>, pixels: SIMD2<Float>, _ geometry: MeshGeometry, camera: OrbitCamera, lens: Lens) throws -> Seen? {
        if case .part(let seen) = try whatIs(at: point, pixels: pixels, geometry, camera: camera, lens: lens) { seen } else { nil }
    }

    /// What is drawn at a pixel: the part or a copy of it, or another design on the bed, which is
    /// in the way of what is behind it and is not itself clicked.
    enum Drawn {
        case part(Seen)
        case anotherDesign
    }

    func whatIs(at point: SIMD2<Float>, pixels: SIMD2<Float>, _ geometry: MeshGeometry, camera: OrbitCamera, lens: Lens) throws -> Drawn? {
        guard geometry.mesh.triangleCount > 0 else { return nil }
        var uniforms = uniforms(geometry, camera, lens)
        var zoom = matrix_identity_float4x4
        zoom.columns.0.x = pixels.x
        zoom.columns.1.y = pixels.y
        zoom.columns.3 = SIMD4(-point.x * pixels.x, -point.y * pixels.y, 0, 1)
        uniforms.projection = zoom * uniforms.projection

        let none = UInt32.max
        let target = try texture(.r32Uint, width: 1, height: 1, samples: 1, storage: .shared)
        let pass = try pass(color: target, clear: MTLClearColor(red: Double(none), green: 0, blue: 0, alpha: 0))
        pass.colorAttachments[0].storeAction = .store
        try run(pass) { encoder in
            encoder.setCullMode(.none)
            encoder.setRenderPipelineState(ids)
            encoder.setDepthStencilState(nearest)
            encoder.setVertexBuffer(geometry.positions, offset: 0, index: 0)
            let view = uniforms.view
            for (copy, place) in geometry.places.enumerated() {
                uniforms.view = view * Self.moved(by: place)
                uniforms.firstTriangle = UInt32(copy * geometry.mesh.triangleCount)
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: geometry.mesh.triangleCount * 3, indexType: .uint32,
                                              indexBuffer: geometry.indices, indexBufferOffset: 0)
            }
            // Numbered after every triangle of the part and its copies.
            uniforms.firstTriangle = UInt32(geometry.places.count * geometry.mesh.triangleCount)
            for other in geometry.others where other.mesh.triangleCount > 0 && !other.isMark {
                encoder.setVertexBuffer(other.positions, offset: 0, index: 0)
                for place in other.places {
                    uniforms.view = view * Self.moved(by: place)
                    encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
                    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
                    encoder.drawIndexedPrimitives(type: .triangle, indexCount: other.mesh.triangleCount * 3, indexType: .uint32,
                                                  indexBuffer: other.indices, indexBufferOffset: 0)
                }
            }
        }
        var triangle = none
        target.getBytes(&triangle, bytesPerRow: 4, from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0)
        guard triangle != none else { return nil }
        let (copy, own) = Int(triangle).quotientAndRemainder(dividingBy: geometry.mesh.triangleCount)
        guard geometry.places.indices.contains(copy) else { return .anotherDesign }
        return .part(Seen(triangle: own, offset: geometry.places[copy]))
    }

    // MARK: images

    func image(_ geometry: MeshGeometry, _ shot: Shot, width: Int, height: Int) throws -> CGImage {
        guard (1...16_384).contains(width), (1...16_384).contains(height) else { throw ViewportError.imageSize }
        if geometry.layers == nil { geometry.light.prepare(geometry, renderer: self) }
        // Millions of lines may not fit in the memory a pass has on the GPU itself.
        let storage = geometry.layers == nil ? MTLStorageMode.memoryless : .private
        let resolved = try texture(Self.colorFormat, width: width, height: height, samples: 1, storage: .shared)
        let pass = try pass(
            color: texture(Self.colorFormat, width: width, height: height, samples: Self.sampleCount, storage: storage),
            clear: shot.theme.clearColor)
        pass.colorAttachments[0].resolveTexture = resolved
        pass.colorAttachments[0].storeAction = .multisampleResolve
        try run(pass) { encode(geometry, shot, pixels: SIMD2(Float(width), Float(height)), into: $0) }

        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            let bytes = context.data else { throw ViewportError.outOfMemory }
        resolved.getBytes(bytes, bytesPerRow: context.bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let image = context.makeImage() else { throw ViewportError.outOfMemory }
        return image
    }

    // MARK: passes

    private func texture(_ format: MTLPixelFormat, width: Int, height: Int, samples: Int, storage: MTLStorageMode) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.textureType = samples > 1 ? .type2DMultisample : .type2D
        descriptor.sampleCount = samples
        descriptor.usage = .renderTarget
        descriptor.storageMode = storage
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw ViewportError.outOfMemory }
        return texture
    }

    private func pass(color: MTLTexture, clear: MTLClearColor) throws -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = clear
        pass.depthAttachment.texture = try texture(Self.depthFormat, width: color.width, height: color.height,
                                                   samples: color.sampleCount, storage: color.storageMode == .private ? .private : .memoryless)
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        return pass
    }

    /// Draws a pass and waits for the GPU to finish it.
    private func run(_ pass: MTLRenderPassDescriptor, _ encode: (MTLRenderCommandEncoder) -> Void) throws {
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
            throw ViewportError.outOfMemory
        }
        encode(encoder)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw ViewportError.drawingFailed(error.localizedDescription) }
    }
}
