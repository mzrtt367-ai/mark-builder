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
grep -n '^C=' "$R/usr/local/bin/fox-capture.sh"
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
sudo tee "$R/etc/xdg/kscreenlockerrc" >/dev/null <<EOF
[Daemon]
Autolock=false
Timeout=0
LockOnResume=false
EOF
cat "$R/etc/xdg/kscreenlockerrc"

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
import fcntl, os, struct, sys, time

EV_SYN, EV_KEY = 0, 1
UI_SET_EVBIT = 0x40045564
UI_SET_KEYBIT = 0x40045565
UI_DEV_CREATE = 0x5501
ENTER = 28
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
    dev = struct.pack('80sHHHHI', b'fox-lock-test', 0x03, 0x1, 0x1, 0x1, 0)
    dev += b'\0' * (64 * 4 * 4)
    os.write(fd, dev)
    started = time.time()
    fcntl.ioctl(fd, UI_DEV_CREATE)
    # Build 48 typed two seconds after creating the device and the lock screen never showed a
    # password field, so the keystrokes went nowhere: the compositor had not opened the new
    # event node yet. Wait until the kernel lists the device, then give the compositor longer,
    # and print how long each wait took.
    listed = False
    while time.time() - started < 20:
        try:
            with open('/proc/bus/input/devices') as f:
                if 'fox-lock-test' in f.read():
                    listed = True
                    break
        except OSError:
            pass
        time.sleep(0.5)
    print('device listed by the kernel: %s after %.1fs' % (listed, time.time() - started), flush=True)
    time.sleep(5.0)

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
say "holding 30s"
sleep 30
if [ -e /dev/uinput ]; then
  # Build 48 typed once, printed that it had, and the lock screen stayed up with no password
  # field on it, so the keys never arrived. Type again until the session says it is unlocked,
  # and write down what the session says after each attempt.
  attempt=0
  while [ "$attempt" -lt 3 ]; do
    attempt=$((attempt + 1))
    say "typing attempt $attempt of 3 through uinput"
    python3 /usr/local/bin/fox-type.py "$PASS" >>"$C" 2>&1 || say "attempt $attempt: the typing script failed"
    sleep 10
    say "locked hint after attempt $attempt: $(locked_hint)"
    [ "$(locked_hint)" = "no" ] && break
  done
  if [ "$(locked_hint)" != "no" ] && command -v ydotool >/dev/null 2>&1; then
    say "uinput did not open it; ydotool is installed here, trying that"
    # ydotool needs its daemon, and nothing in this image starts one, so start it here.
    (ydotoold >>"$C" 2>&1 &)
    sleep 4
    ydotool type "$PASS" >>"$C" 2>&1 || say "ydotool type failed"
    ydotool key 28:1 28:0 >>"$C" 2>&1 || say "ydotool key failed"
    sleep 10
    say "locked hint after ydotool: $(locked_hint)"
  fi
else
  say "no uinput: cannot type, the take will only show the lock screen appearing"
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
grep -c . "$SCRIPT"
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
grep -c . "$THEME/mark.script"
# the initramfs has its own plymouth-start.service, so the drop-in has to exist there as well
sudo mkdir -p "$R/etc/systemd/system/plymouth-start.service.d"
sudo tee "$R/etc/systemd/system/plymouth-start.service.d/50-fox-debug.conf" >/dev/null <<'UNIT'
[Service]
ExecStart=
ExecStart=/usr/sbin/plymouthd --mode=boot --pid-file=/run/plymouth/pid --attach-to-session --debug --debug-file=/run/plymouth.log
# --debug writes to the debug file and to stderr, and stderr is the console, which is why the
# boot scrolled plymouth's own log across the screen before the splash drew. The file still
# gets everything and that file is what the take downloads, so silence the console only.
StandardError=null
UNIT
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
sudo mkdir -p "$IR/etc/systemd/system/plymouth-start.service.d"
sudo tee "$IR/etc/systemd/system/plymouth-start.service.d/50-fox-debug.conf" >/dev/null <<'UNIT'
[Service]
ExecStart=
ExecStart=/usr/sbin/plymouthd --mode=boot --pid-file=/run/plymouth/pid --attach-to-session --debug --debug-file=/run/plymouth.log
# --debug writes to the debug file and to stderr, and stderr is the console, which is why the
# boot scrolled plymouth's own log across the screen before the splash drew. The file still
# gets everything and that file is what the take downloads, so silence the console only.
StandardError=null
UNIT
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
sudo mkdir -p "$R/etc/systemd/system/plymouth-start.service.d"
sudo tee "$R/etc/systemd/system/plymouth-start.service.d/50-fox-debug.conf" >/dev/null <<'UNIT'
[Service]
ExecStart=
ExecStart=/usr/sbin/plymouthd --mode=boot --pid-file=/run/plymouth/pid --attach-to-session --debug --debug-file=/run/plymouth.log
# --debug writes to the debug file and to stderr, and stderr is the console, which is why the
# boot scrolled plymouth's own log across the screen before the splash drew. The file still
# gets everything and that file is what the take downloads, so silence the console only.
StandardError=null
UNIT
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
