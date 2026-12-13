#!/usr/bin/env python3
"""从各平台产物里的 METADATA.txt 汇总生成 release 说明。

用法: release-notes.py <artifacts-dir> <output.md>

<artifacts-dir> 下应当是若干子目录（每个 artifact 一个），各自含 METADATA.txt。
"""

from __future__ import annotations

import sys
from pathlib import Path


def parse_metadata(path: Path) -> dict[str, str]:
    data: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if ":" not in line or line.startswith(" "):
            continue
        key, _, value = line.partition(":")
        data[key.strip()] = value.strip()
    return data


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2

    artifacts = Path(sys.argv[1])
    output = Path(sys.argv[2])

    entries = []
    # artifact 下载后是 <平台>/<包名>/METADATA.txt 这种两层结构，用 rglob
    for meta_file in sorted(artifacts.rglob("METADATA.txt")):
        meta = parse_metadata(meta_file)
        entries.append((meta_file, meta))

    if not entries:
        print("没有找到任何 METADATA.txt", file=sys.stderr)
        return 1

    lines = [
        "静态 libaria2 包（HTTP/HTTPS 最小构建）。每个包都已经在 CI 里用真实消费者",
        "程序链接并跑过下载测试（本地 HTTP 字节比对、真实域名解析、HTTPS/TLS）。",
        "",
        "| 平台 | 包版本 | 上游 commit | 静态库大小 |",
        "| --- | --- | --- | --- |",
    ]
    for _, meta in entries:
        lib_bytes = meta.get("aria2.lib bytes") or meta.get("libaria2.a bytes") or "?"
        try:
            size = f"{int(lib_bytes) / 1024 / 1024:.1f} MiB"
        except ValueError:
            size = lib_bytes
        platform = meta.get("platform", "?")
        commit = (meta.get("upstream-commit") or "?")[:12]
        version = meta.get("package-version", "?")
        lines.append(f"| {platform} | {version} | `{commit}` | {size} |")

    lines += [
        "",
        "## 说明",
        "",
        "- 只面向 HTTP/HTTPS：BitTorrent、Metalink、WebSocket、XML-RPC、SFTP、SQLite cookie 均未编译",
        "- DNS 走系统解析器（`getaddrinfo`），不编译 c-ares：`hosts`、`nsswitch`、",
        "  `systemd-resolved`、VPN 分流、系统级 DoH 都能生效",
        "- Windows 包使用 `/MT`（静态 CRT），消费方必须同样使用 `/MT`",
        "",
        "<details><summary>各平台构建元数据</summary>",
        "",
    ]
    for meta_file, _ in entries:
        lines += ["```", meta_file.read_text(encoding="utf-8").rstrip(), "```", ""]
    lines += ["</details>", ""]

    output.write_text("\n".join(lines), encoding="utf-8")
    print(output.read_text(encoding="utf-8"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
