/**
 * The 3D view of the hero: the camera, and what the mouse, a finger and the
 * keyboard do to it, as in the app. It is loaded on its own, after the page has
 * been drawn, and draws only when something has changed.
 *
 * It never takes the page's scrolling: a plain wheel is left alone, and a
 * finger that moves up or down scrolls the page, while one that moves sideways
 * turns the part.
 */
import {
  cornerView,
  follow,
  frame,
  look,
  openingView,
  orbit,
  projector,
  zoom,
  type Lens,
  type Point,
  type ViewName,
} from '../lib/camera.ts';
import { boxOfPrint, type Layers } from '../lib/layers.ts';
import { drawMarks } from '../lib/marks.ts';
import { pick } from '../lib/pick.ts';
import type { Solid } from '../lib/solid.ts';
import { gridSpacing, type Units } from '../lib/units.ts';
import { createRenderer } from './renderer.ts';

export type View = {
  /** Shows a part. `fits` starts it from its front, or its corner if it has none. */
  show(solid: Solid, units: Units, fits?: boolean): void;
  select(face: string | undefined): void;
  /** Shows a print of the part up to one of its layers, or the part again. */
  showLayers(print: Layers | undefined, layer?: number): void;
  look(view: ViewName): void;
  fit(): void;
  turn(dx: number, dy: number): void;
  zoom(factor: number): void;
};

type Options = {
  canvas: HTMLCanvasElement;
  marks: SVGElement;
  onPick(face: string | undefined): void;
  /** The bracket keys, while layers are shown: so many on, or back. */
  onStep(by: 1 | -1): void;
  /** `true` once a picture is on the canvas, `false` if WebGL lets go of it. */
  onLive(live: boolean): void;
};

export const ZOOM_STEP = 0.8;
export const TURN = 15;
export const TILT = 10;

/** What floats over the edges of the view, and the marks beside the part. */
const margins = (width: number, hasLayers: boolean) =>
  width < 560
    ? { top: 66, right: 60, bottom: 140, left: 24 }
    : { top: 64, right: 72, bottom: hasLayers ? 190 : 136, left: 48 };

