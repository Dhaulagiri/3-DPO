/// Compiled when the renderer is made. Kept as text because a command-line package build does
/// not compile `.metal` files into the module.
let viewportShaders = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float4x4 view;
    float4x4 projection;
    float4 color;
    float2 viewport;   // pixels
    float lineWidth;   // pixels
    float nearPlane;   // millimetres in front of the eye
    float roundCaps;   // 1 for opaque lines, whose joints would otherwise show notches
    float4 lights;         // shares: at the eye, the lamp, from everywhere; how far shadows go
    float4 lightBounds;    // the part's middle and radius, for the pictures the light has of it
    float4 fade;           // the grid's middle, and where it starts and ends growing faint
    float4 hatch;          // the hatching over a face: its colour, and pixels from line to line; 0 for none
    float hatchWidth;      // pixels
    uint lightStep;        // every direction of the light, or every so many while the part turns
    uint firstTriangle;    // the ID buffer's number for the first triangle of this copy
};

static float3 linear(float3 c) { return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045); }

// The ID buffer holds triangles rather than faces, so that a click also yields the point on the
// surface: the triangle under a pixel gives the face, and the plane to intersect.
vertex float4 id_vertex(uint id [[vertex_id]], const device packed_float3* positions [[buffer(0)]], constant Uniforms& u [[buffer(1)]]) {
    return u.projection * (u.view * float4(float3(positions[id]), 1));
}
fragment uint id_fragment(uint triangle [[primitive_id]], constant Uniforms& u [[buffer(1)]]) { return u.firstTriangle + triangle; }

struct LineVertex {
    float4 position [[position]];
    float across [[center_no_perspective]];   // pixels from the line
    float along [[center_no_perspective]];    // pixels from the start of the segment
    float length [[flat]];
    float2 place;   // on the bed, in millimetres
};

// One instance per segment: a quad facing the screen, half a pixel larger all round than the
// line, for the antialiased falloff.
vertex LineVertex line_vertex(uint id [[vertex_id]], uint segment [[instance_id]],
                              const device packed_float3* points [[buffer(0)]], constant Uniforms& u [[buffer(1)]]) {
    LineVertex out;
    float3 a = (u.view * float4(float3(points[2 * segment]), 1)).xyz;
    float3 b = (u.view * float4(float3(points[2 * segment + 1]), 1)).xyz;
    // Cut off what is behind the eye, where dividing by w would turn the line inside out.
    float limit = -u.nearPlane;
    if (a.z > limit && b.z > limit) {
        out.position = float4(0, 0, -1, 1); out.across = 0; out.along = 0; out.length = 0; out.place = 0;
        return out;
    }
    if (a.z > limit) a = mix(b, a, (limit - b.z) / (a.z - b.z));
    if (b.z > limit) b = mix(a, b, (limit - a.z) / (b.z - a.z));
    // Pulled toward the eye: the same place on screen, but in front of the surface it lies on.
    float4 ca = u.projection * float4(a * 0.998, 1), cb = u.projection * float4(b * 0.998, 1);
    float2 half_view = u.viewport * 0.5;
    float2 pa = ca.xy / ca.w * half_view, pb = cb.xy / cb.w * half_view;
    float len = length(pb - pa);
    float2 dir = len > 1e-4 ? (pb - pa) / len : float2(1, 0);
    const float2 corners[6] = { float2(0,-1), float2(0,1), float2(1,1), float2(0,-1), float2(1,1), float2(1,-1) };
    float2 corner = corners[id];
    float reach = u.lineWidth * 0.5 + 0.5;
    float overhang = (corner.x * 2 - 1) * reach * u.roundCaps;
    float4 c = corner.x < 0.5 ? ca : cb;
    c.xy += (dir * overhang + float2(-dir.y, dir.x) * corner.y * reach) / half_view * c.w;
    out.position = c;
    out.place = (corner.x < 0.5 ? float3(points[2 * segment]) : float3(points[2 * segment + 1])).xy;
    out.across = corner.y * reach;
    out.along = corner.x * len + overhang;
    out.length = len;
    return out;
}
fragment float4 line_fragment(LineVertex in [[stage_in]], constant Uniforms& u [[buffer(1)]]) {
    float past = max(max(-in.along, in.along - in.length), 0.0) * u.roundCaps;
    float coverage = clamp(u.lineWidth * 0.5 + 0.5 - length(float2(in.across, past)), 0.0, 1.0);
    float seen = u.fade.w > 0 ? 1 - smoothstep(u.fade.z, u.fade.w, length(in.place - u.fade.xy)) : 1;
    return float4(linear(u.color.rgb), u.color.a * coverage * seen);
}

// MARK: the ground

struct Backdrop { float4 position [[position]]; };
vertex Backdrop backdrop_vertex(uint id [[vertex_id]]) {
    return { float4(id == 1 ? 3 : -1, id == 2 ? 3 : -1, 0.5, 1) };
}
fragment float4 backdrop_fragment(Backdrop in [[stage_in]], constant float4* colours [[buffer(0)]]) {
    float2 at = in.position.xy / colours[2].xy;
    // Widest across, and a little above the middle, as a lamp over a table lights it.
    float t = smoothstep(0.0, 0.95, length((at - float2(0.42, 0.46)) * float2(1.0, 1.15)));
    float3 c = mix(colours[1].rgb, colours[0].rgb, t);
    // Less than a shade of noise, which keeps the slow change from showing as bands.
    float noise = fract(52.9829189 * fract(dot(in.position.xy, float2(0.06711056, 0.00583715)))) - 0.5;
    return float4(linear(c + noise / 255), 1);
}

