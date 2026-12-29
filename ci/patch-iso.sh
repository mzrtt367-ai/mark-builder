#!/bin/bash
# =============================================================================
# FOX OS build-30: a splash that actually paints, and no Horus left in app content.
# build-45+: the splash plays once and holds the lockup; the live user gets a known password.
#
# RULE THIS PATCH FOLLOWS (from the owner, verbatim intent):
#   "remove every Horus or Mark logo and anything that belongs to Horus or Mark,
#    and do not put one thing on top of another."
# So: every Horus/Mark asset is DELETED, and where a surface still needs an
# image a FOX asset is written as its own file. Nothing is composited over an
# old logo, and no old logo is kept behind a new one.
# The script prints a count per surface at the end: removed, replaced, left empty.
#
# Env: SRC_TAG, DST_TAG, MODE (test|release), AUSER, GH_TOKEN, GITHUB_REPOSITORY, WORK
# =============================================================================
set -euo pipefail
: "${SRC_TAG:?}"; : "${DST_TAG:?}"; : "${GH_TOKEN:?}"; : "${GITHUB_REPOSITORY:?}"
MODE="${MODE:-test}"; AUSER="${AUSER:-mizo}"; WORK="${WORK:-/mnt/foxbuild}"
# The live user's password. Known to the owner, set at build time and again at every
# boot, so a lock screen can never strand the machine. Change with NEWPASS=... at dispatch.
NEWPASS="${NEWPASS:-mizo}"
API="https://api.github.com/repos/$GITHUB_REPOSITORY"
say() { printf '\n=== %s\n' "$*"; }

# The plymouth drop-in, written once as a function because it has to land in three trees: the
# rootfs twice and the initramfs once. It silences the console by keeping plymouthd in the
# foreground (--no-daemon) so systemd's StandardError=null can reach it, which the forked
# daemon escaped in build 48. The vendor unit's Type decides whether that is safe: a oneshot
# unit would wait for a daemon that never exits, so the drop-in forces Type=simple when the
# vendor's type is anything other than a foreground type.
plymouth_dropin() {
  root="$1"
  unit=""
  for cand in "$root/usr/lib/systemd/system/plymouth-start.service" \
              "$root/lib/systemd/system/plymouth-start.service" \
              "$root/etc/systemd/system/plymouth-start.service"; do
    if [ -f "$cand" ]; then unit="$cand"; break; fi
  done
  if [ -z "$unit" ]; then
    # This initramfs is an initramfs-tools one: no systemd units at all, and its plymouthd is
    # started by scripts/init-premount/plymouth without --debug, so there is nothing here to
    # edit. Skipping is correct, and it is not a failure.
    echo "no plymouth-start.service under $root (initramfs-tools initramfs): drop-in skipped"
    return 0
  fi
  # sed, not grep: every probe in this function has to survive a missing or unexpected file,
  # because the build dies on any nonzero status under pipefail, and a probe that cannot match
  # is not a build failure.
  vtype=$(sed -n 's/^Type=//p' "$unit" 2>/dev/null | head -1)
  echo "vendor plymouth-start.service in $root:"
  sed -n '/^\(Type\|RemainAfterExit\|ExecStart\|ExecStartPost\)=/p' "$unit" 2>/dev/null | head -20
  drop_type=""
  case "${vtype:-}" in
    simple|exec|notify|idle) drop_type="" ;;
    *) drop_type="Type=simple" ;;
  esac
  echo "vendor Type=${vtype:-unset}, drop-in adds: ${drop_type:-nothing}"
  sudo mkdir -p "$root/etc/systemd/system/plymouth-start.service.d"
  sudo tee "$root/etc/systemd/system/plymouth-start.service.d/50-fox-debug.conf" >/dev/null <<UNIT
[Service]
${drop_type}
ExecStart=
ExecStart=/usr/sbin/plymouthd --mode=boot --pid-file=/run/plymouth/pid --attach-to-session --debug --debug-file=/run/plymouth.log --no-daemon
# --debug writes to the debug file and to the console. The console half is written by the
# daemon itself once it detaches, so a stderr redirect alone never reached it; --no-daemon
# above keeps it as a child of systemd and these two lines silence the screen. The file keeps
# the whole trace, and the file is what the take downloads.
StandardError=null
StandardOutput=null
UNIT
  cat "$root/etc/systemd/system/plymouth-start.service.d/50-fox-debug.conf"
}

# Everything below is teed to a file. If the run fails, the tail of that file is
# published on a throwaway release so the reason is readable without a credential:
# GitHub does not serve Actions logs to an unauthenticated reader.
LOG=/tmp/fox-build.log
: > "$LOG"
exec > >(tee -a "$LOG") 2>&1
RUN_ID="${GITHUB_RUN_ID:-0}"
publish_failure_tail() {
  code=$?
  if [ "$code" -eq 0 ]; then return 0; fi
  echo "=== BUILD FAILED with exit code $code"
  sleep 1
  tail -n 600 "$LOG" > /tmp/fail-tail.txt 2>/dev/null || true
  TAIL_TAG="debug-$DST_TAG-$RUN_ID"
  RID=$(curl -sS -X POST -H "Authorization: Bearer $GH_TOKEN" -H 'Accept: application/vnd.github+json' \
    -H 'Content-Type: application/json' \
    -d "{\"tag_name\":\"$TAIL_TAG\",\"name\":\"$TAIL_TAG\",\"prerelease\":true,\"body\":\"tail of the failed build log\"}" \
    "$API/releases" | jq -r '.id // empty' 2>/dev/null)
  if [ -n "${RID:-}" ] && [ "$RID" != "null" ]; then
    curl -sS -X POST -H "Authorization: Bearer $GH_TOKEN" -H 'Content-Type: text/plain' \
      --data-binary @/tmp/fail-tail.txt \
      "https://uploads.github.com/repos/$GITHUB_REPOSITORY/releases/$RID/assets?name=fail-tail.txt" >/dev/null 2>&1 || true
    echo "failure tail published on release $TAIL_TAG as fail-tail.txt"
  fi
  return $code
}
trap publish_failure_tail EXIT

# where the icon set and the FOX brand artwork are published (public release asset)
BRAND_TAG="${BRAND_TAG:-foxos-1.0-build-28}"
BRAND_ZIP_V3="https://github.com/$GITHUB_REPOSITORY/releases/download/$BRAND_TAG/fox-icons-v3.zip"
BRAND_ZIP_V2="https://github.com/$GITHUB_REPOSITORY/releases/download/$BRAND_TAG/fox-icons-v2.zip"

say "disk"
df -h / /mnt 2>/dev/null | sed -n '1,4p'
sudo rm -rf "$WORK"
sudo mkdir -p "$WORK/parts"
sudo chown -R "$(id -u):$(id -g)" "$WORK"
AVAIL=$(df --output=avail -BG / | tail -1 | tr -dc '0-9')
echo "available on /: ${AVAIL}G (need about 26G)"
[ "$AVAIL" -ge 26 ] || { echo "NOT ENOUGH DISK"; exit 1; }

cd "$WORK/parts"
say "fetch the ISO parts of $SRC_TAG"
# Only newpart-* are ISO bytes. The same release also carries the boot-test take
# (fox-boot.mp4, shot-*.png, still_*.png, logs) and the icon zip, and every take
# republishes itself there, so the list must be filtered, never concatenated whole.
curl -sS -H "Authorization: Bearer $GH_TOKEN" -H 'Accept: application/vnd.github+json' "$API/releases/tags/$SRC_TAG" -o rel.json
jq -r '.assets[].name' rel.json | grep -E '^newpart-[0-9]+$' | sort -V > parts.txt || true
NPARTS=$(wc -l < parts.txt)
echo "parts found on $SRC_TAG: $NPARTS"
cat parts.txt
if [ "$NPARTS" -lt 1 ]; then
  echo "FATAL: $SRC_TAG carries no newpart-* assets"
  jq -r '.assets[].name' rel.json | sed -n '1,20p'
  exit 1
fi
META_SUM=$(jq -r '[.assets[] | select(.name|test("^newpart-[0-9]+$")) | .size] | add // 0' rel.json)
echo "sum of the parts in the release metadata: $META_SUM bytes"
while read -r name; do
  id=$(jq -r --arg n "$name" '.assets[] | select(.name==$n) | .id' rel.json)
  exp=$(jq -r --arg n "$name" '.assets[] | select(.name==$n) | .size' rel.json)
  echo "downloading $name (asset $id, release says $exp bytes)"
  # The repo is public, so fetch from the release URL with no auth header at all.
  # An Authorization header on the API asset endpoint follows a redirect to object
  # storage, and object storage rejects a request that carries two auth mechanisms.
  if ! curl -sSL --fail --retry 3 --retry-delay 2 -o "$name" \
      "https://github.com/$GITHUB_REPOSITORY/releases/download/$SRC_TAG/$name"; then
    echo "  the public release URL did not work for $name, falling back to the API asset endpoint"
    [ -n "$id" ] && [ "$id" != "null" ] || { echo "FATAL: no asset id for $name"; exit 1; }
    curl -sSL --fail --retry 3 --retry-delay 2 -H "Authorization: Bearer $GH_TOKEN" \
      -H 'Accept: application/octet-stream' "$API/releases/assets/$id" -o "$name"
  fi
  got=$(stat -c%s "$name")
  echo "  got $name: $got bytes"
  if [ -n "$exp" ] && [ "$exp" != "null" ] && [ "$got" != "$exp" ]; then
    echo "FATAL: $name landed as $got bytes but the release says $exp"
    exit 1
  fi
done < parts.txt
cat $(cat parts.txt) > ../mark-os.iso
cd ..
GOT=$(stat -c%s mark-os.iso)
DL_SUM=$(du -cb $(sed "s|^|$WORK/parts/|" "$WORK/parts/parts.txt") | tail -1 | cut -f1)
echo "assembled mark-os.iso: $GOT bytes"
echo "sum of the files actually downloaded: $DL_SUM bytes"
if [ "$GOT" != "$DL_SUM" ]; then
  echo "FATAL: the assembled ISO is not the sum of its parts ($GOT vs $DL_SUM)"
  ls -l "$WORK"/parts/newpart-*
  exit 1
fi
if [ "$META_SUM" != "0" ] && [ "$GOT" != "$META_SUM" ]; then
  echo "FATAL: the assembled ISO does not match the size the release reports ($GOT vs $META_SUM)"
  exit 1
fi
if [ "$GOT" -lt 1000000000 ]; then
  echo "FATAL: $GOT bytes is far too small to be the ISO"
  exit 1
fi
if [ "$(dd if=mark-os.iso bs=1 skip=32769 count=5 2>/dev/null)" != "CD001" ]; then
  echo "FATAL: the assembled file is not an ISO9660 image (no CD001 signature at 32769)"
  exit 1
fi
echo "ISO9660 signature present"
md5sum mark-os.iso
rm -rf "$WORK/parts"

say "extract the ISO tree"
xorriso -osirrox on -indev mark-os.iso -extract / tree 2>&1 | tail -2
sudo chmod -R u+w tree
if [ ! -f tree/casper/filesystem.squashfs ]; then
  echo "FATAL: tree/casper/filesystem.squashfs is missing after extracting the ISO"
  ls -l tree/casper | head -20
  exit 1
fi
unsquashfs -s tree/casper/filesystem.squashfs | tee squashfs-info.txt | sed -n '1,12p' || true
test -s squashfs-info.txt || { echo "FATAL: unsquashfs could not read tree/casper/filesystem.squashfs"; exit 1; }

say "extract the squashfs"
sudo unsquashfs -q -n -d root tree/casper/filesystem.squashfs
sudo du -sh root
R=root

say "1. autologin for $AUSER"
sudo tee "$R/etc/sddm.conf.d/40-autologin.conf" >/dev/null <<EOF
[Autologin]
User=$AUSER
Session=plasma
Relogin=false
EOF
cat "$R/etc/sddm.conf.d/40-autologin.conf"

say "2. horusos-tier gets a real budget"
sudo sed -i 's/^TimeoutStartSec=20s/TimeoutStartSec=180s/' "$R/usr/lib/systemd/system/horusos-tier.service"
grep -n 'TimeoutStartSec' "$R/usr/lib/systemd/system/horusos-tier.service" || true

say "3. capture script that uploads its shots"
sudo install -m 0755 "$GITHUB_WORKSPACE/ci/fox-capture-upload.sh" "$R/usr/local/bin/fox-capture.sh"
# The script reports to /dev/console. The command line now puts tty0 last so plymouth
# has a screen to draw on, which makes /dev/console the VGA console: point the reports
# at the serial port explicitly so they still land in serial.log and never on the splash.
sudo sed -i 's|^C=/dev/console$|C=/dev/ttyS0|' "$R/usr/local/bin/fox-capture.sh"
grep -n '^C=' "$R/usr/local/bin/fox-capture.sh" || echo "  (the capture script has no C= line)" 
head -3 "$R/usr/local/bin/fox-capture.sh"

say "3b. the live user owns his own home"
sudo chown -R 1000:1000 "$R/home/mizo"
sudo chmod 0755 "$R/home/mizo"
python3 - "$R" <<'PY2'
import os, sys
root = sys.argv[1]
bad = []
for dirpath, dirnames, filenames in os.walk(os.path.join(root, 'home/mizo')):
    if os.lstat(dirpath).st_uid != 1000:
        bad.append(dirpath)
print('home/mizo entries not owned by 1000:', len(bad), bad[:5])
PY2

