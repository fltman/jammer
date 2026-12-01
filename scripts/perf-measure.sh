#!/bin/zsh
# The measurements for docs/PERFORMANCE.md, run inside scripts/with-app.sh on a guest (scripts/perf.sh starts it):
# opens <dir>/Perf.jammer (scripts/perf.sh makes it: two hours, four tracks, a transcript) and times from outside,
# through the agent API, what a user waits for. Writes "what<TAB>value<TAB>note" lines to <out>.
#
#   perf-measure.sh <dir> <out.tsv>
#
# Cold means the peak indexes have to be built: the WAVs are touched first, so no cached index fits them. CPU is
# top's per-second figure for the app (100 % = one core), memory the app's footprint. Playback is at −40 dB on the
# master (undone after); the zoom and the scrolling are keys sent to the guest only, after a check that it is in
# front (build/tools/keys).
set -u
zmodload zsh/datetime
dir=$1 out=$2
root="$(cd "$(dirname "$0")/.." && pwd)"
P=$JAMMER_PID B=http://127.0.0.1:$JAMMER_PORT/api/v1 H='X-Jammer-Agent: 1'
keys=$root/build/tools/keys front=$root/build/tools/front
app=$(ps -o comm= -p $P); app=${app%/Contents/MacOS/*}
: > "$out"
row() { printf '%s\t%s\t%s\n' "$1" "$2" "${3:-}" | tee -a "$out"; }
json() { python3 -I -c "import json,sys; d=json.load(sys.stdin); $1"; }
post() { curl -s -X POST -H "$H" "$@"; }
since() { printf '%.2f s' $(( EPOCHREALTIME - $1 )); }
footprint_mb() { footprint -p $P 2>/dev/null | awk '/Footprint:/ { v=$(NF-5); u=$(NF-4); if (u=="GB") v*=1024; if (u=="KB") v/=1024; printf "%.0f MB", v; exit }'; }
# CPU over the next $1 seconds while something else runs: mean and peak of top's samples (the first, a total since
# start, left out).
cpu() { top -l $(( $1 + 1 )) -s 1 -pid $P -stats cpu 2>/dev/null | awk '/^[0-9.]+ *$/ { n++; if (n>1) { s+=$1; if ($1>m) m=$1; c++ } } END { if (c) printf "mean %.0f %%, peak %.0f %%", s/c, m; else print "no samples" }'; }
waveform_ready() { curl -s "$B/documents/$1/waveform?start=0&end=1&width=10" | json "print('no' if d.get('waveform',{}).get('readFrom') else 'yes')"; }

row "Memory, no document" "$(footprint_mb)"

open_project() {   # $1 cold|warm
  local t0=$EPOCHREALTIME id=""
  # By this copy's own path: by its bundle id, Launch Services may start another copy with the same id.
  open -a "$app" "$dir/Perf.jammer"
  while [[ -z "$id" ]]; do id=$(curl -s "$B/documents" | json "print(next((x['id'] for x in d['documents']), ''))" 2>/dev/null); [[ -n "$id" ]] || sleep 0.05; done
  row "Open ($1)" "$(since $t0)" "until the API lists the document"
  local peaks_cpu=""; [[ $1 == cold ]] && { cpu 10 > "$out.cpu" & }
  while [[ "$(waveform_ready $id)" != yes ]]; do sleep 0.1; done
  row "Waveform and peaks ready ($1)" "$(since $t0)" "from the open; four sources, 2 h each"
  [[ $1 == cold ]] && { wait; row "CPU while the peaks are built" "$(cat "$out.cpu")" "the first 10 s"; rm -f "$out.cpu"; }
  row "Memory with the document open ($1)" "$(footprint_mb)"
  D=$id
}

touch "$dir"/Perf.jammer/Media/*.wav
open_project cold
row "CPU, document open, idle" "$(cpu 5)"

# Loudness of the whole document, and Normalize (one step, undone).
t0=$EPOCHREALTIME; L=$(curl -s "$B/documents/$D/analysis" | json "a=d.get('analysis',d); print(a.get('integratedLUFS'))")
row "Measure loudness, whole document" "$(since $t0)" "integrated $L LUFS"
t0=$EPOCHREALTIME; r=$(post -H 'Content-Type: application/json' -d '{"steps":[{"op":"normalize","params":{"target":"loudness","level":-16}}]}' "$B/documents/$D/steps" | json "print(d.get('error',{}).get('message','ok'))")
row "Normalize to −16 LUFS, whole document" "$(since $t0)" "$r"
post -o /dev/null "$B/documents/$D/undo"

# Remove Fillers: what Edit › Remove Filler Words does, the filler words' ids to delete_words.
t0=$EPOCHREALTIME; ids=$(curl -s "$B/documents/$D/transcript" | json "
F={'eh','ehm','ehh','öh','öhm','öhh','äh','ähm','hm','hmm','mm','um','umm','uh','uhm','er','erm'}
w=[x['id'] for x in d['words'] if x['text'].lower().strip('.,!?') in F]; print(json.dumps(w))")
n=$(print -r -- "$ids" | json "print(len(d))")
row "Read the transcript" "$(since $t0)" "$n fillers among the words"
t0=$EPOCHREALTIME; r=$(post -H 'Content-Type: application/json' -d "{\"steps\":[{\"op\":\"delete_words\",\"params\":{\"words\":$ids}}]}" "$B/documents/$D/steps" | json "print(d.get('error',{}).get('message','ok'))")
row "Remove Fillers ($n words, ripple on four tracks)" "$(since $t0)" "$r"
row "Memory after Remove Fillers" "$(footprint_mb)"
row "CPU in the 10 s after an edit" "$(cpu 10)" "the clip light's look for full scale, 1.5 s after the last change"
t0=$EPOCHREALTIME; post -o /dev/null "$B/documents/$D/undo"; row "Undo Remove Fillers" "$(since $t0)"

# Playback, quietly.
post -o /dev/null -H 'Content-Type: application/json' -d '{"steps":[{"op":"set_master","params":{"gainDB":-40}}]}' "$B/documents/$D/steps"
"$front" $P 5 >/dev/null
post -o /dev/null -H 'Content-Type: application/json' -d '{"at":1800}' "$B/documents/$D/play"
row "CPU, playback (whole document in view)" "$(cpu 10)"
u=$(post "$B/documents/$D/stop" | json "u=d.get('underruns',0); print(u if isinstance(u,int) else len(u))"); row "Underruns in that playback" "$u"

# Zoom in and out with the keys, then scroll by moving the playhead (→ is one second), then play zoomed in, where
# the view follows the playhead.
if "$front" $P 5 >/dev/null; then
  ( for i in {1..12}; do "$keys" $P cmd + >/dev/null; sleep 0.4; done; for i in {1..12}; do "$keys" $P cmd - >/dev/null; sleep 0.4; done ) &
  row "CPU, zooming in and out (⌘+ ×12, ⌘− ×12)" "$(cpu 10)"; wait
  for i in {1..8}; do "$keys" $P cmd + >/dev/null; sleep 0.2; done
  ( for i in {1..40}; do "$keys" $P code 124 >/dev/null; sleep 0.2; done ) &
  row "CPU, scrolling zoomed in (→ ×40, 1 s each)" "$(cpu 8)"; wait
  post -o /dev/null -H 'Content-Type: application/json' -d '{"at":3600}' "$B/documents/$D/play"
  row "CPU, playback zoomed in, view following" "$(cpu 10)"
  u=$(post "$B/documents/$D/stop" | json "u=d.get('underruns',0); print(u if isinstance(u,int) else len(u))"); row "Underruns in that playback" "$u"
  "$keys" $P cmd 0 >/dev/null
else
  row "Zoom and scroll" "not measured" "the guest wasn't in front"
fi
post -o /dev/null "$B/documents/$D/undo"   # the master's gain

# Again with the peak indexes cached.
curl -s -X DELETE -H "$H" "$B/documents/$D" >/dev/null; sleep 3
row "Memory after closing it" "$(footprint_mb)"
open_project warm
curl -s -X DELETE -H "$H" "$B/documents/$D" >/dev/null

# A short document beside it (90 s on one track): what playing and an edit cost where the length doesn't count.
if [[ -f "$dir/short.wav" ]]; then
  sleep 2
  S=$(post -H 'Content-Type: audio/wav' --data-binary @"$dir/short.wav" "$B/documents?name=Short" | json "print(d['document']['id'])")
  sleep 3
  "$front" $P 5 >/dev/null
  post -o /dev/null -H 'Content-Type: application/json' -d '{"steps":[{"op":"delete","params":{"start":30,"end":30.3}}]}' "$B/documents/$S/steps"
  row "Short document: CPU in the 10 s after an edit" "$(cpu 10)" "90 s, one track"
  post -o /dev/null -H 'Content-Type: application/json' -d '{"steps":[{"op":"set_master","params":{"gainDB":-40}}]}' "$B/documents/$S/steps"
  post -o /dev/null -H 'Content-Type: application/json' -d '{"at":5}' "$B/documents/$S/play"
  row "Short document: CPU, playback" "$(cpu 10)"
  post -o /dev/null "$B/documents/$S/stop"
  post -o /dev/null "$B/documents/$S/undo"; post -o /dev/null "$B/documents/$S/undo"
fi
exit 0
