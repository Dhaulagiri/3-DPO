/**
 * Draws a part with WebGL the way the app draws it with Metal: warm paper lit
 * from the middle, a ruled ground, flat tones with a heavy outline, and edges
 * as quads that face the screen, so that they are clean at any angle. A port of
 * the app's shaders rather than a 3D library, which would weigh many times more
 * than everything else on the page.
 */
import { matrices, type Camera, type Lens } from '../lib/camera.ts';
import { fineStep, grid, type Line } from '../lib/ground.ts';
import type { Solid } from '../lib/solid.ts';

type Colour = [red: number, green: number, blue: number];

/** The app's Workshop look in light. The grid is blended in sRGB here and in
    linear light there, so its strength is not the same number. */
const look = {
  paper: [0.918, 0.89, 0.83],
  glow: [0.972, 0.955, 0.918],
  part: [0.995, 0.965, 0.9],
  edge: [0.15, 0.165, 0.2],
  grid: [0.42, 0.36, 0.26],
  selected: [1, 0.56, 0.16],
} satisfies Record<string, Colour>;
const GRID_STRENGTH = 0.3;
const FINE_GRID_STRENGTH = 0.11;
const GRID_WIDTH = 0.75;
const EDGE_WIDTH = 1.25;
const OUTLINE_WIDTH = 1.6;

const head = `#version 300 es
precision highp float;
uniform mat4 view, projection;
uniform vec2 size;   // pixels
uniform vec3 color;
`;

const partVertex = `${head}
layout(location=0) in vec3 position;
layout(location=1) in vec3 normal;
layout(location=2) in vec2 ends;
uniform float outline;   // pixels to push the back of the part out by
out vec3 place, facing;
flat out vec2 hollow;
void main() {
  place = position; facing = normal; hollow = ends;
  gl_Position = projection * (view * vec4(position, 1));
  vec2 n = (view * vec4(normal, 0)).xy;
  float l = length(n);
  if (outline > 0. && l > 1e-4) gl_Position.xy += n / l * outline * 2. / size * gl_Position.w;
}`;

// The sky's light and a lamp's, each dimmed inside a compartment. The app finds
// that with shadow maps; for an open box it can be worked out. The sky is the
// share of light a rectangle overhead sends to a point (Lambert's formula), and
// the lamp is how much of its broad beam comes in through the opening.
const partFragment = `${head}
in vec3 place, facing;
flat in vec2 hollow;
uniform vec4 opening;   // low y, high y, floor, rim
uniform float outline;
out vec4 result;
vec3 linear(vec3 c) { return mix(pow((c + .055) / 1.055, vec3(2.4)), c / 12.92, step(c, vec3(.04045))); }
vec3 display(vec3 c) { return mix(1.055 * pow(c, vec3(1. / 2.4)) - .055, c * 12.92, step(c, vec3(.0031308))); }
float side(vec3 a, vec3 b, vec3 n) {
  vec3 c = cross(a, b);
  return acos(clamp(dot(a, b), -1., 1.)) * dot(c / max(length(c), 1e-5), n);
}
void main() {
  if (outline > 0.) { result = vec4(color, 1); return; }
  vec3 n = normalize(facing);
  const vec3 lamp = vec3(-.4375, -.3881, .8115);
  vec2 light = vec2(.5 + .5 * n.z, clamp(dot(n, lamp) * 4., 0., 1.));
  if (hollow.y > hollow.x) {
    float up = opening.w - place.z;
    vec3 a = normalize(vec3(hollow.x, opening.x, opening.w) - place + vec3(0, 0, 1e-3));
    vec3 b = normalize(vec3(hollow.y, opening.x, opening.w) - place + vec3(0, 0, 1e-3));
    vec3 c = normalize(vec3(hollow.y, opening.y, opening.w) - place + vec3(0, 0, 1e-3));
    vec3 d = normalize(vec3(hollow.x, opening.y, opening.w) - place + vec3(0, 0, 1e-3));
    light.x = clamp((side(a, b, n) + side(b, c, n) + side(c, d, n) + side(d, a, n)) / 6.2831853, 0., 1.);
    vec2 through = place.xy + lamp.xy / lamp.z * up;
    vec2 soft = vec2(up * .42 + .01);
    vec2 low = vec2(hollow.x, opening.x), high = vec2(hollow.y, opening.y);
    vec2 in_ = clamp((through - low) / soft * .5 + .5, 0., 1.) * clamp((high - through) / soft * .5 + .5, 0., 1.);
    light.y *= in_.x * in_.y;
  }
  light = mix(vec2(1), light, .42);
  float eye = max((view * vec4(n, 0)).z, 0.);
  float amount = .13 * eye * mix(1., light.x, .6) + .34 * max(dot(n, lamp), 0.) * light.y + .72 * light.x * (.75 + .25 * n.z);
  result = vec4(display(min(linear(color) * amount, 1.)), 1);
}`;

