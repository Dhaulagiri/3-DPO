# Changes

What changed in each release of the 3-DPO app, newest first.

## 2026.12.27

### New

- You can print several copies of an object at once. Set Copies under Print in the Design tab, or select the 3D view and use Copy and Paste, which adds one more each time. The copies stand side by side on the bed, the print time and filament are for all of them, and the app says how many fit if there is not room for all.
- An imported project sliced with its designer's settings lists the designer's filaments under Colors, where you can give each one another color or another of your filaments. The designer's painted areas, supports and settings stay as they are. For a project in one filament, the swatches above the part change its color too.
- Settings > Agents has an Effort choice for Claude, and takes a model that Claude Code does not list yet, such as Opus 5.6.
- The filament a print takes is shown once, in grams. The Weight figure is now called Filament, and the length in feet or meters is gone.
- When parts have to fit together, such as a lid on its box, you can print a small fit test piece first. Make a Fit Test Piece, under Print, tries the fit at five clearances, each numbered with raised dots. Pick the one that fits, and the design is set to it.
- A design made from a downloaded model can be printed in several colors. Ask Claude to color a piece of it, such as the eyes, and the 3D view, the color swatches and the print all show that piece in its own color.
- Once a design is sliced, you can look at the print layer by layer before you send it. Press Layers under the 3D view and drag the slider to see the print built up to any layer, in its filament colors, with its supports and prime tower. The app says how high each layer is and what changes there, such as the filament.
- You can note how a print came out. Once you have sent a design to Bambu Connect, its Design tab has a place under Print for a note such as "lid too tight", and an It Came Out Well button. Claude and Codex take your notes into account when they design for the same printer and nozzle, and say when a note changed what they did. Settings > Notes lists them all, to change or delete. They are kept on your Mac and not in your designs.
- Each design has a Print Quality under Print in the Design tab: Draft is quicker to print, Fine has thinner layers, Strong has more walls and infill, and Standard prints as before. The print time and filament follow your choice. Claude or Codex can choose one too, such as Strong for a hook, and tells you why, but keeps the one you chose. Strong makes a print stronger, but 3-DPO does not test how much weight it holds.
- Different designs can be printed together. Add Design to This Print, in the File menu, puts a saved design on the bed beside this one, such as a lid beside its tray, each in its own colors and with its own count. Everything on the bed uses this design's printer, plate, print quality and supports, and the print time and filament are for all of it.
- A new window offers five ready-made designs: a parts tray, a wall hook, a cable clip, a name tag with your own text, and a box with a lid. Pick one and change its sizes in the Design tab, or ask for changes as usual. You can open, change and slice them without an agent.
- Click the width, depth or height under the object to resize it: type a new length, or a percentage such as 150%, and the other sides follow. It works for imported models and for designs made here, in one color or several, and Undo takes it back. It replaces "Scale to This Size" under Change the Model.
- Animals, figures and other organic shapes are now sculpted: their parts flow into one another, with details such as brows, toes and teeth, and supports where the look needs them.
- An object that is too big for the printer can be cut into pieces that print separately. When a design does not fit, the Design tab offers Split into Pieces: 3-DPO chooses where to cut, you can move, add or remove cuts, and loose pegs line the pieces up when you put them together. If the pieces need more than one bed, each bed has its own time, filament and Send button. The design itself stays whole, so you can go on changing it. The File menu can split an object that does fit, too.
- When you add a logo or drawing as an SVG, the design now uses the drawing's exact shapes, so curves are smoother, corners stay sharp, and small details keep their size. If the SVG has something with no exact outline, such as text that is not converted to outlines, Claude or Codex traces a picture of it, as before.
- While Claude or Codex works, the status shows how long it has been. Each reply says how long it took, and the latest one also says the total for the design. Time spent waiting for your answer is not counted.
- 3-DPO's version is now the date of the release, such as 2026.12.27, in place of numbers like 0.1.0. About 3-DPO also shows the commit the app was built from.

### Fixed

- Claude no longer stops to ask permission to run a command. It works only through 3-DPO's own tools, which never need asking.
- When Codex asks to run a command, the card now names everything the command does, in order, such as "Look at files, then send or fetch something over the internet". It used to describe only the first step. A change that also asks for a whole folder says so in its heading.
- Commands that Codex runs can now read and change only the design they are working on. Before, a command could read any file on your Mac without asking, and write to the Mac's temporary folder. For anything else Codex asks you on a card, as it already did before changing files elsewhere. This needs a recent Codex; if yours is too old to take these limits, 3-DPO says so and does not start it.
- The section headings in the Design tab are now all the same size and color. Before, some were larger or fainter than others while sections were folded.
- An imported project sliced with its designer's settings has its overhangs checked against the designer's supports. If the designer used none, the check says to choose 3-DPO's own settings under Print Settings to add them.
- An object in one color is now printed turned the way you see it in the 3D view. Before, Bambu Studio turned some objects, mostly round or slanted ones, when it placed them on the bed.
- While you place pins, Select Next Face and Select Previous Face now move the crosshair from face to face, as the bracket keys do, and Return puts the pin there. Before, each use of the menu dropped another pin on the same face.
- If you switch between inches and millimeters while the resize box is open, the number in it now changes to the same length in the new units. Before, the number stayed and was read in the new units, so 4 inches became 4 millimeters.
- Objects with balls or domes no longer fail the check for gaps when they have none, so Claude and Codex can keep them rounded.
- Signing out of your Bambu account now tells you if the Keychain would not remove the sign-in. Before, the settings said you were signed out while the sign-in stayed on your Mac.
- When a detailed design has been added to the bed, it is no longer loaded into the 3D view again each time the part beside it changes, which made moving a slider stutter.
- The Design panel no longer jumps while a change is being sliced. The print file, the pieces and the files keep their places and are ready again when the slice is done. The list of iterations stays still too.
- Stop now always ends the turn. If Claude or Codex has not stopped ten seconds after you press it, 3-DPO closes the agent and says so, and your next request starts it again in the same conversation. Before, an agent that hung left the window working with no way out but closing it.
- Changing a text setting that has accented letters in it, such as a name on a tag, no longer damages the design.
- A model with more detail than your Mac's graphics processor has room for now says so in the 3D view. Before, the view was simply empty.
- 3-DPO now accepts its list of new versions only when it is signed with 3-DPO's own key, as each update already had to be. Someone who got control of where updates are downloaded from can no longer change that list.

## 0.1.0, 2026-12-26

The first release.
