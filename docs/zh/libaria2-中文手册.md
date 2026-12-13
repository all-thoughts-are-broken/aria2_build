# libaria2 中文手册

> 单文件版，由 `build-single.sh` 从 `docs/zh/` 下的分章文件生成，请勿直接编辑。
> 配套本仓库发布的静态包（HTTP/HTTPS 最小构建）。

## 目录

- 01 快速开始
- 02 核心概念
- 03 API 参考
- 04 下载选项
- 05 进度与事件
- 06 构建与打包
- 07 已知限制与坑

---


<!-- ==================== 01-快速开始.md ==================== -->

## 01 快速开始

## 1. 包结构

```text
aria2-minimal-<版本>-<平台>/
├── include/aria2/aria2.h      # 唯一的公开头文件（注意：它是 C++ 头，含 <string>/<vector>）
├── lib/
│   ├── libaria2.a             # Linux / macOS
│   └── aria2.lib, zlib.lib    # Windows
├── cmake/
│   ├── Aria2Config.cmake
│   └── Aria2ConfigVersion.cmake
├── METADATA.txt               # 上游 commit、编译器、体积、sha256
└── LICENSE.*
```

## 2. CMake 引入

```cmake
cmake_minimum_required(VERSION 3.20)
project(app CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

if(POLICY CMP0091)
  cmake_policy(SET CMP0091 NEW)          # 允许用 CMAKE_MSVC_RUNTIME_LIBRARY 控制 CRT
endif()

## Windows 包是 /MT 编的；Linux/macOS 这行无副作用，可以统一写上
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

list(APPEND CMAKE_PREFIX_PATH "path/to/aria2-minimal-1.37.0-linux")
find_package(Aria2 1.37 REQUIRED)

add_executable(app main.cpp)
target_link_libraries(app PRIVATE Aria2::aria2)
```

版本语义是 **SameMajorVersion**：请求 `1.37`（或更低的 `1.0`）能匹配 1.37.0 的包；
请求 `1.40`（更高的小版本）和 `2.0`（跨大版本）都会被拒绝。

Linux 上 `Aria2Config.cmake` 内部会 `find_dependency(ZLIB / OpenSSL 3.0 / Threads)`，
macOS 会找 `CoreFoundation` 与 `Security` 框架，所以**不需要**你手动再链这些库。

## 3. 最小可运行程序

下面这段就是仓库里的 `tests/consumer/smoke.cpp` 的核心（CI 每次都会跑它）：

```cpp
#include <aria2/aria2.h>

#include <cstdio>
#include <filesystem>
#include <string>

int main(int argc, char **argv) {
    if (argc < 3) {
        std::fprintf(stderr, "usage: %s <url> <out-dir>\n", argv[0]);
        return 2;
    }
    const std::string url = argv[1];
    const std::filesystem::path out_dir = argv[2];

    std::error_code ec;
    std::filesystem::create_directories(out_dir, ec);

    if (aria2::libraryInit() != 0) {          // ① 全局初始化
        std::fprintf(stderr, "libraryInit failed\n");
        return 1;
    }

    aria2::SessionConfig config;
    config.keepRunning = false;               // 队列空了就让 run() 返回

    // ② 全局选项：dir 是"整个会话"的落盘目录
    aria2::KeyVals global_options = {
        {"dir", out_dir.string()},
        {"console-log-level", "error"},
        {"summary-interval", "0"},
    };

    aria2::Session *session = aria2::sessionNew(global_options, config);
    if (session == nullptr) return 1;

    // ③ 单任务选项：out 必须给 addUri，放全局会被静默忽略
    aria2::KeyVals per_download = {{"out", "got.bin"}};
    aria2::A2Gid gid;
    if (aria2::addUri(session, &gid, {url}, per_download) != 0) {
        aria2::sessionFinal(session);
        return 1;
    }

    // ④ 跑事件循环，直到没有任务
    aria2::run(session, aria2::RUN_DEFAULT);

    aria2::sessionFinal(session);             // ⑤ 收尾（会保存 .aria2 控制文件等）
    aria2::libraryDeinit();
    return 0;
}
```

编译：

```sh
cmake -S . -B build -DCMAKE_PREFIX_PATH=/path/to/aria2-minimal-1.37.0-linux
cmake --build build
./build/aria2_smoke https://example.com/ ./out
```

## 4. 五个生命周期点

| 顺序 | 调用 | 说明 |
| --- | --- | --- |
| ① | `libraryInit()` | 进程内调用一次，返回 0 表示成功 |
| ② | `sessionNew(options, config)` | 建一个会话（相当于一个 aria2 实例），可建多个 |
| ③ | `addUri(session, &gid, uris, options)` | 加任务，拿到 GID |
| ④ | `run(session, mode)` | 驱动事件循环 |
| ⑤ | `sessionFinal(session)` / `libraryDeinit()` | 释放 |

**顺序不能乱，也不能漏**：尤其是 `sessionFinal()` 没调，`.aria2` 控制文件不会落盘，断点续传就废了。

## 5. 命令行也是一样的模型

`aria2c url -d dir -o name` 与上面的代码一一对应：

| 代码 | 命令行 |
| --- | --- |
| `{"dir", ...}`（全局） | `-d dir` |
| `{"out", ...}`（单任务） | `-o name` |
| `addUri(...)` | 位置参数 `url` |
| `run(..., RUN_DEFAULT)` | 默认行为（跑到完） |

---



<!-- ==================== 02-核心概念.md ==================== -->

## 02 核心概念

libaria2 的模型和你熟悉的多线程下载库不一样：**它把 aria2 的守护进程塞进了你的进程里**，你负责驱动它的事件循环。

---

## 1. 四层对象

