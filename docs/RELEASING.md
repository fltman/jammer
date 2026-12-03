# Releasing Jämmer

How a release is built, signed, notarised and published, and what a release build contains. Every step that signs, uploads or publishes is done only on Anders's yes, each time.

## The steps

1. `scripts/precommit.sh` green with no arguments, which is the whole gate with the whole suite (package tests, the app's build, the string catalogue, the manual against the menus, the language switch, the entitlements). A commit's gate is targeted at what it changes (`scripts/commit-checked.sh`, the-apps SIBLINGS.md 60820e0); the whole suite runs before every release and when a block merges into main (`commit-checked.sh --full`).
2. `JAMMER_SIGN_ID="Developer ID Application: …" scripts/sign-release.sh`: a Release build signed with the Developer ID, the hardened runtime and timestamps; Sparkle signed from the inside out; no get-task-allow.
3. `JAMMER_UPLOAD_ALLOWED=yes JAMMER_NOTARY_PROFILE=<profile> scripts/notarize-release.sh`: notarised by Apple, the ticket stapled, the archive made. What the user gets is named Jämmer: `Jämmer.app` in `Jämmer-<version>.zip` (the bundle id and everything inside stay ASCII; renaming the folder after signing keeps the signature and the ticket, checked by the script). In the appcast and on the site the file's URL is written percent-encoded: `J%C3%A4mmer-<version>.zip`.
4. Sparkle's `sign_update --account jammer` on the archive; the signature goes into the appcast (`Config/appcast-template.xml`), checked against the app's `SUPublicEDKey`.
5. The site built with `the-apps/site/build.mjs --prod --strict`; the site, the archive under `releases/`, the release notes (`docs/release-notes/`) and `appcast.xml` go up together.

## Release 0.6.2, 2026-12-03

main as it stood at 8df1833, on branch `release/0.6.2`, on Anders's yes in the coordinating session to release all four apps' bug fixes, and his yes to signing, notarising and Sparkle's signature in this window:

| Step | Result |
|---|---|
| Release commit | bc607cc: version 0.6.2 (9), `site/app.json` version and download, `site/agents.md`, the appcast template with 0.6.2 first and the earlier items as published, the notes (new since 0.6.1: text set by Voice Control or another assistive app reaches the field, COMFORT 83) |
| Pre-commit | green (881 tests, the whole suite) on bc607cc, through `scripts/commit-checked.sh --full` |
| The build switches | `scripts/check-release-switches.sh`: every switch both ways, no debug-only argument (`build/release-switches-0.6.2.out`) |
| Dark everywhere | not taken again: the only change since 0.6.1 is a view without size or drawing behind the SwiftUI fields |
| Built and signed | Developer ID Application: Brattoo AB (V783A2L763), hardened runtime, no get-task-allow; 0.6.2 (9) |
| Notarised | Accepted, submission 3813f297-d5a8-428b-9b47-3e59da197bd3; stapled; Gatekeeper "Notarized Developer ID"; `Jämmer-0.6.2.zip`, 26,087,231 bytes, sha256 e5718e5a1d90a9c479653b313805101a131381528115eb6016b898b7e6d6f366 |
| Appcast | 0.6.2 first, signed with `sign_update --account jammer` (verifies; a changed signature is refused), then 0.6.1, 0.6.0, 0.5.3, 0.5.2, 0.5.1, 0.5.0 and 0.1.0 exactly as published |
| The folder to publish | `build/publish-0.6.2`: `appcast.xml`, `releases/Jämmer-0.6.2.zip`, `releases/notes/0.6.2.en.html` and `.sv.html`, and `site/` built from `release/0.6.2` with `--prod --strict --self jammer --src jammer=site` (no warnings; Jämmer's site 59 files) |
| Published | by the coordinating session, on Anders's word: jammer.brattoo.com with all 63 files identical and the appcast with 0.6.2 first |
| Pushed | tag `v0.6.2` on bc607cc and branch `release/0.6.2` (at bc607cc), and the GitHub release; main fast-forwarded to the release branch here, not pushed |

## Release 0.6.1, 2026-12-02

main as it stood at c733ca9, on branch `release/0.6.1`, on Anders's "släpp 0.6.1" in the coordinating session and his yes to signing, notarising and Sparkle's signature in this window:

| Step | Result |
|---|---|
| Release commit | fb3344c: version 0.6.1 (8), `site/app.json` version and download, `site/agents.md`, the appcast template with 0.6.1 first and the earlier items as published, the notes (new since 0.6.0) |
| Pre-commit | green (872 tests, the whole suite) on fb3344c, through `scripts/commit-checked.sh --full` |
| The build switches | `scripts/check-release-switches.sh`: every switch both ways, no debug-only argument (`build/release-switches-0.6.1.out`) |
| Dark everywhere | the questions, Settings, the mixer, History and the export panel the same with the system in light mode as in dark (`scripts/accent-shots.sh` with `-AppleInterfaceStyle Light`) |
| Built and signed | Developer ID Application: Brattoo AB (V783A2L763), hardened runtime, no get-task-allow; 0.6.1 (8) |
| Notarised | Accepted, submission 007bbb8d-0eba-4f26-b1b1-8cb2317ca554; stapled; Gatekeeper "Notarized Developer ID"; `Jämmer-0.6.1.zip`, 26,066,292 bytes, sha256 fc6ff7c3318da923eb11a4e556b67c45cfb363f6ad95132df9119fde73d1e495 |
| Appcast | 0.6.1 first, signed with `sign_update --account jammer` (verifies; a changed signature is refused), then 0.6.0, 0.5.3, 0.5.2, 0.5.1, 0.5.0 and 0.1.0 exactly as published |
| The folder to publish | `build/publish-0.6.1`: `appcast.xml`, `releases/Jämmer-0.6.1.zip`, `releases/notes/0.6.1.en.html` and `.sv.html`, and `site/` built from `release/0.6.1` with `--prod --strict --self jammer` (no warnings; Jämmer's site 59 files) |
| Published | by the coordinating session, on Anders's word: jammer.brattoo.com with all 63 files identical, the appcast with 0.6.1 first and the zip at its length; the site built again from fb3344c with the-apps 87c9870 (pictures that open large), the same files otherwise |
| Pushed | tag `v0.6.1` on fb3344c and branch `release/0.6.1`, and the GitHub release; main fast-forwarded to the release branch here, not pushed |

## Release 0.6.0, 2026-12-01

main as it stood at f8c2669 (with 344b904), on branch `release/0.6.0`, on Anders's "släpp 0.6.0 nu", the site with it, in the coordinating session and his yes to signing, notarising and Sparkle's signature in this window:

| Step | Result |
|---|---|
| Release commit | 06f04ad: version 0.6.0 (7), `site/app.json` version and download, `site/agents.md`, the appcast template with 0.6.0 first and the earlier items as published, the notes gone through, CHANGES' "(not in a release yet)" resolved, `stems.webp` taken again |
| Pre-commit | green (871 tests, the whole suite) on 06f04ad, through `scripts/commit-checked.sh --full` |
| The build switches | `scripts/check-release-switches.sh`: every switch both ways, no debug-only argument (`build/release-switches-0.6.0.out`) |
| Built and signed | Developer ID Application: Brattoo AB (V783A2L763), hardened runtime, no get-task-allow; 0.6.0 (7); NSAccentColorName AccentColor |
| Notarised | Accepted, submission f9988244-afcd-40e4-a665-20667c8c2a73; stapled; Gatekeeper "Notarized Developer ID"; `Jämmer-0.6.0.zip`, 26,062,102 bytes, sha256 8e89d70f87269c5f43fc921b7f77ae7d85c357e9839aa34d4375045cf24a3bfc |
| Appcast | 0.6.0 first, signed with `sign_update --account jammer` (verifies; a changed signature is refused), then 0.5.3, 0.5.2, 0.5.1, 0.5.0 and 0.1.0 exactly as published |
| The folder to publish | `build/publish-0.6.0`: `appcast.xml`, `releases/Jämmer-0.6.0.zip`, `releases/notes/0.6.0.en.html` and `.sv.html`, and `site/` built from `release/0.6.0` with `--prod --strict` (no warnings; Jämmer's site 59 files) |
| Published | by the coordinating session, on Anders's word: jammer.brattoo.com with all 63 files identical, the appcast with 0.6.0 first and the zip at its length |
| Pushed | tag `v0.6.0` on 06f04ad and branch `release/0.6.0`, and the GitHub release with the zip; main fast-forwarded to the release branch here, not pushed |

## Release 0.5.3, 2026-12-01

0.5.2 and af2218e's Find Speakers memory fix (FluidDiarizer.swift and DiarizeMemoryTests, nothing else), on branch `release/0.5.3` from tag v0.5.2, on Anders's "0.5.3 nu" in the coordinating session and his yes to signing and notarising in this window:

| Step | Result |
|---|---|
| Pre-commit | green (794 tests, the whole suite) on c4944da, the commit built |
| The build switches | `scripts/check-release-switches.sh`: every switch both ways, no debug-only argument |
| In Release | DiarizeMemoryTests on the installed model, six rounds of Find Speakers with voiceprints on 90 s: 775 937 937 938 938 938 MB, no growth after the second |
| Built and signed | Developer ID Application: Brattoo AB (V783A2L763), hardened runtime, no get-task-allow; 0.5.3 (6) |
| Notarised | Accepted, submission 1d98f257-3b3f-47b7-85b5-e26ddde3df1d; stapled; `Jämmer-0.5.3.zip`, 25,522,393 bytes, sha256 baef18e34a8a9df9a9bb31bea5245592536e4e8bf712c1ddb8d66a240a44e65f |
| Appcast | 0.5.3 first, signed with `sign_update --account jammer` (verifies; a changed signature is refused), then 0.5.2, 0.5.1, 0.5.0 and 0.1.0 as published |
| Published | by the coordinating session: the site built from `release/0.5.3`, 59 files identical, the appcast with 0.5.3 first and the zip at its length |
| Pushed | branch `release/0.5.3` and tag `v0.5.3` on c4944da, and the GitHub release; main itself not pushed. The release branch isn't in main's history: its notes came over as a commit of their own |

## Release 0.5.2, 2026-12-01

0.5.1 and c251ab5's M4A chapter fix (M4AChapters.swift and ChapterExportTests, nothing else), on branch `release/0.5.2` from tag v0.5.1, on Anders's "0.5.2 nu" in the coordinating session and his yes to signing and notarising in this window:

| Step | Result |
|---|---|
| Pre-commit | green (793 tests, the whole suite) on a139dd2, the commit built |
| The build switches | `scripts/check-release-switches.sh`: every switch both ways, no debug-only argument |
| In Release | ChapterExportTests (ten minutes, ten chapters, AAC and ALAC) green in a Release build of the package |
| Built and signed | Developer ID Application: Brattoo AB (V783A2L763), hardened runtime, no get-task-allow; 0.5.2 (5) |
| Notarised | Accepted, submission 0e6a6be4-47c9-4bf9-b751-d081af3b7e9d; stapled; `Jämmer-0.5.2.zip`, 25,522,298 bytes, sha256 b5627e0bd9bb28701b0d52964fba1962a8d2e60b175312e482a33dfb746efb6b |
| Appcast | 0.5.2 first, signed with `sign_update --account jammer` (verifies; a changed signature is refused), then 0.5.1, 0.5.0 and 0.1.0 as published |
| Published | by the coordinating session: the site built from `release/0.5.2` (nothing of 0.6.0 on it), 59 files identical, the appcast with 0.5.2 first and the zip at its length |
| Pushed | branch `release/0.5.2` and tag `v0.5.2` on a139dd2, and the GitHub release with the zip; main itself not pushed. The release branch isn't in main's history: its notes and CHANGES line were brought over as a commit of their own |

## Release 0.5.1, 2026-11-28

0.5.0 and aca30dc, the omnibar's limit through `Deadline` (the-apps COMFORT.md 7b3c2e1), on Anders's "publicera 0.5.1 när den är klar" in this window and his "ja" in the coordinating session's:

| Step | Result |
|---|---|
| Pre-commit | green (792 tests) on 5c2de79, the commit built |
| The build switches | `scripts/check-release-switches.sh`: every switch both ways, no debug-only argument |
| Built and signed | Developer ID Application: Brattoo AB (V783A2L763), hardened runtime, no get-task-allow; 0.5.1 (4) |
| Notarised | Accepted, submission 3c6251ef-228a-4e66-b85a-f86d9f4f6be5; stapled; `Jämmer-0.5.1.zip`, 25,521,508 bytes, sha256 6cd89619842e4671b270cd5ecbe13b140cb0e3f7305233208ff2c2cb9f594e49 |
| Appcast | 0.5.1 first, signed with `sign_update --account jammer` (verifies; a changed signature is refused), then 0.5.0 and 0.1.0 as published |
| Published | by the coordinating session (tools/publish-site.sh): the site says Download 0.5.1, the zip answers 200 at its length, 0.5.0 and 0.1.0 kept; read back here |
| Pushed | main f6f7dd6..5c2de79, each commit searched for private paths first (none); tag `v0.5.1` on 5c2de79, and the GitHub release with the notes and the zip |

## Release 0.5.0, prepared 2026-11-28

With Anders's yes in this window (2026-11-28: the version, the notes, the switches check, signing, notarising, Sparkle and the signed-build rehearsal; the publishing by the coordinating session of the-apps):

| Step | Result |
|---|---|
| Pre-commit | green (789 tests) on 27634ed, the commit built |
| The build switches | `scripts/check-release-switches.sh`: reverb code 1, 0, 1; freeform 1, 0; CLAP helpers 0 and 2, then 0 as the file says; no debug-only argument in the build |
| In the app first | Round 5 on a guest copy: the two new agent routes (duplicate; save with collect, 8 of 8 sources into a package with the originals untouched); the menus read again into `Config/menus-en.txt` |
| Built and signed | `scripts/sign-release.sh`: Developer ID Application: Brattoo AB (V783A2L763), hardened runtime and timestamp on every program, no get-task-allow; version 0.5.0 (3); entitlements: audio input (for recording), no sandbox; DeepFilter, LAME and Sparkle signed by the same team |
| Notarised | `scripts/notarize-release.sh` (profile `jammer-notary`): Accepted, submission 656b1d34-db3d-4ac2-a0a1-a89aa5751e76; stapled; Gatekeeper "accepted, source=Notarized Developer ID"; archived as `Jämmer-0.5.0.zip` (25,518,488 bytes) |
| Appcast signed | `sign_update --account jammer`; the signature verifies and a changed one is refused; the appcast has 0.5.0 first and 0.1.0's item as published |
| The folder to publish | `build/publish-0.5.0`: `appcast.xml`, `releases/Jämmer-0.5.0.zip`, `releases/notes/0.5.0.en.html` and `.sv.html`; the site is built from `site/` (version and download in `site/app.json`) |
| Published | 2026-11-28 about 05:20 by the coordinating session of the-apps (tools/publish-site.sh), on Anders's "kör": the site, `appcast.xml` (0.5.0 first, 0.1.0 kept), `releases/Jämmer-0.5.0.zip` (200, 25,518,488 bytes, sha256 b11adc96…94f as handed over) and the notes; 59 files identical over HTTPS; read back here too |
| Pushed | main to github.com/fltman/jammer (86d0f4b..f6f7dd6, a fast-forward), tag `v0.5.0` on 27634ed, a GitHub release with the notes and the zip as an asset (GitHub names it Jammer-0.5.0.zip; the site and the appcast use our own copy). The repository has been public since 2026-11-17. 87 of the pushed commits still carry a home-folder path or an external volume's name (removed from the tree in 63b97ad, and since held off by `scripts/check-private-paths.py`); Anders: leave the history as it is |
| Not done in the rehearsal | Another developer's Audio Unit out of process and the sidechain refusal (none is installed on this Mac), and the Keychain item in the signed app (it would mean running the real app, and GUI checks run only a guest copy) |

## Release 0.1.0, prepared 2026-11-19

With Anders's yes at each step, in this window:

| Step | Result |
|---|---|
| Built and signed | `scripts/sign-release.sh` from commit 6596f89: Developer ID Application: Brattoo AB (V783A2L763), hardened runtime on every program in the bundle, timestamped, no get-task-allow; version 0.1.0 (1), com.brattoo.jammer. The feature switches unchanged since their last full check (`scripts/check-release-switches.sh`, 2026-11-17) |
| Notarised | `scripts/notarize-release.sh` (profile `jammer-notary`): Apple answered Accepted, submission bc445f34-e461-4cd5-bf34-efee8bcc9d28; the ticket stapled; Gatekeeper: "accepted, source=Notarized Developer ID" |
| Appcast signed | Sparkle's `sign_update --account jammer` on `Jammer-0.1.0.zip` (24,385,959 bytes); the signature verifies, a changed one is refused, and the app's `SUPublicEDKey` is the same key; `SUFeedURL` https://jammer.brattoo.com/appcast.xml |
| Before it | The model download tried end to end in a test copy (the diarisation model, every file checked against the published sums, Find Speakers after a restart); release notes in `docs/release-notes/` |
| The folder to publish | a local folder (the site built with `--prod --strict`, the release notes, the archive, the signed appcast; `LÄS-MIG.md` beside it). Anders publishes it, through the coordinator |


## Plugins and processes

Decided 2026-11-15 (Anders, through the coordinating session): VST 3 and CLAP plugins run in a helper process from the start, never in Jämmer's own. The app itself never gets `com.apple.security.cs.disable-library-validation`; only the helpers that load plugins (the scanner and the audio host) do, and adding it to their release entitlements is asked of Anders first, since it changes the signing.

What was measured (2026-11-15, ad hoc signatures on this Mac):

- A process without the hardened runtime loads an ad hoc-signed plugin. With the hardened runtime and no entitlements it refuses. With the hardened runtime and `disable-library-validation` it loads. A plugin with no signature at all can't be loaded on Apple silicon by anyone.
- Jämmer is not sandboxed (`app-sandbox` false), so code inside Jämmer's process could reach everything Jämmer can: the user's files, the network, and the Keychain item with the OpenRouter key.
- Not measured: plugins from other vendors (none are installed on this Mac), and plugins that need JIT or executable memory.

The scan depends on `/usr/bin/sandbox-exec`, which Apple calls deprecated but ships in macOS 27. It confines the scanner helper (no network, no writes, of the user's files only the plugin folders and the bundle). If it is missing, Jämmer refuses to scan rather than load plugins unconfined; a replacement is then needed.

### VST 3: what has and hasn't been tried (2026-11-16)

The host (`vst3_host.cpp`, in the helper process) has been through our own test plugin in four shapes: one object for processor and controller, two separate classes that talk in messages the host makes for them, mono, and one with a side-chain bus. Tested: parameters in the plugin's own units, changes heard from the next block, state of both halves saved and restored (also when saved before a block has run), reset, latency compensated to the sample in an export, refusals in words (instrument, wrong channel count, not a VST 3 bundle), crash and hang in the helper, and in the app a crash in the middle of an export (the export finishes, the plugin is switched off, the status bar says so).

Before VST 3 is offered to users (the app scanning `~/Library/Audio/Plug-Ins/VST3` and `/Library/…`, and the guide and manual mentioning it):

1. Real plugins from at least two makers and two frameworks (one JUCE-built, one built on Steinberg's SDK), each asked of Anders first by name, source and licence. None is installed on this Mac.
2. Things real plugins do that the test plugin doesn't: timers and run loops on the main thread (the helper's loop only reads its pipe), threads of their own, files they read at start (presets, licences: the confinement lets them read only the plugin folders and their bundle), `IPlugInterfaceSupport` and `IUnitInfo` queries (answered "no"), sample-accurate automation (every change lands at the start of a block).
3. No editor windows: parameters are set from Jämmer's own list. A plugin whose state only makes sense through its editor is of little use until that exists.
4. The same signing questions as CLAP (the helper's entitlement).

### Plugin settings in a project from elsewhere (decided and built 2026-11-18: out of process)

A project carries each plugin's saved settings, and they are handed to the plugin's own code. What is in place: settings that weren't made in this Jämmer (recognised by a digest of plugin id and settings, kept in the app's defaults, at most 5 000) are not loaded until the user says yes to "This project wants to load settings into …"; the default is "Open Without Them", and the plugin is then not started at all. The same gate sits in front of Audio Units, CLAP and VST 3, also when a step back in the project's own history asks for other settings. Tested with Apple's low-pass in the package tests and in the app.

What that does not do: it doesn't make a plugin safe against settings the user does allow. An Audio Unit runs inside Jämmer unless Safe Mode is on, so a plugin with a parsing bug and a project built for it would run in Jämmer's process after one click on "Load Settings". **Decided by Anders, 2026-11-18, and built:** settings from elsewhere load only out of process. "Load in Separate Processes" keeps them in a list of their own (`plugins.confinedSettings`), and an Audio Unit started with them runs out of process whatever Safe Mode says (`InsertUnits.confined`, `runsOutOfProcess`), as do the settings that plugin makes afterwards (they may still carry what came in). The question names each plugin's kind (Audio Unit effect, music effect or instrument, and the maker's code; VST 3 and CLAP in a helper). Tested with Apple's low-pass: with such settings `isLoadedInProcess` is false and the settings are in; with settings made here it is true, as before. CLAP and VST 3 are already in a confined helper.

## The build switches, checked in the binary (2026-11-16)

`scripts/check-release-switches.sh` builds Release three times (reverb on, off, on) and counts the reverb code in the bundle each time; run it before a release and whenever a switch is added.

What it found the first time: with `JAMMER_DEREVERB = NO` the Release build still had the reverb code. The package manifest read the switch from `Config/Features.xcconfig` when it was evaluated, and Xcode keeps an evaluated manifest until the manifest's own text changes. Shown by flipping the switch and changing the manifest's text together: then the code was gone and the binary's strings 250 kB shorter. Since then the switch stands in `Package.swift` as text, written by `scripts/apply-features.py` (which `scripts/export-agents-guide.sh` runs, and whose `--check` the package tests run), and the flip reaches the build both ways: reverb code counted 0 with NO and 1 with YES.

The same script checks that the launch arguments meant for debug builds (`-openaiEndpoint`, `-openaiTestKey`, `-linkAnyOpen`, `-agentFolder`, `-pluginFolder`, `-masterMeasureOffsetDB`, `-pluginsStrip`, `-silentOutput`, `-dataFolder`, `-registerAudioUnit`, `-assistantScript`, `-ai.noKeychain`, `-linkJournalFolder`, `-mixerWriteMode`, `-stepProbe`) are not in a Release bundle: 0 of each, while the same search finds each once in the Debug build. `JAMMER_SPECTRAL_FREEFORM` and `JAMMER_CLAP` are not read by the manifest and never had this fault; the script proves them all the same, so that it is the one place every switch is proven and a new one isn't forgotten. Freeform leaves its code in the build by design, so it is shown in the app's Release compile conditions (1 with YES, 0 with NO). CLAP is shown by the two helper programs in the bundle: 0 with NO, 2 with YES, and 0 again as the file says. Run on 2026-11-16: every switch reaches the Release build both ways.

## A guest copy, for another session's tests

`scripts/guest-copy.sh` makes `build/guest/Jammer.app`: the Debug build under the bundle id `com.brattoo.jammer.debug.guest` (SIBLINGS.md §1), for a sibling's session that wants to try its round trip against Jämmer without sharing state with our own debug copy. The script's header says how to start it and what follows the id. Tried 2026-11-16: the guest alone opened a file, ran steps, added a plugin and played (silently); nothing under our own debug copy's data folder, settings, saved windows or caches was newer afterwards, and the guest had its own data folder (2 media files) and settings file. Started beside our own copy it took port 9301 while ours had 9003, and each said its own bundle id, pid and port in `GET /api/v1/status`. A debug Jämmer accepts a sibling's guest id (finding Flimmer, a file handed over for linked editing); a release build never does. Not tried: a guest Flimmer actually handing a file over.

**After a visit** the visiting session runs `scripts/guest-clean.sh` (SIBLINGS.md §1): it removes the guest's own data folder (media, plugin catalogue, link journal), the autosaved documents the guest's own list names, and the guest's saved windows, each file by its exact path and printed as it goes; nothing of our own debug copy or of the real app is looked at. `--dry` only says what would go. Tried dry on 2026-11-17 (it listed the guest's seven files and its saved windows), and by `scripts/test-guest-clean.sh` (in the pre-commit check) on a planted tree in a folder of its own: the guest's six files go, each named; our own debug copy's files, another document among the autosaves, and a path the guest's list names outside the autosave folder all stay. Not yet run for real on this Mac (removing files outside the project is Anders's to allow). The shape of a real autosave list from macOS is not known to the script's author: where the list names no path the script can read, the guest's autosaved documents are left and it says so.

**Fetching third-party code.** No script goes to the network on its own. The seven that clone, download or build another's code (`build-libdf`, `build-lame`, `build-whisper`, `fetch-r8brain`, `fetch-plugin-sdks`, `fetch-fluidaudio`, `build-test-sidechain-plugin`) stop with exit 77 and say why unless started with `JAMMER_FETCH_ALLOWED=yes`, which is set only after Anders has said yes in the session's own window. None of them is run by the pre-commit check, the tests or a build. The Swift package and the Xcode project name only what is in the repository (no dependency by URL), so `swift build`, `swift test` and `xcodebuild` never resolve a package from outside. `scripts/check-fetch-guard.sh` (in the pre-commit check) fails when a script that can fetch has no guard, or when a dependency by URL appears; proved by taking one guard away. Models are downloaded only by the app, when the user asks in Settings.

## Release rehearsal: things that can only be checked in a signed build

These can't be tried with ad hoc signing. A hardened ad hoc copy of the app doesn't start at all: library validation refuses Jämmer's own embedded frameworks (DeepFilter, LAME), "mapping process and mapped file (non-platform) have different Team IDs". Tried 2026-11-15.

1. **Other developers' Audio Units run outside Jämmer.** The code loads an Audio Unit in Jämmer's process first and falls back to Apple's host process when that is refused. In a build with the hardened runtime and a Team ID, another developer's unit should be refused in-process and land in Apple's process; Apple's own load in Jämmer's. In today's debug builds, which have no hardened runtime (flags=0x2 despite the project setting), other developers' units load in Jämmer's process. The FAQ and manual therefore no longer say that other developers' units run in a process of their own (removed 2026-11-15); put the sentence back when this step has passed. What they do say is tried: with Safe mode on, an Audio Unit loads in Apple's host process (AUHostingServiceXPC appears, the unit processes); with it off, none appears. That a crash in that process leaves Jämmer standing has not been tried: it needs a unit that crashes. It needs a signed build and at least one Audio Unit from another developer installed (there is none on this Mac): add it to a track, check that it processes, and check with `ps` that an AUHostingService process holds it.
2. **DeepFilter and LAME are signed with the same Team ID as the app**, and load under the hardened runtime. This is exactly what stopped the ad hoc copy. LAME is dynamic on purpose (LGPL), so it can't be folded into the app to avoid it.
3. **The Keychain item.** The OpenRouter key is a generic password in the login keychain, made with `SecItemAdd` and no access settings of its own, so it gets the default access list: the app that made it, by its code signature; other apps make macOS ask the user. With an ad hoc signature that identity is the build's hash, so every rebuild counts as another app. In the signed build: save a key, check with Keychain Access that the item's access list names only Jämmer, and that another app asking is prompted. (No Jämmer item exists on this Mac today, so nothing could be inspected.) Consider the data-protection keychain with an access group instead, which needs the signing identity too.
4. **The helpers** (`jammer-plugin-probe`, `jammer-plugin-host`) are inside the app bundle, signed and notarised with it, each with only its own entitlements.
5. **The helpers' entitlement**: with Anders's approval, `disable-library-validation` on the two helpers and nothing else; check that the app itself still refuses other developers' code.
6. **A real CLAP plugin**: one from another vendor (approved by Anders: name, source, licence), scanned, put on a track, heard, exported, and its helper killed in the middle of playback and of an export. Note what it needed that the confinement refused. Then `JAMMER_CLAP = YES`.
7. **A sidechain key** (mixer step 6, not built yet when this was written): hidden from users until (a) a real plugin with a sidechain input, from another vendor and approved by Anders (name, source, licence), has been keyed from a track and from a bus, heard and exported, and (b) Safe Mode and CLAP either carry a key or refuse it in words, each tried. Done so far (2026-11-16): one plugin from another vendor, keyed from a track and from a bus, in a test (`ThirdPartyKeyTests`, `docs/LICENSES.md` "Used in tests only"), rendered and measured, not heard and not from the app. And in the app, the same plugin registered in the app's process by a debug argument: keyed, measured, played (silently, measured against a render) and exported, and the Key menu of the Plugins sheet seen. **Decided by Anders 2026-11-17: on in Release as it is**, with the reservation printed in the manual (the mixer page, "A plugin that listens to another track"): Audio Units only in a release, since CLAP and VST 3 are off there, and Safe Mode's refusal not seen with an installed plugin. Still to see when there is a plugin to see it with: Safe Mode's refusal seen (needs a plugin that is installed, since one registered in the process can't be loaded outside it), and CLAP's refusal seen.

## CLAP in a release build

CLAP is behind a switch, `JAMMER_CLAP` in `Config/Features.xcconfig`, and it is `NO` for releases (debug builds always have it). With `NO` the two helper programs aren't built into the app, nothing is scanned, and the guide, `/operations`, the Plugins sheet, the manual, the FAQ and the site mention only Audio Units (tried in the app 2026-11-15 with the switch off). After changing it, run `scripts/export-agents-guide.sh`.

It is switched on when both of these are done (also steps 5 and 6 of the rehearsal above):

1. **Anders has approved the entitlement on the helpers.** In a signed build with the hardened runtime, the helpers can only load other developers' plugins with `com.apple.security.cs.disable-library-validation` (measured, see above). They have no entitlements today. It goes on the two helpers only, never on the app, and is asked of Anders first because it changes the signing.
2. **A CLAP plugin from another vendor has worked in a signed build.** So far only test plugins compiled here have been run. The confinement (no network, no writes, of the user's files only the plugin folders) is kept strict; what a real plugin turns out to need is opened one decision at a time.
