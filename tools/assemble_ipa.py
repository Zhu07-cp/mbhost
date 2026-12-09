#!/usr/bin/env python3
# assemble_ipa.py — 把「未签名的 MBHost.app」和「微信 ipa」组装成一个完整的 ipa
#
#   为什么需要它：mb-host/pack.sh 里用了 PlistBuddy / du -sh / find -maxdepth，
#   都是 macOS / Linux 专用；而实际组装是在 Windows 上做的（iOS 编译在 CI 上跑）。
#   这个脚本只用标准库，三平台一致。
#
# 做的事情和 pack.sh 逐条对应：
#   ① 微信主二进制 -> Frameworks/WeChat.dylib（调 tools/mb_pack.py）
#   ② 微信 Frameworks/* 搬到 MBHost.app/Frameworks/
#      —— WeChat.dylib 的 @rpath 是 @executable_path/Frameworks，
#         @executable_path 指向宿主而不是 guest
#   ③ 微信资源搬到 MBHost.app/WeChatPayload/WeChat/
#   ④ 打 zip 成 ipa（不签名，留给使用者用自己的 p12 签）
#
# 用法：
#   python tools/assemble_ipa.py --host MBHost.app --guest 微信.ipa -o MBHost-unsigned.ipa
#   python tools/assemble_ipa.py --host MBHost.app -o shell-only.ipa      # 不含 payload 的空壳
#
# 注意：输出是「未签名」ipa。用 zsign / Sideloadly / SideStore 用自己的证书签。

import argparse
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
MB_PACK = os.path.join(HERE, "mb_pack.py")


def log(msg):
    print(msg, flush=True)


# ---------------------------------------------------------------- zip 工具

def unzip_all(zip_path, dest):
    with zipfile.ZipFile(zip_path) as z:
        z.extractall(dest)


def add_tree(zf, src_root, arc_prefix=""):
    """把 src_root 下的所有东西写进 zip，保留符号链接与可执行位。"""
    count = 0
    for dirpath, dirnames, filenames in os.walk(src_root):
        dirnames.sort()
        for name in sorted(filenames):
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, src_root)
            arc = os.path.join(arc_prefix, rel).replace("\\", "/")

            if os.path.islink(full):
                target = os.readlink(full)
                zi = zipfile.ZipInfo(arc)
                zi.create_system = 3                       # unix
                zi.external_attr = (0o120777 << 16)         # S_IFLNK | 0777
                zi.compress_type = zipfile.ZIP_STORED
                zf.writestr(zi, target)
                count += 1
                continue

            if not os.path.isfile(full):
                continue

            zi = zipfile.ZipInfo(arc, date_time=time.localtime(os.path.getmtime(full))[:6])
            zi.create_system = 3
            mode = os.stat(full).st_mode & 0o777
            zi.external_attr = (0o100000 | mode) << 16
            # 代码段本身已压缩过，deflate 只能省一点但慢很多；和 pack.sh 一样用 level 1
            zi.compress_type = zipfile.ZIP_DEFLATED
            with open(full, "rb") as f:
                zf.writestr(zi, f.read(), compresslevel=1)
            count += 1
    return count


# ---------------------------------------------------------------- 组装

def make_stub_exec(path):
    """造一个 16KB 的最小 arm64 Mach-O 当 guest bundle 的 CFBundleExecutable。

    为什么需要：签名工具（zsign 及其它实现）会遍历包里每个 *.app，读它的
    CFBundleExecutable，再打开同名文件解析 Mach-O —— 找不到就整次签名失败。
    但我们的 payload 目录故意只有资源（主二进制已经被搬去宿主的 Frameworks/
    成了 WeChat.dylib），所以必须塞一个能解析的壳。

    名字故意叫 WeChatStub 而不是 WeChat：
      MBLoader 的兜底链是「宿主 Frameworks/<name>.dylib」→「guest/<name>」，
      如果这里叫 WeChat，某些布局下会把 stub 当真正的 guest 二进制 dlopen 进去。
    """
    MH_MAGIC_64, CPU_ARM64, MH_EXECUTE = 0xFEEDFACF, 0x0100000C, 2
    LC_SEGMENT_64, LC_MAIN, LC_UUID = 0x19, 0x80000028, 0x1B

    def seg(name, vmaddr, vmsize, fileoff, filesize, maxprot=5, initprot=5):
        b = (LC_SEGMENT_64).to_bytes(4, "little") + (72).to_bytes(4, "little")
        b += name.encode().ljust(16, b"\0")
        b += vmaddr.to_bytes(8, "little") + vmsize.to_bytes(8, "little")
        b += fileoff.to_bytes(8, "little") + filesize.to_bytes(8, "little")
        b += maxprot.to_bytes(4, "little", signed=True) + initprot.to_bytes(4, "little", signed=True)
        b += (0).to_bytes(4, "little") * 2
        return b

    cmds = b"".join([
        seg("__PAGEZERO", 0, 0x100000000, 0, 0),
        seg("__TEXT", 0x100000000, 0x4000, 0, 0x4000),
        seg("__LINKEDIT", 0x100004000, 0x4000, 0x4000, 0x400),
        LC_MAIN.to_bytes(4, "little") + (24).to_bytes(4, "little")
        + (0x3F00).to_bytes(8, "little") + (0).to_bytes(8, "little"),
        LC_UUID.to_bytes(4, "little") + (24).to_bytes(4, "little") + b"\x11" * 16,
    ])
    hdr = (MH_MAGIC_64.to_bytes(4, "little") + CPU_ARM64.to_bytes(4, "little")
           + (0).to_bytes(4, "little") + MH_EXECUTE.to_bytes(4, "little")
           + (5).to_bytes(4, "little") + len(cmds).to_bytes(4, "little")
           + (0x00200085).to_bytes(4, "little") + (0).to_bytes(4, "little"))
    blob = hdr + cmds
    blob += b"\0" * (0x4000 - len(blob))
    with open(path, "wb") as f:
        f.write(blob)
    os.chmod(path, 0o755)


