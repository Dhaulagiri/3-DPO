import Core
import Metal
import simd

/// The sliced print in place of the part: its lines of filament, up to one of its layers.
///
/// While these are shown nothing can be picked and no pins are drawn: they belong to the part.
public struct ViewportLayers: Equatable {
    public var print: PrintLayers
    /// The last layer that is drawn, counting from 0.
    public var layer: Int
    /// What is left out.
    public var hidden: Set<PrintLayers.Kind>
    /// The filaments' colours, `#RRGGBB`, by slot. One without a colour is drawn as a part in one
    /// filament is.
    public var colours: [Int: String]
    /// Asked for with the bracket keys: so many layers on, or back.
    public var onStep: (Int) -> Void

    public init(print: PrintLayers, layer: Int, hidden: Set<PrintLayers.Kind> = [], colours: [Int: String] = [:], onStep: @escaping (Int) -> Void = { _ in }) {
        self.print = print
        self.layer = min(max(layer, 0), print.layers.count - 1)
        self.hidden = hidden
        self.colours = colours
        self.onStep = onStep
    }

    public static func == (a: ViewportLayers, b: ViewportLayers) -> Bool {
        a.print == b.print && a.layer == b.layer && a.hidden == b.hidden && a.colours == b.colours
    }
}

/// The lines of a print on the GPU, which are the file's own bytes.
struct LayerGeometry {
    let print: PrintLayers
    let lines, heights, corners: MTLBuffer
    /// The lines of a large print without its insides, and how many of them there are once each layer
    /// is done: what is drawn of it while it is turned.
    let outside: (lines: MTLBuffer, ends: [Int])?
    static let large = 300_000
    /// How much more there is than the object and its copies: how far the print reaches to each side
    /// of the middle of the object, and its height.
    private let reach: Box

    init(_ print: PrintLayers, device: MTLDevice) throws {
        let heights = print.layers.map { Float($0.z) }
        guard let lines = print.withLineBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }),
              let tops = device.makeBuffer(bytes: heights, length: heights.count * 4),
              let corners = device.makeBuffer(bytes: Self.corners, length: Self.corners.count * 2) else { throw ViewportError.outOfMemory }
        self.print = print
        self.lines = lines
        self.heights = tops
        self.corners = corners
        outside = print.lineCount > Self.large ? Self.outside(of: print, device: device) : nil
        let middle = print.object.centre
        reach = Box(low: SIMD3(print.bounds.low - middle, 0), high: SIMD3(print.bounds.high - middle, heights.max() ?? 0))
    }

    static func outside(of print: PrintLayers, device: MTLDevice) -> (lines: MTLBuffer, ends: [Int])? {
        let size = PrintLayers.bytesPerLine
        return print.withLineBytes { bytes in
            func isOutside(_ line: Int) -> Bool { bytes[line * size + 14] != PrintLayers.Kind.inside.rawValue }
            let count = (0..<print.lineCount).count(where: isOutside)
            guard count > 0, let buffer = device.makeBuffer(length: count * size) else { return nil }
            var next = 0, ends: [Int] = []
            for layer in print.layers {
                for line in layer.start..<layer.start + layer.count where isOutside(line) {
                    buffer.contents().advanced(by: next * size).copyMemory(from: bytes.baseAddress! + line * size, byteCount: size)
                    next += 1
                }
                ends.append(next)
            }
            return (buffer, ends)
        }
    }

    /// Everything that is printed, where the 3D view has it. The slicer puts the object somewhere on
    /// the bed and the design has it around zero: the middle of its walls is the middle of the part
    /// with its copies, which stand on the bed as they do in the view.
    func box(under parts: Box) -> Box {
        let middle = SIMD3(parts.centre.x, parts.centre.y, parts.low.z)
        return Box(low: reach.low + middle, high: reach.high + middle)
    }

    /// From millimetres on the bed to where the 3D view has them.
    func shift(under parts: Box) -> SIMD3<Float> {
        let middle = print.object.centre
        return SIMD3(parts.centre.x - middle.x, parts.centre.y - middle.y, parts.low.z)
    }

    /// A line is seven points: three across it at either end, of the two sides of it that are seen,
    /// and the tip of the nearer end.
    private static let corners: [UInt16] = [0, 3, 1, 1, 3, 4, 1, 4, 2, 2, 4, 5, 6, 0, 1, 6, 1, 2]
}

