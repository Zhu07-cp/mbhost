#!/usr/bin/env python3
# macho_check.py — 用字节级解析断言 mb_pack.py 的真实行为（给 selftest.sh 调用）
#
# 所有断言都以 tools/mb_pack.py 的**实际代码**为准，不是凭文档猜：
#   off 0x0C                 filetype  2 -> 6                  (patch_thin ①)
#   PAGEZERO.segname[9]      'O'(0x4F) -> '0'(0x30) 改名        (patch_thin ②)
#   PAGEZERO.vmsize (8B)     0x100000000 -> 0                   (patch_thin ②，pack_into "<Q" 清 8 字节)
#   LC_CODE_SIGNATURE.dataoff  -> 0                             (patch_thin ③)
#   LC_CODE_SIGNATURE.datasize -> 0                             (patch_thin ③)
#
# 用法:
#   python tests/macho_check.py --orig tests/fake_exec \
#                               --patched tests/fake.dylib \
#                               --second tests/fake2.dylib
#
# 每步打印 [PASS] / [FAIL]，任一失败 -> 退出码 1。全过 -> 打印 CHECK OK。

import argparse
import struct
import sys

MH_MAGIC_64 = 0xFEEDFACF
MH_EXECUTE = 2
MH_DYLIB = 6
LC_SEGMENT_64 = 0x19
LC_CODE_SIGNATURE = 0x1D
LC_MAIN = 0x80000028

FAILS = []
PASSES = 0


def ok(msg):
    global PASSES
    PASSES += 1
    print("[PASS] %s" % msg)


def bad(msg):
    FAILS.append(msg)
    print("[FAIL] %s" % msg)


class MachO(object):
    """只解析 32 字节头 + load commands，够用就行"""

    def __init__(self, path):
        self.path = path
        with open(path, "rb") as f:
            self.blob = f.read()
        b = self.blob
        if len(b) < 32:
            raise ValueError("%s 太短" % path)
        (self.magic, self.cputype, self.cpusub, self.filetype,
         self.ncmds, self.sizeofcmds, self.flags, self.reserved) = struct.unpack_from("<IiiIIIII", b, 0)
        self.cmds = self._parse_cmds()

    def _parse_cmds(self):
        out = []
        o = 32
        for i in range(self.ncmds):
            cmd, size = struct.unpack_from("<II", self.blob, o)
            if size < 8:
                raise ValueError("cmdsize %d 非法 @0x%x" % (size, o))
            out.append((o, cmd, size))
            o += size
        if o != 32 + self.sizeofcmds:
            raise ValueError("sizeofcmds 与命令表不一致: walk=0x%x hdr=0x%x" % (o, 32 + self.sizeofcmds))
        return out

    def segment(self, name):
        """返回 dict(offsets...)，按 segname 精确匹配（split \0 后）"""
        want = name.encode("ascii")
        for o, cmd, size in self.cmds:
            if cmd == LC_SEGMENT_64:
                segname = self.blob[o + 8:o + 24]
                if segname.split(b"\0")[0] == want:
                    return {
                        "cmd_off": o,
                        "segname_off": o + 8,
                        "vmaddr_off": o + 24,
                        "vmsize_off": o + 32,
                        "fileoff_off": o + 40,
                        "filesize_off": o + 48,
                        "maxprot_off": o + 56,
                        "initprot_off": o + 60,
                        "nsects_off": o + 64,
                        "flags_off": o + 68,
                        "vmsize": struct.unpack_from("<Q", self.blob, o + 32)[0],
                        "fileoff": struct.unpack_from("<Q", self.blob, o + 40)[0],
                        "filesize": struct.unpack_from("<Q", self.blob, o + 48)[0],
                    }
        return None

    def cmd(self, want_cmd):
        for o, cmd, size in self.cmds:
            if cmd == want_cmd:
                return o
        return None


