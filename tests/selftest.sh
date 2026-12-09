#!/bin/bash
# =============================================================================
#  selftest.sh —— 在 CI 上验证「宿主二进制改造器」的工具链自检
#
#  跑的东西：
#    tests/mkfake.py        造一个最小 arm64 MH_EXECUTE（16KB，形状与真机产物一致）
#    tools/mb_pack.py       把它改成 MH_DYLIB（与微盒那 10 个字节的做法相同）
#    tests/macho_check.py   用字节解析逐项断言改造结果
#
#  这里只测「改 header 的逻辑」，不需要 Xcode / macOS，Windows 上也能跑：
#      bash tests/selftest.sh
#
#  在 CI 里它接在 xcodebuild 之后，作用是保证改造器没在别的分支上被改坏。
# =============================================================================
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"
TESTS="$ROOT/tests"

# python3 优先（macOS runner 与 brew 都是这个名字），退到 python（Windows / Git Bash）
if command -v python3 >/dev/null 2>&1; then
  PY=python3
elif command -v python >/dev/null 2>&1; then
  PY=python
else
  echo "[FAIL] 找不到 python3 / python"
  exit 1
fi

sha256() { "$PY" -c 'import hashlib,sys;print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }

FAKE_EXEC="$TESTS/fake_exec"
FAKE_DYLIB="$TESTS/fake.dylib"
FAKE_DYLIB2="$TESTS/fake2.dylib"
LOG1="$TESTS/fake.pack.log"
LOG2="$TESTS/fake2.pack.log"

echo "== 环境"
echo "   python : $($PY -V 2>&1)"
echo "   root   : $ROOT"
echo

# --- 1. 造输入 -------------------------------------------------------------
echo "== [1/5] 生成合成 MH_EXECUTE"
$PY "$TESTS/mkfake.py" "$FAKE_EXEC"
H0="$(sha256 "$FAKE_EXEC")"
SZ0=$("$PY" -c 'import os,sys;print(os.path.getsize(sys.argv[1]))' "$FAKE_EXEC")
if [ "$SZ0" = "16384" ]; then
  echo "[PASS] fake_exec 大小 0x4000 (16384)"
else
  echo "[FAIL] fake_exec 大小异常: $SZ0"; exit 1
fi
echo "[PASS] fake_exec sha256 = $H0"
echo

# --- 2. 改造 ---------------------------------------------------------------
echo "== [2/5] 跑 tools/mb_pack.py"
$PY "$ROOT/tools/mb_pack.py" "$FAKE_EXEC" -o "$FAKE_DYLIB" | tee "$LOG1"
[ -f "$FAKE_DYLIB" ] || { echo "[FAIL] 没有产出 $FAKE_DYLIB"; exit 1; }
echo "[PASS] 产出 $FAKE_DYLIB"
if grep -q 'changes=5' "$LOG1"; then
  echo "[PASS] 改造器报告 changes=5（filetype / segname / vmsize / dataoff / datasize）"
else
  echo "[FAIL] 改造器报告的改动数不是 5，日志:"; sed -n '1,40p' "$LOG1"; exit 1
fi
H1="$(sha256 "$FAKE_EXEC")"
if [ "$H0" = "$H1" ]; then
  echo "[PASS] 输入文件未被就地修改（sha256 不变）"
else
  echo "[FAIL] 输入文件被改坏了: $H0 -> $H1"; exit 1
fi
echo

# --- 3. 幂等性：对已改过的文件再跑一次 --------------------------------------
echo "== [3/5] 幂等性（对 fake.dylib 再跑一次）"
$PY "$ROOT/tools/mb_pack.py" "$FAKE_DYLIB" -o "$FAKE_DYLIB2" | tee "$LOG2"
if grep -q "changes=0" "$LOG2"; then
  echo "[PASS] 第二次运行无改动（changes=0，已是 dylib 就跳过）"
else
  echo "[FAIL] 第二次运行仍有改动，逐字节比对会失败"; sed -n '1,40p' "$LOG2"; exit 1
fi
echo

# --- 4. 字节级断言 ---------------------------------------------------------
echo "== [4/5] 字节级断言（python 解析，不用 grep/xxd 猜）"
$PY "$TESTS/macho_check.py" --orig "$FAKE_EXEC" --patched "$FAKE_DYLIB" \
    --second "$FAKE_DYLIB2" --second-log "$LOG2"
echo

# --- 5. 汇总 ---------------------------------------------------------------
echo "== [5/5] 汇总"
echo "   fake_exec   $H0  (输入, 未变)"
echo "   fake.dylib  $(sha256 "$FAKE_DYLIB")"
echo "   fake2.dylib $(sha256 "$FAKE_DYLIB2")"
echo
echo "SELFTEST OK"