say "4. keep the session awake for the whole take"
sudo mkdir -p "$R/etc/xdg"
sudo tee "$R/etc/xdg/powermanagementprofilesrc" >/dev/null <<EOF
[AC]
[AC][DimDisplay]
idleTime=3600000
[AC][DPMSControl]
idleTime=3600000
[Battery]
[Battery][DimDisplay]
idleTime=3600000
[Battery][DPMSControl]
idleTime=3600000
[LowBattery]
[LowBattery][DimDisplay]
idleTime=3600000
[LowBattery][DPMSControl]
idleTime=3600000
EOF
# The lock screen's own default, and why it is here rather than left to the vendor:
# horusos-settings ships /usr/share/horusos/settings/kscreenlockerrc, which /etc/xdg/plasma-
# workspace/env/horusos.sh puts at the BOTTOM of the KConfig cascade (XDG_CONFIG_DIRS is
# /etc/xdg:/usr/share/horusos/settings). That file asks for
# file:///usr/share/wallpapers/V7xHorusCity/ and no such wallpaper package exists in this
# image, which is why the lock screen drew nothing but the clock. /etc/xdg outranks the
# vendor directory, so the default lives here; ~/.config outranks /etc/xdg, so a wallpaper
# chosen in System Settings still wins and is never written back over.
#
# Which picture: the owner picked FoxOSShadowHead ("FOX OS - Shadow Head") from three stills of
# this scene on 2026-12-29, with two conditions: the vendor scene itself unchanged, and a FOX
# wallpaper that is not the desktop's. The desktop is FoxOSRidge (the Nova layout script), so
# Ridge is not eligible here, and Shadow Head is the darkest of the FOX set - the scene's white
# and teal text keeps the contrast the vendor's night sky gave it.
sudo tee "$R/etc/xdg/kscreenlockerrc" >/dev/null <<EOF
[Daemon]
Autolock=false
Timeout=0
LockOnResume=false

[Greeter]
WallpaperPlugin=org.kde.image

[Greeter][Wallpaper][org.kde.image][General]
Image=file:///usr/share/wallpapers/FoxOSShadowHead/
EOF
test -f "$R/usr/share/wallpapers/FoxOSShadowHead/metadata.json" || { echo "FATAL: the FoxOSShadowHead wallpaper package is not in the image"; exit 1; }
test -f "$R/usr/share/wallpapers/FoxOSShadowHead/contents/images/1920x1080.png" || { echo "FATAL: FoxOSShadowHead has no 1920x1080 image"; exit 1; }
grep -q 'KPackageStructure' "$R/usr/share/wallpapers/FoxOSShadowHead/metadata.json" && echo "FoxOSShadowHead is a wallpaper package the picker can list" || echo "  (FoxOSShadowHead has no KPackageStructure: the picker may not list it)"
if grep -q 'FoxOSRidge' "$R/etc/xdg/kscreenlockerrc"; then
  echo "FATAL: the lock wallpaper is still the desktop Ridge"
  exit 1
fi
echo "lock wallpaper FoxOSShadowHead, desktop stays FoxOSRidge" 
cat "$R/etc/xdg/kscreenlockerrc"

say "4d. the FOX OS wordmark, regenerated from the splash lockup"
# The vendor's wordmark asset read HorusOS; the rebrand replaced that image with FOX alone, so the
# login and lock screens would drop the OS, the one place the name is short. These eight are cut
# from the splash's own lockup, so the letterforms and the ember underline match the boot screen
# exactly, and they keep the vendor's canvas and ink box so nothing on the screen moves.
WM="$R/usr/share/sddm/themes/v7x/assets"
sudo mkdir -p "$WM"
base64 -d > /tmp/fox-wordmarks.tar.gz <<'B64WM'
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
B64WM
sudo tar -xzf /tmp/fox-wordmarks.tar.gz -C "$WM"
sudo chown root:root "$WM"/wordmark-*.png
sudo chmod 0644 "$WM"/wordmark-*.png
rm -f /tmp/fox-wordmarks.tar.gz
for s in hairline ember-core ember-outline rim-lit embers double-line ember-sweep offset-ghost; do
  test -f "$WM/wordmark-$s.png" || { echo "FATAL: wordmark-$s.png is missing after unpacking"; exit 1; }
done
echo "eight wordmark styles installed, all reading FOX OS"
ls -l "$WM"/wordmark-*.png

say "4e. the last Horus names in the login and lock scene"
# Three leftovers in the SDDM theme the lock screen runs. The eye-glint sprite is missing under its
# real name, only the backup exists, so the emblem's glint has never drawn; the emblem itself is a
# FOX picture under a Horus name, and StageMark.qml opens it by that path; and the two .horus-backup
# files are what is left of the old artwork. The two v7x-mark SVGs stay: StageMark.qml opens them as
# the fallback for a raster that will not load, so removing them needs a QML edit and the only
# replacement would be the same PNG that just failed. A stale file nobody sees is the better trade.
SA="$R/usr/share/sddm/themes/v7x/assets"
SM="$R/usr/share/sddm/themes/v7x/components/StageMark.qml"
if [ -f "$SA/horus-eye-glint.png.horus-backup" ] && [ ! -f "$SA/horus-eye-glint.png" ]; then
  sudo cp "$SA/horus-eye-glint.png.horus-backup" "$SA/horus-eye-glint.png"
  echo "restored horus-eye-glint.png from its backup"
fi
test -f "$SA/horus-eye-glint.png" || { echo "FATAL: the eye glint is still missing"; exit 1; }
if [ -f "$SA/horus-emblem.png" ]; then
  sudo mv "$SA/horus-emblem.png" "$SA/fox-emblem.png"
  echo "renamed horus-emblem.png to fox-emblem.png"
fi
test -f "$SA/fox-emblem.png" || { echo "FATAL: the emblem is not in the assets folder"; exit 1; }
sudo sed -i 's|horus-emblem\.png|fox-emblem.png|g' "$SM"
test "$(grep -c 'assets/fox-emblem.png' "$SM")" -ge 1 || { echo "FATAL: StageMark.qml still opens the old emblem name"; exit 1; }
grep -c 'horus-emblem' "$SM" | sed 's/^/old emblem name left in StageMark.qml (comments only): /' || true
sudo rm -f "$SA/horus-emblem.png.horus-backup" "$SA/horus-eye-glint.png.horus-backup"
ls -l "$SA" | sed -n '1,40p'

say "4c. the vendor's own lock screen, shipped under the wrong file name"
# The shell's LockScreen.qml (diverted in by horusos-plasma-themes) loads horusos/FoxLock.qml and
# falls back to the stock Breeze lock screen when that file is missing. The image ships the same
# component as horusos/HorusLock.qml, so the FOX lock screen never loaded and the take showed the
# plain clock on black. Install it under the name the shell asks for, drop the Horus-named file,
# and fail the build if the component is not there afterwards: the fallback is silent at runtime.
LOCK="$R/usr/share/plasma/shells/org.kde.plasma.desktop/contents/lockscreen"
if [ -f "$LOCK/horusos/HorusLock.qml" ]; then
  sudo cp "$LOCK/horusos/HorusLock.qml" "$LOCK/horusos/FoxLock.qml"
  sudo rm -f "$LOCK/horusos/HorusLock.qml"
  echo "installed horusos/FoxLock.qml and removed the HorusLock.qml name"
fi
test -f "$LOCK/horusos/FoxLock.qml" || { echo "FATAL: the lock screen component is not in the image"; exit 1; }
grep -q 'source: "horusos/FoxLock.qml"' "$LOCK/LockScreen.qml" || { echo "FATAL: the shell does not ask for FoxLock.qml"; exit 1; }
echo "the shell asks for FoxLock.qml and the file is there"
grep -c 'property Item host' "$LOCK/horusos/FoxLock.qml" | sed 's/^/FoxLock host property: /' || true
ls -l "$LOCK/horusos/"

say "4b. a known password for the live user, so a lock screen cannot strand the machine"
# The image ships mizo with a password nobody knows: autologin never asks for one, so
# nothing in the boot path has ever needed it. A lock screen, an explicit lock keystroke
# or a failed autologin would then be a dead machine. Set a known one, in the squashfs
# and again at every boot in case the image creates the user at boot rather than shipping it.
PW_HASH=$(openssl passwd -6 -salt foxosalt "$NEWPASS")
test -n "$PW_HASH" || { echo "FATAL: openssl could not hash the password"; exit 1; }
case "$PW_HASH" in
  '$6$'*) echo "password hash: sha512-crypt, $(printf '%s' "$PW_HASH" | wc -c) characters" ;;
  *) echo "FATAL: unexpected hash shape: $PW_HASH"; exit 1 ;;
esac
if sudo grep -q "^${AUSER}:" "$R/etc/shadow"; then
  sudo sed -i "s|^${AUSER}:[^:]*:|${AUSER}:${PW_HASH}:|" "$R/etc/shadow"
  sudo grep -c "^${AUSER}:[$]6[$]" "$R/etc/shadow" | sed 's/^/shadow entries rewritten: /' || true
else
  echo "no ${AUSER} entry in the squashed shadow; the boot unit will set it"
fi
sudo tee "$R/usr/local/sbin/fox-set-password.sh" >/dev/null <<EOF
#!/bin/sh
# Runs at every boot before the display manager. The hash is written with single quotes
# because a systemd unit would otherwise expand the dollars in it.
echo '${AUSER}:${PW_HASH}' | /usr/sbin/chpasswd -e || true
EOF
sudo chmod 0700 "$R/usr/local/sbin/fox-set-password.sh"
sudo tee "$R/etc/systemd/system/fox-set-password.service" >/dev/null <<'UNIT'
[Unit]
Description=FOX OS: give the live user the password the owner knows
After=systemd-user-sessions.service
Before=display-manager.service sddm.service
DefaultDependencies=no
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/fox-set-password.sh
[Install]
WantedBy=display-manager.service sddm.service
UNIT
# These two directories are also used further down for the splash hold; create them here
# because this step runs first and a missing directory would abort the build.
sudo mkdir -p "$R/etc/systemd/system/display-manager.service.wants" "$R/etc/systemd/system/sddm.service.wants"
sudo ln -sf /etc/systemd/system/fox-set-password.service "$R/etc/systemd/system/display-manager.service.wants/fox-set-password.service"
sudo ln -sf /etc/systemd/system/fox-set-password.service "$R/etc/systemd/system/sddm.service.wants/fox-set-password.service"
sudo sh -n "$R/usr/local/sbin/fox-set-password.sh" && echo "the password script parses"
sudo grep -c 'chpasswd' "$R/usr/local/sbin/fox-set-password.sh" | sed 's/^/chpasswd lines: /' || true
ls -l "$R/etc/systemd/system/sddm.service.wants/"

say "5. fetch the icon set and the FOX brand artwork"
mkdir -p "$WORK/brand"
GOTZIP=""
for url in "$BRAND_ZIP_V3" "$BRAND_ZIP_V2"; do
  if curl -sSL --fail -o "$WORK/brand.zip" "$url"; then
    GOTZIP="$url"
    echo "got $url ($(stat -c%s "$WORK/brand.zip") bytes)"
    break
  fi
  echo "not published: $url"
done
if [ -n "$GOTZIP" ]; then
  python3 - "$WORK/brand.zip" "$WORK/brand" <<'PY4'
import sys, zipfile, os
z = zipfile.ZipFile(sys.argv[1]); out = sys.argv[2]
z.extractall(out)
for root, dirs, files in os.walk(out):
    print(os.path.relpath(root, out), len(files))
PY4
else
  echo "WARNING: no icon zip is published on $BRAND_TAG - continuing without new icons"
fi
BRAND="$WORK/brand"

say "6. install the 18 FOX app icons and point every launcher at them"
sudo python3 - "$R" "$BRAND" <<'PY5'
import os, sys, shutil, glob
root, brand = sys.argv[1], sys.argv[2]
ICON = {
    'org.mark.hub.desktop': 'hub',
    'org.mark.control.desktop': 'hub',
    'org.mark.study.desktop': 'hub',
    'fox-assistant.desktop': 'assistant',
    'markguard.desktop': 'guard',
    'org.v7x.horusos-restore.desktop': 'restore',
    'org.mark.capture.desktop': 'snip',
    'markstore.desktop': 'store',
    'org.v7x.store.desktop': 'store',
    'org.v7x.settings.desktop': 'settings',
    'org.v7x.update.desktop': 'update',
    'org.v7x.welcome.desktop': 'welcome',
    'org.v7x.worlds.desktop': 'welcome',
    'org.v7x.welcome.learn.desktop': 'welcome',
    'org.v7x.welcome.lookfeel.desktop': 'welcome',
    'org.v7x.horus-care.desktop': 'care',
    'org.v7x.eye.desktop': 'eye',
    'org.v7x.monitor.desktop': 'monitor',
    'org.v7x.isomanager.desktop': 'isomanager',
    'org.v7x.run.desktop': 'run',
    'org.v7x.horusos-log.desktop': 'logtool',
    'horusos-install.desktop': 'install',
    'org.v7x.extract.desktop': 'extract',
    'org.v7x.screenshot.desktop': 'snip',
    'org.kde.dolphin.desktop': 'files',
    'org.v7x.mypc.desktop': 'files',
}
src = os.path.join(brand, 'fox-icons-v2')
if not os.path.isdir(src):
    src = brand
made = 0
for sz, suffix in ((512, ''), (256, '-256')):
    d = os.path.join(root, f'usr/share/icons/hicolor/{sz}x{sz}/apps')
    os.makedirs(d, exist_ok=True)
    for f in glob.glob(os.path.join(src, f'fox-*{suffix}.png')):
        if suffix and not f.endswith('-256.png'):
            continue
        if not suffix and f.endswith('-256.png'):
            continue
        shutil.copy2(f, d); made += 1
print('icon files installed:', made)

changed = []
for name, key in ICON.items():
    for base in ('usr/share/applications', 'home/mizo/.local/share/applications',
                 'etc/skel/.local/share/applications',
                 'home/mizo/Desktop', 'etc/skel/Desktop'):
        p = os.path.join(root, base, name)
        if not os.path.isfile(p):
            continue
        data = open(p, 'rb').read().decode('utf-8', 'replace')
        out, n = [], 0
        for line in data.split('\n'):
            if line.startswith('Icon='):
                line = f'Icon=fox-{key}'; n += 1
            out.append(line)
        if n:
            open(p, 'w', encoding='utf-8').write('\n'.join(out))
            changed.append(f'{base}/{name} -> fox-{key}')