def u32(m, off):
    return struct.unpack_from("<I", m.blob, off)[0]


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--orig", required=True)
    ap.add_argument("--patched", required=True)
    ap.add_argument("--second", required=True, help="对已改过的文件再跑一次的产物")
    ap.add_argument("--second-log", default=None, help="第二次运行的 stdout，用来断言 changes=0")
    ns = ap.parse_args(argv[1:])

    orig = MachO(ns.orig)
    pat = MachO(ns.patched)
    sec = MachO(ns.second)

    # ---------- 输入文件的形状（保证测试本身没跑偏） ----------
    if orig.magic == MH_MAGIC_64:
        ok("输入 magic = MH_MAGIC_64 (0x%08x)" % orig.magic)
    else:
        bad("输入 magic 不是 MH_MAGIC_64: 0x%x" % orig.magic)
    if orig.cputype == 0x0100000C:
        ok("输入 cputype = CPU_TYPE_ARM64")
    else:
        bad("输入 cputype 不是 arm64: 0x%x" % orig.cputype)
    if orig.filetype == MH_EXECUTE:
        ok("输入 filetype = MH_EXECUTE(2)")
    else:
        bad("输入 filetype 不是 MH_EXECUTE(2): %d" % orig.filetype)

    pz = orig.segment("__PAGEZERO")
    if pz is None:
        bad("原始文件里找不到 __PAGEZERO 段")
    else:
        ok("原始 __PAGEZERO.segname 是 16 字节定长字段 b'__PAGEZERO'+6*\\0 (off 0x%x)" % pz["segname_off"])
        if pz["vmsize"] == 0x100000000:
            ok("原始 __PAGEZERO.vmsize = 0x100000000")
        else:
            bad("原始 __PAGEZERO.vmsize 异常: 0x%x" % pz["vmsize"])

    sig_off_o = orig.cmd(LC_CODE_SIGNATURE)
    if sig_off_o is not None:
        ok("原始文件有 LC_CODE_SIGNATURE @0x%x (dataoff=0x%x datasize=0x%x)"
           % (sig_off_o, u32(orig, sig_off_o + 8), u32(orig, sig_off_o + 12)))
    else:
        bad("原始文件没有 LC_CODE_SIGNATURE")

    if orig.cmd(LC_MAIN) is not None:
        ok("原始文件有 LC_MAIN @0x%x" % orig.cmd(LC_MAIN))
    else:
        bad("原始文件没有 LC_MAIN")

    # ---------- 断言 1: filetype 0x0C == 6 ----------
    ft = pat.filetype
    if ft == MH_DYLIB:
        ok("filetype @0x0C == 6 (MH_DYLIB)")
    else:
        bad("filetype @0x0C 应为 6，实际 %d" % ft)

    # ---------- 断言 2: __PAGEZERO.segname[9] 'O' -> '0' ----------
    if pz is not None:
        idx = pz["segname_off"] + 9
        got_o = orig.blob[idx]
        got_p = pat.blob[idx]
        if got_o == 0x4F and got_p == 0x30:
            ok("__PAGEZERO.segname[9] @0x%x: 'O'(0x4F) -> '0'(0x30)" % idx)
        else:
            bad("__PAGEZERO.segname[9] @0x%x 期望 0x4F->0x30，实际 0x%02x->0x%02x" % (idx, got_o, got_p))
        field_p = pat.blob[pz["segname_off"]:pz["segname_off"] + 16]
        if field_p == b"__PAGEZER0" + b"\0" * 6:
            ok("改名后整字段 = b'__PAGEZER0'+6*\\0（只变了第 10 个字符）")
        else:
            bad("改名后整字段不对: %r" % field_p)

    # ---------- 断言 3: __PAGEZERO.vmsize == 0 ----------
    if pz is not None:
        # 段已被改名成 __PAGEZER0，所以用原名去查一定查不到；
        # 稳的做法是拿原文件记下的偏移直接读，再顺手验证改名后的新名字能查到。
        v = struct.unpack_from("<Q", pat.blob, pz["vmsize_off"])[0]
        if v == 0:
            ok("__PAGEZERO.vmsize(8B) @0x%x == 0（4GB 已归零）" % pz["vmsize_off"])
        else:
            bad("__PAGEZERO.vmsize 应为 0，实际 0x%x" % v)
        pz_renamed = pat.segment("__PAGEZER0")
        if pz_renamed is not None and pz_renamed["vmsize"] == 0:
            ok("改名后的段 __PAGEZER0 可查到，且 vmsize == 0（改名与归零同时生效）")
        else:
            bad("按新名 __PAGEZER0 查不到该段或 vmsize 非 0")
        if pat.segment("__PAGEZERO") is None:
            ok("改造后已无名为 __PAGEZERO 的段（dyld 不会再按 4GB 空洞处理）")
        else:
            bad("改造后仍存在名为 __PAGEZERO 的段")

    # ---------- 断言 4: LC_CODE_SIGNATURE dataoff/datasize == 0 ----------
    if sig_off_o is not None:
        d_off = u32(pat, sig_off_o + 8)
        d_size = u32(pat, sig_off_o + 12)
        if d_off == 0 and d_size == 0:
            ok("LC_CODE_SIGNATURE.dataoff/datasize @0x%x/0x%x == 0/0" % (sig_off_o + 8, sig_off_o + 12))
        else:
            bad("LC_CODE_SIGNATURE 未清零: dataoff=%d datasize=%d" % (d_off, d_size))

    # ---------- 断言 5（核心）: 除这 5 处外逐字节相同 ----------
    if pz is None or sig_off_o is None:
        bad("缺 __PAGEZERO / LC_CODE_SIGNATURE，跳过逐字节比对")
    elif len(orig.blob) != len(pat.blob):
        bad("文件长度变了: %d -> %d" % (len(orig.blob), len(pat.blob)))
    else:
        # 被允许变化的字节区间（按 mb_pack 真实写入宽度算）
        ranges = [
            (0x0C, 0x0C + 4, "filetype"),
            (pz["segname_off"] + 9, pz["segname_off"] + 10, "__PAGEZERO.segname[9]"),
            (pz["vmsize_off"], pz["vmsize_off"] + 8, "__PAGEZERO.vmsize"),
            (sig_off_o + 8, sig_off_o + 16, "LC_CODE_SIGNATURE.dataoff/datasize"),
        ]
        a = bytearray(orig.blob)
        b = bytearray(pat.blob)
        for lo, hi, _n in ranges:
            a[lo:hi] = b"\0" * (hi - lo)
            b[lo:hi] = b"\0" * (hi - lo)
        diffs = [i for i in range(len(a)) if a[i] != b[i]]
        if not diffs:
            ok("遮掉 5 处改动后，两文件逐字节相同（共 %d 字节全等）" % len(a))
        else:
            bad("遮掉 5 处改动后仍有 %d 字节不同，首个 @0x%x" % (len(diffs), diffs[0]))

        # 附注：真实差异字节数（说明改造器到底动了几个字节）
        real = [i for i in range(len(orig.blob)) if orig.blob[i] != pat.blob[i]]
        inside = [i for i in real if any(lo <= i < hi for lo, hi, _ in ranges)]
        print("[INFO] 实际差异字节 %d 个，全部落在允许区间内" % len(real)
              if len(inside) == len(real) else
              "[FAIL] 有 %d 个差异字节落在允许区间外" % (len(real) - len(inside)))
        if len(inside) != len(real):
            FAILS.append("存在区间外的差异字节")
        print("[INFO] 差异偏移: %s" % ", ".join("0x%x" % i for i in real))

    # ---------- 断言 6: 幂等性 ----------
    if sec.blob == pat.blob:
        ok("对已改造文件再跑一次，产物与第一次逐字节相同（幂等）")
    else:
        n = sum(1 for x, y in zip(sec.blob, pat.blob) if x != y)
        bad("第二次产物与第一次不同（%d 字节，长度 %d vs %d）" % (n, len(sec.blob), len(pat.blob)))
    if sec.filetype == MH_DYLIB:
        ok("第二次产物 filetype 仍为 6（未被改回去）")
    else:
        bad("第二次产物 filetype 变成 %d" % sec.filetype)

    if ns.second_log:
        with open(ns.second_log, "r", encoding="utf-8", errors="replace") as f:
            log = f.read()
        if "changes=0" in log:
            ok("第二次运行输出 changes=0（与 mb_pack 真实行为一致：无字段需要改）")
        else:
            bad("第二次运行未输出 changes=0，日志尾巴: %r" % log[-400:])

    print()
    if FAILS:
        print("CHECK FAILED: %d passed, %d failed" % (PASSES, len(FAILS)))
        for m in FAILS:
            print("  - %s" % m)
        return 1
    print("CHECK OK: %d assertions passed" % PASSES)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
