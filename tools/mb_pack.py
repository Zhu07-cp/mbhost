#!/usr/bin/env python3
# mb_pack.py — 把 iOS App 的主二进制改造成可 dlopen 的 dylib
#
# 复刻的是微盒那 10 个字节，一字不差：
#   off 0x0C  filetype        2(MH_EXECUTE) -> 6(MH_DYLIB)
#   off 0x31  __PAGEZERO.segname[9]  'O' -> '0'   （改名，dyld 不再特殊对待）
#   off 0x44  __PAGEZERO.vmsize[4]   1 -> 0       （4GB 归零，不占地址空间）
#   LC_CODE_SIGNATURE.dataoff  -> 0
#   LC_CODE_SIGNATURE.datasize -> 0              （旧签名段作废，交给后面的 codesign/zsign 重写）
#
# 用法:
#   python mb_pack.py <输入 Mach-O> [-o 输出] [--fat arm64]
#   python mb_pack.py Payload/WeChat.app/WeChat -o /tmp/WeChat.dylib
#   python mb_pack.py X.ipa --unpack /tmp/xx        # 直接从 ipa 找主二进制
#
# 输出 mantfest 片段（供宿主读 entryoff）写入 <输出>.json

import sys, os, struct, zipfile, json, shutil, tempfile

MH_MAGIC_64 = 0xFEEDFACF
MH_EXECUTE  = 2
MH_DYLIB    = 6
LC_SEGMENT_64     = 0x19
LC_CODE_SIGNATURE = 0x1D
LC_MAIN           = 0x80000028
LC_RPATH          = 0x8000001C

PAGEZERO = b"__PAGEZERO"

def parse_cmds(buf, ncmds, off=32):
    """返回 [(绝对偏移, cmd, size)]"""
    out = []
    o = off
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", buf, o)
        out.append((o, cmd, size))
        if size < 8:
            raise ValueError("bad cmdsize %d at 0x%x" % (size, o))
        o += size
    return out

def find_main(buf, cmds):
    """LC_MAIN: entryoff 是文件偏移；返回 (entryoff, stacksize)"""
    for o, cmd, size in cmds:
        if cmd == LC_MAIN:
            entryoff, stacksize = struct.unpack_from("<QQ", buf, o + 8)
            return entryoff, stacksize
    return None

def find_text_vmaddr(buf, cmds):
    for o, cmd, size in cmds:
        if cmd == LC_SEGMENT_64:
            segname = buf[o+8:o+24].split(b"\0")[0]
            if segname == b"__TEXT":
                vmaddr, vmsize, fileoff, filesize = struct.unpack_from("<QQQQ", buf, o+24)
                return vmaddr, fileoff
    return None

def patch_thin(blob):
    """原地改一个 thin arm64/arm64e Mach-O，返回 (新bytes, 变更表, 元信息)"""
    magic, cputype, cpusub, filetype = struct.unpack_from("<IiiI", blob, 0)
    if magic != MH_MAGIC_64:
        raise ValueError("only MH_MAGIC_64 supported (magic=0x%x)" % magic)
    ncmds, sizeofcmds = struct.unpack_from("<II", blob, 16)
    cmds = parse_cmds(blob, ncmds)

    changes = []

    # ① filetype 2 -> 6
    if filetype != MH_DYLIB:
        struct.pack_into("<I", blob, 12, MH_DYLIB)
        changes.append((0x0C, "filetype", "%d" % filetype, "%d" % MH_DYLIB))

    # ② __PAGEZERO：改名 + vmsize 归零
    patched_pagezero = False
    sig_off = None
    for o, cmd, size in cmds:
        if cmd == LC_SEGMENT_64 and not patched_pagezero:
            segname = blob[o+8:o+24]
            if segname.split(b"\0")[0] == PAGEZERO:
                # segname 第 10 个字符 'O'(0x4F) -> '0'(0x30)
                idx = o + 8 + 9
                if blob[idx:idx+1] == b"O":
                    blob[idx] = 0x30
                    changes.append((idx, "__PAGEZERO.segname[9]", "O", "0"))
                # vmsize @ +0x20，8 字节；把高 4 字节清零即可（4GB -> 0）
                vmaddr, vmsize, fileoff, filesize = struct.unpack_from("<QQQQ", blob, o+24)
                if vmsize:
                    old = vmsize
                    struct.pack_into("<Q", blob, o+32, 0)
                    changes.append((o+32, "__PAGEZERO.vmsize", "0x%x" % old, "0x0"))
                patched_pagezero = True
        if cmd == LC_CODE_SIGNATURE:
            sig_off = o

    # ③ LC_CODE_SIGNATURE：dataoff / datasize 归零
    if sig_off is not None:
        dataoff, datasize = struct.unpack_from("<II", blob, sig_off+8)
        if dataoff or datasize:
            struct.pack_into("<II", blob, sig_off+8, 0, 0)
            changes.append((sig_off+8, "LC_CODE_SIGNATURE.dataoff", "0x%x" % dataoff, "0x0"))
            changes.append((sig_off+12, "LC_CODE_SIGNATURE.datasize", "0x%x" % datasize, "0x0"))

    meta = {"filetype": MH_DYLIB, "cputype": cputype, "ncmds": ncmds,
            "sizeofcmds": sizeofcmds, "pagezero_patched": patched_pagezero}
    m = find_main(blob, cmds)
    if m:
        entryoff, stacksize = m
        tv = find_text_vmaddr(blob, cmds)
        meta.update({"entryoff": entryoff, "stacksize": stacksize})
        if tv:
            meta.update({"text_vmaddr": tv[0], "text_fileoff": tv[1]})
            # dlopen 后的真实入口 = image_header + (text_vmaddr + entryoff - text_fileoff)
            # 因为 mh 已含 text_vmaddr 偏置且 text_fileoff==0，实际就是 mh + entryoff
            meta["entry_runtime_offset"] = tv[0] + entryoff - tv[1] - tv[0]
    return bytes(blob), changes, meta