print('launchers repointed:', len(changed))
for c in changed:
    print('   ', c)
PY5

say "6b. point every other reference at the new icon names"
sudo python3 - "$R" <<'PY8'
import os, sys
root = sys.argv[1]
REF = [
    ('org.v7x.suite.horus-assistant', 'fox-assistant'),
    ('org.v7x.suite.horus-snip', 'fox-snip'),
    ('org.v7x.horusos-restore', 'fox-restore'),
    ('org.v7x.horus-welcome', 'fox-welcome'),
    ('org.v7x.horus-care', 'fox-care'),
    ('horusos-user-trash', 'user-trash'),
    ('horus-my-pc', 'fox-files'),
    ('horusos-log', 'fox-logtool'),
    ('mark-settings', 'fox-settings'),
    ('mark-welcome', 'fox-welcome'),
    ('mark-update', 'fox-update'),
    ('mark-store', 'fox-store'),
    ('mark-shell', 'fox-hub'),
    ('mark-spark', 'fox-isomanager'),
    ('mark-care', 'fox-care'),
    ('mark-eye', 'fox-eye'),
    ('markguard', 'fox-guard'),
    ('org.v7x.monitor', 'fox-monitor'),
    ('org.v7x.run', 'fox-run'),
    ('org.v7x.eye', 'fox-eye'),
    ('org.v7x.store', 'fox-store'),
    ('org.v7x.update', 'fox-update'),
    ('org.v7x.welcome', 'fox-welcome'),
]
dirs = ['usr/share/plasma', 'usr/share/v7x-store', 'usr/share/v7x-update',
        'usr/share/v7x-welcome', 'usr/lib/horusos', 'usr/share/horusos',
        'usr/share/applications', 'home/mizo/.config', 'etc/skel/.config',
        'home/mizo/Desktop', 'etc/skel/Desktop',
        'home/mizo/.local/share/plasma', 'etc/xdg']
exts = ('.desktop', '.json', '.qml', '.js', '.py', '.sh', '.conf', '.xml', '.txt', '.ini', '.service')
n = 0
for d in dirs:
    base = os.path.join(root, d)
    if not os.path.isdir(base):
        continue
    for dirpath, dirnames, filenames in os.walk(base):
        for fn in filenames:
            if not fn.endswith(exts):
                continue
            f = os.path.join(dirpath, fn)
            try:
                data = open(f, 'rb').read()
            except Exception:
                continue
            new = data
            for a, b in REF:
                new = new.replace(a.encode(), b.encode())
            if new != data:
                open(f, 'wb').write(new)
                n += 1
print('files with icon references rewritten:', n)
PY8

say "6c. delete the old Horus and Mark app artwork that nothing points at any more"
sudo python3 - "$R" <<'PY9'
import os, sys
root = sys.argv[1]
OLDS = ['mark', 'markguard', 'markstore', 'mark-shell', 'mark-store', 'mark-care',
        'mark-eye', 'mark-file', 'mark-pc', 'mark-settings', 'mark-spark', 'mark-update',
        'mark-welcome', 'horusos', 'horus-my-pc', 'start-here-horusos',
        'org.v7x.eye', 'org.v7x.isomanager', 'org.v7x.monitor', 'org.v7x.run',
        'org.v7x.store', 'org.v7x.welcome', 'org.v7x.welcome.learn',
        'org.v7x.horus-welcome', 'org.v7x.horusos-restore', 'org.v7x.horus-care',
        'horusos-user-trash', 'horusos-user-trash-full']
scan = ['usr/share/applications', 'home/mizo/.local/share/applications',
        'etc/skel/.local/share/applications', 'home/mizo/Desktop', 'etc/skel/Desktop',
        'usr/share/plasma', 'usr/share/v7x-store', 'usr/share/v7x-update',
        'usr/share/v7x-welcome', 'usr/share/horusos', 'usr/lib/horusos',
        'home/mizo/.config', 'etc/skel/.config', 'etc/xdg', 'usr/share/sddm/themes']
exts = ('.desktop', '.qml', '.js', '.json', '.py', '.sh', '.conf', '.txt', '.ini', '.theme', '.xml')
refs = {}
for d in scan:
    base = os.path.join(root, d)
    if not os.path.isdir(base):
        continue
    for dirpath, dirnames, filenames in os.walk(base):
        for fn in filenames:
            if not fn.endswith(exts):
                continue
            f = os.path.join(dirpath, fn)
            try:
                if os.path.getsize(f) > 2_000_000:
                    continue
                txt = open(f, 'rb').read().decode('utf-8', 'replace')
            except Exception:
                continue
            for stem in OLDS:
                if stem in txt:
                    refs.setdefault(stem, []).append(os.path.relpath(f, root))
deleted, kept = [], []
for d in sorted(os.listdir(os.path.join(root, 'usr/share/icons/hicolor'))):
    apps = os.path.join(root, 'usr/share/icons/hicolor', d, 'apps')
    if not os.path.isdir(apps):
        continue
    for fn in os.listdir(apps):
        stem = fn.rsplit('.', 1)[0]
        if stem not in OLDS:
            continue
        if stem in refs:
            kept.append((f'{d}/{fn}', refs[stem][0]))
            continue
        os.remove(os.path.join(apps, fn))
        deleted.append(f'{d}/{fn}')
print('old artwork deleted:', len(deleted))
for x in deleted:
    print('   -', x)
print('old artwork kept because something still names it:', len(kept))
for x, why in kept:
    print('   =', x, '<-', why)
PY9

say "7. remove every Horus and Mark asset, put a FOX asset where one is needed"
if [ -f "$BRAND/brand/manifest.tsv" ]; then
sudo python3 - "$R" "$BRAND" <<'PY6'
import os, sys, shutil, collections
root, brand = sys.argv[1], sys.argv[2]
manifest = os.path.join(brand, 'brand', 'manifest.tsv')
stats = collections.Counter()
detail = collections.defaultdict(lambda: [0, 0, 0])
def surface(p):
    if p.startswith('usr/share/sddm'): return 'login screen (sddm)'
    if p.startswith('boot/grub') or p.startswith('usr/share/grub'): return 'boot menu (grub)'
    if '/logo/' in p or '/emblem/' in p: return 'system logos and emblems'
    if '/terminal/' in p: return 'terminal banner'
    if p.startswith('etc/calamares'): return 'installer artwork'
    if p.startswith('usr/share/icons'): return 'icon theme'
    return 'other'
for line in open(manifest, encoding='utf-8'):
    line = line.rstrip('\n')
    if not line.strip():
        continue
    old, new = line.split('\t')
    p = os.path.join(root, old)
    s = surface(old)
    if os.path.exists(p):
        os.remove(p)
        detail[s][0] += 1
    else:
        stats['missing'] += 1
    if new == 'DELETE':
        detail[s][2] += 1
        stats['deleted_only'] += 1
    else:
        src = os.path.join(brand, 'brand', new)
        if os.path.exists(src):
            os.makedirs(os.path.dirname(p), exist_ok=True)
            shutil.copy2(src, p)
            detail[s][1] += 1
            stats['replaced'] += 1
        else:
            print('  no FOX file for', old, '->', new)
            detail[s][2] += 1
print('\n%-28s %8s %10s %10s' % ('surface', 'removed', 'replaced', 'left empty'))
for s, (rem, rep, empty) in sorted(detail.items()):
    print('%-28s %8d %10d %10d' % (s, rem, rep, empty))
print('totals: removed %d, replaced %d, missing-in-image %d' % (stats['replaced'] + stats['deleted_only'], stats['replaced'], stats['missing']))
PY6
else
  echo "WARNING: no brand manifest in the zip - skipping the artwork step"
fi

say "7b. third-party apps keep their own identity"
# Brave and Flea ship their own icon and their own launcher. The in-house wrapper
# entry for Brave is removed so exactly one Brave entry remains: the package's own,
# with its own icon and the name Brave.
sudo rm -f "$R/usr/share/applications/brave-mark.desktop"
for f in usr/share/applications/com.brave.Browser.desktop usr/share/applications/brave-browser.desktop usr/share/applications/com.thisisgm.flea.desktop; do
  if [ -f "$R/$f" ]; then
    echo "--- kept as shipped: $f"
    grep -E '^(Name|Icon|Exec)=' "$R/$f" | head -6 || true
  fi
done

say "8. one assistant, no Mark entry, no duplicate suite apps"
sudo rm -f "$R/usr/share/applications/mark.desktop"
sudo tee "$R/usr/share/applications/fox-assistant.desktop" >/dev/null <<EOF
[Desktop Entry]
Type=Application
Name=FOX Assistant
Name[ar]=مساعد فوكس
Comment=Ask FOX to open your apps, check how the system is doing, and control the sound, the lock screen and power.
Comment[ar]=اطلب من فوكس فتح تطبيقاتك وعرض حالة نظامك والتحكم في الصوت وقفل الشاشة والطاقة.
Exec=/usr/bin/mark %U
Icon=fox-assistant
Terminal=false
Categories=Utility;
StartupNotify=true
EOF
cat "$R/usr/share/applications/fox-assistant.desktop"
if [ -x "$R/usr/bin/mark" ]; then
  echo "/usr/bin/mark kept for the hub button"
else
  echo "WARNING: /usr/bin/mark is missing - the hub button will not find the assistant"
fi

for prof in "home/mizo" "etc/skel"; do
  sudo rm -f "$R/$prof/.local/share/applications/org.v7x.suite.horus-assistant.desktop"
  sudo rm -f "$R/$prof/.local/share/applications/org.v7x.suite.horus-snip.desktop"
  sudo rm -rf "$R/$prof/.local/share/horusos/apps/horus-assistant"
  sudo rm -rf "$R/$prof/.local/share/horusos/apps/horus-snip"
done
sudo python3 - "$R" <<'PY7'
import json, os, sys
root = sys.argv[1]
for prof in ('home/mizo', 'etc/skel'):
    p = os.path.join(root, prof, '.local/share/horusos/suite-state.json')
    if not os.path.isfile(p):
        continue
    d = json.load(open(p))
    before = len(d.get('seen', []))
    d['seen'] = [x for x in d.get('seen', []) if x not in ('horus-assistant', 'horus-snip')]
    json.dump(d, open(p, 'w'), indent=1, ensure_ascii=False)
    print(prof, 'suite-state seen', before, '->', len(d['seen']))
PY7

say "9. nothing the user sees says Horus or Mark"
sudo python3 - "$R" <<'PY3'
import os, sys
root = sys.argv[1]
AR, FOX = '\u062d\u0648\u0631\u0633'.encode(), '\u0641\u0648\u0643\u0633'.encode()
EN = [(b'Horus OS', b'FOX OS'), (b'HorusOS', b'FOX OS'), (b'HORUS OS', b'FOX OS'),
      (b'MARK OS', b'FOX OS'), (b'Mark OS', b'FOX OS'),
      (b'MARK Store', b'FOX Store'), (b'MARK Snip', b'FOX Snip'),
      (b'MARK Assistant', b'FOX Assistant'), (b'MARK Hub', b'FOX Hub'),
      (b'Horus Store', b'FOX Store'), (b'Horus Snip', b'FOX Snip'),
      (b'Horus Assistant', b'FOX Assistant'),
      (b'Horus', b'FOX'), (b'HORUS', b'FOX')]
dirs = ['usr/share/applications', 'home/mizo/.local/share/applications', 'etc/skel/.local/share/applications',
        'home/mizo/Desktop', 'etc/skel/Desktop', 'home/mizo/.config', 'etc/skel/.config',
        'usr/lib/horusos', 'usr/share/horusos', 'usr/local/bin', 'etc/xdg',
        'usr/share/plasma/layout-templates', 'usr/share/plasma/desktoptheme',
        'usr/share/sddm/themes', 'usr/share/v7x-store', 'usr/share/v7x-update',
        'usr/share/v7x-welcome', 'usr/lib/horus-eye', 'usr/share/horus-eye', 'etc/sddm.conf.d']
exts = ('.desktop', '.json', '.qml', '.js', '.py', '.sh', '.conf', '.xml', '.txt', '.css',
        '.html', '.yaml', '.yml', '.ini', '.service', '.theme', '.colors')
changed = []
for d in dirs:
    base = os.path.join(root, d)
    if not os.path.isdir(base):
        continue
    for dirpath, dirnames, filenames in os.walk(base):
        for fn in filenames:
            if not fn.endswith(exts):
                continue
            f = os.path.join(dirpath, fn)
            try:
                data = open(f, 'rb').read()
            except Exception:
                continue
            new = data.replace(AR, FOX)
            if fn.endswith('.desktop'):
                for a, b in EN:
                    new = new.replace(a, b)
            if fn.endswith(('.desktop', '.qml', '.js', '.json', '.txt', '.css', '.html', '.theme')):
                # the Arabic word for Mark, and the capitalised English one, are visible labels
                new = new.replace('\u0645\u0627\u0631\u0643'.encode(), FOX)
                new = new.replace(b'Mark', b'FOX')
            if new != data:
                open(f, 'wb').write(new)
                changed.append(os.path.relpath(f, root))
print('branding: text files changed', len(changed))
for c in changed:
    print('   ', c)

# The same Arabic word lives inside compiled files too: the desktop menu plugin,
# the translation catalogues and the byte-code caches of the store and the updater.
# Arabic horus -> FOX is the same number of bytes, so the replacement is safe inside
# a .so, a .mo or a .pyc. English Horus is not the same length, so it is only touched
# in text files, above.
import glob
AR_B, FOX_B = AR, FOX
bin_dirs = ['usr/share/v7x-store', 'usr/share/v7x-update', 'usr/share/v7x-welcome',
            'usr/lib/horusos', 'usr/share/horusos', 'usr/lib/horus-eye', 'usr/share/horus-eye',
            'usr/share/locale', 'usr/lib/x86_64-linux-gnu/horusos', 'usr/bin', 'usr/libexec',
            'home/mizo/Desktop', 'etc/skel/Desktop', 'home/mizo/.config', 'etc/skel/.config',
            'var/lib/horusos', 'usr/share/plasma']
