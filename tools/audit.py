#!/usr/bin/env python3
"""液态玻璃助手（LiquidGlassHelper）静态自检（不替代 Xcode 编译）。

检查项：
  1. 已彻底移除 worse_query（源码里不允许再出现调用）；
  2. ObjC 文件括号 / 预处理指令平衡；
  3. 头文件声明的函数在实现里都有定义（按前缀粗查）；
  4. entitlements / project.yml 能解析；
  5. Bridge.h 引用的头文件都存在。
"""

import glob
import os
import plistlib
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
errors = []


def strip_code(code):
    out = []
    i, n = 0, len(code)
    while i < n:
        c = code[i]
        if c == "/" and i + 1 < n and code[i + 1] == "/":
            while i < n and code[i] != "\n":
                i += 1
        elif c == "/" and i + 1 < n and code[i + 1] == "*":
            i += 2
            while i + 1 < n and not (code[i] == "*" and code[i + 1] == "/"):
                i += 1
            i += 2
        elif c in "\"'":
            q = c
            i += 1
            while i < n:
                if code[i] == "\\":
                    i += 2
                    continue
                if code[i] == q:
                    i += 1
                    break
                i += 1
        else:
            out.append(c)
            i += 1
    return "".join(out)


# 1. worse_query 残留
for f in glob.glob(os.path.join(ROOT, "Sources", "*")):
    if not os.path.isfile(f):
        continue
    text = open(f, encoding="utf-8", errors="ignore").read()
    for m in re.finditer(r"\bworse_query\s*\(", text):
        errors.append(f"{os.path.basename(f)}: 仍调用 worse_query（第 {text[:m.start()].count(chr(10)) + 1} 行）")
    if os.path.basename(f).startswith("worse_query"):
        errors.append(f"{os.path.basename(f)}: worse_query 源文件应已删除")

# 2. 括号 / 预处理
for f in glob.glob(os.path.join(ROOT, "Sources", "*.[mh]")):
    raw = open(f, encoding="utf-8").read()
    s = strip_code(raw)
    name = os.path.basename(f)
    checks = [("{", "}"), ("(", ")"), ("[", "]")]
    for a, b in checks:
        if s.count(a) != s.count(b):
            errors.append(f"{name}: {a}{b} 不平衡（{s.count(a)} vs {s.count(b)}）")
    depth = 0
    for line in raw.splitlines():
        t = line.strip()
        if t.startswith("#if"):
            depth += 1
        elif t.startswith("#endif"):
            depth -= 1
            if depth < 0:
                errors.append(f"{name}: #endif 多于 #if")
    if depth != 0:
        errors.append(f"{name}: #if/#endif 不平衡（{depth}）")

# 3. 头文件函数 vs 实现
header_decls = {}
for h in glob.glob(os.path.join(ROOT, "Sources", "*.[h]")) or glob.glob(os.path.join(ROOT, "Sources", "*.h")):
    text = open(h, encoding="utf-8").read()
    for m in re.finditer(r"^(?:BOOL|void|NSString\s*\*|NSArray<[^>]*>\s*\*|int64_t)\s*(\w+)\s*\(", text, re.M):
        header_decls[m.group(1)] = os.path.basename(h)

impl_text = ""
for m in glob.glob(os.path.join(ROOT, "Sources", "*.m")):
    impl_text += open(m, encoding="utf-8").read()
for fn, h in header_decls.items():
    if not re.search(r"\b%s\s*\(" % re.escape(fn), impl_text):
        errors.append(f"{h}: 声明的 {fn}() 在实现里找不到")

# 4. plist / project.yml
for p in glob.glob(os.path.join(ROOT, "*.entitlements")):
    try:
        with open(p, "rb") as fh:
            plistlib.load(fh)
    except Exception as exc:  # noqa: BLE001
        errors.append(f"{os.path.basename(p)}: plist 解析失败（{exc}）")
for p in glob.glob(os.path.join(ROOT, "*.plist")):
    try:
        with open(p, "rb") as fh:
            plistlib.load(fh)
    except Exception as exc:  # noqa: BLE001
        errors.append(f"{os.path.basename(p)}: plist 解析失败（{exc}）")

proj = os.path.join(ROOT, "project.yml")
if os.path.exists(proj):
    text = open(proj, encoding="utf-8").read()
    for key in ("PRODUCT_BUNDLE_IDENTIFIER", "INFOPLIST_FILE", "SWIFT_OBJC_BRIDGING_HEADER"):
        if key not in text:
            errors.append(f"project.yml: 缺少 {key}")

# 5. Bridge.h 引用
bridge = os.path.join(ROOT, "Sources", "Bridge.h")
if os.path.exists(bridge):
    for line in open(bridge, encoding="utf-8"):
        m = re.match(r'#import\s+"([^"]+)"', line.strip())
        if m and not os.path.exists(os.path.join(ROOT, "Sources", m.group(1))):
            errors.append(f"Bridge.h: 引用了不存在的 {m.group(1)}")

if errors:
    print("FAIL")
    for e in errors:
        print("  -", e)
    sys.exit(1)

print("OK: 静态自检全部通过")