const lineVertex = `${head}
layout(location=0) in vec3 from;
layout(location=1) in vec3 to;
uniform float width, near, caps;
out vec3 across;   // pixels from the line, along it, and its length; see below
out vec2 place;
void main() {
  vec3 a = (view * vec4(from, 1)).xyz, b = (view * vec4(to, 1)).xyz;
  gl_Position = vec4(0, 0, 2, 1); across = vec3(0); place = vec2(0);
  // Cut off what is behind the eye, which would turn the line inside out.
  if (a.z > -near && b.z > -near) return;
  if (a.z > -near) a = mix(b, a, (-near - b.z) / (a.z - b.z));
  if (b.z > -near) b = mix(a, b, (-near - a.z) / (b.z - a.z));
  // Pulled towards the eye: the same place on screen, but in front of the
  // surface the line lies on.
  vec4 ca = projection * vec4(a * .998, 1), cb = projection * vec4(b * .998, 1);
  vec2 pa = ca.xy / ca.w * size * .5, pb = cb.xy / cb.w * size * .5;
  float len = length(pb - pa);
  vec2 dir = len > 1e-4 ? (pb - pa) / len : vec2(1, 0);
  vec2 corner = vec2(gl_VertexID >> 1, (gl_VertexID & 1) * 2 - 1);
  float reach = width * .5 + .5, over = (corner.x * 2. - 1.) * reach * caps;
  vec4 c = corner.x < .5 ? ca : cb;
  c.xy += (dir * over + vec2(-dir.y, dir.x) * corner.y * reach) / (size * .5) * c.w;
  gl_Position = c;
  // Times w, and divided by it again for each pixel, to undo the perspective.
  across = vec3(corner.y * reach, corner.x * len + over, len) * c.w;
  place = corner.x < .5 ? from.xy : to.xy;
}`;

const lineFragment = `${head}
in vec3 across;
in vec2 place;
uniform float width, caps, strength;
uniform vec4 fade;   // the grid's middle, and where it starts and ends growing faint
out vec4 result;
void main() {
  vec3 at = across * gl_FragCoord.w;
  float past = max(max(-at.y, at.y - at.z), 0.) * caps;
  float cover = clamp(width * .5 + .5 - length(vec2(at.x, past)), 0., 1.);
  if (fade.w > 0.) cover *= 1. - smoothstep(fade.z, fade.w, length(place - fade.xy));
  result = vec4(color, 1) * (cover * strength);
}`;

const paperVertex = `${head}
void main() { gl_Position = vec4(gl_VertexID == 1 ? 3 : -1, gl_VertexID == 2 ? 3 : -1, .5, 1); }`;
const paperFragment = `${head}
uniform vec3 glow;
out vec4 result;
void main() {
  vec2 at = gl_FragCoord.xy / size;
  float t = smoothstep(0., .95, length((vec2(at.x, 1. - at.y) - vec2(.42, .46)) * vec2(1, 1.15)));
  // Less than a shade of noise keeps the slow change from showing as bands.
  float noise = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(.06711056, .00583715)))) - .5;
  result = vec4(mix(glow, color, t) + noise / 255., 1);
}`;

