# 03 API 参考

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

下一章：[04 下载选项](04-下载选项.md)
