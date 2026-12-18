# Editing

Every edit is non-destructive: clips play from your files, and edits change only the project. Every command can be undone with ⌘Z and redone with ⇧⌘Z.

## Cut, copy, paste and delete

| Command | Shortcut | What it does |
|---|---|---|
| **Edit › Cut** | ⌘X | Copies the selection and removes it; what follows moves left |
| **Edit › Copy** | ⌘C | Copies the selection |
| **Edit › Paste** | ⌘V | Inserts what you copied at the selection start (or the playhead) and pushes the rest right |
| **Edit › Delete** | Delete | Removes the selection; what follows moves left |
| **Audio › Silence** | ⇧⌘L | Replaces the selection with silence without moving anything |
| **Audio › Crop to Selection** | ⌘T | Keeps only the selection |
| **Audio › Insert 1 Second of Silence** | | Opens a one-second gap at the playhead |

You can copy in one project and paste in another.

Markers inside a deleted range are removed; markers after it move with the audio.

*New in 0.6.0:* where a delete cuts through audio (**Edit › Delete**, **Edit › Remove Filler Words**, deleting words in the transcript, or an agent's or the assistant's delete), the two sides of the join fade over 5 ms, so the join doesn't click when the waveform wasn't at zero there. Nothing else changes: an edge that was already there keeps its sound, and Undo brings back the project as it was. **Cut** and **Crop to Selection** keep their edges as they are, so audio cut and pasted back meets again exactly, and a cropped selection is kept sample for sample.

## Handles and tools

The pointer shows what a press will grab: an I-beam selects, ↔ grabs an edge, an open hand grabs a marker.

| Drag | To |
|---|---|
| A selection's edge | Move that edge |
| A clip's edge, in the lower half of the lane | Trim the clip; the sound under it stays where it is |
| The small square at a clip's top corner | Set the fade in or out; the curve is drawn as you drag |
| A marker's flag | Move the marker (double-click it to rename; right-click it to rename or delete it) |

While you drag, the value shows by the pointer, and edges and markers snap to clip edges, markers and the playhead (a dashed line shows the snap; hold ⌃ to drag freely). Past the window's edge the view keeps scrolling. Esc cancels the drag and puts back what was there. Each drag is one step to undo.

The **tool palette** left of the timeline, **View › Tool**, or a tool's letter while the timeline has the keys picks what a press does:

| Tool | Key | A press or drag in a lane |
|---|---|---|
| Selection | A | Selects, and grabs the handles above |
| Split | S | Splits the clip under the pointer, on that track only |
| Trim | T | Grabs a clip's edges over the whole height of the lane |
| Fade | F | Drags the fade of the clip's nearer end to the pointer |
| Gain | G | Drag up or down to change the clip's gain (1 dB per 4 points) |
| Box, Lasso, Brush | B, L, P | Draw an area in the spectrogram ([Restoration](13-restoration.md)); choosing one shows the spectrogram |
| Zoom | Z | Click to zoom in (⌥-click: out); drag across a range to fill the view with it |
| Hand | H | Drag to move along the timeline |

**Edit › Split at Playhead** (⌘B) splits every track's clip under the playhead. A tool is part of the window, not the project: changing it is never a step to undo.

## Fades

**Audio › Fade In** (⌥⌘I) and **Audio › Fade Out** (⌥⌘O) fade over the selection. A fade in starts at the selection start, a fade out ends at the selection end, and the clip is split there if needed. The curve is equal-power, which sounds even to the ear.

The selection must lie inside one clip per track. If it crosses a clip edge, Jämmer says so and changes nothing; fade each clip separately.

## Gain

**Audio › Gain +1 dB** (⌘]) and **Audio › Gain −1 dB** (⌘[) change the level of the selection, or of everything when nothing is selected. The omnibar (⌘K) also has ±6 dB.

Gain at exactly 0 dB leaves the samples bit-exact.

## Markers

**Transport › Add Marker** (⇧⌘M) adds a marker at the selection start, or at the playhead. **Rename Marker…** and **Delete Marker** act on the marker whose flag you clicked last, or the one at the playhead. Markers appear as yellow flags with their names and are saved in exported WAV files as cue points. **Transport › Previous Marker** and **Next Marker** move the playhead between them.

## Tracks

Click in a track to make it the one the **Track** menu acts on: **Rename Track…**, **Mute** and **Solo** (solo is a way of listening and is never an undo step). The menu also has the loudspeaker **Layout**, the **Mixer…** and **Plugins…**.

## Clips

Every edit that cuts through audio splits it into clips. You see clip edges as thin lines in the lanes. Double-click a clip to select it.

## Echo

![The Echo sheet over a selection of the last six seconds: delay 0.3 s, feedback 40 %, mix 35 %, and the box to let the echoes ring out after the end](../screens/echo-sheet.webp)

*New in 0.6.0:* **Audio › Echo…** (and the `echo` operation, for agents and sibling apps) adds a feedback echo to the selection, or to the whole document. The sheet asks for the delay between repeats (0.02–2 s), the feedback (how much comes back each time, up to 95 %) and the mix (how loud the echoes are), and remembers them; ↑ and ↓ step a field, ⇧ ten steps at a time; **Let the echoes ring out after the end** makes room after the range for the tail. For an agent these are `delay`, `feedback` (0–0.95), `mix` (0–1) and `tail`. The audio in the range is rendered into a new file per track with the echo, so the original stays untouched and one undo removes it.

![After the echo with its tail: the last words ring out past where the take ended, the document has grown by the tail, and the whole of it stays in view](../screens/echo-tail.webp)

## Bass and Treble

**Audio › Bass and Treble…** (and the `tone` operation, for agents and sibling apps) turns the whole mix's bass and treble up or down, from −18 to 18 dB each. It puts Apple's AUNBandEQ, which every Mac has, on the master, named Bass and Treble in the mixer: a low shelf at 100 Hz for the bass and a high shelf at 8 kHz for the treble. Nothing is rendered, and the sheet starts from what the master has now: setting it again changes the same plugin, and 0 dB on both takes it away. More bass or treble raises the peaks, so the sheet also puts on the master's limiter unless you untick it. The assistant does the same for "more bass" or "mindre diskant". For an agent, `strip` puts it on a track or a bus instead, and `bassFrequency` (40–300 Hz) and `trebleFrequency` (2–16 kHz) move the shelves.

## History

![The History window: a list of steps where two dimmed steps form a side branch and the current step is highlighted](../screens/history.webp)

Undo never throws work away. If you undo a few steps and then do something else, the steps you undid stay in the history as a branch. **View › Show History** (⌥⌘Y) shows the whole tree: the branch you're on is bright, other branches are dim; click a step to choose it, and double-click it (or press Return) to go there. Going to a step is itself one step, so ⌘Z brings you back to where you were.

What Jämmer says in the status bar goes by itself after a few seconds; a warning stays half a minute and an error until something else is said. When a command fails, **Try Again** beside the message runs it again with the same choices. Double-click a level or pan value beside its slider (in the track headers and the mixer) to set it back to 0 dB or the middle.

A long command, or an agent's steps, that finishes after you've changed the document goes on top of your change when the two touched different things. When they touched the same clip or setting, your change stays, and the result is kept in the history as a branch marked "(late)", so nothing slow or paid has to be done again: choose it there to use it.

The history is saved inside the `.jammer` package, so it's still there when you open the project again. It keeps the last 500 steps; when it has to drop some, it drops old side branches first and says so at the top of the History window.
