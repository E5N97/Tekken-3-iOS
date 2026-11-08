#!/usr/bin/env python3
"""List / extract files from a PS1 MODE2/2352 data track (ISO9660, recursive).
Usage: disc_ls.py <track1.bin> [--extract NAME OUT] [--cnf]
Read-only on the disc image. Never writes into the repo by default."""
import struct, sys

SECTOR = 2352
def user(data_f, lba):
    data_f.seek(lba * SECTOR)
    raw = data_f.read(SECTOR)
    return raw[24:24 + 2048]  # Mode2 Form1 user data

def read_extent(f, lba, size):
    out = bytearray()
    n = (size + 2047) // 2048
    for i in range(n):
        out += user(f, lba + i)
    return bytes(out[:size])

def walk(f, lba, size, path, acc):
    d = read_extent(f, lba, size)
    off = 0
    while off < len(d):
        ln = d[off]
        if ln == 0:
            off = ((off // 2048) + 1) * 2048
            continue
        ext = struct.unpack_from('<I', d, off + 2)[0]
        sz = struct.unpack_from('<I', d, off + 10)[0]
        flags = d[off + 25]
        nl = d[off + 32]
        name = d[off + 33: off + 33 + nl]
        off += ln
        if name in (b'\x00', b'\x01'):
            continue
        name = name.decode('ascii', 'replace').split(';')[0]
        p = f"{path}/{name}" if path else name
        if flags & 2:
            walk(f, ext, sz, p, acc)
        else:
            acc.append((p, ext, sz))

def listing(binpath):
    with open(binpath, 'rb') as f:
        pvd = user(f, 16)
        root = pvd[156:156 + 34]
        lba = struct.unpack_from('<I', root, 2)[0]
        sz = struct.unpack_from('<I', root, 10)[0]
        acc = []
        walk(f, lba, sz, '', acc)
        return acc

if __name__ == '__main__':
    b = sys.argv[1]
    files = listing(b)
    if '--extract' in sys.argv:
        i = sys.argv.index('--extract'); name, out = sys.argv[i + 1], sys.argv[i + 2]
        for p, lba, sz in files:
            if p.upper() == name.upper():
                with open(b, 'rb') as f, open(out, 'wb') as o:
                    o.write(read_extent(f, lba, sz))
                print(f"extracted {p} ({sz} bytes)"); break
        else:
            sys.exit(f"{name} not found")
    else:
        for p, lba, sz in sorted(files, key=lambda x: x[1]):
            print(f"{lba:8d} {sz:11d}  {p}")
