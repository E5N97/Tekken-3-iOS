#!/usr/bin/env python3
"""Find which TEKKEN3.BNS extents are resident in RAM right now (dev runtime on :4370) and which of them
hold code the game has executed (overlay_captures.json.d). Accumulates into a JSON inventory used to write
port/aot/overlays.json (fixed_address_extents). Bytes always come from the disc file, never from RAM.

Usage: t3_overlay_scan.py <TEKKEN3.BNS> <captures dir> <inventory.json>"""
import base64, glob, json, socket, struct, sys

def read_ram():
    with socket.create_connection(("127.0.0.1", 4370), timeout=60) as s:
        s.sendall(b'{"id":1,"cmd":"read_ram","addr":"0x80000000","len":2097152}\n')
        f = s.makefile("r")
        return bytes.fromhex(json.loads(f.readline())["hex"])

def main(bns_path, cap_dir, inv_path):
    bns = open(bns_path, "rb").read()
    ram = read_ram()
    # index BNS by 64-byte keys at 4-byte alignment offsets (code is word aligned)
    CH = 64
    exec_pcs = set()
    for f in glob.glob(cap_dir + "/*.json"):
        for e in json.load(open(f)):
            pcs = e.get("executed_pcs") or []
            for p in pcs:
                exec_pcs.add(int(p, 16) if isinstance(p, str) else p)
    runs = []
    a = 0x0C0000  # overlays live above the 1.13 MB EXE image (0x80010000..0x80131000) and below it too; scan all
    a = 0
    while a + CH <= len(ram):
        key = ram[a:a + CH]
        if key.count(key[:4]) == CH // 4:  # skip constant fill
            a += 0x800; continue
        i = bns.find(key)
        if i < 0 or bns.find(key, i + 1) >= 0:
            a += 0x800; continue
        delta = i - a
        lo, hi = a, a + CH
        while lo >= 4 and lo - 4 + delta >= 0 and ram[lo - 4:lo] == bns[lo - 4 + delta:lo + delta]:
            lo -= 4
        while hi + 4 <= len(ram) and hi + 4 + delta <= len(bns) and ram[hi:hi + 4] == bns[hi + delta:hi + 4 + delta]:
            hi += 4
        code = sorted(p for p in exec_pcs if 0x80000000 + lo <= p < 0x80000000 + hi)
        if code and hi - lo >= 256:
            runs.append({"address": hex(0x80000000 + lo), "file_offset": hex(lo + delta), "size": hex(hi - lo),
                         "executed": len(code), "first_pc": hex(code[0]), "last_pc": hex(code[-1])})
        a = (hi + 0x7FF) & ~0x7FF
    try:
        inv = json.load(open(inv_path))
    except Exception:
        inv = []
    seen = {(r["address"], r["file_offset"]) for r in inv}
    for r in runs:
        if (r["address"], r["file_offset"]) not in seen:
            inv.append(r)
    json.dump(inv, open(inv_path, "w"), indent=1)
    for r in runs:
        print(r)
    print(f"{len(inv)} extents in inventory")

if __name__ == "__main__":
    main(*sys.argv[1:4])
