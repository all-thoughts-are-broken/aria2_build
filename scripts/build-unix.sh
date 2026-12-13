#!/usr/bin/env bash
#
# 构建 aria2 最小静态库包（Linux / macOS），只面向 HTTP/HTTPS。
#
# 用法：
#   build-unix.sh <linux|macos> <package-version> <work-dir> <output-dir> [aria2-ref] [package-name]
#
# 产出：<output-dir>/<package-name>/
#   include/aria2/aria2.h
#   lib/libaria2.a
#   cmake/Aria2Config.cmake  cmake/Aria2ConfigVersion.cmake
#   METADATA.txt             LICENSE.*
#
# 注意：
#   * package-version 必须是纯数字（1.37.0），不能是 release tag（v1.37.0-1），
#     否则写进 Aria2ConfigVersion.cmake 后 find_package 带版本号会直接失败。
#   * 不编译 c-ares：DNS 走系统解析器（getaddrinfo），见 README「关于 DNS」。
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
用法: build-unix.sh <linux|macos> <package-version> <work-dir> <output-dir> [aria2-ref] [package-name]
  package-version  纯数字语义版本，例如 1.37.0
  aria2-ref        aria2 的分支/tag/commit，默认 master
  package-name     包内顶层目录名，默认 aria2-minimal-<version>-<platform>
EOF
}

if [[ $# -lt 4 || $# -gt 6 ]]; then
  usage
  exit 1
fi

platform="$1"
package_version="$2"
work_dir="$3"
output_dir="$4"
aria2_ref="${5:-master}"
package_name="${6:-aria2-minimal-${package_version}-${platform}}"

case "$platform" in
  linux|macos) ;;
  *) echo "不支持的平台: $platform" >&2; usage; exit 1 ;;
esac

# release tag 和包版本是两件事，混用会让 find_package(Aria2 1.x) 永远失败
if [[ ! "$package_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "package-version 必须是 1.37.0 这种纯数字格式，收到: $package_version" >&2
  exit 1
fi
version_major="${package_version%%.*}"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${script_dir}/.." && pwd)"

aria2_repo_url="${ARIA2_REPO_URL:-https://github.com/aria2/aria2.git}"
aria2_local_source="${ARIA2_SOURCE_DIR:-${repo_root}/aria2}"
source_origin="$aria2_repo_url"
is_local_source=0
if [[ -d "${aria2_local_source}/.git" ]]; then
  source_origin="$aria2_local_source"
  is_local_source=1
fi

source_dir="${work_dir}/aria2-source"
build_dir="${work_dir}/build-${platform}"
install_dir="${work_dir}/install-${platform}"
package_dir="${output_dir}/${package_name}"

mkdir -p "$work_dir" "$output_dir"
rm -rf "$source_dir" "$build_dir" "$install_dir" "$package_dir"

echo "==> 克隆 aria2（${source_origin} @ ${aria2_ref}）"
if [[ "$aria2_ref" =~ ^[0-9a-f]{40}$ ]]; then
  # 支持直接钉 commit：--branch 不认 SHA，只能先克隆再 checkout
  git clone --filter=blob:none "$source_origin" "$source_dir"
  git -C "$source_dir" checkout --detach "$aria2_ref"
elif [[ "$is_local_source" -eq 1 ]]; then
  git clone --branch "$aria2_ref" "$source_origin" "$source_dir"
else
  git clone --depth 1 --branch "$aria2_ref" "$source_origin" "$source_dir"
fi

# 记录真正构建的 commit：ref 是可变的，只有 SHA 才能复现
upstream_commit="$(git -C "$source_dir" rev-parse HEAD)"
upstream_describe="$(git -C "$source_dir" describe --tags --always 2>/dev/null || echo "$upstream_commit")"
echo "    上游 commit: ${upstream_commit}"

if [[ "$platform" == "macos" && -z "${LIBTOOLIZE:-}" ]] && command -v glibtoolize >/dev/null 2>&1; then
  export LIBTOOLIZE=glibtoolize
fi

echo "==> autoreconf"
pushd "$source_dir" >/dev/null
autoreconf -fi
popd >/dev/null

# -g0：静态库不需要调试信息。带 -g 的 libaria2.a 约 160MB，去掉后只有几 MB。
export CFLAGS="${CFLAGS:-} -O2 -g0"
export CXXFLAGS="${CXXFLAGS:-} -O2 -g0"

common_args=(
  "--prefix=${install_dir}"
  "--enable-libaria2"
  "--enable-static"
  "--disable-shared"
  "--disable-bittorrent"
  "--disable-metalink"
  "--disable-websocket"
  "--without-libxml2"
  "--without-libexpat"
  "--without-libssh2"
  "--without-sqlite3"
  # 不编 c-ares：DNS 交给系统解析器（hosts / nsswitch / DoH / VPN 分流都能生效）
  "--without-libcares"
  # 关闭 NLS：否则 macOS 上会链接 brew 的 libintl，静态包里留下
  # _libintl_* 未解析符号，消费方链接直接失败。库不需要翻译。
  "--disable-nls"
  "--without-libnettle"
  "--without-libgmp"
  "--without-libgcrypt"
)

extra_args=()
case "$platform" in
  linux)
    extra_args=(
      "--with-openssl"
      "--without-gnutls"
      "--without-appletls"
      "--without-wintls"
    )
    ;;
  macos)
    extra_args=(
      "--without-openssl"
      "--without-gnutls"
      "--without-wintls"
    )
    ;;
