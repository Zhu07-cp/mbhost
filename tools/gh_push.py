#!/usr/bin/env python3
# gh_push.py — 用 GitHub Git Data API 推文件，绕开 `git push` 的代理问题
#
# 背景：这台机器上 `git push` 走 HTTP 代理，CONNECT 隧道经常 502 / TLS 握手失败，
# 重试十几次也不一定通；但 api.github.com 一直是通的。所以改用 API 直接建
# blob → tree → commit → 移动 ref，一次提交多个文件，不依赖 git 传输层。
#
# 用法：
#   python tools/gh_push.py --repo Zhu07-cp/mbhost --branch main \
#       --message "..." --files .github/workflows/ci.yml tools/assemble_ipa.py
#
# token 从本机 Git Credential Manager 取（和 git push 用的是同一个），
# 也可用环境变量 GH_TOKEN 覆盖。

import argparse
import json
import os
import subprocess
import sys
import urllib.error
import urllib.request

API = "https://api.github.com"


def get_token():
    tok = os.environ.get("GH_TOKEN")
    if tok:
        return tok.strip()
    try:
        out = subprocess.run(["git", "credential", "fill"],
                             input="protocol=https\nhost=github.com\n\n",
                             capture_output=True, text=True, timeout=30).stdout
    except Exception as e:
        raise SystemExit("取凭据失败: %s" % e)
    for line in out.splitlines():
        if line.startswith("password="):
            return line.split("=", 1)[1].strip()
    raise SystemExit("Git Credential Manager 里没有 github.com 的凭据，先跑 git credential-manager github login")


class GH:
    def __init__(self, token):
        self.tok = token

    def call(self, method, path, payload=None):
        data = json.dumps(payload).encode() if payload is not None else None
        req = urllib.request.Request(
            API + path, data=data, method=method,
            headers={"Authorization": "Bearer " + self.tok,
                     "Accept": "application/vnd.github+json",
                     "X-GitHub-Api-Version": "2022-11-28",
                     "Content-Type": "application/json",
                     "User-Agent": "mbhost-ci"})
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                body = r.read().decode()
                return json.loads(body) if body.strip() else {}
        except urllib.error.HTTPError as e:
            msg = e.read().decode()[:600]
            raise SystemExit("%s %s -> HTTP %d\n%s" % (method, path, e.code, msg))


def file_mode(path, data):
    """按内容判断 100755 / 100644 —— Windows 上文件系统没有 exec 位，不能靠 stat。"""
    if data.startswith(b"#!") and path.endswith((".sh", ".py")):
        return "100755"
    return "100644"


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", required=True, help="owner/repo")
    ap.add_argument("--branch", default="main")
    ap.add_argument("--message", required=True)
    ap.add_argument("--files", nargs="+", required=True, help="相对仓库根的路径")
    a = ap.parse_args(argv)

    gh = GH(get_token())

    ref = gh.call("GET", "/repos/%s/git/ref/heads/%s" % (a.repo, a.branch))
    base_commit_sha = ref["object"]["sha"]
    base_commit = gh.call("GET", "/repos/%s/git/commits/%s" % (a.repo, base_commit_sha))
    base_tree = base_commit["tree"]["sha"]
    print("base commit = %s" % base_commit_sha[:8])

    tree_items = []
    for p in a.files:
        if not os.path.isfile(p):
            raise SystemExit("文件不存在: %s" % p)
        with open(p, "rb") as f:
            raw = f.read()
        # 统一换行：仓库里必须是 LF，否则 CI 上的 shell 脚本会炸
        text = raw.replace(b"\r\n", b"\n")
        blob = gh.call("POST", "/repos/%s/git/blobs" % a.repo,
                       {"content": text.decode("utf-8"), "encoding": "utf-8"})
        mode = file_mode(p, text)
        tree_items.append({"path": p.replace("\\", "/"), "mode": mode,
                           "type": "blob", "sha": blob["sha"]})
        print("  blob %-10s %-44s %d bytes" % (mode, p, len(text)))

    tree = gh.call("POST", "/repos/%s/git/trees" % a.repo,
                   {"base_tree": base_tree, "tree": tree_items})
    commit = gh.call("POST", "/repos/%s/git/commits" % a.repo,
                     {"message": a.message, "tree": tree["sha"], "parents": [base_commit_sha]})
    print("new commit = %s" % commit["sha"][:8])

    gh.call("PATCH", "/repos/%s/git/refs/heads/%s" % (a.repo, a.branch),
            {"sha": commit["sha"], "force": False})
    print("ref %s -> %s  OK" % (a.branch, commit["sha"][:8]))
    print("https://github.com/%s/commit/%s" % (a.repo, commit["sha"]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