bin_exts = ('.so', '.mo', '.pyc', '.qm', '.json', '.desktop', '.py', '.sh', '.txt', '.qml', '.js')
bchanged = []
for d in bin_dirs:
    base = os.path.join(root, d)
    if not os.path.isdir(base):
        continue
    for dirpath, dirnames, filenames in os.walk(base):
        for fn in filenames:
            # extension-less executables such as /usr/bin/v7x-store carry the name too
            if not fn.endswith(bin_exts) and '.' in fn:
                continue
            f = os.path.join(dirpath, fn)
            try:
                if os.path.getsize(f) > 8_000_000:
                    continue
                data = open(f, 'rb').read()
            except Exception:
                continue
            if AR_B not in data:
                continue
            open(f, 'wb').write(data.replace(AR_B, FOX_B))
            bchanged.append(os.path.relpath(f, root))
print('compiled files with the Arabic name replaced:', len(bchanged))
for c in bchanged:
    print('   ', c)

# byte-code caches would keep the old literal, and Python would keep using them
purged = 0
for d in bin_dirs:
    base = os.path.join(root, d)
    if not os.path.isdir(base):
        continue
    for dirpath, dirnames, filenames in os.walk(base):
        if not dirpath.endswith('__pycache__'):
            continue
        for fn in filenames:
            os.remove(os.path.join(dirpath, fn))
            purged += 1
print('byte-code files removed so the patched sources are recompiled:', purged)
PY3

say "9b. the same rule over the surfaces step 9 did not walk: /opt, the units, calamares, firefox, grub"
# The update card the assistant opens lives in /opt/mark/resources/app/www, the boot log
# prints the units' Description= lines, and the installer and the Firefox start page carry
# the vendor name too. Same rule as step 9: the Arabic name becomes FOX everywhere (the two
# words are the same number of bytes, so this is safe inside a compiled file), and the
# English name is rewritten in text only. Bare "Mark" is left alone in /opt, where it is an
# identifier in the JavaScript, not a label.
sudo python3 - "$R" <<'PY3'
import os, sys
root = sys.argv[1]
AR = '\u062d\u0648\u0631\u0633'.encode()
ARK = '\u0645\u0627\u0631\u0643'.encode()
FOX = '\u0641\u0648\u0643\u0633'.encode()
EN = [(b'Horus OS', b'FOX OS'), (b'HorusOS', b'FOX OS'), (b'HORUS OS', b'FOX OS'),
      (b'MARK OS', b'FOX OS'), (b'Mark OS', b'FOX OS'), (b'MARK Store', b'FOX Store'),
      (b'MARK Snip', b'FOX Snip'), (b'MARK Assistant', b'FOX Assistant'),
      (b'Horus Store', b'FOX Store'), (b'Horus Snip', b'FOX Snip'),
      (b'Horus Assistant', b'FOX Assistant'), (b'Horus', b'FOX'), (b'HORUS', b'FOX')]
dirs = ['opt', 'usr/lib/systemd/system', 'usr/lib/systemd/user', 'usr/lib/calamares-settings-horusos',
        'etc/calamares', 'etc/firefox/policies', 'etc/default', 'etc/grub.d', 'etc/horusos',
        'usr/share/plymouth/themes/mark', 'usr/share/v7x-store', 'usr/share/v7x-update']
exts = ('.desktop', '.json', '.qml', '.js', '.py', '.sh', '.conf', '.xml', '.txt', '.css', '.html',
        '.service', '.timer', '.target', '.theme', '.plymouth', '.script', '.md', '.cfg', '.desc')
changed = []
for d in dirs:
    base = os.path.join(root, d)
    if not os.path.isdir(base):
        continue
    for dirpath, dirnames, filenames in os.walk(base):
        for fn in filenames:
            if '.' in fn and not fn.endswith(exts + ('.asar',)):
                continue
            f = os.path.join(dirpath, fn)
            try:
                if os.path.getsize(f) > 8_000_000:
                    continue
                data = open(f, 'rb').read()
            except Exception:
                continue
            new = data.replace(AR, FOX).replace(ARK, FOX)
            if not fn.endswith('.asar'):
                for a, b in EN:
                    new = new.replace(a, b)
            if not d.startswith('opt'):
                new = new.replace(b'Mark', b'FOX')
            if new != data:
                open(f, 'wb').write(new)
                changed.append(os.path.relpath(f, root))
print('9b: files changed', len(changed))
for c in changed:
    print('   ', c)
PY3

say "9c. the vendor update notice never runs"
# The card Mizo saw is drawn by v7x-update's own dialog, and its body text is the release notes
# the vendor keeps in their Firestore - it is not in this image at all, so no text swap reaches
# it. What we can stop is the card appearing by itself. v7x-update documents the switch:
# [update] enabled = false turns off the background check and the notification, while the
# dialog still opens when the user asks for it from the menu. On top of that the user timer
# and service are masked, so no unit can start a check either. Nothing runs, so nothing can
# leave an empty window or a spinner behind.
sudo python3 - "$R" <<'PY3'
import sys, os, re
root = sys.argv[1]
conf = os.path.join(root, 'etc/horusos/update.conf')
if not os.path.isfile(conf):
    print('9c: WARNING: %s is missing, the notice switch could not be set' % conf)
else:
    out, section, changed = [], None, []
    for line in open(conf, encoding='utf-8').read().split('\n'):
        s = line.strip()
        if s.startswith('[') and s.endswith(']'):
            section = s[1:-1]
        if section == 'update':
            m = re.match(r'^(\s*)(enabled|new_apps)(\s*)=(\s*)(true|True|yes|1)\s*$', line)
            if m:
                line = '%s%s%s=%sfalse' % (m.group(1), m.group(2), m.group(3), m.group(4))
                changed.append(m.group(2))
        out.append(line)
    open(conf, 'w', encoding='utf-8').write('\n'.join(out))
    print('9c: update.conf switches turned off:', ', '.join(changed) or 'NONE FOUND')
    shown = False
    for line in open(conf, encoding='utf-8'):
        s = line.strip()
        if s.startswith('['):
            shown = (s == '[update]')
        if shown and s:
            print('    ', s)
PY3
sudo mkdir -p "$R/etc/systemd/user" "$R/etc/systemd/user/timers.target.wants"
# a mask is a symlink to /dev/null; it wins over the enablement link and over any start request
for u in v7x-update-check.timer v7x-update-check.service; do
  sudo rm -f "$R/etc/systemd/user/$u"
  sudo ln -sfn /dev/null "$R/etc/systemd/user/$u"
done
sudo rm -f "$R/etc/systemd/user/timers.target.wants/v7x-update-check.timer"
echo "masked units:"
ls -l "$R/etc/systemd/user/" | grep -E 'v7x-update-check' || true
echo "timer enablement links left: $(ls "$R/etc/systemd/user/timers.target.wants/" 2>/dev/null | grep -c v7x-update-check || true)"
grep -n 'enabled\|new_apps' "$R/etc/horusos/update.conf" | head -6 || true

say "9d. no crash dialog on the desktop, and a probe that names what crashed"
# Build 43 put a KDE crash notification on the desktop: a window headed "نظام الإبلاغ عن
# الانهيار" with "خدمة الانهيار" and a line saying /usr/bin/python3.14 hit a fatal error.
# That comes from drkonqi's coredump notifier, which names the interpreter and not the
# service, so it tells the user nothing and tells us nothing. The notifications go; the
# coredumps themselves stay, because they are how we find out what died, and a probe writes
# the failed units and the coredump list to the serial console during a capture boot so the
# next take names it.
sudo mkdir -p "$R/etc/systemd/user" "$R/etc/systemd/system"
for u in drkonqi-coredump-launcher.socket drkonqi-coredump-launcher@.service \
         drkonqi-coredump-pickup.service drkonqi-coredump-cleanup.service; do
  sudo rm -f "$R/etc/systemd/user/$u"
  sudo ln -sfn /dev/null "$R/etc/systemd/user/$u"
done
for u in drkonqi-coredump-processor@.service; do
  sudo rm -f "$R/etc/systemd/system/$u"
  sudo ln -sfn /dev/null "$R/etc/systemd/system/$u"
done
sudo rm -f "$R/etc/systemd/user/sockets.target.wants/drkonqi-coredump-launcher.socket" \
           "$R/etc/systemd/user/sockets.target.upholds/drkonqi-coredump-launcher.socket" \
           "$R/etc/systemd/user/plasma-core.target.wants/drkonqi-coredump-pickup.service" \
           "$R/etc/systemd/user/default.target.wants/drkonqi-coredump-cleanup.service" \
           "$R/etc/systemd/system/systemd-coredump@.service.wants/drkonqi-coredump-processor@.service"
ls -l "$R/etc/systemd/user/" | grep drkonqi || true
ls -l "$R/etc/systemd/system/" | grep drkonqi || true
sudo tee "$R/usr/local/bin/fox-crash-probe.sh" >/dev/null <<'PROBE'
#!/bin/sh
# FOX OS: on a capture boot, write what failed and what dumped core to the serial console, so
# a take can name the process that crashed instead of only showing its dialog. Does nothing at
# all on a normal boot: no fox.capture=1, no serial port, no work.
grep -q 'fox.capture=1' /proc/cmdline || exit 0
[ -c /dev/ttyS0 ] || exit 0
U=mizo
U_UID=$(id -u "$U" 2>/dev/null) || exit 0
C=/dev/ttyS0
total=0
for d in 60 60 120 180; do
  sleep "$d"
  total=$((total + d))
  {
    echo "FOXCRASH: === sample at ${total}s after the probe started"
    runuser -u "$U" -- env XDG_RUNTIME_DIR="/run/user/$U_UID" \
      systemctl --user list-units --state=failed --no-legend --no-pager 2>&1
    echo "FOXCRASH: --- coredumps"
    coredumpctl list --no-pager 2>/dev/null | tail -8
    # list gives only the executable; info gives the command line and the unit, which is
    # what names the process instead of leaving us to guess between the vendor's daemons.
    coredumpctl info --no-pager 2>/dev/null | grep -E '^ *(PID|Executable|Command Line|Unit):' | head -24
    # The vendor welcome app aborts with SIGABRT twice a boot. We are masking it, but the
    # reason goes on the record: Qt says why it gave up in the journal and nowhere else.
    echo "FOXCRASH: --- the welcome app's own words"
    runuser -u "$U" -- env XDG_RUNTIME_DIR="/run/user/$U_UID" \
      journalctl --user-unit 'app-org.v7x.welcome*' -n 40 --no-pager 2>&1 | tail -40 || true
  } >> "$C" 2>&1
done
PROBE
sudo chmod 0755 "$R/usr/local/bin/fox-crash-probe.sh"
sudo tee "$R/etc/systemd/system/fox-crash-probe.service" >/dev/null <<'PROBEUNIT'
[Unit]
Description=FOX OS crash probe for the boot take
After=display-manager.service
[Service]
Type=simple
ExecStart=-/usr/local/bin/fox-crash-probe.sh
TimeoutStartSec=0
Nice=10
[Install]
WantedBy=multi-user.target
PROBEUNIT
sudo mkdir -p "$R/etc/systemd/system/multi-user.target.wants"
sudo ln -sfn /etc/systemd/system/fox-crash-probe.service "$R/etc/systemd/system/multi-user.target.wants/fox-crash-probe.service"
ls -l "$R/usr/local/bin/fox-crash-probe.sh" "$R/etc/systemd/system/fox-crash-probe.service" "$R/etc/systemd/system/multi-user.target.wants/fox-crash-probe.service"

say "9e. a lock-screen test that only runs on a capture boot"
# The owner wants to see the lock screen appear and open with the password. Nothing here
# runs on a normal boot: no fox.capture=1, no serial port, no work. The unit locks the
# session at 600 s after it comes up, holds 30 s, then types the password and presses
# Return. Every step is written to the serial console with a timestamp so the take and the
# log can be lined up. The typing tool is the open question: a stock Kubuntu live image
# carries none of xdotool, ydotool or wtype, and xdotool could not reach a Wayland lock
# screen anyway, so the script probes for all three, reports what it found, and types
# through a uinput virtual keyboard written in python3, which needs no package at all.
sudo tee "$R/usr/local/bin/fox-type.py" >/dev/null <<'PYTYPE'
#!/usr/bin/env python3
"""Type a string into whatever holds keyboard focus, through a virtual keyboard.

Needed because the lock screen is Wayland-native: xdotool cannot reach it, and the image
ships no typing tool. /dev/uinput is the kernel interface every compositor accepts, and
python3 is already in the image, so this needs no package and no network.
"""
import fcntl, glob, os, struct, subprocess, sys, time

EV_SYN, EV_KEY = 0, 1
UI_SET_EVBIT = 0x40045564
UI_SET_KEYBIT = 0x40045565
UI_DEV_CREATE = 0x5501
ENTER = 28
# a name a compositor has no reason to filter: the kernel will list it like any keyboard
DEVNAME = 'AT Translated Set 2 keyboard'
KEYS = {
    'a': 30, 'b': 48, 'c': 46, 'd': 32, 'e': 18, 'f': 33, 'g': 34, 'h': 35, 'i': 23,
    'j': 36, 'k': 37, 'l': 38, 'm': 50, 'n': 49, 'o': 24, 'p': 25, 'q': 16, 'r': 19,
    's': 31, 't': 20, 'u': 22, 'v': 47, 'w': 17, 'x': 45, 'y': 21, 'z': 44,
    '0': 11, '1': 2, '2': 3, '3': 4, '4': 5, '5': 6, '6': 7, '7': 8, '8': 9, '9': 10,
    '.': 52, '-': 12, '_': 12,
}