```
libraryInit()            进程级初始化（只做一次）
   └── Session           一个"aria2 实例"，持有全局选项、任务队列、事件循环
          └── A2Gid      每个下载任务的 ID（20 字节，可转 40 位十六进制）
                 └── DownloadHandle   查询单个任务的状态（用完要 delete）
```

- 一个进程可以有多个 `Session`（各自独立的队列和选项），但 `libraryInit/libraryDeinit` 是进程级的；
- `A2Gid` 是值类型，可以拷贝、比较，`aria2::gidToHex()` 转字符串；
- `DownloadHandle` 是**查询快照**，`getDownloadHandle()` 拿到的必须用 `deleteDownloadHandle()` 释放。

## 2. 两种运行模式

`run()` 是整个库的核心：

```cpp
enum RUN_MODE {
  RUN_DEFAULT,   // 一直跑到没有任务为止
  RUN_ONCE       // 做一轮事件轮询就返回（约 1 秒超时）
};
```

返回值语义（官方注释）：

| 情况 | 返回 |
| --- | --- |
| `RUN_DEFAULT` 且任务全部结束 | `0` |
| `RUN_ONCE` 且还有任务 | `1`（调用方需要继续调） |
| `RUN_ONCE` 且没有任务了 | `0` |
| 出错 | 负数 |

所以有两种典型用法：

**① 一次性下载（脚本 / 批处理）**

```cpp
aria2::SessionConfig config;
config.keepRunning = false;
// ... addUri ...
aria2::run(session, aria2::RUN_DEFAULT);   // 阻塞直到全部完成
```

**② 常驻服务（要同时响应 UI / 网络）**

```cpp
aria2::SessionConfig config;
config.keepRunning = true;                 // 即使队列空了，RUN_ONCE 也返回 1

while (running) {
    aria2::run(session, aria2::RUN_ONCE);  // 每次最多阻塞 ~1 秒
    processUiEvents();                     // 你自己的主循环
}
aria2::shutdown(session);                  // 让 run() 尽快返回
```

`keepRunning = true` 的语义是"像 RPC 服务那样一直活着"：队列空了 `run(RUN_ONCE)` 仍返回 1，
必须靠 `shutdown()` 才能退出。

## 3. 选项分两类，放错位置会静默失效（最常见的坑）

aria2 的选项分**全局**和**单任务**两种，通过不同入口传入：

```cpp
// 全局选项：sessionNew 的第二个参数
aria2::KeyVals global = {
    {"dir", "/data/downloads"},          // 落盘目录（全局）
    {"max-concurrent-downloads", "3"},   // 并发任务数（全局）
    {"console-log-level", "warn"},       // 日志级别（全局）
};
aria2::Session *s = aria2::sessionNew(global, config);

// 单任务选项：addUri 的第四个参数
aria2::KeyVals per = {
    {"out", "movie.mp4"},                // 输出文件名（单任务）
    {"split", "8"},                      // 分片数（单任务）
    {"header", "Referer: https://example.com/"},  // 自定义请求头（单任务）
};
aria2::addUri(s, &gid, {"https://example.com/movie.mp4"}, per);
```

**放错的后果**：不报错、不生效。比如把 `out` 放进全局选项，文件不会叫 `movie.mp4`，
而是按 URL 自动命名（目录 URL 会变成 `index.html`）。我就踩过这个坑。

判断标准：**"这个参数对每个任务可能不同吗？"** 不同 → 单任务；整个会话统一 → 全局。
`aria2c --help` 里每个选项都标了类别，也可以用 `aria2::changeGlobalOption()` 在运行时改全局项。

## 4. 任务状态机

```
WAITING ──▶ ACTIVE ──▶ COMPLETE
   │           │
   │           ├──▶ ERROR      （可重试，max-tries 控制）
   └──▶ PAUSED ┘
```

对应的枚举是 `DOWNLOAD_ACTIVE / WAITING / PAUSED / COMPLETE / ERROR / REMOVED`。

注意：**任务"结束"不等于成功**。`run()` 返回 0 只代表"没有待处理任务了"，
要判断成败必须看 `DownloadHandle::getStatus()`（`COMPLETE` / `ERROR`）或 `getErrorCode()`。

## 5. 线程安全

- `Session` **不是线程安全的**。所有 `run/addUri/pause/...` 调用都必须在同一个线程（驱动事件循环的那个）；
- 想在别的线程控制下载，最省事的做法是往队列里塞命令（或者用自己的 mutex 串行化，但别在回调里阻塞）；
- 事件回调（`downloadEventCallback`）**在 `run()` 的线程里同步执行**，回调里不要做耗时操作，否则会卡住所有下载。

## 6. 回调与信号

```cpp
config.useSignalHandler = true;   // 默认 true
```

开启后 `sessionNew()` 会接管 `SIGINT` / `SIGTERM` / `SIGHUP` / `SIGPIPE` / `SIGCHLD`：

- `SIGINT` → 等价 `shutdown(session, false)`（优雅退出，保存控制文件）
- `SIGTERM` / `SIGHUP` → 等价 `shutdown(session, true)`（强制）
- `SIGPIPE` / `SIGCHLD` → 忽略

**库不该抢信号处理**：如果你自己的程序已经装了信号处理器，把 `useSignalHandler` 设为 `false`，
并且保证自己会反复调用 `run()` 直到返回 0，再调 `sessionFinal()`。否则 `.aria2` 控制文件不会落盘、断点续传失效。

---



<!-- ==================== 03-API参考.md ==================== -->

## 03 API 参考

`aria2/aria2.h` 是唯一的公开头文件，全部内容都在 `namespace aria2`。下面是完整清单（按功能分组）。

> 前提：`aria2.h` 里 `#include <string>`、`<vector>`，**它是 C++ 头**，不能当 C 用。

---

## 1. 生命周期

