#!/usr/bin/env python3
# make_app.py —— 在没有 Xcode 的机器上，把「编出来的 Mach-O + 一份 Info.plist」拼成合法 .app
#
# 为什么需要它：正常流程里 xcodebuild 会顺手往 Info.plist 里补一堆键
# （MinimumOSVersion / CFBundleSupportedPlatforms / DTPlatformVersion / UIDeviceFamily …），
# 少了这些键，侧载安装器会直接拒绝安装（典型报错是「Info.plist 缺 MinimumOSVersion」）。
# 这里把 xcodebuild 会补的那几个键按同样语义补上，并把 $(...) 构建变量替换掉。
#
# 用法：
#   python tools/make_app.py --bin MBHost --plist mb-host/host/Info.plist \
#       --out out/MBHost.app --executable MBHost --bundle-id com.mb.host --min-os 15.0 --sdk-version 15.6
#
# 只做纯文件操作，三平台一致（CI 上跑的就是这一份）。

import argparse
import os
import plistlib
import shutil
import sys


def log(msg):
    print(msg, flush=True)


def substitute(value, mapping):
    """把 $(X) 形式替换成 mapping 里的值；未知变量替换成空串并报出来。"""
    if isinstance(value, str):
        out = value
        for k, v in mapping.items():
            out = out.replace("$(%s)" % k, v)
        if "$(" in out:
            log("      [warn] 未定义的构建变量残留在 %r，置空" % value)
            head, _, tail = out.partition("$(")
            out = head + tail.split(")", 1)[-1] if ")" in tail else head
        return out
    if isinstance(value, list):
        return [substitute(v, mapping) for v in value]
    if isinstance(value, dict):
        return {k: substitute(v, mapping) for k, v in value.items()}
    return value


def main(argv=None):
    ap = argparse.ArgumentParser(description="把 Mach-O + Info.plist 拼成 .app")
    ap.add_argument("--bin", required=True, help="编出来的可执行文件")
    ap.add_argument("--plist", required=True, help="Info.plist 模板（可带 $(...) 变量）")
    ap.add_argument("--out", required=True, help="输出 .app 路径")
    ap.add_argument("--executable", required=True, help="CFBundleExecutable 的值（也是 .app 内文件名）")
    ap.add_argument("--bundle-id", required=True)
    ap.add_argument("--product-name", default=None, help="默认同 --executable")
    ap.add_argument("--min-os", default="15.0", help="MinimumOSVersion，要和链接时的 minos 一致")
    ap.add_argument("--sdk-version", default="15.6", help="DTPlatformVersion / DTSDKName 用的 SDK 版本")
    a = ap.parse_args(argv)

    name = a.product_name or a.executable
    out = os.path.abspath(a.out)
    if os.path.isdir(out):
        shutil.rmtree(out)
    os.makedirs(out, exist_ok=True)

    with open(a.plist, "rb") as f:
        info = plistlib.load(f)

    info = substitute(info, {
        "EXECUTABLE_NAME": a.executable,
        "PRODUCT_NAME": name,
        "PRODUCT_BUNDLE_IDENTIFIER": a.bundle_id,
    })

    # 强制成我们要的值（模板里可能是空的或别的）
    info["CFBundleExecutable"] = a.executable
    info["CFBundleIdentifier"] = a.bundle_id
    info["CFBundleName"] = name

    # xcodebuild 会补、少了就装不上的那几个键
    info.setdefault("CFBundleSupportedPlatforms", ["iPhoneOS"])
    info.setdefault("DTPlatformName", "iphoneos")
    info["DTPlatformVersion"] = a.sdk_version
    info["DTSDKName"] = "iphoneos" + a.sdk_version
    info["MinimumOSVersion"] = a.min_os
    info.setdefault("UIDeviceFamily", [1])
    info.setdefault("CFBundlePackageType", "APPL")

    dst_bin = os.path.join(out, a.executable)
    shutil.copyfile(a.bin, dst_bin)
    os.chmod(dst_bin, 0o755)

    with open(os.path.join(out, "Info.plist"), "wb") as f:
        plistlib.dump(info, f, sort_keys=False)

    log("APP %s" % out)
    log("      executable = %s (%d 字节)" % (a.executable, os.path.getsize(dst_bin)))
    log("      bundle id  = %s   MinimumOSVersion = %s   SDK = %s"
        % (a.bundle_id, a.min_os, a.sdk_version))
    for k in ("CFBundleExecutable", "CFBundleIdentifier", "MinimumOSVersion",
              "DTPlatformName", "CFBundleSupportedPlatforms", "UIBackgroundModes"):
        if k in info:
            log("      %-26s %s" % (k, info[k]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
