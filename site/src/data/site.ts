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
    'A Mac app for Bambu Lab printers. Tell Claude or Codex what you need, or start from a picture, then inspect and adjust the design in 3D before sending it to Bambu Connect.',
  heading: 'Describe anything, then print it.',
  introduction:
    '3-DPO is a Mac app for Bambu Lab printers. Tell Claude or Codex what you need, or start from a picture. The app builds the design, lets you inspect and adjust it in 3D, then slices it and opens the file in Bambu Connect. You click Send there.',
};

export const demo = {
  promptLabel: 'Someone asks:',
  prompt: 'A small-parts tray, 4 × 2.5 × 1 in, with three compartments.',
  partsLabel: 'Part',
  viewLabel: '3D view of the part',
  hint: 'Drag to turn it. Click a face to select it.',
  touchHint: 'Drag it sideways to turn it. Tap a face to select it.',
  keys: 'With the view focused: arrow keys turn, + and − zoom, [ and ] step through the faces, Esc clears.',
  caption: 'The app works the same way: turn the part, pick a face, ask for a change.',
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
    'This page can’t run the slicer, so these time and filament figures are still for the starting tray.',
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
      'These figures are for the middle horn length. Change the horns here and the model updates, but the time and filament stay the same.',
    reset: 'Back to the middle horns',
    readOnly:
      'This page offers three horn lengths, built with the same tools as the app. In 3-DPO, you can change the measurements and rebuild the design on your Mac.',
    loading: 'Loading the dinosaur…',
    failed: 'The dinosaur didn’t load.',
    choiceFailed: 'That horn length didn’t load, so the current one stays.',
  },
  bee: {
    prompt:
      'A chubby bumblebee, about 2.4 in tall, sitting upright. Yellow and black stripes, with a cream collar and cream wings.',
    print: beePrint,
    printSource: `From a real slice in three colors of PLA, with no supports: ${yellow}, ${black} and ${cream}. The printer changes filament ${beePrint.changes} times; ${beePrint.wasted}\u00a0g goes to purge waste.`,
    printStale:
      'These figures are for the three-stripe bee. Change the stripe count here and the model updates, but the time and filament stay the same.',
    reset: 'Back to three stripes',
    readOnly:
      'Try two, three or four stripes here. Each version uses the same tools as the app. In 3-DPO, you can change the measurements and rebuild the design on your Mac.',
    loading: 'Loading the bumblebee…',
    failed: 'The bumblebee didn’t load.',
    choiceFailed: 'That number of stripes didn’t load, so the current one stays.',
  },
};

/** Ready-made requests, played back. Their steps are worded as in the app. */
export const requests = {
  heading: 'Ask for a change',
  logLabel: 'The recorded exchange',
  note: 'These little exchanges are recordings; they don’t call an AI. In 3-DPO, your requests go to Claude or Codex on your Mac.',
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
  body: 'Drop a picture on the window or the app’s Dock icon, then say what you want to make from it.',
  drawingLabel: 'The picture',
  drawingAlt: 'A black drawing of a fox’s face',
  partLabel: 'The part',
  partAlt: 'A keychain in the shape of the same fox’s face, raised in orange on a cream plate with a ring hole between the ears',
  caption:
    'This fox drawing became a keychain about 2 in wide, built with the same tools as the app. A real slice for a Bambu Lab P2S took 19 minutes and used 5.3\u00a0g of PLA in two colors.',
  kinds: [
    {
      name: 'A logo or a drawing',
      body: 'The app traces the outline, so the part keeps the shape you drew. Ask for a keychain, a sign, a stamp or a cookie cutter.',
    },
    {
      name: 'A photo of an object',
      body: 'Claude or Codex can use the photo to model a similar object. Measure anything that has to fit; sizes read from a photo are rough.',
    },
    {
      name: 'A sketch with sizes on it',
      body: 'Write the measurements on the drawing, and Claude or Codex can work from them.',
    },
  ],
};

export const steps = {
  heading: 'How it works',
  items: [
    {
      name: 'Describe',
      body: 'Say what the object needs to hold, what it has to fit, and how big it should be. Add a picture if you have one. Claude or Codex writes build123d code, so the design is a Python file you can read and edit.',
    },
    {
      name: 'Adjust',
      body: 'Click a face and ask to change it, or edit a measurement yourself. 3-DPO keeps each version in the design history, so you can go back if the new one isn’t right.',
    },
    {
      name: 'Check',
      body: '3-DPO checks the geometry, then slices the design. You can see the print time and filament use before you send it.',
    },
    {
      name: 'Send',
      body: 'The sliced file opens in Bambu Connect. You check it and click Send there; 3-DPO never starts the print for you.',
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
            'See ',
            releasesPage,
            ' for earlier versions and what changed in each.',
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
                'If you haven’t signed in to Claude Code or Codex yet, sign in with your own account. 3-DPO uses that account.',
              ],
              [
                'The next time you open it, 3-DPO asks whether it should check for updates automatically. You can also choose 3-DPO > Check for Updates… whenever you like.',
              ],
            ],
          },
          {
            heading: 'Make your first design',
            steps: [
              ['Choose File > New.'],
              ['Tell it what you need and include the measurements. Press Return.'],
              [
                'Turn the design to look it over. Click a face to ask for a change, or edit a measurement in the Design tab.',
              ],
              [
                'After each change, check the print time and filament beside the design. When it looks right, click Send to Bambu Connect, then click Send there to start the print.',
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
    'Testing so far has been on a Bambu Lab P2S. Other Bambu Lab printers can be selected in Settings.',
  ],
};

export const moreProjects = 'More side projects';
