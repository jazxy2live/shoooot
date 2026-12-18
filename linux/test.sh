#!/bin/sh
# Runs the built app on a Linux desktop, with a fake phone, and takes pictures of it.
# Usage, from the top folder, on a running X display with a D-Bus session:
#   linux/test.sh <folder with the app in it> <folder for the pictures>
set -u
app=$(cd "$1" && pwd)/shoooot
out=$2
mkdir -p "$out"
failures=''
check() { if eval "$2" >/dev/null 2>&1; then echo "  ok    $1"; else echo "  WRONG $1"; failures="$failures; $1"; fi; }
picture() { import -window root "$out/$1.png"; }
data="$HOME/.local/share/shoooot"
phone() { node protocol/fake-phone.mjs "$data/pair.key" "$port" "$@" 2>&1; }
far_phone() { node protocol/fake-phone.mjs "$data/pair.key" "far:$PWD/far/target/release/examples/call" "$@" 2>&1; }
pair_window() { xdotool search --onlyvisible --name '^Shoooot$' 2>/dev/null | head -n 1; }
# Where the car is: the leftmost of its red, near the top of the screen.
car_x() {
  python3 - "$1" <<'EOF'
import sys
from PIL import Image
image = Image.open(sys.argv[1]).convert("RGB")
xs = [x for x in range(image.width) for y in range(40, 130, 6) if (lambda p: p[0] > 190 and p[1] < 60 and p[2] < 70)(image.getpixel((x, y)))]
print(min(xs) if xs else -1)
EOF
}

samples=$(mktemp -d)
cp docs/card.png "$samples/Card.png"
cp docs/touch-icon.png "$samples/Icon.png"
cp NOTICE "$samples/Notes.txt"
cp docs/card.png "$samples/Far.png"

"$app" &
run=$!
i=0
while [ $i -lt 30 ] && [ -z "$(pair_window)" ]; do sleep 1; i=$((i + 1)); done
echo "        on screen after about $i s"
sleep 1
port=$(ss -ltnpH 2>/dev/null | awk '/shoooot/ { n = split($4, part, ":"); print part[n]; exit }')
check "listens (port $port)" '[ -n "$port" ]'
check 'shows the pairing code' '[ -n "$(pair_window)" ]'
picture 1-pair
check 'serves the setup page' 'curl -fsS "http://127.0.0.1:$port/" | grep -q "Install Shoooot"'
check 'serves nothing else' '[ "$(curl -s -o /dev/null -w "%{http_code}" --path-as-is "http://127.0.0.1:$port/../pair.key")" = 404 ]'

check 'meets a phone' 'phone hello "Pixel 9" | grep -qx ok'
sleep 1
picture 2-welcome
window=$(pair_window)
xdotool windowactivate --sync "$window" key Return 2>/dev/null
sleep 1
check 'closes the welcome with Enter' '[ -z "$(pair_window)" ]'

phone send "$samples/Card.png" "$samples/Icon.png" "$samples/Notes.txt" 'text:Gate code is 2290. Ring twice, the bell is shy.' \
  'link:https://www.openstreetmap.org/directions' >"$samples/sent" &
sleep 1.2
picture 3-printing
wait $!
sed 's/^/        /' "$samples/sent"
check 'takes everything' '[ "$(grep -cE ": (ok|have)$" "$samples/sent")" = 5 ]'
sleep 4
picture 4-printed
check 'keeps files byte for byte' 'cmp "$(find "$data/items" -name Card.png | head -n 1)" docs/card.png'

# As if from mobile data: nothing but the key, by way of the internet.
i=0
while [ $i -lt 30 ] && ! far_phone hello 'Pixel 9' | grep -qx ok; do sleep 2; i=$((i + 1)); done
check "can be reached from another network (after about $((i * 2)) s)" '[ $i -lt 30 ]'
far_phone send "$samples/Far.png" 'text:Sent from far away' >"$samples/far"
sed 's/^/        /' "$samples/far"
check 'takes things from another network' '[ "$(grep -cE ": (ok|have)$" "$samples/far")" = 2 ]'
check 'byte for byte as well' 'cmp "$(find "$data/items" -name Far.png | head -n 1)" docs/card.png'
head -c 32 /dev/urandom >"$samples/stranger.key"
check 'and not from a stranger' '! node protocol/fake-phone.mjs "$samples/stranger.key" "far:$PWD/far/target/release/examples/call" hello Stranger'

