#!/bin/bash
# build.sh — 生成工程并编译（需 macOS + Xcode + xcodegen）
#   ./build.sh                    # 编译 Debug，不签名（CI 也走这条）
#   ./build.sh Release            # 编译 Release，不签名
#   TEAM_ID=ABCDE12345 ./build.sh # 指定团队，自动签名，产物可直接装
set -euo pipefail
cd "$(dirname "$0")"

CONF="${1:-Debug}"
TEAM="${TEAM_ID:-}"

command -v xcodegen >/dev/null || { echo "缺 xcodegen: brew install xcodegen"; exit 1; }
xcodegen generate

SIGN=()
if [ -n "$TEAM" ]; then
  SIGN=(
    -allowProvisioningUpdates
    DEVELOPMENT_TEAM="$TEAM"
    CODE_SIGN_STYLE=Automatic
    CODE_SIGN_IDENTITY="Apple Development"
    CODE_SIGNING_ALLOWED=YES
  )
else
  # 不签名：单靠 CODE_SIGNING_ALLOWED=NO 就够，REQUIRED 一起关掉是双保险
  # （project.pbxproj 里 code sign identity 是空串，避免 Xcode 去找证书）
  SIGN=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
fi

xcodebuild \
  -project MBHost.xcodeproj \
  -scheme MBHost \
  -configuration "$CONF" \
  -sdk iphoneos \
  -derivedDataPath build \
  "${SIGN[@]}" \
  build

APP="build/Build/Products/${CONF}-iphoneos/MBHost.app"
echo
echo "APP = $APP"
du -sh "$APP"