// Must agree between drawing the light's pictures and reading them.
static float3 seen_by_light(float3 p, float3 to, float4 bounds) {
    float3 side = normalize(abs(to.z) > 0.99 ? cross(to, float3(1, 0, 0)) : cross(to, float3(0, 0, 1)));
    float3 up = cross(side, to), at = (p - bounds.xyz) / bounds.w;
    return float3(dot(at, side), dot(at, up), 0.5 - 0.5 * dot(at, to));
}
vertex float4 light_vertex(uint id [[vertex_id]], const device packed_float3* positions [[buffer(0)]],
                           constant float4& bounds [[buffer(1)]], constant float4& to [[buffer(2)]]) {
    return float4(seen_by_light(float3(positions[id]), to.xyz, bounds), 1);
}

constant uint sky_count = \(SoftLight.sky), lamp_count = \(SoftLight.lamp);
constant float light_side = \(SoftLight.side);
constexpr sampler light_sampler(coord::normalized, filter::linear, address::clamp_to_border, border_color::opaque_white, compare_func::less_equal);

static float light_reaches(float3 p, uint i, float2 aside, float4 bounds, constant float4* directions, depth2d_array<float> pictures) {
    float3 at = seen_by_light(p, directions[i].xyz, bounds);
    return pictures.sample_compare(light_sampler, float2(at.x, -at.y) * 0.5 + 0.5 + aside, i, clamp(at.z - 0.006, 0.0, 1.0));
}
// How much of the sky's light arrives, and how much of the lamp's.
static float2 light_at(float3 p, float3 n, float2 pixel, uint step, float4 bounds, constant float4* directions, depth2d_array<float> pictures) {
    // Off the surface by some pixels of the pictures, or it would shade itself.
    p += n * bounds.w * 5 / light_side;
    // Each pixel of the view reads the pictures a little to one side, another way for each picture:
    // the edges of the many shadows run into one another and do not show as bands.
    float turn = 6.2831853 * fract(52.9829189 * fract(dot(pixel, float2(0.06711056, 0.00583715))));
    float sky = 0, lamp = 0, all = 0, all_lamp = 0;
    for (uint i = 0; i < sky_count + lamp_count; i += step) {
        bool from_sky = i < sky_count;
        (from_sky ? all : all_lamp) += 1;
        float facing = saturate(dot(n, directions[i].xyz) * 4);
        if (facing <= 0) continue;
        float angle = turn + i * 2.3999632;
        float2 aside = float2(cos(angle), sin(angle)) * (0.6 + 1.2 * fract(i * 0.618034)) / light_side;
        (from_sky ? sky : lamp) += facing * light_reaches(p, i, aside, bounds, directions, pictures);
    }
    return float2(sky / all, lamp / all_lamp);
}

// MARK: the part

struct FaceVertex { float4 position [[position]]; float3 normal; float3 place; };

vertex FaceVertex face_vertex(uint id [[vertex_id]], const device packed_float3* positions [[buffer(0)]], constant Uniforms& u [[buffer(1)]],
                              const device packed_float3* normals [[buffer(2)]]) {
    FaceVertex out;
    out.place = float3(positions[id]);
    out.normal = float3(normals[id]);
    out.position = u.projection * (u.view * float4(out.place, 1));
    return out;
}
fragment float4 face_fragment(FaceVertex in [[stage_in]], bool front [[front_facing]], constant Uniforms& u [[buffer(1)]],
                              constant float4* directions [[buffer(2)]], depth2d_array<float> pictures [[texture(0)]]) {
    float3 n = normalize(in.normal);
    if (!front) n = -n;
    float2 light = float2(1);
    if (u.lights.w > 0) light = mix(light, light_at(in.place, n, in.position.xy, u.lightStep, u.lightBounds, directions, pictures), u.lights.w);
    float head = max((u.view * float4(n, 0)).z, 0.0) * mix(1.0, light.x, 0.6);
    float lamp = max(dot(n, directions[sky_count].xyz), 0.0) * light.y;
    // A little more from above than from below.
    float around = light.x * (0.75 + 0.25 * n.z);
    float3 own = linear(u.color.rgb);
    if (u.hatch.w > 0) {
        // Even on the screen, whichever way the face lies. Across the lines a pixel is 1 / sqrt(2) wide.
        float across = abs(fract((in.position.x + in.position.y) / u.hatch.w) - 0.5) * u.hatch.w * 0.70710678;
        own = mix(own, linear(u.hatch.rgb), clamp(u.hatchWidth * 0.5 + 0.5 - across, 0.0, 1.0));
    }
    return float4(own * (u.lights.x * head + u.lights.y * lamp + u.lights.z * around), 1);
}

// The back of the part, pushed out by the width of the line: what shows of it is an outline.
vertex float4 outline_vertex(uint id [[vertex_id]], const device packed_float3* positions [[buffer(0)]], constant Uniforms& u [[buffer(1)]],
                             const device packed_float3* normals [[buffer(2)]]) {
    float4 at = u.projection * (u.view * float4(float3(positions[id]), 1));
    float2 n = (u.view * float4(float3(normals[id]), 0)).xy;
    float size = length(n);
    if (size > 1e-4) at.xy += n / size * u.lineWidth * 2 / u.viewport * at.w;
    return at;
}
fragment float4 outline_fragment(constant Uniforms& u [[buffer(1)]]) { return float4(linear(u.color.rgb), 1); }
"""