extension SceneRenderer {
    /// Matches `LayerUniforms` in the shaders.
    private struct LayerUniforms {
        /// From the lines' whole numbers to the view, and how high the bed is.
        var origin: SIMD4<Float>
        var eye: SIMD4<Float>
        /// The hatching over supports.
        var ink: SIMD4<Float>
        /// How far away something is a pixel high for each millimetre of its height.
        var reach: Float
        var unit: Float
        var layer: UInt32
        /// A bit for each kind that is left out.
        var hidden: UInt32
        /// How many layers each one that was kept stands for.
        var every: Float
        /// How bright what is under the last layer is drawn.
        var below: Float
        var hatchPitch: Float
        var hatchWidth: Float
    }

    /// While a large print is turned, or its layers are run through, the insides are drawn only this
    /// many layers down. Deeper ones show through the gaps in the infill, and are back when it rests.
    static let insidesWhileMoving = 25

    /// What is under the layer that is looked at, so that the layer is seen on it.
    private static let below: Float = 0.62

    func drawLayers(_ layers: ViewportLayers, _ geometry: LayerGeometry, under parts: Box, _ shot: Shot, _ uniforms: inout Uniforms, into encoder: MTLRenderCommandEncoder) {
        let print = geometry.print, colours = shot.theme.palette, style = shot.theme.style, mark = style.selection
        let shift = geometry.shift(under: parts), isWhole = layers.layer == print.layers.count - 1
        var own = LayerUniforms(
            origin: SIMD4(print.origin.x + shift.x, print.origin.y + shift.y, shift.z, 0), eye: SIMD4(shot.camera.eye, 1), ink: colours.edge,
            reach: uniforms.viewport.y / (2 * Lens.halfTangent), unit: print.unit, layer: UInt32(layers.layer),
            hidden: layers.hidden.reduce(0) { $0 | 1 << UInt32($1.rawValue) }, every: Float(print.layersEvery), below: isWhole ? 1 : Self.below,
            hatchPitch: mark.pitch * 0.8 * shot.scale, hatchWidth: mark.hatch * 0.8 * shot.scale)
        var filaments = [SIMD4<Float>](repeating: colours.part, count: 65)
        for (slot, colour) in layers.colours where filaments.indices.contains(slot) { filaments[slot] = style.body(colour) ?? colours.part }
        encoder.setRenderPipelineState(beads)
        encoder.setDepthStencilState(nearest)
        encoder.setCullMode(.none)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setVertexBytes(&own, length: MemoryLayout<LayerUniforms>.stride, index: 2)
        encoder.setFragmentBytes(&own, length: MemoryLayout<LayerUniforms>.stride, index: 2)
        encoder.setVertexBuffer(geometry.heights, offset: 0, index: 3)
        encoder.setVertexBytes(&filaments, length: filaments.count * MemoryLayout<SIMD4<Float>>.stride, index: 4)
        encoder.setFragmentBytes(SoftLight.directions(front: nil), length: SoftLight.directions.count * 16, index: 3)
        func draw(_ buffer: MTLBuffer, _ lines: Range<Int>) {
            guard !lines.isEmpty else { return }
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: geometry.corners.length / 2, indexType: .uint16, indexBuffer: geometry.corners,
                                          indexBufferOffset: 0, instanceCount: lines.count, baseVertex: 0, baseInstance: lines.lowerBound)
        }
        // How many of the layers are drawn without their insides.
        let hollow = shot.isMoving ? max(0, layers.layer - Self.insidesWhileMoving) : 0
        if hollow > 0, let outside = geometry.outside {
            draw(outside.lines, 0..<outside.ends[hollow - 1])
            draw(geometry.lines, print.layers[hollow].start..<print.lines(through: layers.layer))
        } else {
            draw(geometry.lines, 0..<print.lines(through: layers.layer))
        }
    }
}

