#!/bin/bash
# pack.sh — 把「本地编出来的 MBHost.app」和「微信 ipa」组装成可侧载的 ipa
#
#   ./pack.sh WeChat.ipa out.ipa                          # 只组装，不签名
#   ./pack.sh WeChat.ipa out.ipa --p12 c.p12 --pass 123 --prov a.mobileprovision
#   MB_HOSTAPP=/path/MBHost.app ./pack.sh WeChat.ipa out.ipa
#
# 组装逻辑本身在 tools/assemble_ipa.py（只用标准库，Windows 也能跑），
# 这里只负责三件事：找宿主 app、调它、需要时调 zsign 签名。
#
# 为什么不在这个脚本里实现组装：之前有一份独立实现，和 tools/assemble_ipa.py
# 分叉出四个 bug —— payload 目录少了 .app 后缀、不修 LC_CODE_SIGNATURE.dataoff、
# 用 PlistBuddy 导致只能在 macOS 跑、payload 里没有 CFBundleExecutable 对应的文件
# 让签名工具整次失败。现在只有一份实现，不会再分叉。
set -euo pipefail
# 先记下调用者的 cwd：脚本会 cd 到自己所在目录，之后再按相对路径找文件就会错位
ORIG_PWD="$PWD"
cd "$(dirname "$0")"

# 把相对路径按调用者的 cwd 解析，别按脚本目录
abspath() {
  case "$1" in
    /*|[A-Za-z]:[\\/]*) printf '%s' "$1" ;;
    *) printf '%s/%s' "$ORIG_PWD" "$1" ;;
  esac
}

SRC="${1:?usage: pack.sh <source.ipa> <out.ipa> [--p12 x --pass y --prov z] [--id bundle.id]}"
OUT="${2:?missing out.ipa}"
shift 2

P12=""; PASS=""; PROV=""; BUNDLE_ID="com.mb.host"
while [ $# -gt 0 ]; do
  case "$1" in
    --p12)  P12="$2"; shift 2;;
    --pass) PASS="$2"; shift 2;;
    --prov) PROV="$2"; shift 2;;
    --id)   BUNDLE_ID="$2"; shift 2;;
    *) echo "unknown arg $1"; exit 2;;
  esac
done

SRC="$(abspath "$SRC")"
OUT="$(abspath "$OUT")"
[ -n "$P12" ]  && P12="$(abspath "$P12")"
[ -n "$PROV" ] && PROV="$(abspath "$PROV")"

TOOLS="$(cd ../tools && pwd)"
HOSTAPP="${MB_HOSTAPP:-$(ls -d build/Build/Products/*-iphoneos/MBHost.app 2>/dev/null | head -1 || true)}"
if [ -z "$HOSTAPP" ] || [ ! -d "$HOSTAPP" ]; then
  echo "找不到 MBHost.app。先跑 ./build.sh Release，或用 MB_HOSTAPP=... 指定" >&2
  exit 1
fi
echo "HOST  $HOSTAPP"

PY=python3
command -v python3 >/dev/null 2>&1 || PY=python

if [ -n "$P12" ] && [ -n "$PROV" ]; then
  # 有证书：先组装出未签名 ipa，解开再用 zsign 就地签，最后自己打包
  command -v zsign >/dev/null || { echo "缺 zsign: https://github.com/zhlynn/zsign/releases" >&2; exit 1; }
  WORK="$(mktemp -d)"
  trap 'rm -rf "$WORK"' EXIT

  "$PY" "$TOOLS/assemble_ipa.py" --host "$HOSTAPP" --guest "$SRC" \
        -o "$WORK/unsigned.ipa" --bundle-id "$BUNDLE_ID"

  ( cd "$WORK" && unzip -q unsigned.ipa )
  # 不传 -e：不给时 zsign 从 profile 里取 entitlements，这是对的。
  # 我们那份 entitlements 是 Xcode 模板，里面是 $(AppIdentifierPrefix) 这类
  # 构建变量，喂给 zsign 会变成字面量，签出来的包直接废。
  # 不传 -o：zsign 的 -o 在部分平台上会把输入父目录整包打进去。
  zsign -k "$P12" -p "$PASS" -m "$PROV" -b "$BUNDLE_ID" "$WORK/Payload"

  "$PY" - "$WORK" "$OUT" <<'PY'
import os, sys, zipfile
work, out = sys.argv[1], sys.argv[2]
root = os.path.join(work, 'Payload')
if not os.path.isdir(root):
    raise SystemExit('zsign 后 Payload 不见了')
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED, compresslevel=1) as z:
    for dp, dn, fn in os.walk(work):
        if '.zsign_cache' in dp:
            continue
        for f in fn:
            p = os.path.join(dp, f)
            z.write(p, os.path.relpath(p, work))
print('wrote', out, '%.1f MB' % (os.path.getsize(out) / 1048576))
PY
else
  "$PY" "$TOOLS/assemble_ipa.py" --host "$HOSTAPP" --guest "$SRC" -o "$OUT" --bundle-id "$BUNDLE_ID"
  echo
  echo "未签名。用自己的 p12 签（解开后用 zsign 就地签，别用它的 -o）："
  echo "  unzip -q \"$OUT\" -d pkg && zsign -k cert.p12 -p PASS -m app.mobileprovision -b $BUNDLE_ID pkg/Payload"
fi

echo
echo "OUT $OUT"
echo "装法: Sideloadly / SideStore / AltStore，或 xcrun devicectl device install app"
