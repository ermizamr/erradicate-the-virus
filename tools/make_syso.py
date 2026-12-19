#!/usr/bin/env python3
"""Generate valid Windows COFF .syso resource files (.rsrc) with RT_MANIFEST + RT_ICON/RT_GROUP_ICON
for Go cross-compilation (amd64 and 386) without requiring external windres/rsrc tools."""
import struct, zlib

def make_shield_png(size=32):
    """Create a crisp 32x32 RGBA PNG shield icon with a white checkmark."""
    pixels = bytearray(size * size * 4)
    cx = (size - 1) / 2.0
    for y in range(size):
        for x in range(size):
            # Shield silhouette
            nx = abs(x - cx) / (size * 0.44)
            ny = y / float(size - 1)
            in_shield = False
            if 0.06 <= ny <= 0.94:
                if ny < 0.50:
                    max_w = 0.92 if ny >= 0.14 else 0.92 * (0.65 + 0.35 * ((ny - 0.06) / 0.08))
                    if nx <= max_w:
                        in_shield = True
                else:
                    t = (ny - 0.50) / 0.44
                    max_w = 0.92 * (1.0 - t * t)
                    if nx <= max_w:
                        in_shield = True
            idx = (y * size + x) * 4
            if in_shield:
                # Border vs inner fill (deep emerald green gradient)
                border = False
                if ny < 0.50:
                    max_w = 0.92 if ny >= 0.14 else 0.92 * (0.65 + 0.35 * ((ny - 0.06) / 0.08))
                    if nx > max_w - 0.10 or ny < 0.11:
                        border = True
                else:
                    t = (ny - 0.50) / 0.44
                    max_w = 0.92 * (1.0 - t * t)
                    if nx > max_w - 0.11 or ny > 0.89:
                        border = True
                if border:
                    r, g, b, a = 15, 118, 110, 255  # teal-700 border
                else:
                    r = int(16 + (1.0 - ny) * 14)
                    g = int(145 + (1.0 - ny) * 45)
                    b = int(105 + (1.0 - ny) * 25)
                    a = 255
                # White checkmark inside
                # Segment 1: (9,16) -> (14,21) ; Segment 2: (14,21) -> (23,11)
                def dist_seg(px, py, x1, y1, x2, y2):
                    dx, dy = x2 - x1, y2 - y1
                    l2 = dx*dx + dy*dy
                    t = max(0.0, min(1.0, ((px - x1)*dx + (py - y1)*dy) / l2))
                    qx, qy = x1 + t*dx, y1 + t*dy
                    return ((px - qx)**2 + (py - qy)**2) ** 0.5
                d1 = dist_seg(x, y, 9.5, 16.5, 14.0, 21.0)
                d2 = dist_seg(x, y, 14.0, 21.0, 23.0, 11.5)
                if min(d1, d2) <= 1.85:
                    r, g, b, a = 255, 255, 255, 255
                pixels[idx:idx+4] = bytes([r, g, b, a])
    # Encode PNG
    raw = bytearray()
    for y in range(size):
        raw.append(0)
        raw.extend(pixels[y*size*4:(y+1)*size*4])
    def chunk(ctype, cdata):
        return struct.pack(">I", len(cdata)) + ctype + cdata + struct.pack(">I", zlib.crc32(ctype + cdata) & 0xffffffff)
    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(bytes(raw), 9)) + chunk(b"IEND", b"")