export type Picture = {
  camera: Camera;
  lens: Lens;
  /** Device pixels to a CSS pixel. */
  scale: number;
  /** The selected face. */
  selected?: string;
  /** Draws each face in its own colour instead of all in one. */
  inColour?: boolean;
};

export type Renderer = {
  show(solid: Solid, gridStep: number): void;
  draw(picture: Picture): void;
};

/** Throws if anything at all is missing; the page then keeps its drawing. */
export function createRenderer(canvas: HTMLCanvasElement): Renderer {
  const gl = canvas.getContext('webgl2', {
    alpha: false,
    antialias: true,
    powerPreference: 'low-power',
  })!;
  if (!gl) throw new Error('No WebGL 2.');

  function program(vertex: string, fragment: string) {
    const made = gl.createProgram();
    for (const [type, source] of [
      [gl.VERTEX_SHADER, vertex],
      [gl.FRAGMENT_SHADER, fragment],
    ] as const) {
      const shader = gl.createShader(type)!;
      gl.shaderSource(shader, source);
      gl.compileShader(shader);
      gl.attachShader(made, shader);
    }
    gl.linkProgram(made);
    if (!gl.getProgramParameter(made, gl.LINK_STATUS))
      throw new Error(gl.getProgramInfoLog(made) ?? 'A shader did not link.');
    const places = new Map<string, WebGLUniformLocation | null>();
    const place = (name: string) => {
      if (!places.has(name)) places.set(name, gl.getUniformLocation(made, name));
      return places.get(name)!;
    };
    return { program: made, place };
  }
  type Program = ReturnType<typeof program>;
  const paper = program(paperVertex, paperFragment);
  const part = program(partVertex, partFragment);
  const lines = program(lineVertex, lineFragment);

  type Shape = { array: WebGLVertexArrayObject; buffers: WebGLBuffer[]; count: number };
  function shape(
    count: number,
    fill: (attribute: (at: number, data: Float32Array, size: number) => WebGLBuffer) => void,
  ): Shape {
    const array = gl.createVertexArray();
    const buffers: WebGLBuffer[] = [];
    gl.bindVertexArray(array);
    fill((at, data, size) => {
      const buffer = gl.createBuffer();
      buffers.push(buffer);
      gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
      gl.bufferData(gl.ARRAY_BUFFER, data, gl.STATIC_DRAW);
      gl.enableVertexAttribArray(at);
      gl.vertexAttribPointer(at, size, gl.FLOAT, false, 0, 0);
      return buffer;
    });
    gl.bindVertexArray(null);
    return { array, buffers, count };
  }
  /** One instance for each piece of line: both of its ends. */
  const segments = (points: Float32Array) =>
    shape(points.length / 6, (attribute) => {
      attribute(0, points, 3);
      gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 24, 0);
      gl.enableVertexAttribArray(1);
      gl.vertexAttribPointer(1, 3, gl.FLOAT, false, 24, 12);
      gl.vertexAttribDivisor(0, 1);
      gl.vertexAttribDivisor(1, 1);
    });
  const flat = (ground: Line[]) => new Float32Array(ground.flat(2));

  let shown:
    | { solid: Solid; reach: number; surface: Shape; edges: Shape; squares: Shape; fine: Shape }
    | undefined;

  function show(solid: Solid, gridStep: number) {
    if (shown) {
      for (const old of [shown.surface, shown.edges, shown.squares, shown.fine]) {
        gl.deleteVertexArray(old.array);
        old.buffers.forEach((buffer) => gl.deleteBuffer(buffer));
      }
    }
    const { positions, normals, edges, hollows, box } = solid;
    const squares = grid(box, gridStep);
    shown = {
      solid,
      reach: Math.hypot(...squares[0][0], ...squares.at(-1)![1]) / Math.SQRT2,
      surface: shape(positions.length / 3, (attribute) => {
        attribute(0, positions, 3);
        attribute(1, normals, 3);
        if (hollows) attribute(2, hollows.ends, 2);
      }),
      edges: segments(edges),
      squares: segments(flat(squares)),
      fine: segments(flat(grid(box, fineStep(gridStep), gridStep))),
    };
  }

  function draw({ camera, lens, scale, selected, inColour }: Picture) {
    if (!shown) return;
    if (gl.isContextLost()) throw new Error('The browser let go of WebGL.');
    const { solid, reach, surface, edges, squares, fine } = shown;
    const width = Math.round(lens.width * scale);
    const height = Math.round(lens.height * scale);
    if (canvas.width !== width || canvas.height !== height)
      [canvas.width, canvas.height] = [width, height];
    gl.viewport(0, 0, width, height);
    gl.clear(gl.DEPTH_BUFFER_BIT);
    const { near, view, projection } = matrices(camera, lens, {
      low: [-reach, -reach, solid.box.low[2]],
      high: [reach, reach, solid.box.high[2]],
    });

    function use({ program, place }: Program, color: Colour) {
      gl.useProgram(program);
      gl.uniform2f(place('size'), width, height);
      gl.uniform3fv(place('color'), color);
      gl.uniformMatrix4fv(place('view'), false, view);
      gl.uniformMatrix4fv(place('projection'), false, projection);
    }
    function drawLines(of: Shape, color: Colour, thick: number, strength = 1, fades = false) {
      use(lines, color);
      gl.uniform1f(lines.place('width'), thick * scale);
      gl.uniform1f(lines.place('near'), near);
      // Round ends on see-through lines would show as dots where they meet.
      gl.uniform1f(lines.place('caps'), strength === 1 ? 1 : 0);
      gl.uniform1f(lines.place('strength'), strength);
      gl.uniform4f(lines.place('fade'), 0, 0, reach * 0.35, fades ? reach * 0.95 : 0);
      gl.bindVertexArray(of.array);
      gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, of.count);
    }

    gl.disable(gl.DEPTH_TEST);
    use(paper, look.paper);
    gl.uniform3fv(paper.place('glow'), look.glow);
    gl.bindVertexArray(null);
    gl.drawArrays(gl.TRIANGLES, 0, 3);

    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    // The grid goes first and leaves no depth, so the part covers it from
    // every side.
    drawLines(fine, look.grid, GRID_WIDTH, FINE_GRID_STRENGTH, true);
    drawLines(squares, look.grid, GRID_WIDTH, GRID_STRENGTH, true);
    // The outline. First along the edges, where the pushed-out back below would
    // leave notches at the corners; the part then covers all but its rim.
    drawLines(edges, look.edge, 2 * OUTLINE_WIDTH);
    gl.disable(gl.BLEND);
    gl.enable(gl.DEPTH_TEST);
    gl.depthFunc(gl.LEQUAL);
    gl.bindVertexArray(surface.array);
    const { y, z } = solid.hollows ?? { y: [0, 0], z: [0, 0] };
    use(part, look.edge);
    gl.uniform4f(part.place('opening'), y[0], y[1], z[0], z[1]);
    // The back of the part, pushed out: what shows of it is an outline.
    gl.uniform1f(part.place('outline'), OUTLINE_WIDTH * scale);
    gl.enable(gl.CULL_FACE);
    gl.cullFace(gl.FRONT);
    gl.drawArrays(gl.TRIANGLES, 0, surface.count);
    gl.cullFace(gl.BACK);
    gl.uniform1f(part.place('outline'), 0);
    for (const face of solid.faces) {
      gl.uniform3fv(
        part.place('color'),
        face.id === selected
          ? look.selected
          : ((inColour && face.color) || look.part),
      );
      gl.drawArrays(gl.TRIANGLES, face.start, face.count);
    }
    gl.disable(gl.CULL_FACE);

    gl.enable(gl.BLEND);
    gl.depthMask(false);
    drawLines(edges, look.edge, EDGE_WIDTH);
    gl.depthMask(true);
    gl.disable(gl.BLEND);
    gl.bindVertexArray(null);
    if (gl.getError() !== gl.NO_ERROR)
      throw new Error('WebGL could not draw the part.');
  }

  return { show, draw };
}
