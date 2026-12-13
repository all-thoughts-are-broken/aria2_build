# aria2 Minimal Static Packages

只负责打包的仓库，不提交上游源码。GitHub Actions 在构建时拉取 [aria2](https://github.com/aria2/aria2)（Linux / macOS）
和 [Mile.Aria2](https://github.com/ProjectMile/Mile.Aria2)（Windows MSVC `/MT`），产出**面向 HTTP/HTTPS 的静态库包**。

**每次发布前都会用生成的包真编一个消费者程序跑三类测试**：本地 HTTP 字节级比对、真实域名解析、真实 HTTPS。
只有测试通过才会发版。

中文文档：[docs/zh/README.md](docs/zh/README.md)

---

## 中文

### 包里有什么

```text
aria2-minimal-<版本>-<平台>/
├── include/aria2/aria2.h
├── lib/
│   ├── libaria2.a            # Linux / macOS
│   └── aria2.lib, zlib.lib   # Windows
├── cmake/
│   ├── Aria2Config.cmake
│   └── Aria2ConfigVersion.cmake
├── METADATA.txt              # 上游 commit、编译器、体积、sha256
└── LICENSE.*
```

### 怎么用

```cmake
cmake_minimum_required(VERSION 3.20)
project(app CXX)
set(CMAKE_CXX_STANDARD 17)

if(POLICY CMP0091)
  cmake_policy(SET CMP0091 NEW)
endif()
# Windows 包是 /MT 编的，消费方必须一致，否则 LNK2038
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

list(APPEND CMAKE_PREFIX_PATH "path/to/aria2-minimal-1.37.0-linux")
find_package(Aria2 1.37 REQUIRED)

add_executable(app main.cpp)
target_link_libraries(app PRIVATE Aria2::aria2)
```

`find_package` 的版本号语义是 **SameMajorVersion**：请求 `1.37` 或更低（如 `1.0`）能匹配 1.37.0 的包；
请求 `1.40`（更高的小版本）或 `2.0`（跨大版本）会被拒绝。

### 能力范围

| 项 | 状态 |
| --- | --- |
| HTTP / HTTPS 下载 | ✅ 完整 |
| FTP | ⚠️ 上游没有单独的编译开关，能编进来但不在承诺范围内（请只传 `http(s)://`） |
| BitTorrent / Metalink | ❌ 未编译 |
| WebSocket / XML-RPC | ❌ 未编译 |
| SFTP (libssh2) | ❌ 未编译 |
| SQLite Cookie DB | ❌ 未编译 |
| c-ares（异步 DNS） | ❌ 未编译，见下 |
| NLS（国际化翻译） | ❌ 关闭：避免依赖 libintl，库里也不需要翻译 |

被裁掉的 API 仍在头文件里，但调用会失败。

### 关于 DNS（重要）

本包**不编译 c-ares**，DNS 走操作系统解析器（`getaddrinfo`）。这不是偷懒，是实测结论：

- c-ares 是独立的 DNS 客户端，只读一份静态配置（Linux 的 `/etc/resolv.conf`、Windows 的注册表），
  然后自己发明文 UDP 53
- 它**不读** `/etc/hosts`、不参与 NSS、不认 systemd-resolved 的 stub 之外的形态、无视 VPN 分流、
  无视 Windows NRPT、无视系统级 DoH/DoT
- 遇到不认识的 nameserver 形态（例如国内常见的 `fe80::1%eth0` 这种带 zone 的 IPv6 地址）会**静默丢弃**，
  最后报 `Could not contact DNS servers`

同一台机器、同一域名实测：`aria2c --async-dns=true`（c-ares）失败，`--async-dns=false`（系统解析器）成功。

代价是：**`--async-dns` 和 `--async-dns-server` 在本包里不可用**（编译期就没了，传了会报 unrecognized option），
解析是同步的（会阻塞事件循环）。详见 [docs/zh/07-已知限制.md](docs/zh/07-已知限制.md)。

### 测试

`scripts/test-package.sh` / `scripts/test-package.ps1` 会拿包编一个消费者程序，跑：

1. **本地 HTTP**：起一个 `python3 -m http.server`，下载 200 KB 固定内容的文件，逐字节比对（不依赖外网）
2. **真实域名**：`http://www.baidu.com/`，验证系统解析器这条路是通的
3. **真实 HTTPS**：`https://www.baidu.com/`，验证 TLS 与 CA

`SKIP_NETWORK_TESTS=1` 可跳过 2、3（离线环境）。

### 构建环境

| 平台 | 环境 | 产物 | TLS 后端 |
| --- | --- | --- | --- |
| linux-x64 | `debian:bookworm` 容器（GCC 12，glibc 2.36） | `libaria2.a`，5.8 MB | OpenSSL 3.x |
| macos-x64 | `macos-15-intel`（Apple Clang） | `libaria2.a`，4.5 MB | AppleTLS（系统钥匙串） |
| windows-x64 | `windows-2022`（MSVC，`/MT`） | `aria2.lib` 18.7 MB + `zlib.lib` | WinTLS / Schannel（系统证书存储） |

后两个后端认系统证书存储，**`--ca-certificate` 会被忽略**；要统一个 CA 配置请走 Linux，或改 Mile.Aria2 的编译配置。

Linux 特意在 Debian 12 容器里构建：如果在 `ubuntu-24.04`（glibc 2.39）上编，
产物会带上 `__isoc23_strtol` 这类新符号，Debian 12 / Ubuntu 22.04 的用户链接时会直接失败。

调试信息在构建时就关掉了（`-g0` / `DebugInformationFormat=None`），静态库体积变化：

| 平台 | 之前 | 现在 |
| --- | --- | --- |
| Linux | 156 MB | 5.8 MB |
| macOS | 87 MB | 4.5 MB |
| Windows | 57.6 MB | 18.7 MB |

### 触发构建

- **CI**（`.github/workflows/ci.yml`）：push 到 `main` / PR 时自动跑三平台构建 + 测试，不发版
- **发版**（`.github/workflows/release.yml`）：手动触发

发版输入：

| 输入 | 说明 |
| --- | --- |
| `release_tag` | GitHub Release 标签，例如 `v1.37.0-1` |
| `package_version` | **纯数字**语义版本（例如 `1.37.0`），写进 `Aria2ConfigVersion.cmake`。填成 tag 会导致 `find_package(Aria2 1.x)` 失败 |
| `aria2_ref` | aria2 的分支/tag/commit，默认 `master` |
| `mile_aria2_ref` | Mile.Aria2 的分支/tag/commit，默认 `main` |
| `skip_network_tests` | 跳过公网测试 |

发版流程会：构建 → 测试 → 打 zip + sha256 → 发布 → **把产物重新拉下来校验 checksum**。
每个包内的 `METADATA.txt` 记录了解析后的上游 commit（分支名是可变的，只有 commit 能复现）。

### 本地调试

```bash
# 若仓库根目录下存在本地 aria2/ 或 Mile.Aria2/ 仓库，脚本会优先用它
bash scripts/build-unix.sh linux 1.37.0 .work .dist master aria2-minimal-1.37.0-linux
bash scripts/test-package.sh .dist/aria2-minimal-1.37.0-linux .verify
```

```powershell
./scripts/build-windows.ps1 -PackageVersion 1.37.0 -WorkDir .work -OutputDir .dist `
  -MileAria2Ref main -PackageName aria2-minimal-1.37.0-windows-x64-msvc-mt
./scripts/test-package.ps1 -PackageDir .dist/aria2-minimal-1.37.0-windows-x64-msvc-mt -WorkDir .verify
```

---

## English

A packaging-only repository. CI clones [aria2](https://github.com/aria2/aria2) for Linux/macOS and
[Mile.Aria2](https://github.com/ProjectMile/Mile.Aria2) for Windows (MSVC `/MT`), and produces
**HTTP/HTTPS-oriented static library packages**.

**Every release is gated by a real consumer build**: the packaged library is linked into a small
program that downloads over local HTTP (byte-exact assertion), a real hostname (system resolver),
and HTTPS (TLS + CA).

Chinese documentation: [docs/zh/README.md](docs/zh/README.md).

### Layout

```text
aria2-minimal-<version>-<platform>/
├── include/aria2/aria2.h
├── lib/            libaria2.a   or   aria2.lib + zlib.lib
├── cmake/          Aria2Config.cmake, Aria2ConfigVersion.cmake
├── METADATA.txt    upstream commit, compiler, size, sha256
└── LICENSE.*
```

### Usage

```cmake
find_package(Aria2 1.37 REQUIRED)          # SameMajorVersion semantics
target_link_libraries(app PRIVATE Aria2::aria2)
```

On Windows set `CMAKE_MSVC_RUNTIME_LIBRARY` to `MultiThreaded$<$<CONFIG:Debug>:Debug>` (policy CMP0091
must be NEW) — the package is built with the static CRT.

### Scope

HTTP/HTTPS only. BitTorrent, Metalink, WebSocket, XML-RPC, SFTP/libssh2, SQLite cookie DB and c-ares
are not compiled. Trimmed APIs remain in the header and simply fail when called.

### DNS

No c-ares: name resolution goes through the OS resolver (`getaddrinfo`). c-ares only reads a static
configuration and speaks plain UDP 53 — it ignores `/etc/hosts`, NSS, VPN split DNS, Windows NRPT and
system-level DoH, and it silently drops nameserver entries it cannot parse (e.g. scoped IPv6 addresses
`fe80::1%eth0`, common behind Chinese routers). Measured on one machine with one hostname:
`--async-dns=true` failed with `Could not contact DNS servers` while `--async-dns=false` succeeded.

Consequence: `--async-dns` / `--async-dns-server` are unavailable in these packages and resolution is
synchronous. See [docs/zh/07-已知限制.md](docs/zh/07-已知限制.md).

### Build environment

| Platform | Environment | Artefact |
| --- | --- | --- |
| linux-x64 | `debian:bookworm` container (GCC 12, glibc 2.36) | `libaria2.a` (~6 MB) |
| macos-x64 | `macos-15-intel` (Apple Clang, Apple TLS) | `libaria2.a` |
| windows-x64 | `windows-2022` (MSVC, `/MT`) | `aria2.lib` + `zlib.lib` |

Debug info is disabled at build time (`-g0` / `DebugInformationFormat=None`), which takes the Linux
archive from 156 MB down to 6 MB.

### Workflows

- `ci.yml` — build + test all three platforms on push/PR, never publishes
- `release.yml` — manual: build → test → zip + sha256 → publish → re-download and verify checksums
