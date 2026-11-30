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

## Open

- **Playback costs about 15 % of a core, nearly all of it the window** (SwiftUI updating and drawing with the
  playhead), not the sound: the engine's thread is about 5 %. A short one-track document costs 12 %, so it hardly
  grows with the length. Not changed here.
- **The clip light renders the whole mix again 1.5 s after each change** (in the background, at low priority,
  stopped by the next change, and stopping where it first finds full scale). Faster now, but in a long document
  without clipping it still reads every file once per change. A bound from the peak indexes could skip what cannot
  reach full scale; not done.
- **Peaks from a disk that has to be read** were not measured (the system's file cache can't be emptied without an
  administrator); STRESS.md has an external disk at 40 MB/s.
