#!/bin/bash
# FOX OS capture helper for test builds (replaces the shipped fox-capture.sh).
# Runs only when the kernel command line carries fox.capture=1. Screenshots the
# running session with spectacle and uploads every shot to the boot-test runner's
# receiver, which saves them into received/ so they reach the artifact. Everything
# it reports also goes to /dev/console, which on a test boot is the serial port.
OUT=/run/fox-capture
mkdir -p "$OUT"; chmod 777 "$OUT"
C=/dev/console
say() { echo "FOXCAP: $*" > "$C" 2>/dev/null; }
diag() { say "=== $1"; say "$2"; }
UP=http://10.0.2.2:8899/
SHOT_GAP=${FOXCAP_GAP:-4}
SHOTS=${FOXCAP_SHOTS:-90}

say "service started"
say "cmdline: $(cat /proc/cmdline)"
say "dri: $(ls /dev/dri 2>/dev/null | tr '\n' ' ')"

for i in $(seq 1 300); do
  [ -S /run/user/1000/wayland-0 ] && break
  sleep 3
done
say "session socket: wayland=$([ -S /run/user/1000/wayland-0 ] && echo yes || echo no) x11=$([ -e /tmp/.X11-unix/X0 ] && echo yes || echo no)"
say "sessions: $(loginctl list-sessions --no-legend 2>/dev/null | tr '\n' '|')"

diag "sddm unit" "$(systemctl is-active sddm 2>&1)"
diag "sddm log" "$(journalctl -b -u sddm --no-pager 2>/dev/null | tail -45 | tr '\n' '|')"
diag "procs" "$(pgrep -a 'plasmashell|kwin_wayland|sddm|Xorg' 2>/dev/null | head -8 | tr '\n' '|')"
diag "qt" "$(journalctl -b --no-pager 2>/dev/null | grep -iE 'qml|qt.qpa|opengl|egl|wayland.*error|segfault|core dump' | tail -30 | tr '\n' '|')"
diag "panel" "$(ls -l /home/mizo/.config/plasma-org.kde.plasma.desktop-appletsrc /home/mizo/.config/plasmashellrc 2>&1 | tr '\n' '|')"
diag "tier" "$(systemctl is-active horusos-tier.service 2>&1) $(cat /var/lib/horusos/tier 2>/dev/null) $(grep -h '^effects' /usr/share/sddm/themes/v7x-oasis/theme.conf.user 2>/dev/null)"

n=0
while [ "$n" -lt "$SHOTS" ]; do
  n=$((n+1))
  if [ -S /run/user/1000/wayland-0 ]; then
    runuser -u mizo -- env XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-0 \
      spectacle -b -n -f -o "$OUT/shot-$n.png" >"$OUT/shot.log" 2>&1
  else
    runuser -u mizo -- env DISPLAY=:0 XAUTHORITY=/home/mizo/.Xauthority \
      spectacle -b -n -f -o "$OUT/shot-$n.png" >"$OUT/shot.log" 2>&1
  fi
  if [ -s "$OUT/shot-$n.png" ]; then
    SZ=$(stat -c%s "$OUT/shot-$n.png")
    NAME=$(printf 'shot-%03d.png' "$n")
    if curl -sS -m 30 -X POST -H "X-Fox-Name: $NAME" --data-binary "@$OUT/shot-$n.png" "$UP" >/dev/null 2>&1; then
      say "shot $n uploaded $SZ bytes"
    else
      say "shot $n UPLOAD FAILED $SZ bytes"
    fi
    rm -f "$OUT/shot-$n.png"
  else
    say "shot $n failed: $(head -3 "$OUT/shot.log" 2>/dev/null | tr '\n' '|')"
  fi
  sleep "$SHOT_GAP"
done
diag "procs at end" "$(pgrep -a 'plasmashell|kwin_wayland' 2>/dev/null | head -4 | tr '\n' '|')"
say "service done"