esac

mkdir -p "$build_dir"
pushd "$build_dir" >/dev/null

echo "==> configure"
"${source_dir}/configure" "${common_args[@]}" "${extra_args[@]}"

build_jobs="$(
  getconf _NPROCESSORS_ONLN 2>/dev/null ||
  sysctl -n hw.logicalcpu 2>/dev/null ||
  echo 4
)"

echo "==> make -j${build_jobs}"
make -j"${build_jobs}"
make install
popd >/dev/null

# ---- 打包 ----------------------------------------------------------------

mkdir -p "${package_dir}/include/aria2" "${package_dir}/lib" "${package_dir}/cmake"

cp "${install_dir}/include/aria2/aria2.h" "${package_dir}/include/aria2/aria2.h"

built_lib="${install_dir}/lib/libaria2.a"
if [[ ! -f "$built_lib" ]]; then
  echo "没有找到 libaria2.a（${built_lib}）" >&2
  exit 1
fi
cp "$built_lib" "${package_dir}/lib/libaria2.a"

# 二次保险：-g0 已经生效时这一步几乎不减体积；万一上游覆盖了 CFLAGS 也能兜住。
before_size="$(wc -c < "${package_dir}/lib/libaria2.a")"
# -g0 已经把调试信息关掉了，这里只是兜底（万一上游覆盖了 CFLAGS）。
# macOS 的 strip 对归档反而会变大（实测 4280 KiB -> 4647 KiB），所以只在 Linux 上做。
if [[ "$platform" == "linux" ]]; then
  strip --strip-debug "${package_dir}/lib/libaria2.a" 2>/dev/null || true
fi
after_size="$(wc -c < "${package_dir}/lib/libaria2.a")"
echo "    libaria2.a: $((before_size / 1024)) KiB -> $((after_size / 1024)) KiB"

cp "${source_dir}/COPYING" "${package_dir}/LICENSE.aria2.txt"
if [[ -f "${source_dir}/LICENSE.OpenSSL" ]]; then
  cp "${source_dir}/LICENSE.OpenSSL" "${package_dir}/LICENSE.OpenSSL.txt"
fi

# ---- CMake 包 ------------------------------------------------------------

cat > "${package_dir}/cmake/Aria2ConfigVersion.cmake" <<EOF
set(PACKAGE_VERSION "${package_version}")

# SameMajorVersion 语义：1.x 之间视为兼容，跨大版本不兼容。
if(PACKAGE_VERSION VERSION_LESS PACKAGE_FIND_VERSION)
  set(PACKAGE_VERSION_COMPATIBLE FALSE)
elseif(PACKAGE_FIND_VERSION_MAJOR STREQUAL "${version_major}")
  set(PACKAGE_VERSION_COMPATIBLE TRUE)
  if(PACKAGE_FIND_VERSION VERSION_EQUAL PACKAGE_VERSION)
    set(PACKAGE_VERSION_EXACT TRUE)
  endif()
else()
  set(PACKAGE_VERSION_COMPATIBLE FALSE)
endif()
EOF

if [[ "$platform" == "linux" ]]; then
  cat > "${package_dir}/cmake/Aria2Config.cmake" <<'EOF'
get_filename_component(_ARIA2_PREFIX "${CMAKE_CURRENT_LIST_DIR}/.." ABSOLUTE)

include(CMakeFindDependencyMacro)
find_dependency(ZLIB)
# libaria2.a 里用了 SSL_PROVIDER_load 等 OpenSSL 3.x 才有的符号
find_dependency(OpenSSL 3.0)
find_dependency(Threads)

