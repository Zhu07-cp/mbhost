#!/usr/bin/env python3
# mkfake.py — 合成一个最小的 arm64 MH_EXECUTE，只为了测 tools/mb_pack.py 的改造逻辑
#
# 为什么需要它：验证 mb_pack.py 需要一份「正版 App 主二进制」形状的输入
# （有 __PAGEZERO / __TEXT / __LINKEDIT / LC_MAIN / LC_CODE_SIGNATURE），
# 但真实输入是 500MB 的微信、而且不能进仓库。于是这里手搓一个 16KB 的骨架，
# 布局与真机产物一致，字节内容无所谓 —— mb_pack 只动 load commands。
#
# 用法:
#   python tests/mkfake.py tests/fake_exec
#
# 布局（全部小端，arm64 thin）:
#   0x0000   mach_header_64                       32 字节
#   0x0020   LC_SEGMENT_64 __PAGEZERO             72
#   0x0068   LC_SEGMENT_64 __TEXT                 72
#   0x00B0   LC_SEGMENT_64 __LINKEDIT             72
#   0x00F8   LC_MAIN                               24
#   0x0110   LC_CODE_SIGNATURE                     16
#   0x0120   sizeofcmds 结束（32 + 0x100 = 0x120），后面是真机 __TEXT 的占位内容
#   0x4000   文件结尾
#
# 注：__PAGEZERO.segname 的 16 字节字段必须是 b"__PAGEZERO" + 6 个 \0，
#     因为 mb_pack.py 用 split(b"\0")[0] == b"__PAGEZERO" 来认这个段。

import struct
import sys

MH_MAGIC_64 = 0xFEEDFACF
CPU_TYPE_ARM64 = 0x0100000C
MH_EXECUTE = 2

LC_SEGMENT_64 = 0x19
LC_MAIN = 0x80000028
LC_CODE_SIGNATURE = 0x1D

PAGE_TOTAL = 0x4000          # 文件总长
TEXT_VMADDR = 0x100000000
ENTRYOFF = 0x3F00
SIG_DATAOFF = 0x3F80
SIG_DATASIZE = 0x80


def segname16(name):
    """段名 -> 16 字节定长字段（不足补 \0），必须正好 16 字节"""
    b = name.encode("ascii")
    if len(b) > 16:
        raise ValueError("segname too long: %r" % name)
    return b + b"\0" * (16 - len(b))


def segment_cmd(name, vmaddr, vmsize, fileoff, filesize, maxprot, initprot, nsects=0, flags=0):
    assert len(segname16(name)) == 16
    return struct.pack(
        "<II16sQQQQiiII",
        LC_SEGMENT_64,        # cmd
        72,                   # cmdsize
        segname16(name),      # segname[16]
        vmaddr,
        vmsize,
        fileoff,
        filesize,
        maxprot,
        initprot,
        nsects,
        flags,
    )


def build():
    cmds = b""

    # __PAGEZERO —— 正版 App 的样子：占住 0..4GB 虚拟地址，文件里不占空间
    cmds += segment_cmd("__PAGEZERO", 0, 0x100000000, 0, 0, 0, 0)

    # __TEXT —— 头 + load commands + 代码，vmaddr 0x100000000 是 arm64 iOS 约定
    cmds += segment_cmd("__TEXT", TEXT_VMADDR, PAGE_TOTAL, 0, PAGE_TOTAL, 5, 5)

    # __LINKEDIT —— 真机上放符号/签名；测试骨架里它是空的，只是让命令表完整
    cmds += segment_cmd("__LINKEDIT", TEXT_VMADDR + PAGE_TOTAL, PAGE_TOTAL, PAGE_TOTAL, 0, 1, 1)

    # LC_MAIN —— 宿主靠它取入口。entryoff 是文件偏移（相对 __TEXT 起点）
    cmds += struct.pack("<IIQQ", LC_MAIN, 24, ENTRYOFF, 0)

    # LC_CODE_SIGNATURE —— mb_pack 要把它清零
    cmds += struct.pack("<IIII", LC_CODE_SIGNATURE, 16, SIG_DATAOFF, SIG_DATASIZE)

    ncmds = 5
    sizeofcmds = len(cmds)
    if sizeofcmds != 0x100:
        raise AssertionError("sizeofcmds 算错了: 0x%x" % sizeofcmds)

    header = struct.pack(
        "<IiiIIIII",
        MH_MAGIC_64,
        CPU_TYPE_ARM64,
        0,              # cpusubtype
        MH_EXECUTE,     # filetype
        ncmds,
        sizeofcmds,
        0,              # flags
        0,              # reserved
    )
    assert len(header) == 32

    head = header + cmds
    body_len = PAGE_TOTAL - len(head)
    if body_len < 0:
        raise AssertionError("load commands 超过一页了")

    # 正文填确定性伪随机字节：这样「除这 5 处外逐字节相同」的断言才有意义
    # （如果填全 0，就算改错地方也看不出差别）
    body = bytearray(body_len)
    x = 0x12345678
    for i in range(body_len):
        x = (1103515245 * x + 12345) & 0xFFFFFFFF
        body[i] = (x >> 16) & 0xFF

    return bytes(head) + bytes(body)


def main(argv):
    if len(argv) != 2:
        sys.stderr.write("usage: python tests/mkfake.py <out_path>\n")
        return 2
    out = argv[1]
    blob = build()
    with open(out, "wb") as f:
        f.write(blob)
    print("MKFAKE %s  size=0x%x  filetype=MH_EXECUTE(2)  cputype=arm64  ncmds=5" % (out, len(blob)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