/// After `viewportShaders`, whose uniforms and light they share.
let layerShaders = """
struct Line { ushort4 ends; ushort layer; ushort width; ushort height; uchar kind; uchar filament; };

struct LayerUniforms {
    float4 origin;
    float4 eye;
    float4 ink;
    float reach;
    float unit;
    uint layer;
    uint hidden;
    float every;
    float below;
    float hatchPitch;
    float hatchWidth;
};

struct BeadVertex { float4 position [[position]]; float3 normal; float3 color [[flat]]; float hatched [[flat]]; };

// One instance per line of filament: only the two of its sides that face the eye, with normals as
// if it were round. Lines are in the order they are printed, so drawing fewer is an earlier layer.
vertex BeadVertex bead_vertex(uint id [[vertex_id]], uint number [[instance_id]], const device Line* lines [[buffer(0)]],
                              constant Uniforms& u [[buffer(1)]], constant LayerUniforms& l [[buffer(2)]],
                              const device float* tops [[buffer(3)]], constant float4* filaments [[buffer(4)]]) {
    BeadVertex out;
    Line line = lines[number];
    out.color = linear(filaments[line.filament].rgb) * (line.layer < l.layer / uint(l.every) * uint(l.every) ? l.below : 1);
    out.hatched = line.kind == 3;
    if ((l.hidden >> line.kind) & 1) {
        out.position = float4(0, 0, -1, 1);
        out.normal = 0;
        return out;
    }
    float w = line.width * 0.0005, h = line.height * 0.0005;
    float2 a = l.origin.xy + float2(line.ends.xy) * l.unit, b = l.origin.xy + float2(line.ends.zw) * l.unit;
    float z = l.origin.z + tops[line.layer] - 2 * h / l.every + h;
    float2 along = b - a;
    float size = length(along);
    along = size > 1e-5 ? along / size : float2(1, 0);
    float3 side = float3(along.y, -along.x, 0), up = float3(0, 0, 1);
    float3 to_eye = l.eye.xyz - float3((a + b) * 0.5, z);
    float across = dot(to_eye, side), above = to_eye.z;
    side *= across < 0 ? -1 : 1;
    up *= above < 0 ? -1 : 1;
    // Of the four sides of the diamond it is, the one toward the eye is seen, and one beside that.
    bool over = abs(above) * w > abs(across) * h;
    float3 points[3] = { over ? -side : up, over ? up : side, over ? side : -up };
    float3 n = points[id == 6 ? 1 : id % 3];
    float3 offset = n * (abs(n.z) > 0.5 ? h : w);
    // The nearer end comes to a point, which closes it, and the other goes on a little, so that
    // there is no notch where a line turns.
    bool from_b = dot(to_eye.xy, along) > 0;
    float2 near = from_b ? b : a, far = from_b ? a : b, out_of_near = from_b ? along : -along;
    float2 at = id == 6 ? near + out_of_near * w : id < 3 ? near + out_of_near * w * 0.4 : far - out_of_near * w * 0.6;
    float3 place = float3(at, z) + (id == 6 ? float3(0) : offset);
    // Where a line is less than some pixels high its roundness would only flicker. It is lit as the
    // wall it is in then, or as the surface.
    float seen = 2 * h * l.reach / max(length(to_eye), 1e-3);
    float3 flat_ = line.kind == 0 || line.kind == 3 ? side : line.kind == 1 ? up : normalize(side * abs(across) + up * abs(above));
    out.normal = normalize(mix(flat_, id == 6 ? float3(out_of_near, 0) : n, smoothstep(1.0, 4.0, seen) * 0.85));
    out.position = u.projection * (u.view * float4(place, 1));
    return out;
}
fragment float4 bead_fragment(BeadVertex in [[stage_in]], constant Uniforms& u [[buffer(1)]], constant LayerUniforms& l [[buffer(2)]],
                              constant float4* directions [[buffer(3)]]) {
    float3 n = normalize(in.normal);
    float head = max((u.view * float4(n, 0)).z, 0.0), lamp = max(dot(n, directions[sky_count].xyz), 0.0);
    float3 own = in.color;
    if (in.hatched > 0) {
        float across = abs(fract((in.position.x + in.position.y) / l.hatchPitch) - 0.5) * l.hatchPitch * 0.70710678;
        own = mix(own, linear(l.ink.rgb), clamp(l.hatchWidth * 0.5 + 0.5 - across, 0.0, 1.0) * 0.8);
    }
    return float4(own * (u.lights.x * head + u.lights.y * lamp + u.lights.z * (0.7 + 0.3 * n.z)), 1);
}
"""