def restore_code_signature_dataoff(dylib_path, keep_datasize=False):
    """把 LC_CODE_SIGNATURE 的 dataoff（可选 datasize）恢复成改造前的值，并打印段几何。

    为什么必须做：mb_pack 把 dataoff / datasize 都清成 0（为了作废旧签名），
    但签名工具拿 dataoff 当 codeLimit —— 0 会让 zsign 直接
    "Build SHA256 CodeDirectory failed"，整次签名失败。
    所以 dataoff 必须恢复原值（给出 codeLimit）。

    datasize 有两种处理，用 --sig-datasize 选：
      · zero（默认）：datasize 保持 0，明确告诉签名工具「这里没有有效签名」。
        签名工具会按需自己分配/扩段。
      · keep：datasize 也恢复原值，即「整槽还原」。
        实测微信 8.0.74 的原始槽是 12.5 MB（dataoff=0x1ea0edf0 datasize=0xc76e90），
        且 __LINKEDIT.filesize 正好覆盖到文件末尾 —— 也就是说这个槽是现成的、
        被 __LINKEDIT 合法覆盖的。用户的证书签出来的签名（SHA-256 页哈希 + CMS）
        通常只有 1~2 MB，整槽还原后可以原地写，不必扩段。
        适用于「签名工具报没有空间 / 扩段后 exec 阶段被拒」的情形。

    原值来自 mb_pack 写的 sidecar JSON 的 changes[]。
    """
    sidecar = dylib_path + ".json"
    if not os.path.exists(sidecar):
        log("      [warn] 没有 sidecar，跳过 LC_CODE_SIGNATURE 修正")
        return
    with open(sidecar, encoding="utf-8") as f:
        meta = json.load(f)
    before = before_size = None
    for ch in meta.get("changes", []):
        field = ch.get("field")
        if field == "LC_CODE_SIGNATURE.dataoff":
            before = int(str(ch["before"]), 0)
        elif field == "LC_CODE_SIGNATURE.datasize":
            before_size = int(str(ch["before"]), 0)
    if not before:
        log("      [dataoff] 原始值就是 0，无需修正")
        return

    with open(dylib_path, "r+b") as f:
        head = f.read(32)
        if len(head) < 32:
            raise SystemExit("dylib 头部不完整")
        ncmds = int.from_bytes(head[16:20], "little")
        sizeofcmds = int.from_bytes(head[20:24], "little")
        cmds = f.read(sizeofcmds)
        o = 0
        cs_off = None
        linkedit_end = None
        for _ in range(ncmds):
            if o + 8 > len(cmds):
                break
            cmd = int.from_bytes(cmds[o:o + 4], "little")
            cs = int.from_bytes(cmds[o + 4:o + 8], "little")
            if cmd == 0x1D:                      # LC_CODE_SIGNATURE
                cs_off = o
            elif cmd == 0x19 and cs >= 72:       # LC_SEGMENT_64
                segname = cmds[o + 8:o + 24].rstrip(b"\0").decode("latin-1")
                if segname == "__LINKEDIT":
                    fileoff = int.from_bytes(cmds[o + 40:o + 48], "little")
                    filesize = int.from_bytes(cmds[o + 48:o + 56], "little")
                    linkedit_end = fileoff + filesize
            if cs < 8:
                break
            o += cs

        if cs_off is None:
            raise SystemExit("dylib 里找不到 LC_CODE_SIGNATURE，无法修正 dataoff")

        f.seek(32 + cs_off + 8)
        f.write(before.to_bytes(4, "little"))
        if keep_datasize:
            f.write((before_size or 0).to_bytes(4, "little"))
            log("      [dataoff] 恢复成 0x%x，datasize 也还原成 0x%x（整槽还原）"
                % (before, before_size or 0))
        else:
            log("      [dataoff] 恢复成 0x%x（datasize 保持 0）" % before)

        size = os.path.getsize(dylib_path)
        if linkedit_end is not None:
            log("      [几何] 文件 %d 字节，__LINKEDIT 末端 0x%x，差 %d 字节；"
                "原始签名槽 %d 字节 @0x%x"
                % (size, linkedit_end, size - linkedit_end, before_size or 0, before))
            if linkedit_end == size:
                log("      [几何] __LINKEDIT 正好顶到文件末尾：签名工具要写新槽必须扩段，"
                    "否则 exec 阶段会被拒（且不留任何日志）")