sleep 2
picture 5-everything
xdotool key ctrl+alt+7
sleep 1.5
picture 6-away
xdotool key ctrl+alt+7
sleep 1.5
picture 7-back
check 'Ctrl+Alt+7 sends it away and brings it back' '[ "$(car_x "$out/6-away.png")" = -1 ] && [ "$(car_x "$out/7-back.png")" -gt 0 ]'

# Into a folder: everything, by its handle on the road.
dropped=$(mktemp -d)
pcmanfm --no-desktop "$dropped" >/dev/null 2>&1 &
files=$!
sleep 4
xdotool search --sync --onlyvisible --class pcmanfm windowmove 60 320 windowsize 900 520 >/dev/null 2>&1
sleep 1
x=$(car_x "$out/7-back.png")
if [ "$x" -gt 0 ]; then
  handle=$((x - 5 + 240 + 8 + 30))
  xdotool mousemove "$handle" 153 sleep 0.3 mousedown 1
  for step in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    xdotool mousemove $((handle - (handle - 500) * step / 20)) $((153 + (600 - 153) * step / 20)) sleep 0.04
  done
  sleep 0.5
  xdotool mouseup 1
  sleep 2
fi
picture 7b-dragged
check 'drags everything into a folder' '[ "$(ls "$dropped" | wc -l)" -ge 3 ] && cmp "$dropped/Card.png" docs/card.png'
kill $files 2>/dev/null
xdotool mousemove 300 900

phone listen 40 >"$samples/heard" &
listening=$!
sleep 3
printf 'Copied on Linux' | xclip -selection clipboard
sleep 1
xdotool key ctrl+alt+8
sleep 2
picture 8-sent-copied
xdotool key ctrl+alt+8
sleep 1
picture 9-not-twice
printf 'file://%s\n' "$samples/Notes.txt" | xclip -selection clipboard -t text/uri-list
sleep 1
xdotool key ctrl+alt+8
sleep 2
picture 10-sent-file

# The settings button, on the road under the car.
picture 11-before-menu
x=$(car_x "$out/11-before-menu.png")
if [ "$x" -gt 0 ]; then
  xdotool mousemove $((x + 14 + 28 + 14)) 153 click 1
  sleep 1
  picture 12-menu
  xdotool key Escape
fi
wait $listening
sed 's/^/        phone: /' "$samples/heard"
check 'Ctrl+Alt+8 sends what was copied' '[ "$(grep -c "Copied on Linux" "$samples/heard")" -ge 1 ]'
check '... but only once' '[ "$(grep -c "Copied on Linux" "$samples/heard")" = 1 ]'
check 'Ctrl+Alt+8 sends copied files' 'grep -q "got file Notes.txt" "$samples/heard"'
check 'still running' 'kill -0 $run'
if [ -f "$data/errors.txt" ]; then head -n 40 "$data/errors.txt"; failures="$failures; errors while running"; fi
kill $run
sleep 1

# Its place among the apps.
place=$(mktemp -d)
check 'adds itself to the apps' 'HOME=$place XDG_DATA_HOME= "$app" --install && grep -q "Exec=\"$app\"" "$place/.local/share/applications/io.github.jazxy2live.Shoooot.desktop" && [ -s "$place/.local/share/icons/hicolor/256x256/apps/io.github.jazxy2live.Shoooot.png" ] && [ -L "$place/.local/bin/shoooot" ]'

# Everything again in the dark, and with GNOME's own shortcuts.
rm -rf "$data"
GTK_THEME=Adwaita:dark XDG_CURRENT_DESKTOP=GNOME "$app" &
run=$!
i=0
while [ $i -lt 30 ] && [ -z "$(pair_window)" ]; do sleep 1; i=$((i + 1)); done
sleep 1
picture 13-dark-pair
check 'meets a phone in the dark' 'phone hello "Pixel 9" | grep -qx ok'
sleep 1
picture 14-dark-welcome
check 'gives GNOME its shortcuts' 'gsettings get org.gnome.settings-daemon.plugins.media-keys custom-keybindings | grep -q shoooot-send'
check '... that run it' 'gsettings get org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/shoooot-send/ command | grep -q -- "--send"'
check 'starts at login once paired' '[ -f "${XDG_CONFIG_HOME:-$HOME/.config}/autostart/io.github.jazxy2live.Shoooot.desktop" ]'
check 'still running in the dark' 'kill -0 $run'
if [ -f "$data/errors.txt" ]; then head -n 40 "$data/errors.txt"; failures="$failures; errors in the dark"; fi
kill $run

if [ -n "$failures" ]; then
  echo
  echo "Wrong:${failures#;}"
  exit 1
fi
echo
echo "All good."