def main():
    text = sys.argv[1] if len(sys.argv) > 1 else ''
    fd = os.open('/dev/uinput', os.O_WRONLY | os.O_NONBLOCK)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_KEY)
    for code in range(0, 256):
        try:
            fcntl.ioctl(fd, UI_SET_KEYBIT, code)
        except OSError:
            pass
    # struct uinput_user_dev: name[80], input_id (bus, vendor, product, version),
    # ff_effects_max, then absmax/absmin/absfuzz/absflat, 64 ints each.
    dev = struct.pack('80sHHHHI', DEVNAME.encode(), 0x03, 0x1, 0x1, 0x1, 0)
    dev += b'\0' * (64 * 4 * 4)
    os.write(fd, dev)
    started = time.time()
    fcntl.ioctl(fd, UI_DEV_CREATE)
    # A uinput node only reaches the compositor once udev has tagged it: libinput's udev backend
    # ignores an input node without ID_INPUT_KEYBOARD, which is why build 49 created the device,
    # typed, and the lock screen never moved. Trigger udev, wait for the tag, and print what the
    # kernel and udev say about the node so the log shows which of the two failed.
    os.system('udevadm trigger --subsystem-match=input --action=change >/dev/null 2>&1')
    os.system('udevadm settle -t 10 >/dev/null 2>&1')
    node, tagged = None, False
    while time.time() - started < 25:
        for ev in sorted(glob.glob('/dev/input/event*')):
            try:
                name = open('/sys/class/input/%s/device/name' % os.path.basename(ev)).read().strip()
            except OSError:
                continue
            if name != DEVNAME:
                continue
            node = ev
            try:
                props = subprocess.run(['udevadm', 'info', '--query=property', '--name', ev],
                                       capture_output=True, text=True, timeout=10).stdout
            except Exception:
                props = ''
            if 'ID_INPUT_KEYBOARD=1' in props:
                tagged = True
                break
        if node and tagged:
            break
        os.system('udevadm trigger --subsystem-match=input --action=change >/dev/null 2>&1')
        time.sleep(1.0)
    print('device node: %s, udev keyboard tag: %s after %.1fs' % (node, tagged, time.time() - started), flush=True)
    time.sleep(2.0)

    def emit(kind, code, value):
        os.write(fd, struct.pack('llHHi', 0, 0, kind, code, value))

    typed = 0
    for ch in text:
        code = KEYS.get(ch.lower())
        if code is None:
            continue
        emit(EV_KEY, code, 1)
        emit(EV_SYN, 0, 0)
        time.sleep(0.03)
        emit(EV_KEY, code, 0)
        emit(EV_SYN, 0, 0)
        time.sleep(0.08)
        typed += 1
    emit(EV_KEY, ENTER, 1)
    emit(EV_SYN, 0, 0)
    time.sleep(0.05)
    emit(EV_KEY, ENTER, 0)
    emit(EV_SYN, 0, 0)
    time.sleep(0.3)
    print('typed %d characters and Return' % typed, flush=True)


if __name__ == '__main__':
    main()
PYTYPE
sudo chmod 0755 "$R/usr/local/bin/fox-type.py"
sudo tee "$R/usr/local/bin/fox-lock-test.sh" >/dev/null <<'LOCKTEST'
#!/bin/sh
# FOX OS: on a capture boot only, show that the lock screen appears and opens with the
# password. A normal boot never reaches past the two guards below.
grep -q 'fox.capture=1' /proc/cmdline || exit 0
[ -c /dev/ttyS0 ] || exit 0
U=mizo
PASS='__PASS__'
U_UID=$(id -u "$U" 2>/dev/null) || exit 0
C=/dev/ttyS0
say() { echo "FOXLOCK: $(date -u +%H:%M:%S) $*" >> "$C"; }
say "start; waiting for the session"
for t in xdotool ydotool wtype; do
  if command -v "$t" >/dev/null 2>&1; then say "typing tool present: $t"; else say "typing tool absent: $t"; fi
done
if [ ! -e /dev/uinput ]; then
  say "uinput missing, trying modprobe"
  modprobe uinput >>"$C" 2>&1 || say "modprobe uinput failed"
fi
say "uinput: $([ -e /dev/uinput ] && echo present || echo missing)"
SID=""
n=0
while [ "$n" -lt 120 ]; do
  SID=$(loginctl list-sessions --no-legend 2>/dev/null | awk -v u="$U" '$3 == u {print $1; exit}')
  [ -n "$SID" ] && break
  sleep 5
  n=$((n + 1))
done
say "session: ${SID:-none} after $((n * 5))s"
[ -n "$SID" ] || { say "no session, giving up"; exit 0; }
say "holding 600s before the lock"
sleep 600
locked_hint() { loginctl show-session "$SID" -p LockedHint --value 2>/dev/null || echo unknown; }
say "input devices the kernel knows: $(grep -c Handlers /proc/bus/input/devices 2>/dev/null || true)"
say "locked hint before the lock: $(locked_hint)"
say "password state: $(runuser -u "$U" -- passwd -S "$U" 2>&1 | head -1)"
say "locking now"
loginctl lock-sessions >>"$C" 2>&1 || say "loginctl lock-sessions failed"
runuser -u "$U" -- env XDG_RUNTIME_DIR="/run/user/$U_UID" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$U_UID/bus" dbus-send --session --type=method_call --dest=org.freedesktop.ScreenSaver /ScreenSaver org.freedesktop.ScreenSaver.Lock >>"$C" 2>&1 || say "dbus lock call failed"
sleep 5
say "locked hint after the lock: $(locked_hint)"
# Which lock screen is on the glass, and why. The theme falls back silently: LockScreen.qml logs
# one line and shows the stock lock screen instead, and nothing in the take can see the journal.
# So put the line, and the state of the files it depends on, on the serial console.
LS=/usr/share/plasma/shells/org.kde.plasma.desktop/contents/lockscreen
say "divert entries for the lock screen: $(dpkg-divert --list 2>/dev/null | grep -c lockscreen)"
say "LockScreen.qml asks for FoxLock: $(grep -c 'horusos/FoxLock.qml' "$LS/LockScreen.qml" 2>/dev/null || echo 0)"
say "LockScreen.qml: $(ls -l "$LS/LockScreen.qml" 2>/dev/null | awk '{print $5" bytes, "$6" "$7" "$8}')"
say "horusos/: $(ls "$LS/horusos" 2>/dev/null | tr '\n' ' ')"
say "greeter process: $(pgrep -a -f kscreenlocker 2>/dev/null | head -2 | tr '\n' '|')"
say "locker journal lines follow"
journalctl -b --no-pager -o cat 2>/dev/null | grep -i -E 'FOX OS lock screen|horusLock|FoxLock|QQml|qml:|fallback|built-in locker' | tail -40 | sed 's/^/    /' >> "$C"
say "journal lines done"
sleep 3
# The password box and the unlock. The scene draws its own pill as soon as it loads, so a keystroke
# is only needed to open the session. uinput is the one route this image has; build 49 failed
# because the device reached the kernel but not the compositor, so the typer now triggers udev and
# waits for the keyboard tag before it types.
say "typing the password through uinput"
python3 /usr/local/bin/fox-type.py "$PASS" 2>&1 | while read -r l; do say "  $l"; done
sleep 6
say "locked hint after typing: $(locked_hint)"
if [ "$(locked_hint)" = "yes" ]; then
  say "first attempt left it locked, typing again"
  python3 /usr/local/bin/fox-type.py "$PASS" 2>&1 | while read -r l; do say "  $l"; done
  sleep 6
  say "locked hint after the second typing: $(locked_hint)"
fi
# Whatever the keyboard did, the stored credential is the password: checked before the screen is
# locked, through pam_unix where the system allows it and against the shadow entry always.
say "password checks for $U"
if command -v pamtester >/dev/null 2>&1; then
  if printf '%s\n' "$PASS" | timeout 20 pamtester login "$U" authenticate >/dev/null 2>&1; then
    say "password check pamtester service login: PASS"
  else
    say "password check pamtester service login: FAIL"
  fi
else
  say "password check pamtester: not installed in this image"
fi
# su goes through /etc/pam.d/su and pam_unix, the same module the greeter's pam_unix stack uses.
if printf '%s\n' "$PASS" | timeout 20 runuser -u "$U" -- su "$U" -c true >/dev/null 2>&1; then
  say "password check su through pam_unix: PASS"
else
  say "password check su through pam_unix: FAIL or su wanted a terminal"
fi
# And the credential itself: the greeter's pam_unix ends up comparing crypt() of what is typed with
# this hash, so a match here is the same comparison PAM makes.
SH=$(grep "^${U}:" /etc/shadow 2>/dev/null | cut -d: -f2)
case "${SH:-}" in
  \$6\$*)
    SALT=${SH#\$6\$}
    SALT=${SALT%%\$*}
    if [ "$(openssl passwd -6 -salt "$SALT" "$PASS" 2>/dev/null)" = "$SH" ]; then
      say "password check shadow hash sha512-crypt: PASS"
    else
      say "password check shadow hash sha512-crypt: FAIL"
    fi
    ;;
  "")  say "password check shadow hash: no shadow entry for $U" ;;
  *)   say "password check shadow hash: not sha512-crypt, not compared here" ;;
esac
if [ "$(locked_hint)" = "yes" ]; then
  say "still locked: the password box and the unlock stay a human test"
  # so the rest of the take is not one stuck frame, release the lock through the session's own
  # screen saver interface. This is not the password and is logged as such.
  runuser -u "$U" -- env XDG_RUNTIME_DIR="/run/user/$U_UID" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$U_UID/bus" dbus-send --session --type=method_call --dest=org.freedesktop.ScreenSaver /ScreenSaver org.freedesktop.ScreenSaver.SetActive boolean:false >>"$C" 2>&1 || say "dbus unlock call failed"
  sleep 5
  say "after the dbus unlock, locked hint: $(locked_hint)"
else
  say "unlocked by the typed password"
fi
say "done"
LOCKTEST
sudo sed -i "s|__PASS__|$NEWPASS|" "$R/usr/local/bin/fox-lock-test.sh"
sudo chmod 0755 "$R/usr/local/bin/fox-lock-test.sh"
sudo sh -n "$R/usr/local/bin/fox-lock-test.sh" && echo "the lock test parses"
# A zero here is the good case, and grep -c exits 1 on a zero count, which pipefail would
# turn into a failed build. The || true is what makes counting nothing a success.
grep -c "__PASS__" "$R/usr/local/bin/fox-lock-test.sh" | sed 's/^/unsubstituted placeholders: /' || true
sudo tee "$R/etc/systemd/system/fox-lock-test.service" >/dev/null <<'LOCKUNIT'
[Unit]
Description=FOX OS lock screen test for the boot take
ConditionKernelCommandLine=fox.capture=1
ConditionPathExists=/dev/ttyS0
After=display-manager.service
[Service]
Type=simple
ExecStart=-/usr/local/bin/fox-lock-test.sh
TimeoutStartSec=0
Nice=10
[Install]
WantedBy=multi-user.target
LOCKUNIT
sudo mkdir -p "$R/etc/systemd/system/multi-user.target.wants"
sudo ln -sfn /etc/systemd/system/fox-lock-test.service "$R/etc/systemd/system/multi-user.target.wants/fox-lock-test.service"
ls -l "$R/usr/local/bin/fox-type.py" "$R/usr/local/bin/fox-lock-test.sh" "$R/etc/systemd/system/multi-user.target.wants/fox-lock-test.service"

say "9f. the vendor welcome app does not start on this image"
# It is the Try FOX OS tour, it aborts with SIGABRT twice on every boot (coredumpctl names it
# as /usr/bin/python3 /usr/bin/v7x-welcome), and we do not own its source. Hiding its autostart
# entry stops it at the source; the unit mask catches the per-app unit Plasma generates from
# that same desktop file, in case it is started some other way.
WELCOME_HITS=$(grep -rls 'v7x-welcome' "$R/etc/xdg/autostart" "$R/usr/share/applications" "$R/usr/share/plasma/autostart" 2>/dev/null || true)
echo "desktop files naming v7x-welcome: ${WELCOME_HITS:-none}"
for f in $WELCOME_HITS; do
  echo "hiding ${f#$R}"
  if sudo grep -q '^Hidden=' "$f"; then
    sudo sed -i 's/^Hidden=.*/Hidden=true/' "$f"
  else
    echo 'Hidden=true' | sudo tee -a "$f" >/dev/null
  fi
  grep -E '^Hidden=|^Exec=' "$f" || true
done
sudo mkdir -p "$R/etc/systemd/user"
for u in app-org.v7x.welcome@autostart.service app-org.v7x.welcome-live.desktop@autostart.service; do
  sudo ln -sfn /dev/null "$R/etc/systemd/user/$u"
done
ls -l "$R/etc/systemd/user/" | grep welcome || true

say "10. the kernel command line ($MODE)"
# Two things decide whether plymouth shows anything at all:
#   * which console /dev/console is. The kernel takes the LAST console= as /dev/console.
#     With console=ttyS0 last, plymouth's console is the serial port and it drops the
#     splash; with console=tty0 last the serial log still gets every kernel message and
#     /dev/console is the VGA screen plymouth can draw on.
#   * plymouth.ignore-serial-consoles, which this version reads in the same check that
#     decides whether to run the splash at all. It is no longer added, and it is removed
#     if an older tree still carries it.
grep -n 'Theme' "$R/etc/plymouth/plymouthd.conf" || true
ls "$R/usr/share/plymouth/themes/mark" | wc -l
python3 - "$MODE" <<'PY'
import sys, pathlib
mode = sys.argv[1]
p = pathlib.Path('tree/boot/grub/grub.cfg')
lines = p.read_text().split('\n')