def patch_guest_binary(guest_app_dir, guest_name, out_dylib, keep_datasize=False):
    """调 mb_pack.py 把 guest 主二进制改成 MH_DYLIB。"""
    src = os.path.join(guest_app_dir, guest_name)
    if not os.path.isfile(src):
        raise SystemExit("guest 主二进制不存在: %s" % src)
    log("[1/4] 改造 %s -> %s" % (src, out_dylib))
    r = subprocess.run([sys.executable, MB_PACK, src, "-o", out_dylib],
                       capture_output=True, text=True)
    sys.stdout.write(r.stdout)
    if r.returncode != 0:
        sys.stderr.write(r.stderr)
        raise SystemExit("mb_pack.py 失败 (rc=%d)" % r.returncode)

    # 改完自己验一遍，别把没改对的东西打进去
    with open(out_dylib, "rb") as f:
        head = f.read(32)
    filetype = int.from_bytes(head[12:16], "little")
    if filetype != 6:
        raise SystemExit("改造后 filetype=%d，不是 MH_DYLIB(6)" % filetype)
    log("      filetype = 6 (MH_DYLIB)  OK")
    restore_code_signature_dataoff(out_dylib, keep_datasize)


def set_bundle_id(app_dir, bundle_id):
    plist_path = os.path.join(app_dir, "Info.plist")
    with open(plist_path, "rb") as f:
        info = plistlib.load(f)
    old = info.get("CFBundleIdentifier")
    info["CFBundleIdentifier"] = bundle_id
    with open(plist_path, "wb") as f:
        plistlib.dump(info, f)
    log("[4/4] CFBundleIdentifier %s -> %s" % (old, bundle_id))


