# Performance with long documents

A real podcast can run two hours on several tracks. This is what Jämmer does with one, measured in the app as a
user meets it, and what was made faster (the coordinator's request, 2026-11-30). The core alone with a three-hour
file is in STRESS.md.

## How it is measured

`scripts/perf.sh` builds Release (ad hoc signed), starts a guest of it under the GUI lock, and runs
`scripts/perf-measure.sh`, which times everything from outside through the agent API, as an agent or a script would
wait for it. CPU is `top`'s figure for the app, one second at a time (100 % is one core); memory is the app's
footprint.

- **Material:** `Perf.jammer`, two hours on four tracks: three voices (the Small Rooms recordings, each looped from
  another point) and music at −18 dB, 16-bit 48 kHz WAVs inside the package, 3.3 GB. The transcript is made to look
  real (PerfMaterialTests): speakers take turns of 15–30 s at about 150 words a minute, 16 713 words, 515 of them
  fillers (um, eh, ehm, uh). Without recordings, `perf.sh` makes speech-like noise of the same size.
- **Mac:** Apple M5, 10 cores, 16 GB, macOS 27.2.1 (26B131), files on the internal disk. One run each; timings vary
  by a few percent between runs.
- **Cold:** no peak index cached for the files (they are touched first). The files themselves may still be in the
  system's file cache, as they are right after they were recorded or copied; from a disk that has to be read, the
  peaks take as long as reading 3.3 GB does.
- **Playback:** through the guest's silent output (`-silentOutput`), the master at −40 dB, from the middle of the
  document.
- **Zoom and scrolling:** keys sent to the guest only (⌘+ and ⌘−; → moves the playhead one second); a trackpad's
  scrolling isn't measured, since there is no safe way to send it to the guest alone.

## The numbers

"Before" is main at 168d281, "after" this change. Profiles with Instruments' Time Profiler (xctrace) found where the
time went.

| Step | Before | After | Notes |
|---|---|---|---|
| Open (until the API lists the document) | 0.83 s | 0.61 s | warm: 0.64 → 0.41 s |
| Waveforms and peaks ready, cold | 2.73 s | 1.85 s | four sources of 2 h; warm (indexes cached): 0.73 → 0.57 s |
| CPU while the peaks are built | mean 32 %, peak 98 % | mean 14 %, peak 66 % | the first 10 s |
| Memory with the document open | 171 MB | 198 MB | 38 MB with no document |
| CPU, open and idle | 1 % | 1 % | |
| Measure Loudness, whole document | 7.08 s | 3.27 s | −15.9 LUFS |
| Normalize to −16 LUFS, whole document | 7.78 s | 3.37 s | |
| Remove Fillers (515 words, ripple on four tracks) | 0.53 s | 0.16 s | the main thread busy 1.16 s → 0.14 s |
| Undo Remove Fillers | 0.93 s | 0.08 s | the main thread busy 0.56 s → 0.14 s |
| CPU in the 10 s after an edit | — | mean 13 %, peak 92 % | the clip light looks for full scale (see below) |
| Memory after Remove Fillers | 227 MB | 226 MB | |
| Memory after closing the document | — | 174 MB | back to where it was after the first open; nothing kept |
| CPU, playback | mean 16 %, peak 20 % | mean 15 %, peak 19 % | no underruns |
| CPU, playback zoomed in, the view following | mean 17 %, peak 20 % | mean 16 %, peak 18 % | no underruns |
| CPU, zooming in and out | mean 38 %, peak 105 % | mean 15 %, peak 72 % | ⌘+ ×12, ⌘− ×12 in 10 s |
| CPU, moving the playhead zoomed in | 1 % | 1 % | → ×40 |

## What was slow, and what was done

1. **Every 512 frames read and decoded on its own.** The renderer works in 512-frame blocks, and for each one it read
   each source from the file: about 2.7 million reads of 1–2 KB for this document, each with a buffer allocated and a
   format switch for every sample. A renderer now reads each source 16 384 frames ahead and takes the blocks from
   there; the common formats (16- and 24-bit and float, little-endian) are decoded in loops of their own; a mono voice
   into stereo, and a clip channel for channel, are summed in loops of their own.
2. **Every clip walked for every block.** After Remove Fillers the document has about 2 000 clips, and each 512-frame
   block went through all the clips that had started before it. The plan now keeps the running end of its clips, and
   a block starts at the first clip that may still sound.
3. **Rendering and measuring by turns on one core.** Loudness, Normalize, the presets, export and the clip light all
   render a block and then use it. The next block is now rendered on another thread while this one is used.
4. **The transcript built and laid out again at every edit: 0.9 s of the main thread.** Each of 16 700 words had a run
   of attributes and a tooltip of its own, and CoreText laid out all of it in one go. The text is now built in one
   piece, with attributes only on the words that look different, the tooltip written when it is shown, and the layout
   done where the text is looked at.

None of it changes a sample: `ReadAheadTests` holds a timeline of 900 clips from 16- and 24-bit files, rendered whole,
in odd pieces and from the middle, to the sum of what was written, and rendering ahead to rendering block by block,
also when stopped early, 300 times; three faults planted one at a time (an off-by-one in the read-ahead, a gain in the
mono loop, a clip skipped) each made it fail. The loudness references (EBU Tech 3341/3342, ffmpeg's ebur128) and the
null tests are unchanged and green. Thread Sanitizer finds nothing in rendering ahead.

## The clip light and the window while playing (the second round, 2026-12-01)

**The clip light's look for full scale** rendered the whole mix again 1.5 s after every change. ClipScan now cuts
the timeline where the clips that sound change, and remembers each piece by what it is made of (which clips, at
which places in their sources, in which order) rather than where it is: a ripple edit moves what comes after it,
but what moved sounds the same, so only the pieces around the cuts are rendered again. It applies to a mix that
keeps no state from sample to sample (no plugins, no limiter on the master, no automation, no frozen or turning
track); any other mix, and any change of a fader, pan or bus, is rendered whole as before. Measured without the app
in Release (PerfMaterialTests.clipLight, on Perf.jammer):

| Look | Whole mix | ClipScan | Rendered |
|---|---|---|---|
| The first one | 1.21 s | 1.07 s | 67.5 % (stops at the first full scale, at 1:20:59) |
| After Remove Fillers (515 words) | 1.29 s | 0.10 s | 1.7 % |
| After deleting one more word | 1.30 s | 0.00 s | 0.0 % |
| 10 dB quieter, nowhere full scale (a fader: everything again) | 1.92 s | 1.87 s | 100 % |
| Then after deleting one word | 1.99 s | 0.00 s | 0.0 % |

`ClipScanTests` holds it to rendering the whole mix after each of thirty edits (ripple cuts, a fade, a fader down
and up, a track moved), and to a piece being new when a fade covers it or a track is moved against the others;
three faults planted one at a time (the alignment left out of what a piece is remembered by, a fade remembered, a
fader left out of the mix's signature) each made it fail.

**The window while playing** was drawn again far more than what moved. The Debug build's counts while playing the
two-hour document: the timeline's overlay, its automation lanes and its strip lanes were each drawn 23 times a
second, though only the playhead moved (a layer of its own, moved 45 times a second). The window laid out its
views at every change of the SwiftUI around the timeline, and the timeline drew itself again at every layout, with
nothing in it changed; it now does only when its size or its lanes change (2 a second while playing). Then the
Time Profiler: half of the main thread's time went to SwiftUI laying out rows again, because what changes with every
frame was read where a whole row depends on it. Every track's header, with its sliders and buttons, was worked out
again 30 times a second because its meter was read in it, and the status bar because its tempo read the playhead
(for a tempo that never changes); the meters, the transport bar's time, timecode and bar position, and the tempo are
now views of their own. A meter's bar is drawn in a Canvas, whose size doesn't follow the level, and the time texts
are drawn over a placeholder as wide as they can get, so neither lays out the row around it again. The main thread's
layout went from 46 % of its time to 25 %.

CPU while playing, measured as the app's CPU time over 15 s of playback (`ps`), three runs of each build taken in
turn (the Mac's own state moves these figures more than one build from the other: one earlier pair ran at 8 % for
both, so only runs taken side by side are compared):

| Playing | Before (main at c251ab5) | After | |
|---|---|---|---|
| Two hours, four tracks, the whole document in view | 20.9, 22.8, 20.5 % (mean 21.4) | 15.6, 17.7, 17.3 % (mean 16.9) | −21 % |
| A short document (90 s, one track) | 18.1, 16.6, 14.4 % (mean 16.4) | 13.9, 15.1, 14.8 % (mean 14.6) | −11 % |
| CPU in the 10 s after an edit, two hours | mean 12 %, peak 85 % | mean 3 %, peak 10 % | the clip light (above) |
| CPU in the 10 s after an edit, short | mean 2 %, peak 3 % | mean 1 %, peak 2 % | |

Then the meters themselves left SwiftUI: each is a view of Core Animation layers (MeterLayerView: a ground, a
gradient bar under a mask, the held peak's line and the clip light), and StripMeters hands a changed level straight
to the meters on screen, so nothing in SwiftUI depends on a level any more. Where a level is drawn is
MeterBallistics.drawn, held by MeterDrawnTests. Measured the same way against main with the steps above, three runs
each in turn, pictured while playing in the track headers and the mixer (they look as before):

| Playing | Before (main at f48147e) | After | |
|---|---|---|---|
| Two hours, four tracks | 17.2, 19.6, 17.4 % (mean 18.1) | 14.0, 12.1, 12.3 % (mean 12.8) | −29 % |
| A short document (90 s, one track) | 14.1, 13.8, 14.5 % (mean 14.1) | 12.1, 13.9, 11.5 % (mean 12.5) | −11 % |

From the start of the second round to here, playing two hours went from about 21 % of a core to about 13 % in runs
taken side by side. What is left is the time texts, the playhead and Core Animation sending it all on.

## The clip light the first time and after a fader (the third round, 2026-12-01)

What ClipScan had not seen (the first look, and every look after a fader, a pan or a bus) it still rendered from
the start up to the first full scale, or all of it. Now each piece is first bounded by its sources' peak indexes,
which the waveforms already have: through a mix without state a track's sound reaches the output at most at its
fader, pan, sends and buses' gains multiplied along every way out and summed, a clip at most at its gain (a fade
only lowers it), so a piece is at most the sum over its clips of that times the highest source sample there. The
sum is taken over each 2048 frames of the piece (over a whole 16 384-frame piece at once, the voices' loudest moments
were added as if they came together, and the first look still rendered 40 %), and a piece under 0.99 of full scale
is clean without being rendered. A mix the bound can't follow simply (more than two channels, sound fields, a source
at another rate or with more channels than the document) renders as before. Measured in Release, side by side in
each of three runs (PerfMaterialTests.clipLight on Perf.jammer: the whole mix, ClipScan without the peaks, which is
the code as it was, and ClipScan with them; both must find the frame the whole mix finds, and did in every look):

| Look | Whole mix | ClipScan as before | With the peaks |
|---|---|---|---|
| The first one (full scale at 1:20:59) | 1.00, 1.31, 1.09 s | 0.96, 1.32, 0.97 s (67.5 % rendered) | 0.30, 0.41, 0.32 s (18.1 %) |
| After a fader (1 dB down) | 0.97, 1.01, 1.07 s | 0.91, 0.95, 1.04 s (67.5 %) | 0.25, 0.30, 0.28 s (15.2 %) |
| After Remove Fillers (515 words) | 0.95, 1.12, 0.98 s | 0.90, 1.03, 0.92 s (67.4 %) | 0.29, 0.31, 0.30 s (17.9 %) |
| 10 dB quieter, nowhere full scale | 1.56, 1.62, 1.57 s | 1.81, 1.85, 1.85 s (100 %) | 0.02, 0.02, 0.02 s (0.0 %) |

(After Remove Fillers both scans render again here because the fader before it changed the mix.) `ClipScanTests`
holds it to the whole mix in forty random mixes (mono and stereo, buses in a chain, sends before and after the
fader, pans, a VCA, fades), each with its master set so that its highest sample lands just over or just under full
scale; two faults planted one at a time (the master's gain, a track's sends, left out of the bound) each made it fail.

## Open

- **Peaks from a disk that has to be read** were not measured (the system's file cache can't be emptied without an
  administrator); STRESS.md has an external disk at 40 MB/s.
