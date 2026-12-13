// libaria2 冒烟测试：真下载一个 URL，并断言落盘结果。
//
//   aria2_smoke <url> <out-dir> [expected-bytes]
//
// 用法要点（踩过的坑）：
//   * `dir` 是全局选项，给 sessionNew；`out` 是单任务选项，必须给 addUri，
//     放错位置不会报错，只会静默忽略。
//   * RUN_DEFAULT 会一直跑到没有任务为止；SessionConfig::keepRunning=false
//     让它在队列清空后返回。
#include <aria2/aria2.h>

#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <string>

int main(int argc, char **argv) {
    if (argc < 3) {
        std::fprintf(stderr, "usage: %s <url> <out-dir> [expected-bytes]\n", argv[0]);
        return 2;
    }

    const std::string url = argv[1];
    const std::filesystem::path out_dir = argv[2];
    const long long expected = (argc > 3) ? std::atoll(argv[3]) : 0;

    std::error_code ec;
    std::filesystem::create_directories(out_dir, ec);
    const auto target = out_dir / "got.bin";
    std::filesystem::remove(target, ec);

    if (aria2::libraryInit() != 0) {
        std::fprintf(stderr, "libraryInit failed\n");
        return 1;
    }

    aria2::SessionConfig config;
    config.keepRunning = false;

    aria2::KeyVals global_options = {
        {"dir", out_dir.string()},
        {"console-log-level", "error"},
        {"summary-interval", "0"},
        {"max-tries", "2"},
        {"connect-timeout", "10"},
        {"timeout", "20"},
    };
    if (const char *proxy = std::getenv("SMOKE_PROXY"); proxy && *proxy)
        global_options.emplace_back("all-proxy", proxy);

    aria2::Session *session = aria2::sessionNew(global_options, config);
    if (session == nullptr) {
        std::fprintf(stderr, "sessionNew failed\n");
        return 1;
    }

    aria2::A2Gid gid;
    aria2::KeyVals per_download = {{"out", "got.bin"}};
    if (aria2::addUri(session, &gid, {url}, per_download) != 0) {
        std::fprintf(stderr, "addUri failed for %s\n", url.c_str());
        aria2::sessionFinal(session);
        aria2::libraryDeinit();
        return 1;
    }

    const int rv = aria2::run(session, aria2::RUN_DEFAULT);

    // 在 sessionFinal 之前取快照，失败时好打印 aria2 自己的诊断信息
    int status = -1;
    int error_code = -1;
    if (aria2::DownloadHandle *dh = aria2::getDownloadHandle(session, gid)) {
        status = static_cast<int>(dh->getStatus());
        error_code = dh->getErrorCode();
        aria2::deleteDownloadHandle(dh);
    }

    aria2::sessionFinal(session);
    aria2::libraryDeinit();

    if (rv != 0)
        std::fprintf(stderr, "run() returned %d\n", rv);

    const auto size = std::filesystem::file_size(target, ec);
    if (ec) {
        std::fprintf(stderr, "FAIL: %s 没有产生输出文件（run=%d status=%d errorCode=%d）\n",
                     url.c_str(), rv, status, error_code);
        return 1;
    }
    if (size == 0) {
        std::fprintf(stderr, "FAIL: %s 下载到 0 字节\n", url.c_str());
        return 1;
    }
    std::printf("%s -> %lld bytes\n", url.c_str(), static_cast<long long>(size));

    if (expected > 0 && static_cast<long long>(size) != expected) {
        std::fprintf(stderr, "FAIL: 期望 %lld 字节，实际 %lld\n", expected,
                     static_cast<long long>(size));
        return 1;
    }
    return 0;
}