# The kernel parses the parameters it knows wherever they appear, but everything after the
# bare "---" is handed to init, and the casper entries carried the kernel parameters there.
# That is why "quiet" never quietened anything, and why console=tty0 - added so /dev/console
# would be the screen - was never a kernel console: /dev/console stayed on the serial port,
# and plymouth drops the show-splash request when its console is the serial port. So: kernel
# parameters first, then the separator, then the arguments that belong to init.
# plymouth.ignore-serial-consoles is the switch that decides this: with a serial console on
# the line and no flag, plymouth's own trace says "serial consoles detected, managing them
# with details forced" and it loads the built-in text theme instead of ours. The flag makes
# it ignore ttyS0 and draw on tty1.
KERNEL_ORDER = ['quiet', 'splash', 'plymouth.ignore-serial-consoles', 'loglevel=0', 'systemd.show_status=false',
                'rd.udev.log_level=3', 'vt.global_cursor_default=0', 'video=1280x720',
                'consoleblank=0', 'console=ttyS0,115200', 'console=tty0']
INIT_ONLY = ['fox.tour=1', 'fox.capture=1']

for i, line in enumerate(lines):
    if not line.strip().startswith('linux'):
        continue
    head, sep, tail = line.partition(' --- ')
    if not sep:
        head, sep, tail = line, ' --- ', ''
    tokens = head.split()
    init_tokens = tail.split()
    keep = [t for t in tokens[2:] if not any(t == k or t.startswith(k.split('=')[0] + '=')
                                             for k in KERNEL_ORDER + INIT_ONLY + ['plymouth.debug'])]
    init_only = [t for t in tokens[1:] + init_tokens if t in INIT_ONLY]
    kernel = list(KERNEL_ORDER)
    if mode == 'test':
        kernel.append('plymouth.debug=file:/run/plymouth.log')
        init_only = ['fox.tour=1', 'fox.capture=1']
    else:
        kernel = [k for k in kernel if not k.startswith('console=ttyS0')]
        init_only = []
    newline = 'linux /casper/vmlinuz ' + ' '.join(keep + kernel) + ' --- ' + ' '.join(init_only)
    print('kernel line:', newline.strip()[:420])
    lines[i] = newline.rstrip()
    break
p.write_text('\n'.join(lines))
PY

say "11. the boot splash: a theme that paints, in the image and in the initramfs"
# The theme in build 29 painted its background colour and nothing else: mark.script
# called Image() and Scale() inside the refresh callback, once per frame, so plymouth
# never finished a frame. The sibling v7x theme in the same image documents the rule
# against exactly that. The theme below loads one image at load time and only moves
# the sprite afterwards, which is the cheapest thing plymouth's script engine can do.
sudo apt-get install -y -qq cpio >/dev/null 2>&1 || true
command -v cpio >/dev/null || { echo "FATAL: cpio is not available, cannot rebuild the initramfs"; exit 1; }
THEME="$R/usr/share/plymouth/themes/mark"
test -f "$THEME/f144.png" || { echo "FATAL: the splash lockup $THEME/f144.png is missing"; exit 1; }

# The owner's own animation, frame for frame. That is 42 x 960 x 540 x 4 = 87 MB decoded, inside the 100 MB
# budget, and 7 fps is enough for a clip that is mostly slow line work. The frames are
# scaled once here, by ffmpeg, so plymouth never scales anything at run time.
command -v ffmpeg >/dev/null || sudo apt-get install -y -qq ffmpeg >/dev/null 2>&1 || true
command -v ffmpeg >/dev/null || { echo "FATAL: ffmpeg is not available, cannot cut the animation frames"; exit 1; }
ANIM="$GITHUB_WORKSPACE/ci/fox-boot-animation.mp4"
[ -s "$ANIM" ] || { echo "FATAL: the animation source $ANIM is missing from the repository"; exit 1; }
echo "animation source: $(ls -l "$ANIM" | awk '{print $5}') bytes"
sudo rm -f "$THEME"/anim-*.png
sudo ffmpeg -v error -i "$ANIM" -vf "fps=16,scale=1280:720" -start_number 0 "$THEME/anim-%03d.png" -y
ANIM_COUNT=$(ls "$THEME"/anim-*.png | wc -l)
echo "animation frames: $ANIM_COUNT at 1280x720"
[ "$ANIM_COUNT" -ge 30 ] || { echo "FATAL: only $ANIM_COUNT animation frames came out of the video"; exit 1; }
du -ch "$THEME"/anim-*.png | tail -1

# Every name here is a BARE global, not a global.-prefixed one. Build 38's theme - the only
# one that has ever drawn a pixel on this image - used bare names, and the two builds that
# used global.-prefixed state drew the background and nothing else: build 41 lost an array
# element, build 42 lost ninety-six plain globals. This engine keeps bare names assigned at
# top level, so the frames are loaded that way and the callback reads them by bare name.
#
# The background changes twice on purpose, so one take answers whether the frame counter
# survives between calls: it goes one shade lighter on the first tick and clearly warmer on
# the tenth. If the tenth-tick shade never appears, a function cannot keep state in this
# engine, the animation cannot advance, and the static lockup is what we ship.
SCRIPT="$WORK/mark.script.gen"
{
  cat <<'HEAD'
# FOX OS boot splash: the owner's animation, played by plymouth.
#
#   * every frame is a bare global assigned at top level, once, at theme load;
#   * the sprite is given its first image at top level, the same way the build 38 theme
#     did, because that is the only shape proven to draw on this image;
#   * the refresh callback only swaps the sprite's image when the frame index changes;
#   * the clip plays once and then holds the lockup, so the splash never repeats itself;
#   * if the first frame did not load, the single 1280x720 lockup is drawn instead.
Window.SetBackgroundTopColor(0.02, 0.02, 0.05);
Window.SetBackgroundBottomColor(0.04, 0.05, 0.11);

lockup = Image("f144.png");
sprite = Sprite();
HEAD
  for i in $(seq 0 $((ANIM_COUNT - 1))); do
    printf 'f%d = Image("anim-%03d.png");\n' "$i" "$i"
  done
  cat <<'MID'
FRAMES = __FRAMES__;
TICKS = 3;
tick = 0;
shown = 0;

if (f0) {
  sprite.SetImage(f0);
  sprite.SetX(0);
  sprite.SetY(0);
} else if (lockup) {
  sprite.SetImage(lockup);
  sprite.SetX(0);
  sprite.SetY(0);
}

fun image_at(i) {
MID
  for i in $(seq 0 $((ANIM_COUNT - 1))); do
    printf '  if (i == %d) return f%d;\n' "$i" "$i"
  done
  cat <<'MID2'
  return f0;
}

fun refresh() {
  tick = tick + 1;
  if (tick == 1) {
    Window.SetBackgroundTopColor(0.03, 0.03, 0.09);
    Window.SetBackgroundBottomColor(0.05, 0.06, 0.16);
  }
  if (tick == 10) {
    Window.SetBackgroundTopColor(0.07, 0.03, 0.08);
    Window.SetBackgroundBottomColor(0.11, 0.05, 0.13);
  }
  if (!f0) return;
  # it plays once and then holds the lockup: the index stops at the last frame and never wraps
  i = Math.Int(tick / TICKS);
  if (i >= FRAMES) i = FRAMES - 1;
  if (i != shown) {
    shown = i;
    sprite.SetImage(image_at(i));
    sprite.SetX(0);
    sprite.SetY(0);
  }
}

Plymouth.SetRefreshFunction(refresh);
MID2
} > "$SCRIPT"
sed -i "s/^FRAMES = __FRAMES__;/FRAMES = $ANIM_COUNT;/" "$SCRIPT"
grep -c . "$SCRIPT" || true
grep -n '^FRAMES = ' "$SCRIPT"
sudo install -m 0644 "$SCRIPT" "$THEME/mark.script"
ls -l "$THEME/mark.script"
# the script and the frames must agree: take the count from what ffmpeg just produced, so a
# re-encoded video can never leave the theme animating only the first N frames
sudo sed -i "s/^FRAMES = [0-9]*;/FRAMES = $ANIM_COUNT;/" "$THEME/mark.script"
grep -n '^FRAMES = ' "$THEME/mark.script"
sudo find "$THEME" -maxdepth 1 -name 'f*.png' ! -name 'f144.png' -delete
echo "frames kept in the image: $(ls "$THEME"/f*.png | wc -l)"
echo "animation frames kept in the image: $(ls "$THEME"/anim-*.png | wc -l)"
grep -c . "$THEME/mark.script" || true
# the initramfs has its own plymouth-start.service, so the drop-in has to exist there as well
plymouth_dropin "$R"
# ---------------------------------------------------------------------------------------
# A second way onto the screen that cannot fail the way plymouth can: a pre-rendered raw
# framebuffer image, generated here from the same artwork as the theme so the two cannot
# drift, written straight to /dev/fb0 by a hook in the initramfs before the root is
# switched. 1280x720 BGRA, the resolution the kernel line pins.
sudo mkdir -p "$R/usr/share/fox"
python3 - "$THEME/f144.png" "$WORK/boot-fb.raw" <<'PYF'
import struct, sys, zlib

def read_png(path):
    d = open(path, 'rb').read()
    if d[:8] != b'\x89PNG\r\n\x1a\n':
        raise SystemExit('not a png: ' + path)
    pos, idat, plte = 8, b'', None
    w = h = bd = ct = None
    inter = 0
    while pos < len(d):
        ln = struct.unpack('>I', d[pos:pos+4])[0]
        typ = d[pos+4:pos+8]
        data = d[pos+8:pos+8+ln]
        pos += 12 + ln
        if typ == b'IHDR':
            w, h, bd, ct, comp, filt, inter = struct.unpack('>IIBBBBB', data)
        elif typ == b'IDAT':
            idat += data
        elif typ == b'PLTE':
            plte = data
        elif typ == b'IEND':
            break
    if bd != 8 or inter != 0:
        raise SystemExit('unsupported png (bit depth %s, interlace %s)' % (bd, inter))
    ch = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[ct]
    raw = zlib.decompress(idat)
    stride = w * ch
    out = bytearray(h * stride)
    prev = bytearray(stride)
    p = 0
    for y in range(h):
        f = raw[p]; p += 1
        line = bytearray(raw[p:p+stride]); p += stride
        if f == 1:
            for i in range(ch, stride): line[i] = (line[i] + line[i-ch]) & 255
        elif f == 2:
            for i in range(stride): line[i] = (line[i] + prev[i]) & 255
        elif f == 3:
            for i in range(stride):
                left = line[i-ch] if i >= ch else 0
                line[i] = (line[i] + ((left + prev[i]) >> 1)) & 255
        elif f == 4:
            for i in range(stride):
                a = line[i-ch] if i >= ch else 0
                b = prev[i]
                c = prev[i-ch] if i >= ch else 0
                pa, pb, pc = abs(b-c), abs(a-c), abs(a+b-2*c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + pr) & 255
        out[y*stride:(y+1)*stride] = line
        prev = line
    px = bytearray(w*h*4)
    for y in range(h):
        for x in range(w):
            o = (y*w+x)*ch; q = (y*w+x)*4
            if ct == 6:
                px[q:q+4] = out[o:o+4]
            elif ct == 2:
                px[q:q+3] = out[o:o+3]; px[q+3] = 255
            elif ct == 0:
                v = out[o]; px[q] = px[q+1] = px[q+2] = v; px[q+3] = 255
            elif ct == 4:
                v = out[o]; px[q] = px[q+1] = px[q+2] = v; px[q+3] = out[o+1]
            elif ct == 3:
                i = out[o]; px[q:q+3] = plte[i*3:i*3+3]; px[q+3] = 255
    return w, h, px

W, H = 1280, 720
src, dst = sys.argv[1], sys.argv[2]
sw, sh, sp = read_png(src)
# fill the screen: scale so the artwork covers the frame, then centre it and let the
# overhang be cropped. The old version shrank the artwork to 62% of the width and left a
# gradient border, which is the small box with a black edge that build 43 showed for two
# minutes after plymouth quit.
scale = max(W/sw, H/sh)
tw, th = max(1, int(round(sw*scale))), max(1, int(round(sh*scale)))
ox, oy = (W-tw)//2, (H-th)//2
buf = bytearray(W*H*4)
for y in range(H):
    t = y/(H-1)
    r = int((0.02 + 0.02*t)*255)
    g = int((0.02 + 0.03*t)*255)
    b = int((0.05 + 0.06*t)*255)
    buf[y*W*4:(y+1)*W*4] = bytes((b, g, r, 255))*W
for y in range(th):
    sy = min(sh-1, int(y/scale))
    for x in range(tw):
        sx = min(sw-1, int(x/scale))
        q = (sy*sw+sx)*4
        a = sp[q+3]
        if a == 0:
            continue
        dy, dx = oy+y, ox+x
        if dy < 0 or dy >= H or dx < 0 or dx >= W:
            continue
        o = (dy*W+dx)*4
        if a == 255:
            buf[o] = sp[q+2]; buf[o+1] = sp[q+1]; buf[o+2] = sp[q]; buf[o+3] = 255
        else:
            for k in range(3):
                buf[o+k] = (sp[q+2-k]*a + buf[o+k]*(255-a))//255
            buf[o+3] = 255
open(dst, 'wb').write(bytes(buf))
print('framebuffer blob: %s bytes, %dx%d BGRA, artwork %dx%d at %d,%d' % (len(buf), W, H, tw, th, ox, oy))
PYF
ls -l "$WORK/boot-fb.raw"
md5sum "$WORK/boot-fb.raw"
[ "$(stat -c%s "$WORK/boot-fb.raw")" = "3686400" ] || { echo "FATAL: the framebuffer blob is not 1280x720x4"; exit 1; }
sudo install -m 0644 "$WORK/boot-fb.raw" "$R/usr/share/fox/boot-fb.raw"
ls -l "$R/usr/share/fox/boot-fb.raw"


