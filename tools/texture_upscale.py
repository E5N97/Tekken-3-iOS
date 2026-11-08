#!/usr/bin/env python3
"""Offline AI upscaling for a Tekken 3 texture pack (dump -> upscale -> reload).

The runtime's HD Texture Packs mod (psx.enhancement.hd-textures) hashes every texture + CLUT upload and names
dumps and replacements by that hash (DuckStation-compatible filenames). This script takes a dumps folder, runs an
external upscaler over every PNG and writes the results, same filenames, into the replacements folder.

  1. Mac build: enable HD Texture Packs with "Dump textures" on (mods/state.toml or the desktop launcher), play the
     modes and stages you want, quit. Dumps land in <build>/mods/texture-packs/SLUS-00402/dumps.
  2. python3 tools/texture_upscale.py <dumps> <replacements> --upscaler "/path/realesrgan-ncnn-vulkan" --scale 4
     (any CLI that takes -i <in.png> -o <out.png> -s <scale> works; see --cmd for others).
  3. Turn "Dump textures" off and "Load replacements" on, and play.

Hand-fixing (the script lists candidates in replacements/_REVIEW.txt):
  - Faces: AI upscalers invent skin texture and smear eyes/mouths at 64x64 or smaller. Upscale faces with a
    face-aware model or paint over at 2x, and keep the original's eye and mouth positions exactly: the game's
    UVs place them.
  - Logos and text (title, menus, character names, the HUD font): upscalers soften glyph edges and break
    palettes. Redraw these by hand, or upscale with a pixel-art model (xBRZ/nearest) instead.
  - Keep the alpha channel: PS1 "transparent black" (colour 0) must stay fully transparent, or sprites get black
    boxes. Use an upscaler that keeps alpha (Real-ESRGAN ncnn does), and check sprites with transparency.
  - Keep integer multiples of the original size and the same aspect ratio, or the replacement is rejected.

Nothing here touches the disc or the repo: dumps and packs come from your own copy and stay out of git.
"""
import argparse
import os
import shlex
import subprocess
import sys
import struct


def png_size(path):
    with open(path, "rb") as f:
        head = f.read(24)
    if head[:8] != b"\x89PNG\r\n\x1a\n":
        return None
    return struct.unpack(">II", head[16:24])


def review_reason(w, h, name):
    if w <= 64 and h <= 64:
        return "small (faces/icons: check by hand)"
    if h <= 16 or w <= 16:
        return "thin strip (likely text or HUD: redraw or use a pixel-art model)"
    return None


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("dumps")
    ap.add_argument("replacements")
    ap.add_argument("--upscaler", help="upscaler executable (Real-ESRGAN ncnn style: -i -o -s)")
    ap.add_argument("--cmd", help='full command template, e.g. "upscayl-bin -i {in} -o {out} -s {scale}"')
    ap.add_argument("--scale", type=int, default=4, choices=[2, 3, 4])
    ap.add_argument("--force", action="store_true", help="redo textures that already have a replacement")
    args = ap.parse_args()
    if not args.upscaler and not args.cmd:
        sys.exit("give --upscaler or --cmd")
    template = args.cmd or f'{shlex.quote(args.upscaler)} -i {{in}} -o {{out}} -s {{scale}}'
    os.makedirs(args.replacements, exist_ok=True)
    review = []
    done = skipped = failed = 0
    for root, _, files in os.walk(args.dumps):
        for name in sorted(files):
            if not name.lower().endswith(".png"):
                continue
            src = os.path.join(root, name)
            rel = os.path.relpath(src, args.dumps)
            dst = os.path.join(args.replacements, rel)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            if os.path.exists(dst) and not args.force:
                skipped += 1
                continue
            size = png_size(src)
            if size:
                why = review_reason(size[0], size[1], name)
                if why:
                    review.append(f"{rel}: {size[0]}x{size[1]} {why}")
            cmd = template.format(**{"in": shlex.quote(src), "out": shlex.quote(dst), "scale": args.scale})
            r = subprocess.run(cmd, shell=True, capture_output=True, text=True)
            if r.returncode != 0 or not os.path.exists(dst):
                failed += 1
                print(f"FAILED {rel}: {r.stderr.strip()[:200]}")
                continue
            done += 1
            print(f"{rel} -> x{args.scale}")
    with open(os.path.join(args.replacements, "_REVIEW.txt"), "w") as f:
        f.write("Textures to check by hand (faces, logos, text):\n" + "\n".join(review) + "\n")
    print(f"{done} upscaled, {skipped} kept, {failed} failed; {len(review)} flagged in _REVIEW.txt")


if __name__ == "__main__":
    main()