def build_rsrc_section(resources):
    """resources: list of (type_id, name_id, lang_id, data_bytes) sorted by (type, name, lang)."""
    resources = sorted(resources, key=lambda r: (r[0], r[1], r[2]))
    # Group: type -> name -> [(lang, data)]
    tree = {}
    for t, n, l, d in resources:
        tree.setdefault(t, {}).setdefault(n, []).append((l, d))

    # Calculate directory layout offsets
    # Level 1: 16 + 8*num_types
    types = sorted(tree.keys())
    off = 16 + 8 * len(types)
    l2_offs = {}
    for t in types:
        l2_offs[t] = off
        off += 16 + 8 * len(tree[t])
    l3_offs = {}
    for t in types:
        for n in sorted(tree[t].keys()):
            l3_offs[(t, n)] = off
            off += 16 + 8 * len(tree[t][n])
    data_entry_offs = {}
    for t in types:
        for n in sorted(tree[t].keys()):
            for l, _ in tree[t][n]:
                data_entry_offs[(t, n, l)] = off
                off += 16
    # Align data payloads to 8 bytes
    off = (off + 7) & ~7
    payload_offs = {}
    for t in types:
        for n in sorted(tree[t].keys()):
            for l, d in tree[t][n]:
                payload_offs[(t, n, l)] = off
                off = (off + len(d) + 7) & ~7

    rsrc = bytearray(off)
    relocs = [] # offsets within .rsrc pointing to IMAGE_RESOURCE_DATA_ENTRY.OffsetToData

    def write_dir(pos, entries):
        struct.pack_into("<IIHHHH", rsrc, pos, 0, 0, 0, 0, 0, len(entries))
        p = pos + 16
        for eid, target in entries:
            struct.pack_into("<II", rsrc, p, eid, target)
            p += 8

    # Write L1
    write_dir(0, [(t, 0x80000000 | l2_offs[t]) for t in types])
    # Write L2
    for t in types:
        names = sorted(tree[t].keys())
        write_dir(l2_offs[t], [(n, 0x80000000 | l3_offs[(t, n)]) for n in names])
    # Write L3
    for t in types:
        for n in sorted(tree[t].keys()):
            write_dir(l3_offs[(t, n)], [(l, data_entry_offs[(t, n, l)]) for l, _ in tree[t][n]])
    # Write Data Entries + Payloads
    for t in types:
        for n in sorted(tree[t].keys()):
            for l, d in tree[t][n]:
                deo = data_entry_offs[(t, n, l)]
                po = payload_offs[(t, n, l)]
                struct.pack_into("<IIII", rsrc, deo, po, len(d), 0, 0)
                relocs.append(deo)
                rsrc[po:po+len(d)] = d
    return bytes(rsrc), relocs

def write_coff_syso(out_path, machine, reloc_type, rsrc_bytes, relocs):
    # COFF Header (20B) + 1 Section Header (40B) + .rsrc raw data + relocs (10B each) + 1 symbol (18B) + string table (4B)
    raw_off = 20 + 40
    reloc_off = raw_off + len(rsrc_bytes)
    sym_off = reloc_off + len(relocs) * 10
    # COFF file header
    hdr = struct.pack("<HHIIIHH", machine, 1, 0, sym_off, 1, 0, 0)
    # Section header ".rsrc"
    # Characteristics: IMAGE_SCN_CNT_INITIALIZED_DATA (0x40) | IMAGE_SCN_MEM_READ (0x40000000)
    sec = struct.pack("<8sIIIIIIHHI", b".rsrc\x00\x00\x00", 0, 0, len(rsrc_bytes), raw_off, reloc_off, 0, len(relocs), 0, 0x40000040)
    # Relocations: ADDR32NB (RVA) relative to symbol 0 (.rsrc section)
    rel_bytes = bytearray()
    for r in relocs:
        rel_bytes.extend(struct.pack("<IIH", r, 0, reloc_type))
    # Symbol table: 1 symbol for .rsrc section (section 1, storage class IMAGE_SYM_CLASS_STATIC = 3)
    sym = struct.pack("<8sIHHBB", b".rsrc\x00\x00\x00", 0, 1, 0, 3, 0)
    strtab = struct.pack("<I", 4)
    with open(out_path, "wb") as f:
        f.write(hdr + sec + rsrc_bytes + rel_bytes + sym + strtab)

if __name__ == "__main__":
    import os
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    with open(os.path.join(root, "app.manifest"), "rb") as f:
        manifest = f.read()
    png = make_shield_png(32)
    # GRPICONDIR (6B) + GRPICONDIRENTRY (14B) pointing to icon ID 1
    grp_icon = struct.pack("<HHH", 0, 1, 1) + struct.pack("<BBBBHHIH", 32, 32, 0, 0, 1, 32, len(png), 1)
    resources = [
        (3, 1, 0x0409, png),       # RT_ICON
        (14, 1, 0x0409, grp_icon), # RT_GROUP_ICON
        (24, 1, 0x0409, manifest), # RT_MANIFEST
    ]
    rsrc, relocs = build_rsrc_section(resources)
    # AMD64: machine=0x8664, IMAGE_REL_AMD64_ADDR32NB=3
    write_coff_syso(os.path.join(root, "rsrc_windows_amd64.syso"), 0x8664, 3, rsrc, relocs)
    # I386: machine=0x014c, IMAGE_REL_I386_DIR32NB=7
    write_coff_syso(os.path.join(root, "rsrc_windows_386.syso"), 0x014c, 7, rsrc, relocs)
    print("Generated rsrc_windows_amd64.syso and rsrc_windows_386.syso successfully!")