def assemble(host_app, guest_ipa, out_ipa, bundle_id, keep_datasize=False):
    work = tempfile.mkdtemp(prefix="assemble-")
    try:
        stage = os.path.join(work, "stage")
        payload = os.path.join(stage, "Payload")
        os.makedirs(payload, exist_ok=True)

        app_dir = os.path.join(payload, os.path.basename(host_app))
        shutil.copytree(host_app, app_dir, symlinks=True)
        log("[0/4] 宿主 %s -> %s" % (host_app, app_dir))

        if guest_ipa:
            src_root = os.path.join(work, "src")
            os.makedirs(src_root, exist_ok=True)
            log("[1/4] 解 %s" % guest_ipa)
            unzip_all(guest_ipa, src_root)
            payloads = [d for d in os.listdir(os.path.join(src_root, "Payload"))
                        if d.endswith(".app")] if os.path.isdir(os.path.join(src_root, "Payload")) else []
            if not payloads:
                raise SystemExit("源 ipa 里没有 Payload/*.app")
            guest_name = os.path.splitext(sorted(payloads)[0])[0]
            guest_app = os.path.join(src_root, "Payload", sorted(payloads)[0])
            log("      guest = %s (%s)" % (guest_app, guest_name))

            dylib_dir = os.path.join(work, "dylib")
            os.makedirs(dylib_dir, exist_ok=True)
            dylib = os.path.join(dylib_dir, guest_name + ".dylib")
            patch_guest_binary(guest_app, guest_name, dylib, keep_datasize)

            log("[2/4] 资源 -> WeChatPayload/%s.app" % guest_name)
            res_dst = os.path.join(app_dir, "WeChatPayload", guest_name + ".app")
            os.makedirs(res_dst, exist_ok=True)
            skip = {guest_name, "SC_Info", "_CodeSignature", "Frameworks"}
            n = 0
            for entry in sorted(os.listdir(guest_app)):
                if entry in skip:
                    continue
                s = os.path.join(guest_app, entry)
                d = os.path.join(res_dst, entry)
                if os.path.isdir(s) and not os.path.islink(s):
                    shutil.copytree(s, d, symlinks=True)
                else:
                    shutil.copy2(s, d, follow_symlinks=False)
                n += 1
            log("      搬了 %d 项" % n)

            # 签名工具要求 CFBundleExecutable 指向的文件真实存在，
            # 而这里只有资源 —— 塞一个 16KB 的壳，并把 Info.plist 指过去
            stub_name = "WeChatStub"
            make_stub_exec(os.path.join(res_dst, stub_name))
            guest_plist = os.path.join(res_dst, "Info.plist")
            if os.path.exists(guest_plist):
                with open(guest_plist, "rb") as f:
                    gi = plistlib.load(f)
                old_exec = gi.get("CFBundleExecutable")
                gi["CFBundleExecutable"] = stub_name
                with open(guest_plist, "wb") as f:
                    plistlib.dump(gi, f)
                log("      CFBundleExecutable %s -> %s（16KB stub）" % (old_exec, stub_name))
            else:
                log("      [warn] payload 里没有 Info.plist，签名可能仍会失败")

            log("[3/4] framework -> 宿主 Frameworks/")
            fw_src = os.path.join(guest_app, "Frameworks")
            fw_dst = os.path.join(app_dir, "Frameworks")
            os.makedirs(fw_dst, exist_ok=True)
            if os.path.isdir(fw_src):
                for entry in sorted(os.listdir(fw_src)):
                    s = os.path.join(fw_src, entry)
                    d = os.path.join(fw_dst, entry)
                    if os.path.isdir(s) and not os.path.islink(s):
                        shutil.copytree(s, d, symlinks=True)
                    else:
                        shutil.copy2(s, d, follow_symlinks=False)
                log("      搬了 %d 个 framework/资源" % len(os.listdir(fw_src)))
            shutil.copy2(dylib, os.path.join(fw_dst, guest_name + ".dylib"))
            log("      主二进制 -> Frameworks/%s.dylib" % guest_name)
        else:
            log("[1-3/4] 无 guest，只打空壳（装上会显示 payload 未找到）")

        set_bundle_id(app_dir, bundle_id)

        log("[打包] 写 %s" % out_ipa)
        with zipfile.ZipFile(out_ipa, "w", zipfile.ZIP_DEFLATED, compresslevel=1) as zf:
            cnt = add_tree(zf, stage, "")
        size = os.path.getsize(out_ipa)
        log("        %d 个文件, %.1f MB" % (cnt, size / 1048576.0))

        # 自检：ipa 里必须能找到 Payload/<app>/Info.plist
        with zipfile.ZipFile(out_ipa) as zf:
            names = zf.namelist()
            must = os.path.join("Payload", os.path.basename(host_app), "Info.plist").replace("\\", "/")
            if must not in names:
                raise SystemExit("产物里缺 %s，打包失败" % must)
            if guest_ipa:
                dylib_arc = os.path.join("Payload", os.path.basename(host_app),
                                         "Frameworks", guest_name + ".dylib").replace("\\", "/")
                if dylib_arc not in names:
                    raise SystemExit("产物里缺 %s" % dylib_arc)
                log("[自检] OK: 结构与 dylib 均就位")
        return out_ipa
    finally:
        shutil.rmtree(work, ignore_errors=True)


def main(argv=None):
    ap = argparse.ArgumentParser(description="组装 MBHost 可安装 ipa（未签名）")
    ap.add_argument("--host", required=True, help="未签名的 MBHost.app 目录")
    ap.add_argument("--guest", default=None, help="微信 ipa（不给就是空壳）")
    ap.add_argument("-o", "--out", required=True, help="输出 ipa")
    ap.add_argument("--bundle-id", default="com.mb.host")
    ap.add_argument("--sig-datasize", choices=["zero", "keep"], default="zero",
                    help="LC_CODE_SIGNATURE.datasize 怎么处理：zero=保持 0（默认，"
                         "明确告诉签名工具这里无有效签名）；keep=还原原值（整槽还原，"
                         "给签名工具一个现成的 12.5MB 槽，避免它扩 __LINKEDIT）")
    a = ap.parse_args(argv)

    if not os.path.isdir(a.host):
        raise SystemExit("--host 不是目录: %s" % a.host)

    out = os.path.abspath(a.out)
    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
    t0 = time.time()
    assemble(os.path.abspath(a.host), os.path.abspath(a.guest) if a.guest else None, out,
             a.bundle_id, a.sig_datasize == "keep")
    log("")
    log("OUT %s  %.1f MB  (%ds)" % (out, os.path.getsize(out) / 1048576.0, time.time() - t0))
    log("未签名。用自己的 p12 签（先解开，再就地签 —— 别用 zsign 的 -o，")
    log("它在部分平台上会把输入父目录整包打进去）：")
    log('  unzip -q "%s" -d pkg && zsign -k cert.p12 -p PASS -m app.mobileprovision -b %s pkg/Payload'
        % (out, a.bundle_id))
    return 0


if __name__ == "__main__":
    sys.exit(main())