def patch_file(path, out_path=None):
    with open(path, "rb") as f:
        head = f.read(0x1000)
    magic = struct.unpack_from("<I", head, 0)[0]
    if magic == 0xCAFEBABE or magic == 0xBEBAFECA:
        return patch_fat(path, out_path)

    size = os.path.getsize(path)
    buf = bytearray()
    with open(path, "rb") as f:
        # 只读 header + load commands 区，其余原样拷（500MB 不整读进内存改动）
        ncmds, sizeofcmds = struct.unpack_from("<II", head, 16)
        need = 32 + sizeofcmds
        f.seek(0)
        buf = bytearray(f.read(need))
        rest_off = need
    newblob, changes, meta = patch_thin(buf)
    out = out_path or (path + ".dylib")
    with open(path, "rb") as src, open(out, "wb") as dst:
        dst.write(newblob)
        src.seek(rest_off)
        shutil.copyfileobj(src, dst, 1 << 22)
    meta["source"] = os.path.abspath(path)
    meta["output"] = os.path.abspath(out)
    meta["changes"] = [{"offset": c[0], "field": c[1], "before": c[2], "after": c[3]} for c in changes]
    with open(out + ".json", "w", encoding="utf-8") as f:
        json.dump(meta, f, ensure_ascii=False, indent=2)
    return out, changes, meta

def patch_fat(path, out_path):
    """fat 包里挑 arm64 切片，其余架构原样保留"""
    with open(path, "rb") as f:
        head = f.read(8)
    magic = struct.unpack_from(">I", head, 0)[0]
    if magic != 0xCAFEBABE:
        raise ValueError("only FAT_MAGIC(big-endian) supported")
    nfat = struct.unpack_from(">I", head, 4)[0]
    arches = []
    with open(path, "rb") as f:
        for i in range(nfat):
            f.seek(8 + i*20)
            cputype, cpusub, offset, size, align = struct.unpack(">iiIII", f.read(20))
            arches.append((cputype, offset, size))
    # CPU_TYPE_ARM64 = 0x0100000C
    target = None
    for cputype, offset, size in arches:
        if cputype == 0x0100000C:
            target = (offset, size)
            break
    if target is None:
        raise ValueError("no arm64 slice in fat binary")
    offset, size = target
    tmp = tempfile.mktemp(suffix=".thin")
    with open(path, "rb") as src, open(tmp, "wb") as dst:
        src.seek(offset)
        remaining = size
        while remaining:
            chunk = src.read(min(1 << 22, remaining))
            if not chunk:
                break
            dst.write(chunk)
            remaining -= len(chunk)
    out, changes, meta = patch_file(tmp, out_path)
    meta["fat_slices"] = len(arches)
    os.unlink(tmp)
    return out, changes, meta

def unpack_ipa(ipa, dest):
    with zipfile.ZipFile(ipa) as z:
        z.extractall(dest)
    for dp, dn, fn in os.walk(dest):
        for d in dn:
            if d.endswith(".app"):
                app = os.path.join(dp, d)
                main = os.path.splitext(d)[0]
                p = os.path.join(app, main)
                if os.path.exists(p):
                    return app, p
    raise FileNotFoundError("no *.app/<same-name> in %s" % ipa)

def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    args = argv[1:]
    src = None; out = None; do_unpack = None
    i = 0
    while i < len(args):
        a = args[i]
        if a in ("-o", "--out"):
            i += 1; out = args[i]
        elif a == "--unpack":
            i += 1; do_unpack = args[i]
        else:
            src = a
        i += 1
    if not src:
        print("need input"); return 2
    if src.lower().endswith(".ipa"):
        dest = do_unpack or tempfile.mkdtemp(prefix="mbpack-")
        app, mainbin = unpack_ipa(src, dest)
        print("APP  %s" % app)
        print("MAIN %s" % mainbin)
        src = mainbin
    o, changes, meta = patch_file(src, out)
    print()
    print("OUT  %s" % o)
    print("SIZE %.1f MB" % (os.path.getsize(o)/1048576.0))
    print()
    print("%-10s %-28s %-14s %s" % ("OFFSET", "FIELD", "BEFORE", "AFTER"))
    for c in changes:
        print("0x%-8x %-28s %-14s %s" % (c[0], c[1], c[2], c[3]))
    print()
    print("changes=%d  bytes_touched=%d" % (len(changes), len(changes)))
    if "entryoff" in meta:
        print("entryoff=0x%x  text_vmaddr=0x%x  text_fileoff=0x%x" %
              (meta["entryoff"], meta.get("text_vmaddr", 0), meta.get("text_fileoff", 0)))
        print("宿主入口 = (uint8_t*)mh + 0x%x" % meta["entryoff"])
    print("sidecar: %s.json" % o)
    return 0

if __name__ == "__main__":
    sys.exit(main(sys.argv))
