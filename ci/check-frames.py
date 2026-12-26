#!/usr/bin/env python3
"""Convert captured PPM frames to PNG and check that the boot produced a real picture.

Fails when every frame is uniform black, which is what a build that never
reached a graphical stage looks like.
"""
import glob
import os
import sys

from PIL import Image, ImageStat

MIN_AFTER_SECONDS = 120


def main(frames_dir: str) -> int:
    ppts = sorted(glob.glob(os.path.join(frames_dir, "frame_*.ppm")))
    if not ppts:
        print("no PPM frames found")
        return 1

    rows = []
    for path in ppts:
        with Image.open(path) as im:
            rgb = im.convert("RGB")
            stat = ImageStat.Stat(rgb)
            mean = sum(stat.mean) / 3.0
            std = sum(stat.stddev) / 3.0
            png = path[:-4] + ".png"
            rgb.save(png, "PNG")
        rows.append((os.path.basename(path), mean, std, os.path.getsize(png)))
        os.remove(path)

    print(f"{'frame':<14}{'mean':>8}{'stddev':>9}{'png bytes':>12}")
    for name, mean, std, size in rows:
        print(f"{name:<14}{mean:>8.2f}{std:>9.2f}{size:>12}")

    interesting = [r for r in rows[MIN_AFTER_SECONDS // 15:] if r[2] > 6.0]
    if not interesting:
        print("\nFAIL: every frame is a flat screen; the boot never drew anything.")
        return 1

    print(f"\nOK: {len(interesting)} frame(s) after the first two minutes show content.")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print("usage: check-frames.py <frames-dir>")
        sys.exit(2)
    sys.exit(main(sys.argv[1]))
