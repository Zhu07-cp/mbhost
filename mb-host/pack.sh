#!/bin/bash
# pack.sh — 把一个原始 .ipa 变成可侧载的 MBHost 包
#
#   ./pack.sh WeChat.ipa out.ipa
#   ./pack.sh WeChat.ipa out.ipa --p12 cert.p12 --pass 123456 --prov a.mobileprovision
#
# 做四件事：
#   ① 微信主二进制 -> Frameworks/WeChat.dylib（filetype 2->6，__PAGEZERO 归零，抹旧签名）
#   ② 微信的 Frameworks/* 全部搬到宿主 MBHost.app/Frameworks/
#      —— 因为 WeChat.dylib 的 @rpath 是 @executable_path/Frameworks，
#         而 @executable_path 指向的是宿主，不是 guest
#   ③ 微信的资源目录搬到 MBHost.app/WeChatPayload/WeChat
#   ④ 整个 bundle 重签
set -euo pipefail
cd "$(dirname "$0")"

SRC="${1:?usage: pack.sh <source.ipa> <out.ipa> [--p12 x --pass y --prov z]}"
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

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
TOOLS="$(cd ../tools && pwd)"
HOSTAPP="${MB_HOSTAPP:-$(ls -d build/Build/Products/*-iphoneos/MBHost.app 2>/dev/null | head -1 || true)}"

if [ -z "$HOSTAPP" ]; then
  echo "先跑 ./build.sh 编出 MBHost.app"; exit 1
fi
echo "HOST  $HOSTAPP"

# ---------- ① 解原始 ipa ----------
mkdir -p "$WORK/src"
python -c "import zipfile,sys; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$SRC" "$WORK/src"
SRCAPPS="$(find "$WORK/src/Payload" -maxdepth 1 -name '*.app' | head -1)"
[ -n "$SRCAPPS" ] || { echo "源 ipa 里没有 Payload/*.app"; exit 1; }
GUESTNAME="$(basename "$SRCAPPS" .app)"
echo "GUEST $SRCAPPS  ($GUESTNAME)"

# ---------- ② 主二进制改造 ----------
mkdir -p "$WORK/dylib"
python "$TOOLS/mb_pack.py" "$SRCAPPS/$GUESTNAME" -o "$WORK/dylib/$GUESTNAME.dylib"

# ---------- ③ 资源 + frameworks 就位 ----------
APPDST="$WORK/out/MBHost.app"
rm -rf "$WORK/out"; mkdir -p "$WORK/out"
cp -R "$HOSTAPP" "$APPDST"

# 微信资源（去掉主二进制、SC_Info、_CodeSignature，其余全带）
mkdir -p "$APPDST/WeChatPayload/$GUESTNAME"
(cd "$SRCAPPS" && ls -A) | while read -r f; do
  case "$f" in
    "$GUESTNAME"|SC_Info|_CodeSignature|Frameworks) continue;;   # Frameworks 单独搬到宿主
  esac
  cp -R "$SRCAPPS/$f" "$APPDST/WeChatPayload/$GUESTNAME/" 2>/dev/null || true
done

# guest 的 framework 必须落在宿主的 Frameworks/（@executable_path 指向宿主）
mkdir -p "$APPDST/Frameworks"
if [ -d "$SRCAPPS/Frameworks" ]; then
  cp -R "$SRCAPPS/Frameworks/." "$APPDST/Frameworks/"
fi
cp "$WORK/dylib/$GUESTNAME.dylib" "$APPDST/Frameworks/$GUESTNAME.dylib"

# 宿主自己的 Info.plist 里 bundle id 换成目标值
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APPDST/Info.plist" 2>/dev/null || true

echo
echo "=== 产物结构 ==="
du -sh "$APPDST" "$APPDST/Frameworks" "$APPDST/WeChatPayload" 2>/dev/null
echo
echo "=== dylib 头 ==="
python -c "
import sys,struct
p=sys.argv[1]; b=open(p,'rb').read(32)
print('filetype =', struct.unpack_from('<I',b,12)[0], '(6=MH_DYLIB 正确)')
print('cputype  = 0x%x' % struct.unpack_from('<i',b,4)[0])
" "$APPDST/Frameworks/$GUESTNAME.dylib"

# ---------- ④ 重签 ----------
mkdir -p "$WORK/out/Payload"
mv "$APPDST" "$WORK/out/Payload/"

if [ -n "$P12" ] && [ -n "$PROV" ]; then
  command -v zsign >/dev/null || { echo "缺 zsign: https://github.com/zhlynn/zsign/releases"; exit 1; }
  zsign -k "$P12" -p "$PASS" -m "$PROV" -b "$BUNDLE_ID" -o "$OUT" "$WORK/out/Payload"
else
  # 不签，只打包，留给后面自己签
  python -c "
import zipfile,sys,os
out=sys.argv[1]; root=sys.argv[2]
with zipfile.ZipFile(out,'w',zipfile.ZIP_DEFLATED,compresslevel=1) as z:
    for dp,dn,fn in os.walk(root):
        for f in fn:
            p=os.path.join(dp,f)
            z.write(p, os.path.relpath(p, root))
print('wrote', out, '%.1f MB' % (os.path.getsize(out)/1048576))
" "$OUT" "$WORK/out"
fi

echo
echo "OUT $OUT  $(du -h "$OUT" | cut -f1)"
echo "装法: Sideloadly / SideStore / AltStore，或 xcrun devicectl device install app"
