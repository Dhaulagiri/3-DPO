/**
 * Copy for 3dpo.brianrunnells.com. What the app does is taken from the README
 * and `docs/`; keep it to things that already work.
 */
/** The site this one belongs to. */
export const home = 'https://brianrunnells.com/';

export const github = {
  text: '3-DPO on GitHub',
  href: 'https://github.com/Dhaulagiri/3-DPO',
};

export const page = {
  name: '3-DPO',
  title: '3-DPO — Brian Runnells',
  description:
    'A Mac app Brian Runnells is building for his 3D printer: describe anything to an AI agent or drop in a picture, adjust it in 3D, and send it to print without opening the slicer.',
  heading: 'Describe anything, then print it.',
  introduction:
    '3-DPO is a Mac app I’m building for my Bambu Lab printer. You describe the thing you need to Claude or Codex, or start from a picture. Then you see it in 3D, adjust it, and send it to the printer without opening the slicer.',
};

export const demo = {
  promptLabel: 'Someone asks:',
  prompt: 'A small-parts tray, 4 × 2.5 × 1 in, with three compartments.',
  partsLabel: 'Part',
  viewLabel: '3D view of the part',
  hint: 'Drag to turn it. Click a face to select it.',
  touchHint: 'Drag it sideways to turn it. Tap a face to select it.',
  keys: 'With the view focused: arrow keys turn, + and − zoom, [ and ] step through the faces, Esc clears.',
  caption: 'The 3D view in the app works the same way.',
  noScript: 'Drawn to scale, from the measurements in the request.',
  noWebGL:
    '3D isn’t available in this browser, so this is a drawing. The sliders still work.',
  /**
   * From one real slice, not an estimate: the starting tray (4 × 2.5 × 1 in;
   * walls, dividers and floor 0.08 in; corner radius 0.16 in) written as a
   * build123d part.py, then `3dpo build` and `3dpo slice` on 24 December 2026.
   * Bambu Lab P2S, 0.4 mm nozzle, "0.20mm Standard", Bambu PLA Basic, no
   * supports. They are true of that tray only: slice again if it changes.
   */
  print: { seconds: 3094, grams: 38.9, metres: 12.83 },
  printSource: 'From a real slice for a Bambu Lab P2S in PLA.',
  printStale:
    'The app would slice the design again here to get a new time and weight. This page can’t do that.',
  reset: 'Back to the starting tray',
};

/**
 * Whether the app can print in several colors. The bumblebee, which is in three
 * colors, its requests and figures, and the line about filaments under "Limits"
 * all follow it.
 */
export const printsInColour: boolean = true;

/**
 * From a real slice, not an estimate: `designs/bumblebee/part.py` as it stands
 * (46.7 × 42.2 × 60 mm, 3 stripes), `3dpo slice` on 24 December 2026. Bambu Lab
 * P2S, 0.4 mm nozzle, "0.20mm Standard", Bambu PLA Basic in every color, no
 * supports, purging into the infill. Slice again if the design changes.
 */
const beePrint = {
  seconds: 5328,
  grams: 37.3,
  metres: 12.32,
  /** What each filament uses, the waste included. */
  filaments: [
    { colour: 'yellow', grams: 19.3 },
    { colour: 'black', grams: 11.1 },
    { colour: 'cream', grams: 7.0 },
  ],
  changes: 23,
  wasted: 18.8,
};
const [yellow, black, cream] = beePrint.filaments.map(
  ({ colour, grams }) => `${grams.toFixed(1)}\u00a0g of ${colour}`,
);

/** What the page says about each toy while it is in the view. */
export const toyCopy = {
  dinosaur: {
    prompt:
      'A chubby little dinosaur with three horns, about 2.7 in long. Nothing pointy, it’s for a kid.',
    /**
     * From a real slice, not an estimate: `designs/horned-dinosaur/part.py` as
     * it stands (43 × 68 × 43.6 mm, horns 12 mm), sliced as the bee was.
     */
    print: { seconds: 2267, grams: 17.9, metres: 5.91 },
    printSource: 'From a real slice in one color of PLA, with no supports.',
    printStale:
      'The app would slice it again here to get a new time and weight. Only the middle horn length was sliced for this page.',
    reset: 'Back to the middle horns',
    readOnly:
      'The horns come in three lengths here, each built with the same tools the app uses. In the app you can change every number below, and the design is rebuilt on your Mac.',
    loading: 'Loading the dinosaur…',
    failed: 'The dinosaur didn’t load.',
    choiceFailed: 'That horn length didn’t load, so the current one stays.',
  },
  bee: {
    prompt:
      'A chubby bumblebee, about 2.4 in tall, sitting upright. Yellow and black stripes, with a cream collar and cream wings.',
    print: beePrint,
    printSource: `From a real slice in three colors of PLA, with no supports: ${yellow}, ${black} and ${cream}. The printer changes filament ${beePrint.changes} times, and ${beePrint.wasted}\u00a0g of the total is wasted on those changes.`,
    printStale:
      'The app would slice it again here to get a new time and weight. Only the bumblebee with three stripes was sliced for this page.',
    reset: 'Back to three stripes',
    readOnly:
      'You can choose two, three or four stripes here, each built with the same tools the app uses. In the app you can change every number below, and the design is rebuilt on your Mac.',
    loading: 'Loading the bumblebee…',
    failed: 'The bumblebee didn’t load.',
    choiceFailed: 'That number of stripes didn’t load, so the current one stays.',
  },
};