if(NOT TARGET Aria2::aria2)
  add_library(Aria2::aria2 STATIC IMPORTED)
  set_target_properties(Aria2::aria2 PROPERTIES
    IMPORTED_LOCATION "${_ARIA2_PREFIX}/lib/libaria2.a"
    IMPORTED_LINK_INTERFACE_LANGUAGES "CXX"
    INTERFACE_INCLUDE_DIRECTORIES "${_ARIA2_PREFIX}/include"
    INTERFACE_LINK_LIBRARIES
      "ZLIB::ZLIB;OpenSSL::SSL;OpenSSL::Crypto;Threads::Threads")
endif()

unset(_ARIA2_PREFIX)
EOF
else
  cat > "${package_dir}/cmake/Aria2Config.cmake" <<'EOF'
get_filename_component(_ARIA2_PREFIX "${CMAKE_CURRENT_LIST_DIR}/.." ABSOLUTE)

include(CMakeFindDependencyMacro)
find_dependency(ZLIB)
find_dependency(Threads)

find_library(_ARIA2_FRAMEWORK_COREFOUNDATION CoreFoundation REQUIRED)
find_library(_ARIA2_FRAMEWORK_SECURITY Security REQUIRED)

if(NOT TARGET Aria2::aria2)
  add_library(Aria2::aria2 STATIC IMPORTED)
  set_target_properties(Aria2::aria2 PROPERTIES
    IMPORTED_LOCATION "${_ARIA2_PREFIX}/lib/libaria2.a"
    IMPORTED_LINK_INTERFACE_LANGUAGES "CXX"
    INTERFACE_INCLUDE_DIRECTORIES "${_ARIA2_PREFIX}/include"
    INTERFACE_LINK_LIBRARIES
      "ZLIB::ZLIB;Threads::Threads;${_ARIA2_FRAMEWORK_COREFOUNDATION};${_ARIA2_FRAMEWORK_SECURITY}")
endif()

unset(_ARIA2_FRAMEWORK_COREFOUNDATION)
unset(_ARIA2_FRAMEWORK_SECURITY)
unset(_ARIA2_PREFIX)
EOF
fi

# ---- 元数据 --------------------------------------------------------------

if command -v sha256sum >/dev/null 2>&1; then
  lib_sha256="$(sha256sum "${package_dir}/lib/libaria2.a" | awk '{print $1}')"
else
  lib_sha256="$(shasum -a 256 "${package_dir}/lib/libaria2.a" | awk '{print $1}')"
fi

# 用 sed -n '1p' 而不是 head -1：head 会提前关闭管道，配合 pipefail 会让
# 上游命令收到 SIGPIPE，`|| echo unknown` 就会把 "unknown" 追加到结果里。
compiler_line="$( { ${CXX:-c++} --version 2>/dev/null || true; } | sed -n '1p')"
[[ -n "$compiler_line" ]] || compiler_line="unknown"
glibc_line="unknown"
if [[ "$platform" == "linux" ]]; then
  glibc_line="$(ldd --version 2>&1 | sed -n '1p' || true)"
  [[ -n "$glibc_line" ]] || glibc_line="unknown"
fi

cat > "${package_dir}/METADATA.txt" <<EOF
package          : ${package_name}
package-version  : ${package_version}
platform         : ${platform}
built-at         : $(date -u +%Y-%m-%dT%H:%M:%SZ)

upstream         : aria2 ${upstream_describe}
upstream-url     : https://github.com/aria2/aria2
upstream-commit  : ${upstream_commit}
upstream-ref     : ${aria2_ref}

compiler         : ${compiler_line}
glibc            : ${glibc_line}
libaria2.a sha256: ${lib_sha256}
libaria2.a bytes : ${after_size}

features         : HTTP/HTTPS only
  - disabled     : bittorrent, metalink, websocket, xml-rpc, sftp/libssh2,
                   sqlite cookie db, expat/libxml2, c-ares
  - tls          : $([[ "$platform" == "linux" ]] && echo "OpenSSL 3.x (system, --ca-certificate honoured)" || echo "AppleTLS (system store; --ca-certificate is ignored)")
  - zlib         : system

dns              : system resolver via getaddrinfo (no c-ares)
                   -> hostname resolution follows /etc/hosts, nsswitch, systemd-resolved,
                      VPN/split-DNS and system-level DoH
EOF

echo "==> 包已生成: ${package_dir}"
