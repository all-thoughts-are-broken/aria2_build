#!/usr/bin/env bash
#
# 用生成的包编译一个消费者程序并跑三类测试：
#   1) 本地 HTTP：确定性断言（字节数 + 内容逐字节比对），不依赖外网
#   2) 真实域名 HTTP：验证系统解析器（getaddrinfo）
#   3) 真实 HTTPS：验证 TLS 与 CA
#
# 用法: test-package.sh <package-dir> <work-dir>
#   SKIP_NETWORK_TESTS=1  跳过 2/3（离线环境）
#   SMOKE_PROXY=...       给 aria2 指定代理（本地调试用，CI 不需要）
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "用法: $0 <package-dir> <work-dir>" >&2
  exit 1
fi

package_dir="$(cd "$1" && pwd)"
work_dir="$2"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
consumer_src="${script_dir}/../tests/consumer"

build_dir="${work_dir}/consumer-build"
fixture_dir="${work_dir}/fixture"
port="${SMOKE_HTTP_PORT:-18765}"

rm -rf "$build_dir" "$fixture_dir"
mkdir -p "$fixture_dir"

# 固定内容的测试文件，便于逐字节比对
python3 - "$fixture_dir/blob.bin" <<'PY'
import sys
data = bytes((i * 37 + 11) % 256 for i in range(200000))
with open(sys.argv[1], "wb") as f:
    f.write(data)
PY

server_log="${work_dir}/http-server.log"
python3 -m http.server "$port" --bind 127.0.0.1 --directory "$fixture_dir" >"$server_log" 2>&1 &
server_pid=$!
trap 'kill "$server_pid" 2>/dev/null || true' EXIT

# 等到真的能访问再继续：直接 sleep 1 在慢一点的 runner 上会假失败
ready=0
for _ in $(seq 1 50); do
  if curl -fsS -o /dev/null "http://127.0.0.1:${port}/blob.bin" 2>/dev/null; then
    ready=1
    break
  fi
  sleep 0.2
done
if [[ "$ready" -ne 1 ]]; then
  echo "本地 HTTP 服务没有起来，服务端日志：" >&2
  cat "$server_log" >&2 || true
  exit 1
fi

echo "==> 编译消费者（CMAKE_PREFIX_PATH=${package_dir}）"
cmake -S "$consumer_src" -B "$build_dir" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_PREFIX_PATH="$package_dir" \
  -DAria2_DIR="$package_dir/cmake" >/dev/null
cmake --build "$build_dir" --parallel

exe="${build_dir}/bin/aria2_smoke"
if [[ ! -x "$exe" ]]; then
  echo "没有生成 $exe" >&2
  exit 1
fi

echo
echo "== [1/3] 本地 HTTP + 字节级断言"
"$exe" "http://127.0.0.1:${port}/blob.bin" "${work_dir}/out-http" 200000
cmp "${fixture_dir}/blob.bin" "${work_dir}/out-http/got.bin"
echo "   内容一致 ✅"

if [[ "${SKIP_NETWORK_TESTS:-0}" == "1" ]]; then
  echo
  echo "== 已跳过公网测试（SKIP_NETWORK_TESTS=1）"
  exit 0
fi

echo
echo "== [2/3] 真实域名（系统解析器 getaddrinfo）"
"$exe" "http://www.baidu.com/" "${work_dir}/out-dns"

echo
echo "== [3/3] 真实 HTTPS（TLS + CA）"
"$exe" "https://www.baidu.com/" "${work_dir}/out-tls"

echo
echo "全部测试通过 ✅"
