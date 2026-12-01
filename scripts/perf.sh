#!/bin/zsh
# The numbers in docs/PERFORMANCE.md: a two-hour podcast (three voices and music, about 16 700 words with 3 % fillers)
# opened, measured, edited and played in a Release build of the app, timed from outside through the agent API
# (scripts/perf-measure.sh). Needs ffmpeg and about 4 GB in build/perf; the material stays there for the next run.
#
#   scripts/perf.sh [voice1 voice2 voice3 music]   recordings, each looped to two hours (the voices from different
#                                                  points); without them, speech-like noise made by ffmpeg
#   PERF_FRESH=1 scripts/perf.sh …                 make the material again
#
# Builds Release (ad hoc signed, build/dd-perf) under the build lock, then runs a guest of it under the GUI lock.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
tools="$(cd "$root/.." && pwd)/the-apps/tools"
out="$root/build/perf"
mkdir -p "$out"
cd "$root"

if [[ -n "${PERF_FRESH:-}" || ! -f "$out/Perf.jammer/project.json" ]]; then
  rm -rf "$out/Perf.jammer"
  wav() { ffmpeg -v error -y "$@"; }
  if (( $# == 4 )); then
    wav -stream_loop -1 -i "$1" -t 7200 -ac 1 -ar 48000 -c:a pcm_s16le "$out/voice-a.wav"
    wav -stream_loop -1 -i "$2" -af "aresample=48000,atrim=start=30,asetpts=N/SR/TB" -t 7200 -ac 1 -c:a pcm_s16le "$out/voice-b.wav"
    wav -stream_loop -1 -i "$3" -af "aresample=48000,atrim=start=60,asetpts=N/SR/TB" -t 7200 -ac 1 -c:a pcm_s16le "$out/voice-c.wav"
    wav -stream_loop -1 -i "$4" -af "aresample=48000,volume=-18dB,apad" -t 7200 -ac 2 -c:a pcm_s16le "$out/music.wav"
  else
    # Phrases of shaped pink noise with pauses, each voice its own; chords for the music.
    for v in a:1 b:2 c:3; do
      wav -f lavfi -i "anoisesrc=c=pink:r=48000:a=0.35:s=${v#*:}" -af "volume='if(lt(mod(t+${v#*:}*0.9,2.7),2.0),0.6+0.4*sin(2*PI*3.1*t),0.01)':eval=frame" \
          -t 7200 -ac 1 -c:a pcm_s16le "$out/voice-${v%%:*}.wav"
    done
    wav -f lavfi -i "aevalsrc=0.04*sin(2*PI*220*t)+0.03*sin(2*PI*277.2*t)+0.03*sin(2*PI*329.6*t)|0.04*sin(2*PI*220*t)+0.03*sin(2*PI*329.6*t):s=48000" \
        -t 7200 -c:a pcm_s16le "$out/music.wav"
  fi
  JAMMER_PERF_DIR="$out" scripts/test.sh --filter PerfMaterialTests | grep "PERF" || true
fi
# And a short document: the first 90 s of the first voice.
[[ -f "$out/short.wav" && -z "${PERF_FRESH:-}" ]] || ffmpeg -v error -y -i "$out/voice-a.wav" -t 90 -c:a pcm_s16le "$out/short.wav"

# The clip light's look for full scale without the app, in Release: the whole mix against ClipScan.
JAMMER_PERF_DIR="$out" scripts/test.sh -c release -Xswiftc -enable-testing --filter "PerfMaterialTests/clipLight" 2>&1 | grep "PERF" || true

"$tools/with-build-lock.sh" jammer --wait "${BUILD_WAIT:-3600}" -- \
  xcodebuild -project Jammer.xcodeproj -scheme Jammer -configuration Release -derivedDataPath build/dd-perf \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= build > "$out/build.log" 2>&1 \
  || { echo "perf: the Release build failed; see $out/build.log" >&2; exit 1; }

"$tools/with-gui-lock.sh" jammer --wait 1800 -- "$tools/run-supervised.sh" --timeout 1200 -- \
  env -u OPENROUTER_API_KEY JAMMER_APP_BUNDLE="$root/build/dd-perf/Build/Products/Release/Jammer.app" JAMMER_LANG=en \
      JAMMER_ARGS="-AppleInterfaceStyle Dark -AppleLocale en_US" \
  scripts/with-app.sh scripts/perf-measure.sh "$out" "$out/latest.tsv"