/** Ready-made requests, played back. Their steps are worded as in the app. */
export const requests = {
  heading: 'Ask for a change',
  logLabel: 'The recorded exchange',
  note: 'These are recordings, not a live AI. In the app you type your own requests, and they go to Claude or Codex on your Mac.',
  steps: {
    edit: ['Read part.py', 'Edited part.py', 'Built the part and ran the checks'],
    make: ['Wrote part.py', 'Built the part and ran the checks'],
  },
  answers: {
    dividers: (now: string, before: string) =>
      `The dividers are now ${now} thick, up from ${before}. The compartments are slightly narrower to make room.`,
    thickest: 'They’re already at the thickest this page allows.',
    noDividers: 'There’s only one compartment, so there’s nothing to divide.',
    four: 'It has four compartments now, all the same width. The outside size is unchanged.',
    already: (count: number) => `It already has ${count}.`,
    dinosaur: (length: string) =>
      `Here’s a dinosaur with three horns, ${length} long. It lies flat on its belly, so it prints without supports.`,
    horns: (now: string, before: string) =>
      `The two long horns are now ${now}. They were ${before}, and the nose horn changed to match.`,
    bee: (height: string) =>
      `Here’s a bumblebee, ${height} tall, in yellow, black and cream. It sits on a flat base, so it prints without supports.`,
    stripes: (now: number, before: number) =>
      `It has ${now} stripes now. It had ${before}. The body is the same height, so each stripe is ${now > before ? 'narrower' : 'wider'}.`,
    mostStripes: 'That’s the most stripes on this page.',
    fewestStripes: 'That’s the fewest stripes on this page.',
    longest: 'That’s the longest horn length on this page.',
    shortest: 'That’s the shortest horn length on this page.',
    failed: 'That one didn’t load. Try it again in a moment.',
  },
};

type PartName = 'tray' | 'dinosaur' | 'bee';
type Request = { id: string; part: PartName; text: string };

/** Everything on the page that depends on `printsInColour`. */
export const colourCopy = (inColour: boolean) => {
  const parts: [PartName, string][] = [
    ['tray', 'Parts tray'],
    ['dinosaur', 'Dinosaur'],
  ];
  const asks: Request[] = [
    { id: 'dividers', part: 'tray', text: 'Make the dividers thicker' },
    { id: 'compartment', part: 'tray', text: 'Add a fourth compartment' },
    { id: 'dinosaur', part: 'tray', text: 'Can you make a dinosaur? With horns!' },
    { id: 'bigger', part: 'dinosaur', text: 'Give it bigger horns' },
    { id: 'smaller', part: 'dinosaur', text: 'Make the horns shorter' },
  ];
  if (!inColour) return { parts, asks, limit: 'It prints one object in one filament at a time.' };
  return {
    parts: [...parts, ['bee', 'Bumblebee'] as [PartName, string]],
    asks: [
      ...asks,
      { id: 'bee', part: 'tray', text: 'Make a bumblebee in yellow and black' },
      { id: 'more-stripes', part: 'bee', text: 'Add another stripe' },
      { id: 'fewer-stripes', part: 'bee', text: 'Use one less stripe' },
    ] as Request[],
    limit: 'It prints one object at a time, in up to four colors if your printer has an AMS.',
  };
};
export const shown = colourCopy(printsInColour);

/**
 * What can be made from a picture. The figures are from a real slice, not an
 * estimate: `designs/fox-keychain/part.py` as it stands (49.8 × 47.6 × 3.6 mm),
 * `3dpo slice` on 24 December 2026, with the settings the bee was sliced with.
 * It took 1110 seconds. Slice again if the design changes, and draw it again
 * with `site/scripts/draw_keychain.py`.
 */
