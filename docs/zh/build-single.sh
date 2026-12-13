#!/usr/bin/env bash
# 把分章文档拼成一个单文件，便于离线阅读和全文搜索。
# 用法：./build-single.sh  →  生成 libaria2-中文手册.md
set -euo pipefail
cd "$(dirname "$0")"

out="libaria2-中文手册.md"
files=(
  01-快速开始.md
  02-核心概念.md
  03-API参考.md
  04-下载选项.md
  05-进度与事件.md
  06-构建与打包.md
  07-已知限制.md
)

for f in "${files[@]}"; do
  [ -f "$f" ] || { echo "缺少 $f" >&2; exit 1; }
done

{
  printf '%s\n\n' '# libaria2 中文手册'
  printf '%s\n' '> 单文件版，由 `build-single.sh` 从 `docs/zh/` 下的分章文件生成，请勿直接编辑。'
  printf '%s\n' '> 配套本仓库发布的静态包（HTTP/HTTPS 最小构建）。'
  printf '\n%s\n\n' '## 目录'
  for f in "${files[@]}"; do
    printf '%s\n' "- $(grep -m1 '^# ' "$f" | sed 's/^# //')"
  done
  printf '\n%s\n' '---'
  for f in "${files[@]}"; do
    printf '\n\n<!-- ==================== %s ==================== -->\n\n' "$f"
    sed -E 's/^# (.*)$/## \1/' "$f" | grep -vE '^(下一章|上一章)：'
  done
} > "$out"

echo "已生成 $out（$(wc -l < "$out") 行，$(du -h "$out" | cut -f1)）"
