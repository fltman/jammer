#!/bin/zsh
# The app's accent colour where a control is accented: pictures of the main windows and sheets with their accented
# controls showing (a selection, a focused field, a default button, checkboxes, pop-ups, segmented controls, sliders,
# the omnibar's and the history's selected rows, the mixer's toggles), a contact sheet of them, and build/tools/bluescan
# over every picture: a control that has fallen back to the system's blue fails it. Jämmer's colour is #2ef2d8
# (App/Assets.xcassets/AccentColor; Theme.neon), the icon's turquoise.
#
#   <the-apps>/tools/with-gui-lock.sh jammer -- <the-apps>/tools/run-supervised.sh --timeout 900 -- \
#     env -u OPENROUTER_API_KEY JAMMER_ARGS="-AppleInterfaceStyle Dark -AppleLocale en_US -agent.splashAtLaunch NO" \
#     scripts/with-app.sh scripts/accent-shots.sh <data> <out>
#
# <data> as for scripts/site-shots.sh (its site/ folder). Writes <out>/<name>.png, <out>/contact-sheet.png, and exits 1
# when bluescan finds the system's blue in a picture. Run it a second time with "-AppleAccentColor 5" added to JAMMER_ARGS:
# the test copy then has a purple system accent of its own (the argument domain; the Mac's setting is never touched), and
# it fails where the purple shows anywhere but the focused control's focus ring and text selection, which keep the user's
# colour: Jämmer stays turquoise whatever the user has chosen (App/Accent.swift). Keys only to the test copy's pid after a check that it is in front
# (build/tools/keys); never System Events.
data=${1:?the folder with the test material}; out=${2:?a folder for the pictures}
root="$(cd "$(dirname "$0")/.." && pwd)"; tools="$root/../the-apps/tools"
AX="$tools/axaudit/axaudit"; SM="$tools/safemenu/safemenu"; SP="$tools/safepointer/safepointer"
P=$JAMMER_PID; B=http://127.0.0.1:$JAMMER_PORT/api/v1; H='X-Jammer-Agent: 1'; site="$data/site"
gt="$root/build/tools"
[[ -x "$gt/bluescan" ]] || { echo "accent-shots: build/tools/bluescan is missing; run scripts/build-gui-tools.sh first." >&2; exit 1; }
mkdir -p "$out"; rm -f "$out"/*.png(N) "$out/focused.txt"

front() { "$gt/front" $P 5 >/dev/null || { echo "accent-shots: the test copy isn't in front; stopping before a key goes elsewhere." >&2; exit 1; }; sleep 0.3; }
key() { front; "$gt/keys" $P "$@" >/dev/null || exit 1; sleep 0.3; }
t() { "$root/scripts/l10n.sh" "$1"; }
menu() { front; "$SM" --pid $P "$@" >/dev/null || echo "   (menu not pressed: $*)"; sleep 1.2; }
post() { curl -s -m 120 -X POST -H "$H" "$@"; }
json() { python3 -c "import json,sys; d=json.load(sys.stdin); $1" 2>/dev/null; }
open_audio() { post -H 'Content-Type: audio/wav' --data-binary @"$1" "$B/documents?name=$2" | json "print(d['document']['id'])"; }
add_track() { post -o /dev/null -H 'Content-Type: audio/wav' --data-binary @"$2" "$B/documents/$1/tracks?name=$3"; }
steps() { post -H 'Content-Type: application/json' -d "{\"steps\":[$2]}" "$B/documents/$1/steps" >/dev/null; }
size() { front; "$gt/ax" $P set-window-frame "$1" 30 40 1480 880; sleep 0.8; key cmd 0; sleep 0.5; }
shot() {
  local why; why=$("$root/build/winshot" --pid $P ${2:+--only "$2"} "$out/$1.png" 2>&1 >/dev/null) || { echo "   $1: no picture ($why)"; return; }
  echo "   $1.png"
  # The focused control, where its focus ring and text selection keep the user's colour: in the picture's pixels, with
  # 6 points round it for the ring.
  local f=($("$gt/ax" $P focused-frame "${2:-}")) wf=($("$gt/ax" $P window-frame "${2:-}"))
  local px=$(sips -g pixelWidth "$out/$1.png" 2>/dev/null | awk '/pixelWidth/ {print $2}')
  # Only a control: a focused list, scroll area or window (a quarter of the window or more) draws no ring of its own,
  # and leaving it out would hide everything in it.
  if (( ${#f} == 4 && ${#wf} == 4 && ${wf[3]} > 0 && f[3] * f[4] * 4 < wf[3] * wf[4] )); then
    local k=$(( px / ${wf[3]} ))
    echo "$1 $(( (f[1] - 6) * k )),$(( (f[2] - 6) * k )),$(( (f[3] + 12) * k )),$(( (f[4] + 12) * k ))" >> "$out/focused.txt"
  fi
}
at() { "$AX" --pid $P --all | grep -F -- "$1" | grep -o 'at [0-9-]*,[0-9-]*' | head -1 | sed 's/at //; s/,/ /'; }

D=$(open_audio "$site/Episode 7.wav" "Episode"); sleep 1
add_track $D "$site/Music bed.wav" "Music"; sleep 1; size "Episode"
steps $D '{"op":"add_marker","params":{"at":0.1,"name":"Intro"}},{"op":"gain","params":{"db":-1}},{"op":"select","params":{"start":5.2,"end":9.6}}'
sleep 1
# The timeline with a selection and the keyboard (its focus ring), the toolbar and the transport.
front; shot 01-window "Episode"
# The assistant's field with the keyboard and a few words in it.
key cmd+opt a; sleep 0.6; key text "make it louder"; sleep 0.4
shot 02-assistant-field "Episode"
key cmd a; key code 51; key code 53; sleep 0.4
# The omnibar open, its first row selected.
key cmd k; sleep 0.6; key text "loop"; sleep 0.6
shot 03-omnibar "Episode"
key code 53; key code 53; sleep 0.4
# History, its current step.
menu "$(t menu.view)" "$(t view.history)"; sleep 0.8
shot 04-history "Episode"
front; "$gt/ax" $P raise "History"; key cmd w; sleep 0.5; "$gt/ax" $P raise "Episode"; sleep 0.4
# Sheets with a default button, fields, a slider and pop-ups.
menu "$(t menu.audio)" "$(t audio.echo)"; sleep 0.8
shot 05-echo-sheet "Episode"; key code 53; sleep 0.5
menu "$(t menu.audio)" "$(t audio.limit)"; sleep 0.8
shot 06-limit-peaks "Episode"; key code 53; sleep 0.5
menu "$(t menu.transport)" "$(t audio.setTempo)"; sleep 0.8
shot 06b-set-tempo "Episode"; key code 53; sleep 0.5
# The mixer: faders, pans, mute and solo.
menu "$(t menu.track)" "$(t audio.mixer)"; sleep 1.5
front; "$gt/ax" $P set-window-frame Mixer 50 120 1400 520; sleep 1
shot 07-mixer "Mixer"; key cmd w; sleep 0.6
# Settings, each pane: checkboxes, pop-ups, segmented controls, buttons.
post -o /dev/null -H 'Content-Type: application/json' -d '{"pane":"models"}' "$B/settings/open"; sleep 1.5
shot 08-settings-models "$(t settings.title)"
n=9
for pane in settings.agents paid.settings.tab voiceProfiles.settings.tab; do
  front; "$gt/ax" $P press "$(t settings.title)" "$(t $pane)" || echo "   (the $pane tab wasn't pressed)"; sleep 1
  shot "$(printf %02d $n)-settings-$(t $pane | tr -d " ")" "$(t settings.title)"; n=$((n + 1))
done
# Export last: its panel is drawn by macOS in a process of its own, which keys to the app can't close (docs/STRESS.md).
"$gt/ax" $P raise "Episode"; sleep 0.4
menu "$(t menu.file)" "$(t file.export)"; sleep 1.5
shot 12-export "Episode"

# The contact sheet: every picture, four across, with its name.
pics=("$out"/[0-9]*.png(N))
if (( ${#pics} )); then
  magick montage -background '#1b1d20' -fill '#c8c8c8' -pointsize 22 -label '%t' "${pics[@]}" -geometry 720x450+16+16 -tile 4x "$out/contact-sheet.png" \
    && echo "   contact-sheet.png"
fi
echo "bluescan, the system's blue:"
"$gt/bluescan" "${pics[@]}"; blue=$?
# Run with a purple system accent (JAMMER_ARGS with -AppleAccentColor 5, the argument domain: the Mac's own setting is
# never touched), the purple may show only in the focused control's focus ring and text selection.
# Still NSAlert sheets: AppKit draws an alert's default button in the system accent whatever bezelColor says, so their
# purple is reported, not failed, until each is made Jämmer's own SwiftUI sheet (the coordinator, 2026-12-01). Take a
# picture off this list when its sheet is. Echo, Limit Peaks and Set Tempo are (App/AskSheet.swift).
alerts=()
purple=0
if [[ " ${JAMMER_ARGS:-} " == *" -AppleAccentColor 5 "* ]]; then
  echo "bluescan, the system accent (purple), but for the focused control:"
  for pic in "${pics[@]}"; do
    ex=$(awk -v n="${pic:t:r}" '$1 == n {print $2}' "$out/focused.txt" 2>/dev/null); exa=(); [[ -n "$ex" ]] && exa=(--except "$ex")
    if (( ${alerts[(Ie)${pic:t:r}]} )); then
      "$gt/bluescan" --hue 280-320 "${exa[@]}" "$pic" || echo "   (an NSAlert sheet, not yet Jämmer's own: reported, not failed)"
    else
      "$gt/bluescan" --hue 280-320 "${exa[@]}" "$pic" || purple=1
    fi
  done
fi
exit $(( blue || purple ))