export const pictures = {
  heading: 'Start from a picture',
  body: 'Drag a picture onto the window or the app’s Dock icon, and say what you want made from it.',
  drawingLabel: 'The picture',
  drawingAlt: 'A black drawing of a fox’s face',
  partLabel: 'The part',
  partAlt: 'A keychain in the shape of the same fox’s face, raised in orange on a cream plate with a ring hole between the ears',
  caption:
    'This keychain is about 2 in wide and was built from the drawing with the same tools the app uses. It takes 19 minutes and 5.3\u00a0g of PLA in two colors, from a real slice for a Bambu Lab P2S.',
  kinds: [
    {
      name: 'A logo or a drawing',
      body: 'The app traces its outline, so the object has the shape you drew. Ask for a keychain, a sign, a stamp or a cookie cutter.',
    },
    {
      name: 'A photo of an object',
      body: 'Claude or Codex uses the photo to model a similar object. Give it the measurements that have to fit, because sizes read from a photo are rough.',
    },
    {
      name: 'A sketch with sizes on it',
      body: 'Write the measurements on a drawing by hand, and Claude or Codex works from those.',
    },
  ],
};

export const steps = {
  heading: 'How it works',
  items: [
    {
      name: 'Describe',
      body: 'Describe the object: what it holds, what it has to fit, and how big it is. You can add a picture. Claude or Codex writes it as build123d code, so each design is a Python file you can read and edit.',
    },
    {
      name: 'Adjust',
      body: 'Click a face and ask for a change to it, or change a measurement yourself. Every version is kept in the design’s history, so you can go back to an earlier one.',
    },
    {
      name: 'Check',
      body: 'The app checks the design and slices it, so you see the print time and how much filament it uses before you print.',
    },
    {
      name: 'Send',
      body: 'The sliced file opens in Bambu Connect, where you click Send. 3-DPO doesn’t start a print by itself.',
    },
  ],
};

/**
 * Whether 3-DPO can be downloaded from the releases page. Switch it on with the
 * first release; the line under the heading and the "Get 3-DPO" section both
 * follow it.
 */
export const released: boolean = true;

/** A sentence, in pieces where part of it is a link. */
export type Text = (string | { text: string; href: string })[];

type Release = {
  /** The line under the page's heading. */
  status: Text;
  notes: Text[];
  guides: { heading: string; steps: Text[] }[];
};

const releasesPage = { text: 'the releases page on GitHub', href: `${github.href}/releases` };
/** The newest release, which GitHub keeps at this address. */
const latestRelease = { text: 'the latest release on GitHub', href: `${github.href}/releases/latest` };

/** The names of menus and buttons are the app's own. Check them when they change. */
export const releaseCopy = (isReleased: boolean): Release =>
  isReleased
    ? {
        status: [{ text: 'Download 3-DPO from GitHub.', href: latestRelease.href }],
        notes: [
          [
            'Earlier versions, and what changed in each, are on ',
            releasesPage,
            '.',
          ],
        ],
        guides: [
          {
            heading: 'Install',
            steps: [
              ['Download the 3-DPO disk image from ', latestRelease, '.'],
              ['Open it and drag 3-DPO into your Applications folder.'],
              [
                'Open 3-DPO. The first time, it checks for Bambu Studio, Bambu Connect and Claude Code or Codex, and shows you where to get any that are missing.',
              ],
              [
                'If you have not signed in to Claude Code or Codex yet, sign in with your own account. 3-DPO uses that account.',
              ],
              [
                'The second time you open it, 3-DPO asks whether to check for updates automatically. You can also choose 3-DPO > Check for Updates… at any time.',
              ],
            ],
          },
          {
            heading: 'Make your first design',
            steps: [
              ['Choose File > New.'],
              ['Describe the object you need, with its measurements, and press Return.'],
              [
                'Turn the design to look at it. Click a face to ask for a change to it, or change a measurement in the Design tab.',
              ],
              [
                'The print time and filament appear beside the design after each change. When they look right, click Send to Bambu Connect, then click Send there to start the print.',
              ],
            ],
          },
        ],
      }
    : {
        status: ['It’s still in development, and there’s nothing to download yet.'],
        notes: [
          [
            'There is no download yet. When there is one, it will be on ',
            { ...releasesPage, text: 'the releases page' },
            ' on GitHub.',
          ],
          ['The source code is ', { text: 'on GitHub', href: github.href }, '.'],
        ],
        guides: [],
      };

export const release = releaseCopy(released);

export const get = { heading: 'Get 3-DPO' };

export const needs = {
  heading: 'What you will need',
  items: [
    'A Mac with Apple silicon, running macOS 27 or later.',
    'A Bambu Lab printer.',
    'Bambu Studio and Bambu Connect, both free from Bambu Lab.',
    'Claude Code or Codex, signed in with your own account.',
  ],
};

export const limits = {
  heading: 'Limits',
  items: [
    shown.limit,
    'I’ve only tested it on a Bambu Lab P2S, which is the printer I have. Other Bambu Lab printers can be chosen in Settings.',
  ],
};

export const moreProjects = 'More of my side projects';