export function startView({ canvas, marks, onPick, onStep, onLive }: Options): View {
  let renderer = createRenderer(canvas);
  let lens: Lens = { width: 0, height: 0, top: 0, right: 0, bottom: 0, left: 0 };
  let solid: Solid | undefined;
  let units: Units = 'in';
  let camera = cornerView({ low: [0, 0, 0], high: [1, 1, 1] }, { ...lens, width: 1, height: 1 });
  /** Until the visitor zooms, the part is kept whole when the view's size changes. */
  let isFitted = true;
  let selected: string | undefined;
  let print: Layers | undefined;
  let layer = 0;
  let isOnScreen = false;
  let isLive = false;
  let frameAsked = 0;

  /** All that there is to see: beside a print in colors stands its prime tower. */
  const whole = ({ box }: Solid) => (print ? boxOfPrint(print, box) : box);

  function draw() {
    frameAsked = 0;
    if (!solid || !isOnScreen || lens.width === 0) return;
    try {
      renderer.draw({
        camera,
        lens,
        scale: Math.min(window.devicePixelRatio || 1, 2),
        selected,
        layer,
      });
    } catch {
      setLive(false);
      return;
    }
    marks.setAttribute('viewBox', `0 0 ${lens.width} ${lens.height}`);
    marks.innerHTML = drawMarks(solid.box, camera, projector(camera, lens), units);
    setLive(true);
  }
  function setLive(live: boolean) {
    if (live !== isLive) onLive((isLive = live));
  }
  /** One picture at most for each of the screen's. None while the view is off
      screen; a hidden tab gets no animation frames to begin with. */
  function redraw() {
    if (isOnScreen && !frameAsked) frameAsked = requestAnimationFrame(draw);
  }

  function resize() {
    const { clientWidth: width, clientHeight: height } = canvas;
    if (!width || !height || (width === lens.width && height === lens.height)) return;
    lens = { width, height, ...margins(width, Boolean(print)) };
    if (solid && isFitted) camera = frame(camera, whole(solid), lens);
    redraw();
  }
  new ResizeObserver(resize).observe(canvas);
  // The pixels can change without the size, on a move to another screen.
  addEventListener('resize', redraw);
  new IntersectionObserver((entries) => {
    // After a quick scroll there are several, and the last one is true now.
    isOnScreen = entries.at(-1)!.isIntersecting;
    redraw();
  }).observe(canvas);

  canvas.addEventListener('webglcontextlost', (event) => {
    event.preventDefault(); // Asks for it back.
    setLive(false);
  });
  canvas.addEventListener('webglcontextrestored', () => {
    try {
      renderer = createRenderer(canvas);
      if (solid) renderer.show(solid, gridSpacing[units]);
      renderer.showPrint(print);
      redraw();
    } catch {
      // The drawing is back in its place already.
    }
  });

  const view: View = {
    show(next, nextUnits, fits = false) {
      const isFirst = !solid;
      solid = next;
      units = nextUnits;
      renderer.show(solid, gridSpacing[units]);
      resize();
      if (isFirst || fits) {
        camera = openingView(solid, lens);
        isFitted = true;
      } else if (isFitted) {
        camera = follow(camera, whole(solid), lens);
      } else {
        camera = { ...camera, target: frame(camera, whole(solid), lens).target };
      }
      redraw();
    },
    select(face) {
      selected = face;
      redraw();
    },
    showLayers(next, nextLayer = 0) {
      const isSwitched = Boolean(next) !== Boolean(print);
      print = next;
      layer = nextLayer;
      try {
        renderer.showPrint(print);
      } catch {
        return setLive(false);
      }
      if (isSwitched) {
        lens = { ...lens, ...margins(lens.width, Boolean(print)) };
        if (solid && isFitted) camera = frame(camera, whole(solid), lens);
      }
      redraw();
    },
    look(name) {
      camera = look(camera, name);
      view.fit();
    },
    fit() {
      if (solid) camera = frame(camera, whole(solid), lens);
      isFitted = true;
      redraw();
    },
    turn(dx, dy) {
      camera = orbit(camera, dx, dy);
      redraw();
    },
    zoom(factor) {
      if (solid) camera = zoom(camera, factor, solid.box);
      isFitted = false;
      redraw();
    },
  };

  // Mouse, pen and fingers. Dragging turns; two fingers zoom; a press that
  // hardly moves is a click.
  const pressed = new Map<number, Point>();
  let start: Point | undefined;
  let isDragging = false;

  const apart = () => {
    const [a, b] = [...pressed.values()];
    return Math.hypot(a.x - b.x, a.y - b.y);
  };
  canvas.addEventListener('pointerdown', (event) => {
    if (event.button !== 0 || pressed.size === 2) return;
    canvas.setPointerCapture(event.pointerId);
    pressed.set(event.pointerId, { x: event.clientX, y: event.clientY });
    if (pressed.size === 1) {
      start = { x: event.clientX, y: event.clientY };
      isDragging = false;
    } else isDragging = true;
  });
  canvas.addEventListener('pointermove', (event) => {
    const last = pressed.get(event.pointerId);
    if (!last || !start) return;
    const now = { x: event.clientX, y: event.clientY };
    if (!isDragging) {
      const [dx, dy] = [Math.abs(now.x - start.x), Math.abs(now.y - start.y)];
      const isTouch = event.pointerType === 'touch';
      if (Math.hypot(dx, dy) < (isTouch ? 8 : 3)) return;
      // A finger that sets off up or down is scrolling the page.
      if (isTouch && dy > dx) start = undefined;
      else isDragging = true;
      if (!start) return;
    }
    if (pressed.size === 2) {
      const before = apart();
      pressed.set(event.pointerId, now);
      view.zoom(before / Math.max(apart(), 1));
    } else {
      pressed.set(event.pointerId, now);
      view.turn(now.x - last.x, now.y - last.y);
    }
  });
  canvas.addEventListener('pointerup', (event) => {
    if (!pressed.delete(event.pointerId) || isDragging || !start || !solid || print) return;
    const { left, top } = canvas.getBoundingClientRect();
    const at = { x: event.clientX - left, y: event.clientY - top };
    onPick(pick(solid, camera, lens, at)?.id);
  });
  canvas.addEventListener('pointercancel', (event) => pressed.delete(event.pointerId));

  // A pinch on a trackpad arrives as a wheel with Ctrl held; Safari on a Mac
  // has events of its own for it.
  canvas.addEventListener(
    'wheel',
    (event) => {
      if (!event.ctrlKey) return;
      event.preventDefault();
      view.zoom(Math.exp(Math.min(Math.max(event.deltaY, -20), 20) * 0.01));
    },
    { passive: false },
  );
  let pinched = 1;
  const onGesture = (event: Event) => {
    event.preventDefault();
    if (pressed.size > 0) return; // Fingers on glass have been counted already.
    const { scale } = event as Event & { scale: number };
    if (event.type === 'gesturechange') view.zoom(pinched / scale);
    pinched = scale;
  };
  canvas.addEventListener('gesturestart', onGesture);
  canvas.addEventListener('gesturechange', onGesture);

  function stepFace(by: 1 | -1) {
    if (print) return onStep(by);
    if (!solid) return;
    const { faces } = solid;
    const at = faces.findIndex(({ id }) => id === selected);
    const next = at < 0 ? (by > 0 ? 0 : faces.length - 1) : at + by;
    onPick(faces[(next + faces.length) % faces.length].id);
  }
  const keys: Record<string, () => void> = {
    ArrowLeft: () => view.turn(TURN, 0),
    ArrowRight: () => view.turn(-TURN, 0),
    ArrowUp: () => view.turn(0, TILT),
    ArrowDown: () => view.turn(0, -TILT),
    '+': () => view.zoom(ZOOM_STEP),
    '=': () => view.zoom(ZOOM_STEP),
    '-': () => view.zoom(1 / ZOOM_STEP),
    ']': () => stepFace(1),
    '[': () => stepFace(-1),
  };
  canvas.addEventListener('keydown', (event) => {
    const { ctrlKey, metaKey, altKey, key } = event;
    if (ctrlKey || metaKey || altKey || !(key in keys)) return;
    event.preventDefault();
    keys[key]();
  });

  return view;
}
