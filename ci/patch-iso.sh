#!/bin/bash
# Rebuild a published FOX OS ISO with the login, tier and capture fixes.
# Env: SRC_TAG, DST_TAG, MODE (test|release), AUSER, GH_TOKEN, GITHUB_REPOSITORY, WORK
set -euo pipefail
: "${SRC_TAG:?}"; : "${DST_TAG:?}"; : "${GH_TOKEN:?}"; : "${GITHUB_REPOSITORY:?}"
MODE="${MODE:-test}"; AUSER="${AUSER:-mizo}"; WORK="${WORK:-/mnt/foxbuild}"
API="https://api.github.com/repos/$GITHUB_REPOSITORY"
say() { printf '\n=== %s\n' "$*"; }

say "disk"
df -h / /mnt 2>/dev/null | sed -n '1,4p'

sudo rm -rf "$WORK"
sudo mkdir -p "$WORK/parts"
sudo chown -R "$(id -u):$(id -g)" "$WORK"
AVAIL=$(df --output=avail -BG / | tail -1 | tr -dc '0-9')
echo "available on /: ${AVAIL}G (need about 26G)"
[ "$AVAIL" -ge 26 ] || { echo "NOT ENOUGH DISK"; exit 1; }
cd "$WORK/parts"
say "fetch parts of $SRC_TAG"
curl -sS -H "Authorization: Bearer $GH_TOKEN" -H 'Accept: application/vnd.github+json' "$API/releases/tags/$SRC_TAG" -o rel.json
jq -r '.assets[] | "\(.name) \(.id)"' rel.json | sort > assets.txt
cat assets.txt
while read -r name id; do
  curl -sSL --fail -H "Authorization: Bearer $GH_TOKEN" -H 'Accept: application/octet-stream' "$API/releases/assets/$id" -o "$name"
done < assets.txt
cat $(awk '{print $1}' assets.txt) > ../mark-os.iso
cd ..; ls -l mark-os.iso; md5sum mark-os.iso
rm -rf "$WORK/parts"

say "extract the ISO tree"
xorriso -osirrox on -indev mark-os.iso -extract / tree 2>&1 | tail -2
sudo chmod -R u+w tree
unsquashfs -s tree/casper/filesystem.squashfs | tee squashfs-info.txt | sed -n '1,12p'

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
grep -n 'TimeoutStartSec' "$R/usr/lib/systemd/system/horusos-tier.service"

say "3. capture script that uploads its shots"
sudo install -m 0755 "$GITHUB_WORKSPACE/ci/fox-capture-upload.sh" "$R/usr/local/bin/fox-capture.sh"
head -3 "$R/usr/local/bin/fox-capture.sh"

say "3b. the live user owns his own home"
sudo chown -R 1000:1000 "$R/home/mizo"
sudo chmod 0755 "$R/home/mizo"
python3 - "$R" <<'PY2'
import os, sys
root = sys.argv[1]
bad = []
for dirpath, dirnames, filenames in os.walk(os.path.join(root, 'home/mizo')):
    st = os.lstat(dirpath)
    if st.st_uid != 1000:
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
sudo tee "$R/etc/xdg/kscreenlockerrc" >/dev/null <<EOF
[Daemon]
Autolock=false
LockOnResume=false
EOF
grep -c . "$R/etc/xdg/powermanagementprofilesrc"

say "5. grub command line ($MODE)"
python3 - "$MODE" <<'PY'
import re, sys, pathlib
mode = sys.argv[1]
p = pathlib.Path('tree/boot/grub/grub.cfg')
s = p.read_text()
lines = s.split('\n')
for i, line in enumerate(lines):
    if line.strip().startswith('linux'):
        if mode == 'test':
            if 'fox.capture=1' not in line:
                line = line.rstrip() + ' fox.capture=1'
            if 'console=ttyS0' not in line:
                line = line.rstrip() + ' console=ttyS0,115200'
        else:
            line = line.replace(' console=ttyS0,115200', '').replace(' fox.tour=1', '').replace(' fox.capture=1', '')
        if 'consoleblank=0' not in line:
            line = line.rstrip() + ' consoleblank=0' 
        lines[i] = line
        print('default entry:', line.strip()[:300])
        break
p.write_text('\n'.join(lines))
PY

if [ "$MODE" = release ]; then
  say "5. release: strip the test hooks"
  sudo rm -f "$R/etc/fox-tour-enabled"
  for u in fox-tour.service fox-capture.service; do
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
  -map tree/casper/filesystem.squashfs /casper/filesystem.squashfs \
  -map tree/casper/filesystem.size /casper/filesystem.size \
  -map tree/boot/grub/grub.cfg /boot/grub/grub.cfg \
  -boot_image any replay -commit 2>&1 | tail -18
ls -l mark-os-new.iso; md5sum mark-os-new.iso
say "boot records of the new ISO"
xorriso -indev mark-os-new.iso -report_el_torito plain 2>&1 | head -12

rm -f mark-os.iso
say "publish as $DST_TAG"
RID=$(curl -sS -X POST -H "Authorization: Bearer $GH_TOKEN" -H 'Accept: application/vnd.github+json' -H 'Content-Type: application/json' \
  -d "{\"tag_name\":\"$DST_TAG\",\"name\":\"$DST_TAG\",\"prerelease\":true}" "$API/releases" | jq -r '.id')
echo "release id $RID"
split -b 572M -d -a 1 mark-os-new.iso newpart-
for p in newpart-*; do
  curl -sS --fail -X POST -T "$p" -H "Authorization: Bearer $GH_TOKEN" -H 'Content-Type: application/octet-stream' \
    "https://uploads.github.com/repos/$GITHUB_REPOSITORY/releases/$RID/assets?name=$p" -o /dev/null
  echo "uploaded $p $(stat -c%s "$p")"
done
echo "DONE $DST_TAG md5=$(md5sum mark-os-new.iso | cut -d' ' -f1)"
