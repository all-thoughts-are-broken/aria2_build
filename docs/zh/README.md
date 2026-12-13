# libaria2 中文手册

面向 C++ 开发者的 libaria2 中文文档，配套本仓库发布的静态包。

- **基于版本**：aria2 1.37 系列（Linux/macOS 来自上游 `aria2/aria2`，Windows 来自 `ProjectMile/Mile.Aria2`）
- **示例验证**：手册里的示例程序在仓库的 `tests/consumer/smoke.cpp`，CI 每次构建都会用它真下载并断言结果
- **范围**：本包只面向 **HTTP/HTTPS**，BitTorrent / Metalink / WebSocket / XML-RPC / SFTP / SQLite 都没编译

> 官方英文文档：<https://aria2.github.io/manual/en/html/libaria2.html>。本手册补中文侧，并在每章末尾给出对应官方页面。

---

## 目录

| 章节 | 内容 |
| --- | --- |
| [01 快速开始](01-快速开始.md) | 包结构、CMake 引入、最小可运行程序 |
| [02 核心概念](02-核心概念.md) | Session / GID / 选项 / 事件循环 / 两种运行模式 |
| [03 API 参考](03-API参考.md) | `aria2.h` 全部公开 API（签名 + 中文说明） |
| [04 下载选项](04-下载选项.md) | 全局选项 vs 单任务选项、常用选项表 |
| [05 进度与事件](05-进度与事件.md) | 事件回调、GlobalStat、DownloadHandle |
| [06 构建与打包](06-构建与打包.md) | 本仓库的构建流程、`/MT`、glibc 基线、体积 |
| [07 已知限制](07-已知限制.md) | DNS（为什么不用 c-ares）、HTTP-only、静态链接的坑 |

## 三条阅读路线

**我只要下个文件**：01 → 02（只看"两种运行模式"）→ 04。

**我要做下载管理器**（多任务、进度条、暂停/续传）：02 → 03 → 05 → 04。

**我在排查"为什么下不动"**：07 → 02 → 04（选项放错位置是最常见的坑）。

## 约定

- 所有代码都是 C++17，`namespace aria2`
- `KeyVals` 是 `std::vector<std::pair<std::string, std::string>>`，即 aria2 的"选项表"
- 本包在 Windows 上使用静态 CRT（`/MT`），消费方必须一致，否则 `LNK2038`