| 函数 | 说明 |
| --- | --- |
| `int libraryInit()` | 进程级初始化，返回 0 成功。只调一次 |
| `int libraryDeinit()` | 与之配对，进程退出前调 |
| `Session* sessionNew(const KeyVals& options, const SessionConfig& config)` | 建会话，`options` 是全局选项 |
| `int sessionFinal(Session* session)` | 销毁会话，**会落盘 `.aria2` 控制文件**，别漏 |

### `SessionConfig`

| 成员 | 默认 | 说明 |
| --- | --- | --- |
| `bool keepRunning` | `false` | `true` 时 `run(RUN_ONCE)` 即使没任务也返回 1（守护进程模式），要靠 `shutdown()` 退出 |
| `bool useSignalHandler` | `true` | 是否由库接管 SIGINT/SIGTERM 等信号（见 [02 章](02-核心概念.md#6-回调与信号)） |
| `DownloadEventCallback downloadEventCallback` | `NULL` | 下载事件回调 |
| `void* userData` | `NULL` | 传给回调的自定义指针，库不负责释放 |

## 2. 任务管理

| 函数 | 说明 |
| --- | --- |
| `int addUri(Session*, A2Gid* gid, const std::vector<std::string>& uris, const KeyVals& options, int position = -1)` | 添加 HTTP/HTTPS/FTP 任务（多个 URI 视为镜像，必须指向同一文件）。返回 0 成功 |
| `int removeDownload(Session*, A2Gid, bool force = false)` | 删除任务（`force` 强制） |
| `int pauseDownload(Session*, A2Gid, bool force = false)` | 暂停 |
| `int unpauseDownload(Session*, A2Gid)` | 恢复 |
| `int changeOption(Session*, A2Gid, const KeyVals& options)` | 改**单个任务**的选项（只能改部分运行期可变的，见下文） |
| `int changeGlobalOption(Session*, const KeyVals& options)` | 改全局选项 |
| `int changePosition(Session*, A2Gid, int pos, OffsetMode how)` | 调整队列位置 |
| `std::vector<A2Gid> getActiveDownload(Session*)` | 当前活动任务（WAITING/ACTIVE）的 GID 列表 |
| `int shutdown(Session*, bool force = false)` | 请求退出事件循环 |

`OffsetMode` 有两个值：`OFFSET_MODE_SET`（绝对位置）、`OFFSET_MODE_CUR`（相对当前位置）。

### 运行期不能改的选项

`changeOption` 只对"队列里还没开始"的任务有效；已经在跑的下载，大部分选项改了也不会生效
（大小、分片数这类）。要换参数就 `removeDownload` 后重新 `addUri`。

## 3. 驱动与查询

| 函数 | 说明 |
| --- | --- |
| `int run(Session*, RUN_MODE mode)` | 驱动事件循环；返回值语义见 [02 章](02-核心概念.md#2-两种运行模式) |
| `GlobalStat getGlobalStat(Session*)` | 全局统计（速度、任务数），见 [05 章](05-进度与事件.md) |
| `const std::string& getGlobalOption(Session*, const std::string& name)` | 读一个全局选项 |
| `KeyVals getGlobalOptions(Session*)` | 读全部全局选项 |
| `DownloadHandle* getDownloadHandle(Session*, A2Gid)` | 拿任务快照，**必须** `deleteDownloadHandle()` |
| `void deleteDownloadHandle(DownloadHandle*)` | 释放快照 |

## 4. GID 工具

| 函数 | 说明 |
| --- | --- |
| `std::string gidToHex(A2Gid gid)` | 20 字节 GID → 40 位十六进制字符串（日志/界面用） |
| `A2Gid hexToGid(const std::string& hex)` | 反向转换 |
| `bool isNull(A2Gid gid)` | 是否是空 GID（例如 addUri 失败时） |

## 5. 下载事件

```cpp
typedef int (*DownloadEventCallback)(Session* session, A2Gid gid,
                                     DownloadEvent event,
                                     const std::string& url,
                                     void* userData);
```

| 事件 | 触发时机 |
| --- | --- |
| `EVENT_ON_DOWNLOAD_START` | 开始下载 |
| `EVENT_ON_DOWNLOAD_PAUSE` | 暂停 |
| `EVENT_ON_DOWNLOAD_STOP` | 停止（`shutdown`/`remove`） |
| `EVENT_ON_DOWNLOAD_COMPLETE` | 完成（**注意：也可能是失败后重试耗尽**，要再查 `DownloadHandle`） |
| `EVENT_ON_DOWNLOAD_ERROR` | 出错 |
| `EVENT_ON_BT_DOWNLOAD_COMPLETE` | BT 下载完成（**本包不编译 BT，永远收不到**） |

回调返回值：返回 `0` 继续；返回非 0（如 `1`）表示请求停止该任务。

## 6. `DownloadHandle`（任务快照）

| 方法 | 说明 |
| --- | --- |
| `DownloadStatus getStatus()` | `ACTIVE/WAITING/PAUSED/COMPLETE/ERROR/REMOVED` |
| `int64_t getTotalLength()` | 总字节数（未知时为 0） |
| `int64_t getCompletedLength()` | 已完成字节数 |
| `int64_t getUploadLength()` | 已上传字节数（BT 才有意义） |
| `int getDownloadSpeed()` / `getUploadSpeed()` | 瞬时速度（字节/秒） |
| `int getConnections()` | 当前连接数 |
| `int getErrorCode()` | 错误码（成功为 0） |
| `std::string getBitfield()` | 分片完成位图（十六进制） |
| `size_t getPieceLength()` / `int getNumPieces()` | 分片大小 / 分片数 |
| `A2Gid getFollowedBy()` / `getFollowing()` / `getBelongsTo()` | 任务关系（重定向、镜像跟随） |
| `const std::string& getDir()` | 落盘目录 |
| `int getNumFiles()` / `FileData getFile(int index)` | 文件列表（HTTP 通常 1 个） |
| `BtMetaInfoData getBtMetaInfo()` | BT 元信息（**本包无 BT，别用**） |
| `const std::string& getOption(const std::string&)` / `KeyVals getOptions()` | 该任务的选项 |

## 7. 辅助结构

| 结构 | 字段 |
| --- | --- |
| `struct GlobalStat` | `int downloadSpeed; int uploadSpeed; int numActive; int numWaiting; int numStopped;` |
| `struct FileData` | `index`、`path`、`length`、`completedLength`、`selected`、`uris` |
| `struct UriData` | `uri`、`status` |
| `struct BtMetaInfoData` | BT 专用，本包不可用 |

---



<!-- ==================== 04-下载选项.md ==================== -->

## 04 下载选项

aria2 的选项是"名字 → 字符串"的键值对。**分三类**，传错位置不报错、只是不生效。

| 类别 | 传入位置 | 判断依据 |
| --- | --- | --- |
| 全局 | `sessionNew(options, config)` | 整个会话统一（目录、并发数、限速、日志） |
| 单任务 | `addUri(..., options)` | 每个任务可能不同（文件名、分片、请求头、referer） |
| 两者都行 | 两处都可以 | 大多数 HTTP 选项（如 `dir`、`split`、`all-proxy`） |

> 依据是上游 `OptionHandlerFactory.cc` 的 `setInitialOption()`（可单任务）与
> `setChangeGlobalOption()`（可全局）。下面表格里都标注了。

---

## 1. 落盘

| 选项 | 类别 | 说明 |
| --- | --- | --- |
| `dir` | 全局 + 单任务 | 下载目录，默认当前目录 |
| `out` | **仅单任务** | 输出文件名。放全局会被**静默忽略**（目录 URL 会变成 `index.html`） |
| `continue` | 全局 | 断点续传（默认 `true`） |
| `allow-overwrite` | 全局 | 允许覆盖已存在文件（默认 `false`） |
| `auto-file-renaming` | 全局 | 重名时自动加 `.1`、`.2`（默认 `true`） |
| `file-allocation` | 全局 | `none`（默认）/ `prealloc` / `trunc` / `falloc` |
| `remote-time` | 全局 + 单任务 | 用服务器返回的 `Last-Modified` 设置文件时间 |
| `conditional-get` | 全局 | 带 `If-Modified-Since`，只在服务端更新时下载 |
| `content-disposition-default-utf8` | 全局 + 单任务 | 把 `Content-Disposition` 里的 latin1 文件名按 UTF-8 解释（中文文件名常需要） |

## 2. 连接与分片

| 选项 | 类别 | 说明 |
| --- | --- | --- |
| `split` | 全局 + 单任务 | 单个任务的分片数（默认 5） |
| `max-connection-per-server` | **仅单任务** | 对同一服务器的连接数（1–16，默认 1） |
| `min-split-size` | 全局 + 单任务 | 最小分片（默认 20M），太小会浪费连接 |
| `max-concurrent-downloads` | 全局 | 同时下载的任务数（默认 5） |
| `max-tries` | 全局 | 重试次数（默认 5，`0` 表示无限） |
| `retry-wait` | 全局 | 重试间隔秒数（默认 0） |
| `timeout` | 全局 + 单任务 | 读超时秒数（默认 60） |
| `connect-timeout` | 全局 + 单任务 | 连接超时秒数（默认 60） |
| `lowest-speed-limit` | 全局 + 单任务 | 低于此速度（字节/秒）就断开重连 |
| `max-file-not-found` | 全局 | 连续 404 多少次后放弃（默认 0 = 不限） |

**分片与限速注意**：`split` 与 `min-split-size` 决定实际分片数——文件小时只会有 1 个分片，
此时 `max-connection-per-server` 再大也没用。

## 3. HTTP 请求

| 选项 | 类别 | 说明 |
| --- | --- | --- |
| `header` | 全局 + 单任务 | 自定义请求头，**可叠加**（多次 `--header`），格式 `Name: value` |
| `user-agent` | 全局 + 单任务 | UA，默认 `aria2/1.37.0` |
| `referer` | 全局 + 单任务 | Referer |
| `http-accept-gzip` | 全局 + 单任务 | 接受 gzip（默认 `false`，开了会边下边解压） |
| `no-want-digest-header` | 全局 | 忽略 `Want-Digest` |
| `load-cookies` | **全局** | 从 Netscape cookie 文件读取（本包没有 SQLite，只能读文件） |
| `save-cookies` | **全局** | 保存 cookie 到文件 |

## 4. 代理

| 选项 | 类别 | 说明 |
| --- | --- | --- |
| `all-proxy` | 全局 + 单任务 | 所有协议的代理，例如 `http://127.0.0.1:7890` |
| `http-proxy` / `https-proxy` / `ftp-proxy` | 全局 + 单任务 | 分协议代理 |
| `no-proxy` | 全局 + 单任务 | 不走代理的域名列表（逗号分隔） |
| `all-proxy-user` / `all-proxy-passwd` | 全局 + 单任务 | 代理认证 |

> `http_proxy` / `https_proxy` **环境变量对 libaria2 无效**，必须显式传选项。
> 这是从 `aria2c` 迁到库时最常踩的一条。

## 5. TLS

| 选项 | 类别 | 说明 |
| --- | --- | --- |
| `check-certificate` | **全局** | 是否校验证书，默认 `true`。**不要为了省事关掉** |
| `ca-certificate` | **全局** | 指定 CA bundle（PEM）。**只在 OpenSSL 后端生效**；Windows（Schannel）和 macOS（AppleTLS）用系统证书存储，这个选项会被忽略 |
| `certificate` / `private-key` | 全局 | 客户端证书 |
| `min-tls-version` | 全局 | 最低 TLS 版本 |
| `verify-peer` | 全局 | 对端校验（默认 `true`） |

> **三个平台的 TLS 后端不一样**（详见 [07 章](07-已知限制.md#1-三个平台的-tls-后端不同)）：
> Linux 用 OpenSSL、macOS 用 AppleTLS、Windows 用 WinTLS/SChannel。
> 前者的证书路径由选项控制，后两者由系统证书存储 + 组策略控制。

## 6. 限速与日志

| 选项 | 类别 | 说明 |
| --- | --- | --- |
| `max-overall-download-limit` | 全局 | 全局下载限速（如 `1M`） |
| `max-download-limit` | 全局 + 单任务 | 单任务限速 |
| `max-overall-upload-limit` / `max-upload-limit` | 全局 | 上传限速（HTTP 下基本用不到） |
| `console-log-level` | 全局 | `debug/info/notice/warn/error`，默认 `notice` |
| `log` | 全局 | 写日志文件（`-` 表示 stdout） |
| `summary-interval` | 全局 | 控制台进度刷新间隔秒数，`0` 关闭 |
| `quiet` | 全局 | 不打印任何输出 |
| `show-console-readout` | 全局 | 是否显示进度表（默认 `true`） |

> 在库模式下建议 `console-log-level=warn` + `show-console-readout=false`，
> 否则 aria2 会往 stdout 打进度表，和宿主程序的输出混在一起。

## 7. 断点续传与会话

| 选项 | 类别 | 说明 |
| --- | --- | --- |
| `continue` | 全局 | 续传（默认 true），依赖 `.aria2` 控制文件 |
| `save-session` | 全局 | 退出时把任务列表写成文件 |
| `save-session-interval` | 全局 | 定时保存 |
| `input-file` | 全局 | 启动时读任务列表 |
| `force-save` | 全局 | 即使任务失败也保存会话 |

**关键**：`.aria2` 控制文件在 `sessionFinal()` 时落盘。如果进程被 `kill -9`，
或者你忘了调 `sessionFinal()`，控制文件不会写，续传就是从头开始。

## 8. 本项目里不可用的选项

| 选项 | 为什么 |
| --- | --- |
| `async-dns` / `async-dns-server` | 编译期没有 c-ares，这两个选项**根本不存在**，传了 aria2 会报 unrecognized option 并直接退出 |
| `bt-*`（BitTorrent 全部） | 未编译 |
| `metalink-*` | 未编译 |
| `enable-rpc`（XML-RPC/JSON-RPC） | 未编译 |
| `ssh-host-key-md`（SFTP） | 未编译 |

---



<!-- ==================== 05-进度与事件.md ==================== -->

## 05 进度与事件

库模式下没有命令行那套进度条，进度要自己读。三个来源：**事件回调**、**GlobalStat**、**DownloadHandle**。

---

## 1. 事件回调

```cpp
int on_event(aria2::Session* session, aria2::A2Gid gid,
             aria2::DownloadEvent event, const std::string& url, void* userdata)
{
    const char *name = "?";
    switch (event) {
    case aria2::EVENT_ON_DOWNLOAD_START:    name = "start";    break;
    case aria2::EVENT_ON_DOWNLOAD_PAUSE:    name = "pause";    break;
    case aria2::EVENT_ON_DOWNLOAD_STOP:     name = "stop";     break;
    case aria2::EVENT_ON_DOWNLOAD_COMPLETE: name = "complete"; break;
    case aria2::EVENT_ON_DOWNLOAD_ERROR:    name = "error";    break;
    case aria2::EVENT_ON_BT_DOWNLOAD_COMPLETE: name = "bt-complete"; break;
    }
    std::printf("[%s] %s %s\n", name, aria2::gidToHex(gid).c_str(), url.c_str());
    return 0;   // 返回非 0 表示请求停止该任务
}

int main() {
    // ...
    aria2::SessionConfig config;
    config.keepRunning = false;
    config.downloadEventCallback = on_event;
    config.userData = nullptr;            // 会被原样传给回调
    aria2::Session *s = aria2::sessionNew({}, config);
    // ...
}
```

要点：

- 回调**在 `run()` 的线程里同步执行**，别在里面做耗时操作（sleep、写大文件、等锁都会卡住所有下载）；
- `EVENT_ON_DOWNLOAD_COMPLETE` **不等于成功**：重试耗尽后的最终状态也可能是"完成流程走完但任务失败"。要判断成败必须再查 `DownloadHandle::getStatus()`；
- `EVENT_ON_BT_DOWNLOAD_COMPLETE` 在本包里永远收不到（没有编译 BT）；
- 回调返回非 0 会让 aria2 停止该下载（相当于 `pauseDownload`）。

## 2. 全局统计

```cpp
aria2::GlobalStat st = aria2::getGlobalStat(session);
std::printf("speed=%d B/s active=%d waiting=%d stopped=%d\n",
            st.downloadSpeed, st.numActive, st.numWaiting, st.numStopped);
```

| 字段 | 含义 |
| --- | --- |
| `downloadSpeed` | 全局下载速度（字节/秒） |
| `uploadSpeed` | 全局上传速度 |
| `numActive` | 正在下载的任务数 |
| `numWaiting` | 排队等待的任务数 |
| `numStopped` | 已结束（完成 + 出错 + 被删除）的任务数 |

配合 `RUN_ONCE` 用：

```cpp
config.keepRunning = true;
while (running) {
    aria2::run(session, aria2::RUN_ONCE);          // 最多阻塞 1 秒
    auto st = aria2::getGlobalStat(session);
    renderProgress(st.downloadSpeed, st.numActive, st.numWaiting);
}
```

## 3. 单任务详情

```cpp
aria2::DownloadHandle *dh = aria2::getDownloadHandle(session, gid);
if (dh) {
    std::printf("status=%d total=%lld done=%lld speed=%d conn=%d err=%d\n",
                (int) dh->getStatus(),
                (long long) dh->getTotalLength(),
                (long long) dh->getCompletedLength(),
                dh->getDownloadSpeed(),
                dh->getConnections(),
                dh->getErrorCode());

    if (dh->getStatus() == aria2::DOWNLOAD_COMPLETE) { /* 成功 */ }
    if (dh->getStatus() == aria2::DOWNLOAD_ERROR)    { /* 失败，看 getErrorCode() */ }

    aria2::deleteDownloadHandle(dh);   // 必须释放，不是 RAII
}
```

`getTotalLength()` 在服务器没给 `Content-Length` 时返回 0，此时进度只能看"已完成字节数是否不再增长"。

`getFile(0).path` 能拿到最终落盘路径（服务器通过 `Content-Disposition` 改名时尤其有用）：

```cpp
if (dh->getNumFiles() > 0) {
    aria2::FileData f = dh->getFile(0);
    std::printf("path=%s length=%lld\n", f.path.c_str(), (long long) f.length);
}
```

## 4. 一个可用的进度刷新节奏

| 场景 | 建议 |
| --- | --- |
| 命令行工具 | `RUN_ONCE` + 每 0.5–1 秒打印一次 `GlobalStat` |
| GUI / 服务 | `RUN_ONCE` + 每 200–500 ms 取一次，只在值变化时刷新界面 |
| 批量下载 | `RUN_DEFAULT` 阻塞到底，只在事件回调里打日志 |

不要每次循环都建 `DownloadHandle`（每次都分配一个对象）；只在需要详情的任务上取，用完立刻
`deleteDownloadHandle()`。

## 5. 暂停 / 恢复 / 取消

```cpp
aria2::pauseDownload(session, gid);      // 暂停，保留 .aria2 控制文件
aria2::unpauseDownload(session, gid);    // 继续
aria2::removeDownload(session, gid);     // 取消（force=true 连文件一起删）
aria2::changePosition(session, gid, 0, aria2::OFFSET_MODE_SET);  // 插到队首
```

取消是**异步**的：`removeDownload` 返回后任务还在跑，等收到 `EVENT_ON_DOWNLOAD_STOP` 才算真停。

---



<!-- ==================== 06-构建与打包.md ==================== -->

## 06 构建与打包

这一章讲本仓库怎么把上游编成包，以及消费方需要知道的环境约束。

---

## 1. 三个平台各从哪来

| 平台 | 上游 | 构建方式 |
| --- | --- | --- |
| Linux | `aria2/aria2` | autotools，GCC，静态库 |
| macOS | `aria2/aria2` | autotools，Apple Clang，Apple TLS |
| Windows | `ProjectMile/Mile.Aria2` | MSVC 工程（`.vcxproj`），`/MT` |

Windows 用 Mile.Aria2 是因为上游 aria2 官方没有 MSVC 工程；Mile.Aria2 是社区维护的 MSVC 移植，
它自带一份 `config.h` 和依赖（包括静态 zlib）。

## 2. Linux 为什么在 Debian 12 容器里编

静态库会把**符号引用**钉在构建时的 glibc 上。如果在 `ubuntu-24.04`（glibc 2.39）上构建，
归档里会出现 `__isoc23_strtol`、`__isoc23_strtoll` 这类新符号——Debian 12（2.36）、
Ubuntu 22.04（2.35）的用户链接时直接 `undefined reference`。

所以 Linux job 用 `container: debian:bookworm`（glibc 2.36），覆盖 Debian 12+ / Ubuntu 22.04+ / Deepin 23。

> 同样的坑我在 libvips 那个仓库也踩过（当时是 `free_aligned_sized`），解决办法一样：在旧容器里编。

## 3. 体积：156 MB → 6 MB

默认 `configure` 会带 `-g`，静态库会把完整调试信息塞进 `.a`。实测：

```
-rw-r--r-- 163285534 libaria2.a      # 带调试信息
-rw-r--r--   6110208 libaria2.a      # -g0 之后
```

三个平台的实测体积：

| 平台 | 之前 | 现在 |
| --- | --- | --- |
| Linux | 156 MB | 5.8 MB |
| macOS | 87 MB | 4.5 MB |
| Windows | 57.6 MB | 18.7 MB |

现在构建脚本里：

- 传给 configure 的 `CFLAGS`/`CXXFLAGS` 带 `-g0`
- 打包时再 `strip --strip-debug`（Linux）/ `strip -S`（macOS）兜一次底

Windows 侧同理：脚本会往 `vcxproj` 末尾注入一个 Release 的 `ItemDefinitionGroup`，
把 `DebugInformationFormat` 设为 `None`，并用 `llvm-objcopy --strip-debug` 再收一次。

## 4. 构建流水线

```
ci.yml / release.yml
  ├── linux   (debian:bookworm 容器)
  │     build-unix.sh → test-package.sh
  ├── macos   (macos-15-intel)
  │     build-unix.sh → test-package.sh
  └── windows (windows-2022)
        build-windows.ps1 → test-package.ps1
```

`build-*.sh/ps1` 只负责"编出来 + 组装成包"，`test-package.*` 只负责"拿包编消费者 + 跑测试"。
两者都能在本地单独跑，CI 只是把它们串起来。

## 5. 测试做了什么

| # | 测试 | 断言 |
| --- | --- | --- |
| 1 | 本地 HTTP（`python3 -m http.server`） | 200000 字节，**逐字节比对**内容 |
| 2 | `http://www.baidu.com/` | 非零字节（验证系统解析器 `getaddrinfo`） |
| 3 | `https://www.baidu.com/` | 非零字节（验证 TLS 与 CA） |

第 1 条不依赖外网，是确定性断言；第 2、3 条验证"真实世界能用"。
`SKIP_NETWORK_TESTS=1` 可跳过 2、3。

> 为什么专门测第 2 条：之前所有测试都用 `127.0.0.1` 或 `--all-proxy`，**目标域名根本没被解析**，
> 等于完全没测 DNS。这是真实的测试盲区。

## 6. 包内元数据

每个包都有 `METADATA.txt`：

```
package          : aria2-minimal-1.37.0-linux
package-version  : 1.37.0
platform         : linux
built-at         : 2026-12-13T04:11:26Z

upstream         : aria2 9e72735
upstream-commit  : 9e7273583f83e881e3ec067b523ba88724088d2f
upstream-ref     : master

compiler         : c++ (Deepin 12.3.0) 12.3.0
glibc            : ldd (Debian GLIBC 2.36) 2.36
libaria2.a sha256: ...
libaria2.a bytes : 6110208

features         : HTTP/HTTPS only
  - tls          : OpenSSL 3.x (system, --ca-certificate honoured)   # Windows 包是 WinTLS/SChannel
```

`upstream-commit` 是**解析后的 SHA**，不是分支名——分支会移动，只有 SHA 能复现。

## 7. 发版

`release.yml` 的手动输入：

| 输入 | 注意 |
| --- | --- |
| `release_tag` | 例如 `v1.37.0-1`，只是 tag |
| `package_version` | **纯数字**（`1.37.0`）。填成 tag 会让 `find_package(Aria2 1.x)` 直接失败 |
| `aria2_ref` | 分支/tag/commit |
| `mile_aria2_ref` | 分支/tag/commit |

流程：构建 → 测试（失败就停）→ 打 zip + sha256 → 发布 → **把产物重新拉下来 `sha256sum -c`**。
最后一步能挡住上传损坏。

## 8. 自己复现

```bash
## Linux / macOS
bash scripts/build-unix.sh linux 1.37.0 .work .dist master aria2-minimal-1.37.0-linux
bash scripts/test-package.sh .dist/aria2-minimal-1.37.0-linux .verify
```

```powershell
## Windows
./scripts/build-windows.ps1 -PackageVersion 1.37.0 -WorkDir .work -OutputDir .dist `
  -MileAria2Ref main -PackageName aria2-minimal-1.37.0-windows-x64-msvc-mt
./scripts/test-package.ps1 -PackageDir .dist/aria2-minimal-1.37.0-windows-x64-msvc-mt -WorkDir .verify
```

如果仓库根目录下存在 `aria2/` 或 `Mile.Aria2/` 的 git 仓库，脚本会优先用它，方便改上游代码调试。

---



<!-- ==================== 07-已知限制.md ==================== -->

## 07 已知限制与坑

---

## 1. 三个平台的 TLS 后端不同

| 平台 | 后端 | 证书来源 | `--ca-certificate` |
| --- | --- | --- | --- |
| Linux | OpenSSL 3.x | OpenSSL 默认 CA 路径，或你显式指定 | ✅ 生效 |
| macOS | AppleTLS（系统 Security 框架） | 系统钥匙串 | ❌ 忽略 |
| Windows | WinTLS（Schannel） | Windows 证书存储 + 组策略/企业 CA | ❌ 忽略 |

这不是我们改的，是上游的默认策略：aria2 在 Windows 上**优先**用 Schannel（`--without-wintls` 才会退回
OpenSSL/GnuTLS），macOS 上优先用 AppleTLS。依据是 Mile.Aria2 的 `config.h`：

```
/* #undef HAVE_OPENSSL */
#define HAVE_WINTLS 1
```

成品 `aria2.lib` 里也能验证：有 `AcquireCredentialsHandleW` / `InitializeSecurityContextW` /
`EncryptMessage` 等 Schannel 符号，没有任何 `SSL_CTX_new` 这类 OpenSSL 符号。

**实践含义**：

- Windows 上的证书校验走系统，企业环境里由域策略/证书存储决定，`--check-certificate=false` 仍然可用来关校验；
- 想让 Windows 包用 OpenSSL（比如统一 CA 配置），得在 Mile.Aria2 的 `config.h` 里
  `#define HAVE_OPENSSL 1` / `/* #undef HAVE_WINTLS */`，并补上 OpenSSL 的静态库依赖——本仓库目前不这么做；
- Linux 上如果要换 CA，用 `ca-certificate` 指定 PEM 即可。

## 2. DNS 走系统解析器（没有 c-ares）

这是最容易踩的一条，也是最容易被误判成"网络问题"的一条。

### 现象

同一台机器、同一个域名、同一时刻：

```
$ aria2c --async-dns=true  http://www.baidu.com/
errorCode=19 Name resolution for www.baidu.com failed: Could not contact DNS servers

$ aria2c --async-dns=false http://www.baidu.com/
下载完成 4.1MiB/s
```

### 原因

c-ares 是**独立的 DNS 客户端**：它只读一份静态配置（Linux 的 `/etc/resolv.conf`、Windows 注册表的
`Tcpip\Parameters`），然后自己发明文 UDP 53 查询。

它**不参与**系统解析栈：

| 系统解析器会做 | c-ares |
| --- | --- |
| 读 `/etc/hosts`（NSS） | ❌ |
| 支持带 zone 的 IPv6 nameserver（`fe80::1%eth0`） | ❌ 解析不了就**静默丢弃** |
| `ndots` / search 域（老版本） | ❌ 1.18.x 不支持 |
| systemd-resolved stub / Docker 内嵌 DNS | 能用，但对方没监听就死 |
| VPN 分域名解析、Windows NRPT | ❌ |
| 系统级 DoH / DoT | ❌ |
| 系统 DNS 缓存 | ❌ |

丢掉 nameserver 的那段代码（c-ares `config_nameserver()`）：

```c
if (ares_inet_pton(AF_INET, txtaddr, &host.addrV4) == 1)      host.family = AF_INET;
else if (ares_inet_pton(AF_INET6, txtaddr, &host.addrV6) == 1) host.family = AF_INET6;
else
    continue;          /* 解析不了就跳过，不报错 */
```

一个带 zone 的地址（国内路由器/运营商下发的 `fe80::5%enx00e01b6357c4`）就会让**唯一的**名字服务器被丢掉，
服务器列表为空，查询直接失败。

### 所以本包不编 c-ares

代价要认：

- **`--async-dns` / `--async-dns-server` 选项不存在**。传了 aria2 会报 `unrecognized option` 并退出；
- 解析是**同步**的，在事件循环线程里调用 `getaddrinfo`，一个慢解析会卡住所有下载；
- 无法指定自定义 DNS 服务器（要 DoH/自定义 DNS 请配在系统层）。

缓解手段：aria2 自带进程内 IP 缓存，同一主机重复下载不会反复解析。

---

## 3. 只承诺 HTTP/HTTPS

| 能力 | 状态 |
| --- | --- |
| HTTP / HTTPS | ✅ |
| FTP | ⚠️ 上游没有单独的编译开关，代码在，但**不在承诺范围**，请只传 `http(s)://` |
| BitTorrent（magnet/torrent） | ❌ 未编译，`addTorrent` 等 API 调用会失败 |
| Metalink | ❌ |
| WebSocket 通知 | ❌ |
| XML-RPC / JSON-RPC（`enable-rpc`） | ❌ |
| SFTP（libssh2） | ❌ |
| SQLite cookie DB | ❌（`load-cookies` 读文件仍然可用） |

被裁掉的 API 仍在头文件里，**调用不会链接错误，但运行时会失败**。

---

## 4. Linux 静态链接 + DNS 的矛盾

如果你把 `libaria2.a` 链成**完全静态**的可执行文件（`-static`），会因为 DNS 而翻车：

```
$ gcc -static -o app app.cpp ...
/usr/bin/ld: 警告：Using 'getaddrinfo' in statically linked applications
              requires at runtime the shared libraries from the glibc version used for linking
$ strings app | grep nss
libnss_files.so.2
```

也就是说，静态二进制在运行时**仍要加载宿主机的 `libnss_dns.so.2`**，而且必须是链接时那个 glibc 版本的模块。
"拷到任何机器都能跑"在这个组合下不成立。

- 想彻底避开：要么用 c-ares（本包没有，见第 2 节），要么把 DNS 结果预先解析成 IP 再传入；
- 只想"不带第三方 .so"（libssl/libcrypto/libz 静态，glibc 动态）：没问题，正常链接即可。

---

## 5. Windows 上必须 `/MT`

包里的 `aria2.lib`、`zlib.lib` 都是 `/MT`（静态 CRT）编的。消费方用 `/MD` 会：

```
LNK2038: mismatch detected for 'RuntimeLibrary': value 'MD_DynamicRelease' doesn't match 'MT_StaticRelease'
```

```cmake
if(POLICY CMP0091)
  cmake_policy(SET CMP0091 NEW)
endif()
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
```

`Aria2Config.cmake` 会在配置阶段检查并打印警告提醒（`ARIA2_ALLOW_DYNAMIC_CRT=ON` 可关闭）。

Debug 配置也建议用 `MultiThreaded`（不带 `Debug`）——包里只有 Release 版库。

---

## 6. 选项放错位置 = 静默失效

```cpp
// ❌ out 放全局：不生效，文件按 URL 命名（目录 URL 变成 index.html）
aria2::KeyVals global = {{"dir", "/data"}, {"out", "movie.mp4"}};
aria2::sessionNew(global, config);

// ✅ out 是单任务选项
aria2::KeyVals per = {{"out", "movie.mp4"}};
aria2::addUri(session, &gid, {url}, per);
```

判断依据见 [04 章](04-下载选项.md)。**未知选项也会被静默忽略**，所以拼错名字同样不报错。

---

## 7. 其他容易踩的点

| 现象 | 原因 | 解决 |
| --- | --- | --- |
| `find_package(Aria2 1.37)` 失败 | 包的 `PACKAGE_VERSION` 被写成了 tag（`v1.0.0`） | 发版时 `package_version` 填纯数字 |
| 断点续传失效 | 没调 `sessionFinal()`，`.aria2` 控制文件没落盘 | 必须配对调用 |
| 下载完文件却报失败 | `EVENT_ON_DOWNLOAD_COMPLETE` 不代表成功 | 查 `DownloadHandle::getStatus()` |
| 进度条和宿主输出混在一起 | aria2 默认往 stdout 打进度表 | `show-console-readout=false`、`console-log-level=warn` |
| `http_proxy` 环境变量无效 | libaria2 不读环境变量 | 显式传 `all-proxy` 选项 |
| 中文文件名乱码 | `Content-Disposition` 是 latin1 | `content-disposition-default-utf8=true` |
| 大文件下载很慢 | `min-split-size` 太大，只分了 1 片 | 调小 `min-split-size`、调大 `max-connection-per-server`（≤16） |
| 多线程里调用崩溃 | `Session` 非线程安全 | 所有调用集中在一个线程 |
| 回调里卡住全部下载 | 回调在 `run()` 线程同步执行 | 回调里只做入队，别做 IO |

---

## 8. 排查顺序

1. **能不能解析**：用 `getent hosts <域名>`（Linux）/ `nslookup <域名>`（Windows）确认系统层能解析；
2. **选项传对了吗**：`out`/`dir` 位置、代理是否显式传入；
3. **状态是什么**：`getStatus()` + `getErrorCode()`，别只看 `run()` 返回值；
4. **控制文件在不在**：`<文件名>.aria2` 是否存在（决定能不能续传）；
5. **运行时依赖**：`ldd`（Linux）/ `dumpbin /dependents`（Windows）看有没有意外的动态库。

---

