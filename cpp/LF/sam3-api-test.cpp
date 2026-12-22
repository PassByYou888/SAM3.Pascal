#include "sam3_api.hpp"

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <mutex>
#include <stdexcept>
#include <string>
#include <system_error>
#include <thread>
#include <vector>

namespace {

    struct Args {
        std::string endpoint;
        std::string image_path;
        std::string mode;
        std::string payload;
        std::string target_app = "sam3_api";
        std::string notify_app = "sam3_test_client";
        uint64_t    task_id = 0;
        std::string out_dir;
        int         timeout_ms = 120000;
        int         wait_ms = 10000;
        bool        verbose = false;
    };

    struct NotifyState {
        std::mutex              mtx;
        std::condition_variable cv;
        std::atomic<uint64_t>   received{ 0 };
        std::atomic<uint64_t>   expected{ 0 };
        std::atomic<bool>       write_failed{ false };
        std::string             out_dir;
        uint64_t                task_id = 0;
    };

    NotifyState g_state;

    bool is_safe_artifact_name(const std::string& name) {
        if (name.empty()) return false;
        if (name == "." || name == "..") return false;
        for (char c : name) {
            if (c == '/' || c == '\\' || c == ':') return false;
        }
        return true;
    }

    bool write_file(const std::string& path, const void* data, size_t len) {
        FILE* f = std::fopen(path.c_str(), "wb");
        if (!f) {
            std::fprintf(stderr, "[test] cannot open for write: %s\n", path.c_str());
            return false;
        }
        const size_t written = len > 0 ? std::fwrite(data, 1, len, f) : 0;
        const int close_rc = std::fclose(f);
        if (written != len || close_rc != 0) {
            std::fprintf(stderr, "[test] short write: %s\n", path.c_str());
            return false;
        }
        return true;
    }

    void on_notify(void* /*trigger*/, void* input_raw) {
        try {
            lf::DataHandle in = lf::DataHandle::wrap(input_raw, false);
            lf::proto::NotifyPayload np = lf::proto::parse_notify(in);
            if (np.task_id != g_state.task_id) {
                std::fprintf(stderr,
                    "[test] notify task_id mismatch: got %llu expected %llu\n",
                    static_cast<unsigned long long>(np.task_id),
                    static_cast<unsigned long long>(g_state.task_id));
                return;
            }
            if (!g_state.out_dir.empty()) {
                if (!is_safe_artifact_name(np.name)) {
                    std::fprintf(stderr,
                        "[test] rejecting unsafe artifact name: %s\n",
                        np.name.c_str());
                    return;
                }
                const std::string path = g_state.out_dir + "/" + np.name;
                if (!write_file(path, np.data.data(), np.data.size())) {
                    g_state.write_failed.store(true);
                }
            }
            uint64_t got = 0;
            uint64_t exp = 0;
            {
                // Hold the mutex while updating the predicate and notifying so
                // the waiter cannot miss the wakeup (avoids a lost-wakeup race).
                std::lock_guard<std::mutex> lk(g_state.mtx);
                got = g_state.received.fetch_add(1) + 1;
                exp = g_state.expected.load();
                g_state.cv.notify_all();
            }
            std::fprintf(stderr,
                "[test] notify task_id=%llu name=%s size=%llu (%llu/%llu)\n",
                static_cast<unsigned long long>(np.task_id),
                np.name.c_str(),
                static_cast<unsigned long long>(np.data.size()),
                static_cast<unsigned long long>(got),
                static_cast<unsigned long long>(exp));
        }
        catch (const std::exception& e) {
            std::fprintf(stderr, "[test] notify parse error: %s\n", e.what());
        }
    }

    std::vector<uint8_t> read_file(const std::string& path) {
        std::ifstream in(path, std::ios::binary);
        if (!in) throw std::runtime_error("cannot open: " + path);
        in.seekg(0, std::ios::end);
        const std::streamsize n = in.tellg();
        if (n < 0) throw std::runtime_error("tellg failed: " + path);
        in.seekg(0, std::ios::beg);
        std::vector<uint8_t> buf(static_cast<size_t>(n));
        if (n > 0) in.read(reinterpret_cast<char*>(buf.data()), n);
        if (!in) throw std::runtime_error("read failed: " + path);
        return buf;
    }

    uint64_t extract_notify_attempted(const std::string& json) {
        const std::string key = "\"notify_attempted\":";
        const size_t pos = json.find(key);
        if (pos == std::string::npos) return 0;
        size_t p = pos + key.size();
        while (p < json.size() && (json[p] == ' ' || json[p] == '\t')) ++p;
        size_t e = p;
        while (e < json.size() && json[e] >= '0' && json[e] <= '9') ++e;
        if (e == p) return 0;
        return std::strtoull(json.c_str() + p, nullptr, 10);
    }