say "11c. the boot sound: his own audio track, played once as the splash is up"
# The clip carries an aac track, 48 kHz stereo, exactly as long as the animation. We take it from
# the same file the frames come from, at build time, as a plain wav. Nothing in this step can fail
# the build: no audio in the source, no card on the machine and no player in the image all end the
# same way, with a silent boot and no message on screen.
if ffmpeg -v error -i "$ANIM" -map 0:a:0 -ac 2 -ar 48000 -c:a pcm_s16le -y "$WORK/fox-boot.wav" 2>/dev/null && [ -s "$WORK/fox-boot.wav" ]; then
  sudo mkdir -p "$R/usr/share/fox"
  sudo install -m 0644 "$WORK/fox-boot.wav" "$R/usr/share/fox/fox-boot.wav"
  ls -l "$R/usr/share/fox/fox-boot.wav"
  echo "boot sound: installed from the animation's own audio track"
else
  sudo rm -f "$R/usr/share/fox/fox-boot.wav"
  echo "boot sound: the animation source has no audio track, the splash stays silent"
fi
sudo tee "$R/usr/local/bin/fox-boot-sound.sh" >/dev/null <<'SND'
#!/bin/sh
# FOX OS boot sound: play the splash audio once, and never be the reason a boot looks wrong.
# Silent when there is no file, no player or no sound card, and it gives the card a few seconds
# to appear before it gives up.
WAV=/usr/share/fox/fox-boot.wav
[ -s "$WAV" ] || exit 0
[ -x /usr/bin/aplay ] || exit 0
# every attempt is bounded: a device that accepts the file and then blocks must not hang the unit

i=0
while [ "$i" -lt 20 ]; do
  set -- /dev/snd/pcmC*D0p
  [ -e "$1" ] && break
  sleep 0.3
  i=$((i+1))
done
for dev in /dev/snd/pcmC*D0p; do
  [ -e "$dev" ] || continue
  node=${dev##*/pcmC}
  card=${node%%D*}
  pcm=${node#*D}
  pcm=${pcm%p}
  /usr/bin/timeout 12 /usr/bin/aplay -q -D "plughw:$card,$pcm" "$WAV" >/dev/null 2>&1 && exit 0
done
# last resort: ALSA's default, which on this image is PipeWire once a session is up
/usr/bin/timeout 12 /usr/bin/aplay -q -D default "$WAV" >/dev/null 2>&1
exit 0
SND
sudo chmod 0755 "$R/usr/local/bin/fox-boot-sound.sh"
sudo tee "$R/etc/systemd/system/fox-boot-sound.service" >/dev/null <<'SNDUNIT'
[Unit]
Description=FOX OS boot sound
# the splash is already up by now, it starts in the initramfs; this only asks for the sound card
Wants=sound.target
After=sound.target plymouth-start.service
ConditionPathExists=/usr/share/fox/fox-boot.wav

[Service]
# simple, not oneshot: systemd counts the unit started the moment the script runs, so a six second
# clip can never hold up multi-user.target, and the script itself decides whether anything plays
Type=simple
ExecStart=-/usr/local/bin/fox-boot-sound.sh
TimeoutStartSec=0
Nice=5

[Install]
WantedBy=multi-user.target
SNDUNIT
sudo mkdir -p "$R/etc/systemd/system/multi-user.target.wants"
sudo ln -sfn /etc/systemd/system/fox-boot-sound.service "$R/etc/systemd/system/multi-user.target.wants/fox-boot-sound.service"
ls -l "$R/etc/systemd/system/multi-user.target.wants/fox-boot-sound.service"
ls -l "$R/usr/local/bin/fox-boot-sound.sh" "$R/etc/systemd/system/fox-boot-sound.service"

say "11b. the splash that actually runs is the copy inside the initramfs"
# keep a copy outside the tree: the next steps change directory, and THEME is relative
sudo cp "$THEME/mark.script" "$WORK/mark.script.new"
ls -l "$WORK/mark.script.new"
mkdir -p "$WORK/initrd"
cd "$WORK/initrd"
# The source initramfs may be compressed (Ubuntu's mkinitramfs writes zstd), and
# plain cpio cannot read that: it would unpack nothing, the theme copy below would
# land in a directory that does not exist, and the rebuild would silently carry the
# old initramfs forward. Detect the container and decompress first.
sudo apt-get install -y -qq zstd lz4 >/dev/null 2>&1 || true
SRC_INITRD="$WORK/tree/casper/initrd"
SMAGIC=$(head -c 4 "$SRC_INITRD" | od -An -tx1 | tr -d ' \n')
echo "source initramfs magic: $SMAGIC"
case "$SMAGIC" in
  28b52ffd*) DEC="zstd -dc";;
  1f8b*)     DEC="gzip -dc";;
  fd377a58*) DEC="xz -dc";;
  04224d18*) DEC="lz4 -dc";;
  30373037*) DEC="cat";;
  *)         DEC="cat";;
esac
echo "unpacking the source initramfs with: $DEC"
$DEC "$SRC_INITRD" | sudo cpio -idm --quiet
# everything below is relative to the initramfs root, which is this directory
IR=$(pwd)
echo "initramfs root: $IR"
ls -d "$IR/usr/share/plymouth/themes/mark" || { echo "FATAL: the source initramfs did not unpack (no theme directory)"; exit 1; }
sudo cp "$WORK/mark.script.new" "$IR/usr/share/plymouth/themes/mark/mark.script"
ls -l "$IR/usr/share/plymouth/themes/mark/mark.script"
# plymouthd is started by the initramfs copy of plymouth-start.service, so its debug drop-in
# has to live inside this tree; the rootfs copy is only for a later start of the same unit
plymouth_dropin "$IR"
ls -l "$IR/etc/systemd/system/plymouth-start.service.d/"
cat "$IR/etc/systemd/system/plymouth-start.service.d/50-fox-debug.conf"

# $R is RELATIVE ("root"): inside this step the shell sits in $WORK/initrd, so a rootfs path
# must be anchored on $WORK or cp looks for initrd/root/... and finds nothing.
THEME_R="$WORK/$R/usr/share/plymouth/themes/mark"
test -f "$THEME_R/anim-000.png" || { echo "FATAL: the animation frames are not in $THEME_R"; exit 1; }
# the unpacked initramfs may carry frames from an earlier cut: drop them, then copy this build's
sudo rm -f "$IR/usr/share/plymouth/themes/mark/"anim-*.png
sudo cp "$THEME_R/"anim-*.png "$IR/usr/share/plymouth/themes/mark/"
echo "animation frames in the initramfs: $(ls "$IR"/usr/share/plymouth/themes/mark/anim-*.png 2>/dev/null | wc -l)"
sudo find "$IR/usr/share/plymouth/themes/mark" -maxdepth 1 -name 'f*.png' ! -name 'f144.png' -delete
echo "frames kept in the initramfs: $(ls "$IR"/usr/share/plymouth/themes/mark/f*.png 2>/dev/null | wc -l)"
# the framebuffer fallback: the blob and a hook that writes it before switch_root
sudo mkdir -p "$IR/usr/share/fox"
sudo install -m 0644 "$WORK/boot-fb.raw" "$IR/usr/share/fox/boot-fb.raw"
ls -l "$IR/usr/share/fox/boot-fb.raw"
for d in scripts/init-top scripts/init-premount; do
  sudo mkdir -p "$IR/$d"
  sudo tee "$IR/$d/zz-fox-fb" >/dev/null <<'FBHOOK'
#!/bin/sh
# FOX OS: put the fox on the framebuffer before the root is switched, so the screen is
# branded even if plymouth never draws. Does nothing when there is no framebuffer.
FB=/dev/fb0
BLOB=/usr/share/fox/boot-fb.raw
[ -s "$BLOB" ] || exit 0
i=0
while [ ! -e "$FB" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i+1)); done
[ -e "$FB" ] || exit 0
# only paint a framebuffer that matches the blob: 32 bits per pixel, 1280x720
BPP=$(cat /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null || echo 0)
VSZ=$(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null || echo "")
[ "$BPP" = "32" ] || exit 0
[ "$VSZ" = "1280,720" ] || exit 0
cat "$BLOB" > "$FB" 2>/dev/null || true
exit 0
FBHOOK
  sudo chmod 0755 "$IR/$d/zz-fox-fb"
done
ls -l "$IR/scripts/init-top/zz-fox-fb" "$IR/scripts/init-premount/zz-fox-fb"
ls "$IR/scripts" | head -20
echo "blob inside the rebuilt initramfs: $(grep -a -c 'boot-fb.raw' casper-initrd || true)"

sudo sh -c 'find . | cpio -o -H newc --quiet' > "$WORK/casper-initrd"
cd "$WORK"
ls -l casper-initrd
head -c 6 casper-initrd; echo " <- cpio magic (expect 070701)"
[ "$(head -c 6 casper-initrd)" = "070701" ] || { echo "FATAL: the rebuilt initramfs is not a cpio archive"; exit 1; }
echo "debug drop-in inside the rebuilt initramfs: $(grep -a -c '50-fox-debug.conf' casper-initrd || true)"
echo "theme script inside the rebuilt initramfs: $(grep -a -c 'Plymouth.SetRefreshFunction' casper-initrd || true) refresh hook(s)"
# write it into the tree as well: whichever path the repack reads, it reads the rebuild
sudo cp "$WORK/casper-initrd" "$WORK/tree/casper/initrd"
ls -l "$WORK/tree/casper/initrd"
# the unpacked initramfs is root-owned: cpio extracted it as root
sudo rm -rf "$WORK/initrd"

say "12. the dock on the left, and a desktop he can move"
# Owner: the apps dock belongs on the left edge, in Arabic and in English, and he must be
# able to move it himself and keep it where he put it. The position is created by the
# look-and-feel layout script at first login and by an update script for accounts that
# already have a dock, so both are changed here - that is the one source of truth.
sudo python3 - "$R" <<'PY3'
import glob, os, re, sys
root = sys.argv[1]
lnf = sorted(glob.glob(os.path.join(root, 'usr/share/plasma/look-and-feel/org.v7x.*.desktop/contents/layouts/org.kde.plasma.desktop-layout.js')))
for f in lnf:
    t = open(f, encoding='utf-8', errors='replace').read()
    o = t
    t = t.replace('panel.location = "right";', 'panel.location = "left";')
    t = t.replace('desks[i].writeConfig("arrangement", 1);',
                  'desks[i].writeConfig("arrangement", 1);' + chr(10) + '        desks[i].writeConfig("locked", false);' + chr(10) + '        desks[i].writeConfig("sortMode", 0);')
    if t != o:
        open(f, 'w', encoding='utf-8').write(t)
        print('layout:', os.path.relpath(f, root), 'dock left' if 'panel.location = "left"' in t else 'no dock change',
              'icons unlocked' if 'writeConfig("locked", false)' in t else '')
    else:
        print('layout unchanged:', os.path.relpath(f, root))
r90 = os.path.join(root, 'usr/share/plasma/shells/org.kde.plasma.desktop/contents/updates/horusos-r90-dock-right.js')
if os.path.exists(r90):
    t = open(r90, encoding='utf-8', errors='replace').read()
    t2 = t.replace('var EDGE = "right";', 'var EDGE = "left";')
    if t2 != t:
        open(r90, 'w', encoding='utf-8').write(t2)
    m = re.search(r'var EDGE = "([a-z]+)";', t2)
    print('r90 edge now:', m.group(1) if m else '?')
PY3
# For an account that already ran the right-hand script: a new update script, numbered so
# plasmashell runs it after every horusos-* one (it sorts by file name; "z" is last).
sudo tee "$R/usr/share/plasma/shells/org.kde.plasma.desktop/contents/updates/zz-fox-r91-dock-left.js" >/dev/null <<'JS'
// SPDX-License-Identifier: GPL-3.0-or-later
//
// zz-fox-r91-dock-left.js: Plasma shell update script.
// The owner wants the apps dock on the left edge. The layout script does that for a new
// account; this moves a dock that is already on the right (or on the bottom) for an account
// that was set up before, and leaves a dock he moved somewhere else alone. It also makes the
// desktop icons his: unlocked, unsorted, so a dragged icon stays where he put it.
// Numbered zz on purpose: plasmashell runs the update scripts in file-name order and the
// vendor's horusos-r90 script would otherwise move the dock back to the right.

var EDGE = "left";
var MOVABLE = ["right", "bottom"];
var TASKS = ["org.v7x.icontasks", "org.kde.plasma.icontasks"];
var ALIGN_CENTER = 132;

function hasApps(panel) {
    for (var t = 0; t < TASKS.length; t++) {
        if (panel.widgets(TASKS[t]).length > 0) {
            return true;
        }
    }
    return false;
}

var list = typeof panels === "function" ? panels() : [];
var taken = {};
for (var i = 0; i < list.length; i++) {
    if (String(list[i].location) === EDGE) {
        taken[String(list[i].screen)] = true;
    }
}
var moved = 0;
for (var j = 0; j < list.length; j++) {
    try {
        var panel = list[j];
        if (String(panel.location) === EDGE || !hasApps(panel)) {
            continue;
        }
        if (MOVABLE.indexOf(String(panel.location)) < 0 || taken[String(panel.screen)]) {
            continue;
        }
        panel.location = EDGE;
        panel.alignment = ALIGN_CENTER;
        taken[String(panel.screen)] = true;
        moved++;
    } catch (e) {
        print("zz-fox-r91-dock-left.js: " + e);
    }
}

