#!/bin/zsh
# A key saved or removed in one place is seen at once where it is shown (the series' COMFORT 81): Berget's key saved in
# a document's assistant settings while Settings › Paid Services is open, and removed there, and the assistant's
# settings (a popover, read again each time it opens) after each. With a made-up key, in a test copy whose keys are held
# in memory, and the app run without a network (scripts/no-network.sb), so nothing leaves the Mac: Berget's model list
# can't be fetched, and what the popover says about that tells whether it asked with a key or without.
#
#   <lock tool> jammer -- env JAMMER_WRAP="sandbox-exec -f scripts/no-network.sb" \
#       JAMMER_ARGS="-assistant.source berget -AppleInterfaceStyle Dark" scripts/with-app.sh scripts/test-key-changes.sh
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
ax=$root/build/tools/ax keys=$root/build/tools/keys front=$root/build/tools/front
B="http://127.0.0.1:$JAMMER_PORT/api/v1"
t() { "$root/scripts/l10n.sh" "$@"; }
fail() { echo "test-key-changes: $*"; exit 1; }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
ffmpeg -v error -f lavfi -i "sine=f=440:d=3:r=48000" -c:a pcm_s16le "$work/keytest.wav" || fail "no test file"
open -a "$JAMMER_APP" "$work/keytest.wav"
for _ in {1..100}; do [[ "$(curl -s "$B/documents" | grep -c keytest)" != 0 ]] && break; sleep 0.1; done
win=keytest
sleep 1
"$front" "$JAMMER_PID" >/dev/null || fail "Jämmer didn't come to the front"
"$ax" "$JAMMER_PID" raise "$win" || fail "no document window"
popover() { # opens the assistant's settings (View › Show Assistant first when the panel is hidden)
  "$ax" "$JAMMER_PID" raise "$win"
  if ! "$ax" "$JAMMER_PID" press "$win" "$(t assistant.settings.ax)"; then
    "$keys" "$JAMMER_PID" cmd+opt a || fail "keys"
    sleep 0.5
    "$ax" "$JAMMER_PID" press "$win" "$(t assistant.settings.ax)" || fail "no button for the assistant's settings"
  fi
}
needs="${$(t assistant.list.needsKey)//\%@/Berget}"
field="${$(t assistant.key)//\%@/Berget}"
saved="$(t assistant.key.saved)"
settings="$(t settings.title)"
texts() { "$ax" "$JAMMER_PID" texts "$1"; }
wait_for() { # <what> <window> <has|hasnt> <text>: up to 5 s
  local what=$1 w=$2 how=$3 text=$4
  for _ in {1..50}; do
    if [[ $how == has ]]; then [[ "$(texts "$w")" == *"$text"* ]] && return 0; else [[ "$(texts "$w")" != *"$text"* ]] && return 0; fi
    sleep 0.1
  done
  echo "--- the window \"$w\" says:"; texts "$w"; fail "$what"
}

popover
wait_for "the assistant's settings don't say Berget needs a key, with none saved" "$win" has "$needs"
wait_for "the key field doesn't ask for Berget's key" "$win" has "[field] $field"
echo "test-key-changes: no key: the assistant's settings say \"$needs\" and the field asks for one"

# Settings › Paid Services opened, and left open.
"$keys" "$JAMMER_PID" cmd , || fail "keys"
for _ in {1..30}; do "$ax" "$JAMMER_PID" window-frame "$settings" >/dev/null && break; sleep 0.1; done
"$ax" "$JAMMER_PID" press "$settings" "$(t paid.settings.tab)" || fail "no Paid Services tab"
wait_for "Settings says Berget's key is saved, with none" "$settings" has "[field] $(t paid.berget.key)"

# A made-up key saved in the document's assistant settings: Settings, still open, follows.
popover
"$ax" "$JAMMER_PID" focus-field "$win" assistant.key || fail "no key field in the assistant's settings"
"$keys" "$JAMMER_PID" text "made-up-key-for-a-test" || fail "keys"
"$ax" "$JAMMER_PID" press "$win" "$(t button.done)" || fail "no Done"
wait_for "Settings › Paid Services, open, doesn't say Berget's key is saved after it was saved in a document" "$settings" has "[field] $(t paid.berget.saved)"
echo "test-key-changes: saved in a document's assistant settings: Settings › Paid Services, open all along, says it is saved"
popover
wait_for "the assistant's settings still say Berget needs a key after one was saved" "$win" hasnt "$needs"
wait_for "the assistant's key field doesn't say a key is saved" "$win" has "[field] $saved"
echo "test-key-changes: and the assistant's settings, opened again, asked for the list with the key (offline it says so) and say it is saved"

# Removed in Settings (the second Remove Key: ElevenLabs' comes first).
"$ax" "$JAMMER_PID" raise "$settings"
"$ax" "$JAMMER_PID" press "$settings" "$(t paid.elevenlabs.remove)" 2 || fail "no Remove Key for Berget"
wait_for "Settings still says Berget's key is saved after Remove Key" "$settings" has "[field] $(t paid.berget.key)"
popover
wait_for "the assistant's settings don't say Berget needs a key after it was removed" "$win" has "$needs"
wait_for "the assistant's key field doesn't ask for a key again" "$win" has "[field] $field"
echo "test-key-changes: removed in Settings: the assistant's settings are back to \"$needs\""
curl -s -X DELETE -H "X-Jammer-Agent: 1" "$B/documents/$(curl -s "$B/documents" | python3 -c 'import json,sys; print(json.load(sys.stdin)["documents"][0]["id"])')" >/dev/null
echo "test-key-changes: green"