    void print_usage() {
        std::fprintf(stderr,
            "usage: sam3-api-test <endpoint> <image_path> <mode> <payload> [options]\n"
            "  endpoint         LingoFuse endpoint; must exactly match the service\n"
            "                   <host> (e.g. 127.0.0.1:12345)\n"
            "  image_path       JPEG/PNG file to send\n"
            "  mode             text | point | box\n"
            "  payload          text:  any UTF-8 string (e.g. \"person\")\n"
            "                   point: \"x1,y1;x2,y2;...\" (pixel coordinates)\n"
            "                   box:   \"x1,y1,x2,y2\"     (pixel coordinates)\n"
            "options:\n"
            "  --app <name>        target app name        (default: sam3_api)\n"
            "  --notify-app <name> client app name        (default: sam3_test_client)\n"
            "  --task-id <u64>     task id                (default: from clock)\n"
            "  --out-dir <dir>     directory to save PNGs (default: none)\n"
            "  --timeout <ms>      LF_Call timeout        (default: 120000)\n"
            "  --wait <ms>         max wait for Notify    (default: 10000)\n"
            "  --verbose           enable LingoFuse debug trace\n");
    }

}  // namespace

int main(int argc, char** argv) {
    if (argc < 5) {
        print_usage();
        return 1;
    }

    Args args;
    std::vector<std::string> pos;
    for (int i = 1; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "--app" && i + 1 < argc) {
            args.target_app = argv[++i];
            continue;
        }
        if (a == "--notify-app" && i + 1 < argc) {
            args.notify_app = argv[++i];
            continue;
        }
        if (a == "--task-id" && i + 1 < argc) {
            args.task_id = static_cast<uint64_t>(std::strtoull(argv[++i], nullptr, 10));
            continue;
        }
        if (a == "--out-dir" && i + 1 < argc) {
            args.out_dir = argv[++i];
            continue;
        }
        if (a == "--timeout" && i + 1 < argc) {
            args.timeout_ms = std::atoi(argv[++i]);
            continue;
        }
        if (a == "--wait" && i + 1 < argc) {
            args.wait_ms = std::atoi(argv[++i]);
            continue;
        }
        if (a == "--verbose") {
            args.verbose = true;
            continue;
        }
        pos.push_back(a);
    }
    if (pos.size() < 4) {
        print_usage();
        return 1;
    }
    args.endpoint = pos[0];
    args.image_path = pos[1];
    args.mode = pos[2];
    args.payload = pos[3];

    if (args.timeout_ms <= 0 || args.wait_ms <= 0) {
        std::fprintf(stderr, "[test] --timeout and --wait must be positive\n");
        return 1;
    }
    if (args.mode != "text" && args.mode != "point" && args.mode != "box") {
        std::fprintf(stderr, "[test] unknown mode: %s\n", args.mode.c_str());
        return 1;
    }

    if (!args.out_dir.empty()) {
        std::error_code ec;
        std::filesystem::create_directories(args.out_dir, ec);
        if (ec) {
            std::fprintf(stderr, "[test] cannot create out-dir '%s': %s\n",
                         args.out_dir.c_str(), ec.message().c_str());
            return 1;
        }
    }

    if (args.task_id == 0) {
        args.task_id = static_cast<uint64_t>(
            std::chrono::duration_cast<std::chrono::milliseconds>(
                std::chrono::system_clock::now().time_since_epoch()).count());
    }
    g_state.task_id = args.task_id;
    g_state.out_dir = args.out_dir;

    std::fprintf(stderr, "[test] task_id=%llu mode=%s\n",
        static_cast<unsigned long long>(args.task_id),
        args.mode.c_str());

    std::vector<uint8_t> image_bytes;
    try {
        image_bytes = read_file(args.image_path);
    }
    catch (const std::exception& e) {
        std::fprintf(stderr, "[test] cannot read image: %s\n", e.what());
        return 2;
    }
    if (image_bytes.empty()) {
        std::fprintf(stderr, "[test] image file is empty: %s\n",
            args.image_path.c_str());
        return 2;
    }
    std::fprintf(stderr, "[test] image bytes: %llu\n",
        static_cast<unsigned long long>(image_bytes.size()));

    void* client_app = nullptr;
    bool  lib_loaded = false;
    bool  app_created = false;
    bool  notify_registered = false;
    bool  prepare_reset = false;
    bool  prepare_done_ok = false;
    int   exit_code = 1;

    if (LF_LoadLibrary() != 1) {
        std::fprintf(stderr, "[test] LF_LoadLibrary failed\n");
        return 3;
    }
    lib_loaded = true;

    if (args.verbose) {
        LF_SetOption("Quiet", "False");
    }

    client_app = LF_CreateApp(args.notify_app.c_str(), "sam3-api-test client");
    if (!client_app) {
        std::fprintf(stderr, "[test] LF_CreateApp failed\n");
        exit_code = 4;
        goto cleanup;
    }
    app_created = true;

    if (!LF_RegisterNotify(client_app, "sam3_notify_from_service",
        "receive PNG notify", nullptr, on_notify)) {
        std::fprintf(stderr, "[test] LF_RegisterNotify failed\n");
        exit_code = 5;
        goto cleanup;
    }
    notify_registered = true;
    std::fprintf(stderr,
        "[test] ready: notify_app=%s notify_api=sam3_notify_from_service\n",
        args.notify_app.c_str());

    LF_ResetPrepare();
    prepare_reset = true;

    std::fprintf(stderr, "[test] prepare_client endpoint=%s\n",
        args.endpoint.c_str());
    if (!LF_PrepareClient(args.endpoint.c_str(), client_app)) {
        std::fprintf(stderr, "[test] LF_PrepareClient failed\n");
        exit_code = 3;
        goto cleanup;
    }
    if (!LF_PrepareDone()) {
        std::fprintf(stderr, "[test] LF_PrepareDone failed\n");
        exit_code = 3;
        goto cleanup;
    }
    prepare_done_ok = true;

    // Wait until the target app/API shows up in the local mesh view before
    // issuing the call. App discovery propagates via periodic broadcasts
    // (typically ~3 s, per LingoFuse.h).
    {
        const char* api_name = (args.mode == "text") ? "sam3_text_segment"
                                                     : "sam3_segment";
        const auto deadline = std::chrono::steady_clock::now()
            + std::chrono::milliseconds(15000);
        while (!LF_CheckApp(args.target_app.c_str())) {
            if (std::chrono::steady_clock::now() >= deadline) {
                std::fprintf(stderr, "[test] app '%s' not discovered\n",
                             args.target_app.c_str());
                exit_code = 3;
                goto cleanup;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(200));
        }
        while (!LF_CheckApi(args.target_app.c_str(), api_name)) {
            if (std::chrono::steady_clock::now() >= deadline) {
                std::fprintf(stderr, "[test] api '%s' not discovered on app '%s'\n",
                             api_name, args.target_app.c_str());
                exit_code = 3;
                goto cleanup;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(200));
        }
    }

    {
        try {
            lf::DataHandle input;
            if (args.mode == "text") {
                input = lf::proto::build_text_segment_input(
                    args.task_id, args.payload,
                    image_bytes.data(), image_bytes.size());
            }
            else if (args.mode == "point") {
                input = lf::proto::build_segment_input(
                    args.task_id, 0, args.payload,
                    image_bytes.data(), image_bytes.size());
            }
            else {
                input = lf::proto::build_segment_input(
                    args.task_id, 1, args.payload,
                    image_bytes.data(), image_bytes.size());
            }

            std::fprintf(stderr,
                "[test] calling %s / %s (task_id=%llu, timeout=%dms)\n",
                args.target_app.c_str(),
                (args.mode == "text") ? "sam3_text_segment" : "sam3_segment",
                static_cast<unsigned long long>(args.task_id),
                args.timeout_ms);

            lf::DataHandle result = lf::call(args.target_app.c_str(), input,
                static_cast<uint64_t>(args.timeout_ms));
            if (!result) {
                throw std::runtime_error(
                    "LF_Call returned null handle (timeout or dispatch failure)");
            }
            const auto raw = result.read_bytes();
            if (raw.empty()) {
                throw std::runtime_error(
                    "empty response (timeout or dispatch failure; verify the service "
                    "is running and <endpoint> matches the service <host>)");
            }
            const std::string json(raw.begin(), raw.end());
            std::cout << "[test] response: " << json << "\n";
            if (json.find("\"ok\":true") == std::string::npos) {
                throw std::runtime_error("service reported failure: " + json);
            }

            const uint64_t exp = extract_notify_attempted(json);
            g_state.expected.store(exp);
            std::fprintf(stderr, "[test] expecting %llu notify payload(s)\n",
                static_cast<unsigned long long>(exp));

            if (exp > 0) {
                std::unique_lock<std::mutex> lk(g_state.mtx);
                const auto deadline = std::chrono::steady_clock::now()
                    + std::chrono::milliseconds(args.wait_ms);
                while (g_state.received.load() < exp) {
                    if (g_state.cv.wait_until(lk, deadline)
                        == std::cv_status::timeout) {
                        break;
                    }
                }
                const uint64_t got = g_state.received.load();
                if (got < exp) {
                    std::fprintf(stderr,
                        "[test] timeout: received %llu / %llu notify\n",
                        static_cast<unsigned long long>(got),
                        static_cast<unsigned long long>(exp));
                    exit_code = 6;
                    goto cleanup;
                }
                std::fprintf(stderr, "[test] all %llu notify received\n",
                    static_cast<unsigned long long>(got));
            }

            if (g_state.write_failed.load()) {
                throw std::runtime_error("one or more artifact files could not be written");
            }
        }
        catch (const std::exception& e) {
            std::fprintf(stderr, "[test] error: %s\n", e.what());
            exit_code = 7;
            goto cleanup;
        }
    }

    exit_code = 0;

cleanup:
    if (prepare_done_ok) {
        LF_ExitMainThread();
    }
    if (app_created && client_app) {
        LF_FreeApp(client_app);
        client_app = nullptr;
        app_created = false;
    }
    if (prepare_done_ok || prepare_reset) {
        LF_Shutdown();
    }
    if (lib_loaded) {
        LF_FreeLibrary();
    }

    std::fprintf(stderr, "[test] shutdown complete\n");
    return exit_code;
}