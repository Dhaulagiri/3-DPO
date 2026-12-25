import Core
import Metal
import simd

/// How much of the light from each of many directions reaches a part: one small depth picture of
/// the part for each direction. Together they give soft shadows, and darker corners inside the
/// part. The light stands still in the room, so they are made once for a mesh and not for every
/// frame.
final class SoftLight {
    /// How many directions are from the whole sky, and how many from a large lamp at the upper
    /// left; and the sides of the pictures, in pixels. That is 6 MB for a part. On an M-series Mac
    /// 3.4 million triangles take about 56 ms to be made ready and 15 ms a frame at rest;
    /// `scripts/viewport-benchmark.sh` measures the same part while it turns.
    static let sky = 32, lamp = 16, side = 256

    static let directions: [SIMD4<Float>] = {
        let golden = Float.pi * (3 - Float(5).squareRoot())
        // Spread so that each stands for as much light on level ground as any other.
        let sky = (0..<SoftLight.sky).map { i -> SIMD4<Float> in
            let r = ((Float(i) + 0.5) / Float(SoftLight.sky)).squareRoot() * 0.97, a = Float(i) * golden
            return SIMD4(r * cos(a), r * sin(a), (1 - r * r).squareRoot(), 0)
        }
        let to = lampDirection, side = simd_normalize(simd_cross(to, SIMD3(0, 0, 1))), up = simd_cross(side, to)
        let lamp = (0..<SoftLight.lamp).map { i -> SIMD4<Float> in
            let r = ((Float(i) + 0.5) / Float(SoftLight.lamp)).squareRoot() * 0.34, a = Float(i) * golden
            return SIMD4(simd_normalize(to + side * r * cos(a) + up * r * sin(a)), 0)
        }
        return sky + lamp
    }()
    /// The same for a part with its front on that side: the room turns with it, so that no part is
    /// opened from its dark side.
    static func directions(front: PartSide?) -> [SIMD4<Float>] {
        (0..<(front ?? .usualFront).quarterTurns).reduce(directions) { turned, _ in turned.map { SIMD4(-$0.y, $0.x, $0.z, $0.w) } }
    }

    /// From the left and a little behind the viewer of the usual corner view.
    static let lampDirection = simd_normalize(SIMD3<Float>(-0.62, -0.55, 1.15))

    /// Of the directions, one in how many is used for a part that is being turned. Only one with so
    /// many triangles that lighting it takes long is lit more coarsely.
    static func step(whileMoving mesh: ViewportMesh) -> UInt32 { mesh.triangleCount > 500_000 ? 4 : 1 }

    private(set) var pictures: MTLTexture?

    func prepare(_ geometry: MeshGeometry, renderer: SceneRenderer) {
        guard pictures == nil, geometry.mesh.triangleCount > 0,
              let texture = Self.texture(side: Self.side, count: Self.directions.count, device: renderer.device),
              let commands = renderer.queue.makeCommandBuffer() else { return }
        var bounds = Self.bounds(of: geometry.mesh)
        for (slice, direction) in Self.directions(front: geometry.mesh.front).enumerated() {
            let pass = MTLRenderPassDescriptor()
            pass.depthAttachment.texture = texture
            pass.depthAttachment.slice = slice
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.storeAction = .store
            guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
            var direction = direction
            encoder.setRenderPipelineState(renderer.lightPictures)
            encoder.setDepthStencilState(renderer.nearest)
            encoder.setVertexBuffer(geometry.positions, offset: 0, index: 0)
            encoder.setVertexBytes(&bounds, length: 16, index: 1)
            encoder.setVertexBytes(&direction, length: 16, index: 2)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: geometry.mesh.triangleCount * 3, indexType: .uint32,
                                          indexBuffer: geometry.indices, indexBufferOffset: 0)
            encoder.endEncoding()
        }
        commands.commit()
        pictures = texture
    }

    static func texture(side: Int, count: Int, device: MTLDevice) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type2DArray
        descriptor.pixelFormat = .depth16Unorm
        (descriptor.width, descriptor.height, descriptor.arrayLength) = (side, side, count)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        return device.makeTexture(descriptor: descriptor)
    }

    /// The middle of the part, and a radius around it.
    static func bounds(of mesh: ViewportMesh) -> SIMD4<Float> { SIMD4(mesh.box.centre, max(mesh.box.radius * 1.03, 0.01)) }
}
