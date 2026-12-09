#!/usr/bin/env python3
# ci_comment.py — 把 xcodebuild 的 build.log 压成一条 commit comment 正文
#
# 用法:
#   python tests/ci_comment.py <build.log> <out.txt> <job.status> <run_url>
#
# 规则（与 .github/workflows/ci.yml 约定一致）:
#   1. 优先抽所有 error: 行，再抽所有 warning: 行（各自去重）
#   2. 再拼 build.log 的最后 120 行
#   3. 正文总长硬截到 60000 字符（GitHub commit comment 上限约 65536，留余量）
#      截断时优先保住 error: —— 只从尾部段落里往前砍
#
# 为什么单独成文件：JSON 必须用 jq --rawfile 组（日志里全是引号/反斜杠，
# 手拼字符串一定炸）；而正文怎么压，需要能本地跑单测，不适合塞在 YAML 里。

import sys

LIMIT = 60000
TAIL_LINES = 120


def load_lines(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            return f.read().splitlines()
    except FileNotFoundError:
        return []
    except OSError:
        return []


def pick(lines, needle, cap):
    seen = set()
    out = []
    for ln in lines:
        if needle in ln and ln not in seen:
            seen.add(ln)
            out.append(ln)
            if len(out) >= cap:
                break
    return out


def build_body(lines, status, run_url, size):
    total_err = sum(1 for ln in lines if "error:" in ln)
    total_warn = sum(1 for ln in lines if "warning:" in ln)
    errs = pick(lines, "error:", 400)
    warns = pick(lines, "warning:", 300)

    fixed = (
        "## MBHost CI — %s\n"
        "\n"
        "- run: %s\n"
        "- build.log: %s bytes\n"
        "- error 行 %d 条 / warning 行 %d 条（去重后展示 %d / %d）\n"
        % (status, run_url, size, total_err, total_warn, len(errs), len(warns))
    )
    if errs:
        fixed += "\n```\n==== error: ====\n" + "\n".join(errs) + "\n```\n"
    if warns:
        fixed += "\n```\n==== warning: ====\n" + "\n".join(warns) + "\n```\n"

    if not lines:
        fixed += (
            "\n（build.log 没生成 —— 大概率连 xcodebuild 都没跑到，"
            "看 Actions 里失败那一步的日志）\n"
        )
        return fixed

    room = LIMIT - len(fixed) - 260
    if room < 500:
        # 极端情况：error 段自己就吃满了。保住 error，砍掉尾部段落。
        return fixed[:LIMIT]

    kept = []
    used = 0
    for ln in reversed(lines[-TAIL_LINES:]):
        if used + len(ln) + 1 > room:
            break
        kept.insert(0, ln)
        used += len(ln) + 1

    body = fixed + "\n```\n==== 尾部 %d 行（共 %d 行）====\n" % (len(kept), len(lines))
    body += "\n".join(kept) + "\n```\n"
    if len(kept) < len(lines):
        body += "\n（尾部被截：正文上限 %d 字符）\n" % LIMIT
    return body[:LIMIT]


def main(argv):
    if len(argv) != 5:
        sys.stderr.write("usage: python tests/ci_comment.py <build.log> <out.txt> <status> <run_url>\n")
        return 2
    log_path, out_path, status, run_url = argv[1:5]
    lines = load_lines(log_path)
    try:
        import os
        size = os.path.getsize(log_path)
    except OSError:
        size = 0
    body = build_body(lines, status, run_url, size)
    with open(out_path, "w", encoding="utf-8") as f:
        f.write(body)
    sys.stderr.write("comment body: %d chars (limit %d)\n" % (len(body), LIMIT))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