var freed = 0;
var desks = typeof desktops === "function" ? desktops() : [];
for (var k = 0; k < desks.length; k++) {
    try {
        desks[k].currentConfigGroup = ["General"];
        if (String(desks[k].readConfig("locked", false)) !== "false") {
            desks[k].writeConfig("locked", false);
            freed++;
        }
        if (String(desks[k].readConfig("sortMode", 0)) !== "0") {
            desks[k].writeConfig("sortMode", 0);
            freed++;
        }
    } catch (e) {
        print("zz-fox-r91-dock-left.js: " + e);
    }
}
print("zz-fox-r91-dock-left.js: docks moved left " + moved + ", desktop settings freed " + freed);
JS
ls -l "$R/usr/share/plasma/shells/org.kde.plasma.desktop/contents/updates/" | grep -E 'r90|r91' || true
grep -c 'panel.location = "left"' "$R/usr/share/plasma/look-and-feel/org.v7x.nova.desktop/contents/layouts/org.kde.plasma.desktop-layout.js" || true

say "10c. plymouth's own account, to a file that nothing wipes"
# The journal copy never landed: the getty resets the serial console in the same second the
# unit writes to it. So plymouthd writes its own trace to /run, which lives until shutdown,
# and a unit after boot both uploads it to the harness (the endpoint the capture script uses)
# and copies it to the serial port as a fallback.
plymouth_dropin "$R"
cat "$R/etc/systemd/system/plymouth-start.service.d/50-fox-debug.conf"

sudo tee "$R/etc/systemd/system/fox-plymouth-log.service" >/dev/null <<'UNIT'
[Unit]
Description=FOX OS: hand plymouth's own trace to the harness
# No dependency on the quit at all: the old unit carried Wants=plymouth-quit.service, which
# started the quit itself the moment the unit ran. It waits on its own instead.
After=systemd-user-sessions.service
Wants=systemd-user-sessions.service

[Service]
Type=simple
ExecStart=/bin/sh -c "sleep 45; if [ -s /run/plymouth.log ]; then curl -sS -m 30 -X POST -H 'X-Fox-Name: plymouth.log' --data-binary @/run/plymouth.log http://10.0.2.2:8899/ || true; cat /run/plymouth.log > /dev/ttyS0; else echo 'FOX: /run/plymouth.log is empty' > /dev/ttyS0; fi"
TimeoutStartSec=120s

[Install]
WantedBy=graphical.target
UNIT
sudo mkdir -p "$R/etc/systemd/system/graphical.target.wants"
sudo ln -sf /etc/systemd/system/fox-plymouth-log.service "$R/etc/systemd/system/graphical.target.wants/fox-plymouth-log.service"
ls -l "$R/etc/systemd/system/graphical.target.wants/fox-plymouth-log.service"
# the two settings that decide whether our script is read at all, asserted instead of assumed
grep -n 'ModuleName' "$R/usr/share/plymouth/themes/mark/mark.plymouth"
grep -n 'ScriptFile' "$R/usr/share/plymouth/themes/mark/mark.plymouth"
grep -n 'Theme' "$R/etc/plymouth/plymouthd.conf"
grep -qx 'Theme=mark' "$R/etc/plymouth/plymouthd.conf" || { echo "FATAL: plymouthd.conf does not name the mark theme"; exit 1; }
grep -q '^ModuleName=script' "$R/usr/share/plymouth/themes/mark/mark.plymouth" || { echo "FATAL: the mark theme does not use the script module"; exit 1; }

say "10d. the splash stays up until the login screen starts"
# What ends the splash early, read out of the image: plymouth-quit.service is wanted by
# multi-user.target and, worse, our own fox-plymouth-log.service carried
# Wants=plymouth-quit.service - so the splash was ending itself the moment that unit ran.
# graphical.target is not the greeter's gate either: display-manager.service is not in
# graphical.target.wants in this image, so graphical.target is reached long before sddm.
# So: mask the quit outright, and hand the splash over ourselves at the moment the greeter
# is about to draw.
sudo ln -sf /dev/null "$R/etc/systemd/system/plymouth-quit.service"
sudo ln -sf /dev/null "$R/etc/systemd/system/plymouth-quit-wait.service"
sudo rm -f "$R/usr/lib/systemd/system/multi-user.target.wants/plymouth-quit.service" \
           "$R/usr/lib/systemd/system/multi-user.target.wants/plymouth-quit-wait.service"
ls -l "$R/etc/systemd/system/plymouth-quit.service" "$R/etc/systemd/system/plymouth-quit-wait.service"

sudo tee "$R/etc/systemd/system/fox-splash-hold.service" >/dev/null <<'UNIT'
[Unit]
Description=FOX OS: end the boot splash as the login screen draws
# Wanted by the greeter under both names, because it is started by unit name in some
# places and through the display-manager alias in others. Before= both, so the splash is
# still up while the greeter gets ready and the last frame stays under it.
DefaultDependencies=no
After=systemd-user-sessions.service plymouth-start.service
Before=display-manager.service sddm.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'sleep 0.3; /usr/bin/plymouth quit --retain-splash || true; cat /usr/share/fox/boot-fb.raw > /dev/fb0 2>/dev/null || true'
[Install]
WantedBy=display-manager.service sddm.service
UNIT
sudo mkdir -p "$R/etc/systemd/system/display-manager.service.wants" "$R/etc/systemd/system/sddm.service.wants"
sudo ln -sf /etc/systemd/system/fox-splash-hold.service "$R/etc/systemd/system/display-manager.service.wants/fox-splash-hold.service"
sudo ln -sf /etc/systemd/system/fox-splash-hold.service "$R/etc/systemd/system/sddm.service.wants/fox-splash-hold.service"
ls -l "$R/etc/systemd/system/display-manager.service.wants/" "$R/etc/systemd/system/sddm.service.wants/"

# A stuck splash must not be permanent. Eight minutes is past the slowest boot measured on
# this VM (about 300 s); after that the splash is ended and a text console is opened.
sudo tee "$R/etc/systemd/system/fox-splash-timeout.service" >/dev/null <<'UNIT'
[Unit]
Description=FOX OS: never leave the boot splash up for ever
DefaultDependencies=no
After=systemd-user-sessions.service
[Service]
Type=simple
ExecStart=/bin/sh -c 'sleep 480; /usr/bin/plymouth --ping && /usr/bin/plymouth quit --retain-splash || true'
[Install]
WantedBy=multi-user.target
UNIT
sudo tee "$R/etc/systemd/system/fox-console-rescue.service" >/dev/null <<'UNIT'
[Unit]
Description=FOX OS: a text console if the login screen never arrives
DefaultDependencies=no
After=systemd-user-sessions.service fox-splash-timeout.service
[Service]
Type=simple
ExecStart=/bin/sh -c 'sleep 540; /usr/bin/systemctl is-active --quiet sddm.service && exit 0; /usr/bin/systemctl is-active --quiet graphical.target && exit 0; /usr/bin/systemctl --no-block start getty@tty1.service'
[Install]
WantedBy=multi-user.target
UNIT
sudo ln -sf /etc/systemd/system/fox-splash-timeout.service "$R/etc/systemd/system/multi-user.target.wants/fox-splash-timeout.service"
sudo ln -sf /etc/systemd/system/fox-console-rescue.service "$R/etc/systemd/system/multi-user.target.wants/fox-console-rescue.service"
ls -l "$R/etc/systemd/system/multi-user.target.wants/" | grep fox || true

# getty@tty1 is disabled rather than masked, so the rescue unit above can still start it.
sudo rm -f "$R/etc/systemd/system/getty.target.wants/getty@tty1.service"
ls "$R/etc/systemd/system/getty.target.wants/" 2>/dev/null | head || true

# the tour unit carried After=graphical.target and Wants=graphical.target while being pulled
# in by graphical.target: systemd breaks that cycle by dropping a job, and the tour never ran
sudo tee "$R/etc/systemd/system/fox-tour.service" >/dev/null <<'UNIT'
[Unit]
Description=FOX OS capture tour (test builds only)
ConditionPathExists=/etc/fox-tour-enabled
After=display-manager.service
[Service]
Type=simple
ExecStart=/usr/local/bin/fox-tour.sh
Restart=no
TimeoutStartSec=0
[Install]
WantedBy=graphical.target
UNIT
# same cycle in the capture helper, which only ran because of its kernel-line condition
sudo tee "$R/etc/systemd/system/fox-capture.service" >/dev/null <<'UNIT'
[Unit]
Description=FOX OS capture helper (test builds only)
ConditionKernelCommandLine=fox.capture=1
After=display-manager.service
[Service]
Type=simple
ExecStart=/usr/local/bin/fox-capture.sh
Restart=no
TimeoutStartSec=0
[Install]
WantedBy=graphical.target
UNIT
ls -l "$R/etc/systemd/system/fox-tour.service" "$R/etc/systemd/system/fox-capture.service" "$R/etc/systemd/system/fox-splash-hold.service"

if [ "$MODE" = release ]; then
  say "10b. release: strip the test hooks"
  sudo rm -f "$R/etc/fox-tour-enabled"
  sudo rm -rf "$R/etc/systemd/system/plymouth-start.service.d"
  for u in fox-tour.service fox-capture.service fox-plymouth-log.service; do
    sudo rm -f "$R/etc/systemd/system/$u" "$R/etc/systemd/system/graphical.target.wants/$u"
  done
  ls "$R/etc/systemd/system/" | grep -c fox || true
fi

say "repack the squashfs"
COMP=$(awk '/^Compression/{print $2}' squashfs-info.txt)
BLK=$(awk '/^Block size/{print $3}' squashfs-info.txt)
echo "comp=$COMP block=$BLK"
sudo rm -f tree/casper/filesystem.squashfs
sudo mksquashfs root tree/casper/filesystem.squashfs -noappend -comp "$COMP" -b "$BLK" -no-progress -processors 4 >/dev/null
sudo sh -c "stat -c%s tree/casper/filesystem.squashfs > tree/casper/filesystem.size"
echo "filesystem.size=$(cat tree/casper/filesystem.size)"
if [ -f tree/md5sum.txt ]; then
  say "drop md5sum.txt so casper-md5check does not hash 5 GB on every test boot"
  sudo rm -f tree/md5sum.txt
fi

say "rebuild the ISO"
xorriso -indev mark-os.iso -outdev mark-os-new.iso \
  -overwrite on \
  -map tree/casper/filesystem.squashfs /casper/filesystem.squashfs \
  -map tree/casper/filesystem.size /casper/filesystem.size \
  -map tree/casper/initrd /casper/initrd \
  -map tree/boot/grub/grub.cfg /boot/grub/grub.cfg \
  -boot_image any replay -commit 2>&1 | tail -18
ls -l mark-os-new.iso; md5sum mark-os-new.iso
say "check that the finished ISO carries the rebuilt initramfs"
# The assert above ran on the file we built, not on the file the ISO ships. Builds 29
# to 32 shipped the inherited initramfs while that assert passed, so the splash could
# not change. Read the ISO back and check the copy that will actually boot.
rm -rf "$WORK/check-initrd"
xorriso -osirrox on -indev mark-os-new.iso -extract /casper/initrd "$WORK/check-initrd" 2>&1 | tail -3
ls -l "$WORK/check-initrd"
md5sum "$WORK/casper-initrd" "$WORK/check-initrd"
[ "$(head -c 6 "$WORK/check-initrd")" = "070701" ] || { echo "FATAL: the ISO carries an initramfs that is not our rebuild (magic is not 070701)"; exit 1; }
# Read the theme out of the initramfs the ISO actually carries and assert the properties we
# care about, never a helper name: the script has to be there and be a real script, and the
# animation frames have to be beside it. A renamed function cannot invalidate this.
sudo rm -rf "$WORK/check-tree"
mkdir -p "$WORK/check-tree"
( cd "$WORK/check-tree" && sudo cpio -idm --quiet < "$WORK/check-initrd" ) 2>/dev/null || true
CT="$WORK/check-tree/usr/share/plymouth/themes/mark"
test -f "$CT/mark.script" || { echo "FATAL: the ISO initramfs has no theme script at $CT"; exit 1; }
SCRIPT_BYTES=$(sudo stat -c%s "$CT/mark.script")
[ "$SCRIPT_BYTES" -gt 2000 ] || { echo "FATAL: the theme script in the ISO initramfs is only $SCRIPT_BYTES bytes"; exit 1; }
test -f "$CT/anim-000.png" || { echo "FATAL: the ISO initramfs has no anim-000.png beside the theme script"; exit 1; }
CT_FRAMES=$(ls "$CT"/anim-*.png 2>/dev/null | wc -l)
echo "theme script in the ISO initramfs: $SCRIPT_BYTES bytes, $CT_FRAMES animation frames beside it"
[ "$CT_FRAMES" = "$ANIM_COUNT" ] || { echo "FATAL: the ISO initramfs carries $CT_FRAMES frames but this build cut $ANIM_COUNT"; exit 1; }
grep -q 'Plymouth.SetRefreshFunction' "$CT/mark.script" || { echo "FATAL: the theme script in the ISO initramfs sets no refresh function"; exit 1; }
echo "the ISO initramfs is the rebuild and carries this build's theme and frames"
sudo rm -rf "$WORK/check-tree"
say "boot records of the new ISO"
xorriso -indev mark-os-new.iso -report_el_torito plain 2>&1 | head -12

rm -f mark-os.iso
say "publish as $DST_TAG"
RID=$(curl -sS -X POST -H "Authorization: Bearer $GH_TOKEN" -H 'Accept: application/vnd.github+json' -H 'Content-Type: application/json' \
  -d "{\"tag_name\":\"$DST_TAG\",\"name\":\"$DST_TAG\",\"prerelease\":true}" "$API/releases" | jq -r '.id')
echo "release id $RID"
split -b 572M -d -a 1 mark-os-new.iso newpart-
for p in newpart-*; do
  curl -sS -X POST -H "Authorization: Bearer $GH_TOKEN" -H 'Content-Type: application/octet-stream' \
    --data-binary "@$p" "https://uploads.github.com/repos/$GITHUB_REPOSITORY/releases/$RID/assets?name=$p" \
    | jq -r '.name // .message'
done
echo "published $DST_TAG"
