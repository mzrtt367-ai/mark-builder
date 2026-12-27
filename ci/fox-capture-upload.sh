#!/bin/bash
# FOX OS capture and diagnostics helper for test builds.
# Runs only when the kernel command line carries fox.capture=1. Everything it
# reports goes to /dev/console, which on a test boot is the serial port, so the
# runner's serial.log has it even when the screen shows nothing.
OUT=/run/fox-capture
mkdir -p "$OUT"; chmod 777 "$OUT"
C=/dev/console
say() { echo "FOXCAP: $*" > "$C" 2>/dev/null; }
diag() { say "=== $1"; say "$2"; }
UP=http://10.0.2.2:8899/
SHOT_GAP=${FOXCAP_GAP:-4}
SHOTS=${FOXCAP_SHOTS:-80}

u() { runuser -u mizo -- env XDG_RUNTIME_DIR=/run/user/1000 DISPLAY=:0 "$@" 2>/dev/null; }

procs() { pgrep -a 'plasmashell|kwin_wayland|sddm|xdg-desktop-portal' 2>/dev/null | head -6 | tr '\n' '|'; }

say "service started"
say "cmdline: $(cat /proc/cmdline)"
say "dri: $(ls /dev/dri 2>/dev/null | tr '\n' ' ')"

for i in $(seq 1 300); do
  [ -S /run/user/1000/wayland-0 ] && break
  sleep 3
done
say "session socket: wayland=$([ -S /run/user/1000/wayland-0 ] && echo yes || echo no) x11=$([ -e /tmp/.X11-unix/X0 ] && echo yes || echo no)"
say "sessions: $(loginctl list-sessions --no-legend 2>/dev/null | tr '\n' '|')"
say "graphical: $(systemctl is-active graphical.target sddm.service 2>&1 | tr '\n' ' ')"

diag "sddm unit" "$(systemctl is-active sddm 2>&1)"
diag "sddm log" "$(journalctl -b -u sddm --no-pager 2>/dev/null | tail -50 | tr '\n' '|')"
diag "procs" "$(procs)"
diag "plasma units" "$(journalctl -b --no-pager 2>/dev/null | grep -iE 'plasmashell|plasma-plasmashell|ksmserver|plasma_session' | tail -25 | tr '\n' '|')"
diag "qt" "$(journalctl -b --no-pager 2>/dev/null | grep -iE 'qml|qt.qpa|opengl|egl|wayland.*error|segfault|core dump' | tail -30 | tr '\n' '|')"
diag "panel" "$(ls -l /home/mizo/.config/plasma-org.kde.plasma.desktop-appletsrc /home/mizo/.config/plasmashellrc 2>&1 | tr '\n' '|')"
diag "tier" "$(systemctl is-active horusos-tier.service 2>&1) tier=$(cat /var/lib/horusos/tier 2>/dev/null) effects=$(grep -h '^effects' /usr/share/sddm/themes/v7x-oasis/theme.conf.user 2>/dev/null)"
diag "blanking" "$(grep -c . /etc/xdg/powermanagementprofilesrc 2>/dev/null) lines in powermanagementprofilesrc"

n=0
while [ "$n" -lt "$SHOTS" ]; do
  n=$((n+1))
  # keep the session from blanking or locking between shots
  u dbus-send --session --type=method_call --dest=org.freedesktop.ScreenSaver /ScreenSaver org.freedesktop.ScreenSaver.SimulateUserActivity >/dev/null 2>&1
  if [ -S /run/user/1000/wayland-0 ]; then
    runuser -u mizo -- env XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-0 \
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
    say "shot $n failed: $(head -2 "$OUT/shot.log" 2>/dev/null | tr '\n' '|')"
  fi
  if [ $((n % 10)) -eq 0 ]; then say "procs at shot $n: $(procs)"; fi
  sleep "$SHOT_GAP"
done
diag "procs at end" "$(procs)"
diag "plasmashell unit" "$(runuser -u mizo -- env XDG_RUNTIME_DIR=/run/user/1000 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus systemctl --user is-active plasma-plasmashell.service 2>&1)"
say "service done"
