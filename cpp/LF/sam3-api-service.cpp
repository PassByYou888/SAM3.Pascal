#include "sam3_api.hpp"
#include "sam3/pipeline.h"

#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "stb_image_write.h"
#include "stb_image.h"

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <climits>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <memory>
#include <mutex>
#include <queue>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace {

struct Artifact {
    std::string          name;
    std::vector<uint8_t> bytes;
};

// Outbound notification work. A Call callback (worker thread) only enqueues;
// the main thread drains the queue and performs the actual LF_UID_Notify.
// LingoFuse forbids remote invocations from inside a callback.
struct NotifyJob {
    lf::P2PUID              sender;
    uint64_t                task_id = 0;
    std::vector<Artifact>   artifacts;
};

struct JobResult {
    bool                                     ok         = false;
    std::string                              error;
    int                                      width      = 0;
    int                                      height     = 0;
    std::vector<lf::proto::DetectionSummary> detections;
    std::vector<Artifact>                    artifacts;
};

struct DecodedImage {
    int                  width  = 0;
    int                  height = 0;
    std::vector<uint8_t> rgb;
};

struct Color { uint8_t r, g, b; };

Color pick_color(int index) {
    static const Color palette[] = {
        {255, 0, 0}, {0, 180, 255}, {0, 220, 120}, {255, 180, 0},
        {180, 0, 255}, {0, 255, 255}, {255, 0, 255}, {255, 255, 0},
    };
    constexpr size_t n = sizeof(palette) / sizeof(palette[0]);
    return palette[static_cast<size_t>(index) % n];
}

void png_write_func(void* ctx, void* data, int size) {
    auto* out = static_cast<std::vector<uint8_t>*>(ctx);
    auto* p   = static_cast<uint8_t*>(data);
    out->insert(out->end(), p, p + size);
}

}  // namespace

static std::atomic<bool> g_running{true};
static std::atomic<bool> g_verbose{false};
static std::unique_ptr<sam3::Sam3ImagePipeline> g_pipeline;
static std::mutex        g_infer_mutex;
static std::mutex        g_cmd_mutex;
static std::queue<std::string> g_cmds;
static std::mutex        g_notify_mutex;
static std::queue<NotifyJob> g_notify_jobs;
static void*             g_app = nullptr;
static std::string       g_app_name = "sam3_api";

namespace {

DecodedImage decode_image_rgb(const std::vector<uint8_t>& bytes) {
    if (bytes.empty()) throw std::runtime_error("empty image buffer");
    if (bytes.size() > static_cast<size_t>(INT_MAX)) throw std::runtime_error("image buffer too large");
    int w = 0, h = 0, ch = 0;
    uint8_t* p = stbi_load_from_memory(bytes.data(), static_cast<int>(bytes.size()), &w, &h, &ch, 3);
    if (!p) throw std::runtime_error("failed to decode image");
    DecodedImage di;
    di.width  = w;
    di.height = h;
    di.rgb.assign(p, p + static_cast<size_t>(w) * static_cast<size_t>(h) * 3);
    stbi_image_free(p);
    return di;
}

std::vector<float> parse_points_px(const std::string& text) {
    std::vector<float> values;
    const char* p = text.c_str();
    while (*p != '\0') {
        const unsigned char ch = static_cast<unsigned char>(*p);
        if (std::isspace(ch) || *p == ',' || *p == ';') { ++p; continue; }
        char* end = nullptr;
        const float v = std::strtof(p, &end);
        if (end == p) throw std::runtime_error(std::string("invalid point token near: ") + p);
        values.push_back(v);
        p = end;
    }
    if (values.empty() || (values.size() % 2) != 0)
        throw std::runtime_error("point mode requires one or more 'x,y' pairs");
    return values;
}

std::vector<float> parse_box_px(const std::string& text) {
    std::vector<float> values;
    const char* p = text.c_str();
    while (*p != '\0') {
        const unsigned char ch = static_cast<unsigned char>(*p);
        if (std::isspace(ch) || *p == ',') { ++p; continue; }
        char* end = nullptr;
        const float v = std::strtof(p, &end);
        if (end == p) throw std::runtime_error(std::string("invalid box token near: ") + p);
        values.push_back(v);
        p = end;
    }
    if (values.size() != 4)
        throw std::runtime_error("box mode requires exactly 4 floats: x1,y1,x2,y2");
    if (values[0] > values[2]) std::swap(values[0], values[2]);
    if (values[1] > values[3]) std::swap(values[1], values[3]);
    return values;
}

JobResult build_job_result(const sam3::Sam3Prediction& pred, const DecodedImage& di) {
    JobResult res;
    res.width  = di.width;
    res.height = di.height;

    if (pred.width != di.width || pred.height != di.height) {
        res.error = "pipeline returned mismatched image dimensions";
        return res;
    }

    std::vector<uint8_t> overlay = di.rgb;
    constexpr float kMaskThreshold = 0.5f;
    const size_t hw = static_cast<size_t>(di.width) * static_cast<size_t>(di.height);

    for (int32_t i = 0; i < pred.count; ++i) {
        const float* mask = pred.masks.data() + static_cast<size_t>(i) * hw;
        const float* box  = pred.boxes_xyxy.data() + static_cast<size_t>(i) * 4;

        lf::proto::DetectionSummary ds;
        ds.score = pred.scores[static_cast<size_t>(i)];
        for (int k = 0; k < 4; ++k) ds.box_xyxy[k] = box[k];
        ds.mask_index = i;

        int min_x = di.width, min_y = di.height, max_x = -1, max_y = -1, area = 0;
        std::vector<uint8_t> bin(hw, 0);
        for (size_t p = 0; p < hw; ++p) {
            if (mask[p] > kMaskThreshold) {
                ++area;
                bin[p] = 255;
                const int x = static_cast<int>(p % static_cast<size_t>(di.width));
                const int y = static_cast<int>(p / static_cast<size_t>(di.width));
                if (x < min_x) min_x = x;
                if (y < min_y) min_y = y;
                if (x > max_x) max_x = x;
                if (y > max_y) max_y = y;
            }
        }
        ds.mask_area = area;
        if (area > 0) {
            ds.mask_bbox[0] = min_x;
            ds.mask_bbox[1] = min_y;
            ds.mask_bbox[2] = max_x;
            ds.mask_bbox[3] = max_y;
        }

        {
            std::vector<uint8_t> png;
            stbi_write_png_to_func(png_write_func, &png,
                                   di.width, di.height, 1, bin.data(), di.width);
            if (png.empty()) {
                res.error = "failed to encode mask PNG for detection " + std::to_string(i);
                return res;
            }
            res.artifacts.push_back({"det_" + std::to_string(i) + ".mask.png", std::move(png)});
        }

        const Color c = pick_color(i);
        for (size_t p = 0; p < hw; ++p) {
            if (bin[p] == 0) continue;
            overlay[p * 3 + 0] = static_cast<uint8_t>((static_cast<int>(overlay[p * 3 + 0]) + c.r) / 2);
            overlay[p * 3 + 1] = static_cast<uint8_t>((static_cast<int>(overlay[p * 3 + 1]) + c.g) / 2);
            overlay[p * 3 + 2] = static_cast<uint8_t>((static_cast<int>(overlay[p * 3 + 2]) + c.b) / 2);
        }

        res.detections.push_back(ds);
    }

    {
        std::vector<uint8_t> png;
        stbi_write_png_to_func(png_write_func, &png,
                               di.width, di.height, 3, overlay.data(), di.width * 3);
        if (png.empty()) {
            res.error = "failed to encode overlay PNG";
            return res;
        }
        res.artifacts.insert(res.artifacts.begin(), {"overlay.png", std::move(png)});
    }

    res.ok = true;
    return res;
}

JobResult run_text_segment_job(const sam3::Sam3ImagePipeline& pipeline,
                                const std::vector<uint8_t>& image,
                                const std::string& prompt) {
    JobResult res;
    try {
        DecodedImage di = decode_image_rgb(image);
        sam3::Sam3Prediction pred = pipeline.predict_memory(image.data(), image.size(), prompt);
        return build_job_result(pred, di);
    } catch (const std::exception& e) {
        res.error = e.what();
        return res;
    }
}

JobResult run_segment_job(const sam3::Sam3ImagePipeline& pipeline,
                           const std::vector<uint8_t>& image,
                           uint8_t mode,
                           const std::string& coords) {
    JobResult res;
    try {
        DecodedImage di = decode_image_rgb(image);
        sam3::Sam3Prediction pred;

        if (mode == 0) {
            const std::vector<float> pts_px = parse_points_px(coords);
            const int32_t count = static_cast<int32_t>(pts_px.size() / 2);
            std::vector<float> norm(pts_px.size());
            for (size_t i = 0; i < pts_px.size(); i += 2) {
                norm[i]     = pts_px[i]     / static_cast<float>(di.width);
                norm[i + 1] = pts_px[i + 1] / static_cast<float>(di.height);
            }
            std::vector<int32_t> labels(static_cast<size_t>(count), 1);
            pred = pipeline.predict_points_memory(image.data(), image.size(),
                                                   norm.data(), labels.data(), count);
        } else if (mode == 1) {
            const std::vector<float> box = parse_box_px(coords);
            pred = pipeline.predict_box_memory(image.data(), image.size(),
                                                box[0], box[1], box[2], box[3]);
        } else {
            res.error = "unknown mode (0=point, 1=box)";
            return res;
        }

        return build_job_result(pred, di);
    } catch (const std::exception& e) {
        res.error = e.what();
        return res;
    }
}

}  // namespace

static void send_notifications(const lf::P2PUID& sender, uint64_t task_id,
                                const std::vector<Artifact>& artifacts) {
    for (const auto& art : artifacts) {
        lf::DataHandle h = lf::proto::build_notify(task_id, art.name,
                                                    art.bytes.data(), art.bytes.size());
        lf::uid_notify(sender, h.raw());
        if (g_verbose.load()) {
            std::fprintf(stderr, "[service] notify task_id=%llu name=%s size=%llu\n",
                         static_cast<unsigned long long>(task_id),
                         art.name.c_str(),
                         static_cast<unsigned long long>(art.bytes.size()));
        }
    }
}

// Called from a Call callback (worker thread). Do not perform the remote
// Notify here: queue it and let the main thread send it.
static void enqueue_notifications(const lf::P2PUID& sender, uint64_t task_id,
                                  std::vector<Artifact>&& artifacts) {
    if (artifacts.empty()) return;
    std::lock_guard<std::mutex> lk(g_notify_mutex);
    g_notify_jobs.push(NotifyJob{sender, task_id, std::move(artifacts)});
}

// Called from the main thread (and once during shutdown).
static void drain_notifications() {
    std::queue<NotifyJob> local;
    {
        std::lock_guard<std::mutex> lk(g_notify_mutex);
        std::swap(local, g_notify_jobs);
    }
    while (!local.empty()) {
        NotifyJob job = std::move(local.front());
        local.pop();
        try {
            send_notifications(job.sender, job.task_id, job.artifacts);
        } catch (const std::exception& e) {
            std::fprintf(stderr, "[service] notify failed: %s\n", e.what());
        }
    }
}

static void write_output_json(void* output_raw, const std::string& json) {
    try {
        lf::DataHandle out = lf::DataHandle::wrap(output_raw, false);
        out.write_bytes(json.data(), json.size());
    } catch (const std::exception& e) {
        std::fprintf(stderr, "[service] write output failed: %s\n", e.what());
    }
}

static void on_text_segment(void* /*trigger*/, void* input_raw, void* output_raw) {
    uint64_t    task_id = 0;
    std::string out_json;

    try {
        if (!g_pipeline) {
            out_json = lf::proto::encode_error(0, "pipeline not initialized");
        } else {
            const lf::P2PUID sender = lf::get_p2p_uid(input_raw);
            if (sender.is_null()) {
                out_json = lf::proto::encode_error(0, "no p2p uid, cannot notify back");
            } else {
                lf::DataHandle input = lf::DataHandle::wrap(input_raw, false);
                const lf::proto::TextSegmentRequest req = lf::proto::parse_text_segment(input);
                task_id = req.task_id;

                JobResult res;
                {
                    std::lock_guard<std::mutex> lk(g_infer_mutex);
                    res = run_text_segment_job(*g_pipeline, req.image, req.prompt);
                }

                if (res.ok) {
                    const int notify_count = static_cast<int>(res.artifacts.size());
                    enqueue_notifications(sender, req.task_id, std::move(res.artifacts));
                    out_json = lf::proto::encode_ok(req.task_id, res.width, res.height,
                                                     res.detections, notify_count);
                    std::fprintf(stderr, "[service] text_segment task_id=%llu detections=%llu notify=%d\n",
                                 static_cast<unsigned long long>(req.task_id),
                                 static_cast<unsigned long long>(res.detections.size()),
                                 notify_count);
                } else {
                    out_json = lf::proto::encode_error(req.task_id, res.error);
                    std::fprintf(stderr, "[service] text_segment task_id=%llu error=%s\n",
                                 static_cast<unsigned long long>(req.task_id),
                                 res.error.c_str());
                }
            }
        }
    } catch (const std::exception& e) {
        out_json = lf::proto::encode_error(task_id, e.what());
        std::fprintf(stderr, "[service] text_segment task_id=%llu exception=%s\n",
                     static_cast<unsigned long long>(task_id), e.what());
    }

    write_output_json(output_raw, out_json);
}

static void on_segment(void* /*trigger*/, void* input_raw, void* output_raw) {
    uint64_t    task_id = 0;
    std::string out_json;

    try {
        if (!g_pipeline) {
            out_json = lf::proto::encode_error(0, "pipeline not initialized");
        } else {
            const lf::P2PUID sender = lf::get_p2p_uid(input_raw);
            if (sender.is_null()) {
                out_json = lf::proto::encode_error(0, "no p2p uid, cannot notify back");
            } else {
                lf::DataHandle input = lf::DataHandle::wrap(input_raw, false);
                const lf::proto::SegmentRequest req = lf::proto::parse_segment(input);
                task_id = req.task_id;

                JobResult res;
                {
                    std::lock_guard<std::mutex> lk(g_infer_mutex);
                    res = run_segment_job(*g_pipeline, req.image, req.mode, req.coords);
                }

                if (res.ok) {
                    const int notify_count = static_cast<int>(res.artifacts.size());
                    enqueue_notifications(sender, req.task_id, std::move(res.artifacts));
                    out_json = lf::proto::encode_ok(req.task_id, res.width, res.height,
                                                     res.detections, notify_count);
                    std::fprintf(stderr, "[service] segment task_id=%llu mode=%u detections=%llu notify=%d\n",
                                 static_cast<unsigned long long>(req.task_id),
                                 static_cast<unsigned>(req.mode),
                                 static_cast<unsigned long long>(res.detections.size()),
                                 notify_count);
                } else {
                    out_json = lf::proto::encode_error(req.task_id, res.error);
                    std::fprintf(stderr, "[service] segment task_id=%llu error=%s\n",
                                 static_cast<unsigned long long>(req.task_id),
                                 res.error.c_str());
                }
            }
        }
    } catch (const std::exception& e) {
        out_json = lf::proto::encode_error(task_id, e.what());
        std::fprintf(stderr, "[service] segment task_id=%llu exception=%s\n",
                     static_cast<unsigned long long>(task_id), e.what());
    }

    write_output_json(output_raw, out_json);
}

static void handle_command(const std::string& raw) {
    std::string line;
    line.reserve(raw.size());
    for (char c : raw) {
        if (c != '\r' && c != '\n' && c != '\t') line.push_back(c);
    }
    if (line.empty()) return;

    std::istringstream ss(line);
    std::string op;
    ss >> op;
    if (op.empty()) return;

    if (op == "help" || op == "?") {
        std::cout <<
            "commands:\n"
            "  help                     show this list\n"
            "  debug on|off             toggle LingoFuse debug option + verbose logs\n"
            "  stats                    print LF status queue length\n"
            "  status                   drain LF status queue to stdout\n"
            "  app                      print registered app name + api list\n"
            "  bind                     bind the app to currently unbound clients\n"
            "  quit | exit              graceful shutdown\n";
    } else if (op == "debug") {
        std::string val;
        ss >> val;
        if (val == "on" || val == "1") {
            LF_SetOption("debug", "1");
            g_verbose.store(true);
            std::cout << "[service] debug ON\n";
        } else if (val == "off" || val == "0") {
            LF_SetOption("debug", "0");
            g_verbose.store(false);
            std::cout << "[service] debug OFF\n";
        } else {
            std::cout << "usage: debug on|off\n";
        }
    } else if (op == "stats") {
        std::cout << "[service] status queue: " << LF_GetStatusCount() << "\n";
    } else if (op == "status") {
        int drained = 0;
        while (LF_GetStatusCount() > 0) {
            const char* s = LF_GetStatus();
            if (!s) break;
            std::cout << "[LF] " << s << "\n";
            ++drained;
            if (drained > 10000) break;
        }
        if (drained == 0) std::cout << "[service] status queue empty\n";
    } else if (op == "app") {
        std::cout << "[service] app=" << g_app_name
                  << " apis=sam3_text_segment, sam3_segment\n";
    } else if (op == "bind") {
        if (g_app != nullptr) {
            const int bound = LF_BindApp(g_app);
            std::cout << "[service] bound " << bound << " client(s)\n";
        } else {
            std::cout << "[service] app not ready\n";
        }
    } else if (op == "quit" || op == "exit") {
        g_running.store(false);
    } else {
        std::cout << "unknown command: " << op << " (try 'help')\n";
    }
    std::cout.flush();
}

static void drain_stdin_commands() {
    std::queue<std::string> local;
    {
        std::lock_guard<std::mutex> lk(g_cmd_mutex);
        std::swap(local, g_cmds);
    }
    while (!local.empty()) {
        handle_command(local.front());
        local.pop();
    }
}

static void stdin_thread_fn() {
    std::string line;
    while (g_running.load() && std::getline(std::cin, line)) {
        std::lock_guard<std::mutex> lk(g_cmd_mutex);
        g_cmds.push(line);
    }
}

static void signal_handler(int /*sig*/) {
    g_running.store(false);
}

static void print_usage() {
    std::fprintf(stderr,
        "usage: sam3-api-service <model.gguf> <listen> <host> [options]\n"
        "  listen           listening bind address, passed verbatim to\n"
        "                   LF_PrepareService, e.g. 0.0.0.0\n"
        "  host             advertised (physics) address, passed verbatim to\n"
        "                   LF_PrepareService; it MUST exactly match the client's\n"
        "                   <endpoint> string, e.g. 127.0.0.1:12345\n"
        "  --cpu            disable GPU\n"
        "  --bpe <path>     tokenizer BPE path (default: built-in)\n"
        "  --app <name>     LingoFuse app name (default: sam3_api)\n"
        "  --verbose        print per-request logs\n");
}

int main(int argc, char** argv) {
    std::string model_path;
    std::string listen_addr;
    std::string host_addr;
    std::string bpe_path;
    bool        prefer_gpu = true;
    bool        initial_verbose = false;

    std::vector<std::string> pos;
    for (int i = 1; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "--cpu") { prefer_gpu = false; continue; }
        if (a == "--verbose") { initial_verbose = true; continue; }
        if (a == "--bpe" && i + 1 < argc) { bpe_path = argv[++i]; continue; }
        if (a == "--app" && i + 1 < argc) { g_app_name = argv[++i]; continue; }
        if (a.size() > 2 && a[0] == '-' && a[1] == '-') {
            std::fprintf(stderr, "[service] unknown option: %s\n", a.c_str());
            return 1;
        }
        pos.push_back(a);
    }

    if (pos.size() < 3) {
        print_usage();
        return 1;
    }
    model_path  = pos[0];
    listen_addr = pos[1];
    host_addr   = pos[2];

    g_verbose.store(initial_verbose);
    std::signal(SIGINT, signal_handler);

    int  exit_code         = 0;
    bool lib_loaded        = false;
    bool prepare_attempted = false;
    bool prepare_done      = false;

    auto cleanup = [&]() {
        // Documented cleanup order: LF_ExitMainThread -> LF_FreeApp -> LF_Shutdown.
        // Unregister while the framework is still fully active.
        if (g_app != nullptr) {
            LF_Unregister(g_app, "sam3_segment");
            LF_Unregister(g_app, "sam3_text_segment");
        }
        if (prepare_done) {
            LF_ExitMainThread();
        }
        if (g_app != nullptr) {
            LF_FreeApp(g_app);
            g_app = nullptr;
        }
        if (prepare_attempted) {
            LF_Shutdown();
        }
        if (lib_loaded) {
            LF_FreeLibrary();
        }
    };

    // 1. Load the LingoFuse runtime FIRST. Until this succeeds every LF_*
    //    wrapper is a no-op that returns 0 / NULL (see LingoFuse.c guards).
    if (LF_LoadLibrary() != 1) {
        std::fprintf(stderr, "[service] LF_LoadLibrary failed\n");
        return 1;
    }
    lib_loaded = true;

    if (initial_verbose) {
        LF_SetOption("Quiet", "False");
    }

    // 2. Load the model.
    std::fprintf(stderr, "[service] loading model: %s\n", model_path.c_str());
    try {
        g_pipeline.reset(new sam3::Sam3ImagePipeline(model_path, prefer_gpu, bpe_path));
    } catch (const std::exception& e) {
        std::fprintf(stderr, "[service] model load failed: %s\n", e.what());
        exit_code = 2;
        cleanup();
        return exit_code;
    }
    std::fprintf(stderr, "[service] model loaded (gpu=%s)\n", prefer_gpu ? "on" : "off");

    // 3. Create the app and register the APIs before preparing the service
    //    (matches the ordering documented in LingoFuse.h).
    g_app = LF_CreateApp(g_app_name.c_str(), "SAM3 segmentation service");
    if (!g_app) {
        std::fprintf(stderr, "[service] LF_CreateApp failed\n");
        exit_code = 4;
        cleanup();
        return exit_code;
    }

    if (!LF_RegisterCall(g_app, "sam3_text_segment", "text prompt segmentation",
                         nullptr, on_text_segment)) {
        std::fprintf(stderr, "[service] register sam3_text_segment failed\n");
        exit_code = 5;
        cleanup();
        return exit_code;
    }
    if (!LF_RegisterCall(g_app, "sam3_segment", "point/box prompt segmentation",
                         nullptr, on_segment)) {
        std::fprintf(stderr, "[service] register sam3_segment failed\n");
        exit_code = 5;
        cleanup();
        return exit_code;
    }

    // 4. Start the service.
    std::fprintf(stderr, "[service] prepare_service listen=%s host=%s\n",
                 listen_addr.c_str(), host_addr.c_str());
    prepare_attempted = true;
    const int prep_rc = LF_PrepareService(listen_addr.c_str(), host_addr.c_str());
    if (prep_rc != 1) {
        std::fprintf(stderr, "[service] LF_PrepareService failed: rc=%d\n", prep_rc);
        exit_code = 3;
        cleanup();
        return exit_code;
    }

    const int done_rc = LF_PrepareDone();
    if (done_rc != 1) {
        std::fprintf(stderr, "[service] LF_PrepareDone failed: rc=%d\n", done_rc);
        exit_code = 3;
        cleanup();
        return exit_code;
    }
    prepare_done = true;

    // 5. Bind the app to inbound clients. A pure service has no
    //    LF_PrepareClient(..., app) call path, so LF_BindApp is the way to
    //    attach the app to the service's client connections. Rebinding
    //    periodically catches clients that connect after startup.
    {
        const int bound = LF_BindApp(g_app);
        std::fprintf(stderr, "[service] bind: %d client(s)\n", bound);
    }

    std::fprintf(stderr, "[service] ready: app=%s apis=sam3_text_segment,sam3_segment\n",
                 g_app_name.c_str());
    std::fprintf(stderr, "[service] type 'help' for commands\n");

    std::thread stdin_thread(stdin_thread_fn);
    stdin_thread.detach();

    auto last_bind = std::chrono::steady_clock::now();
    while (g_running.load()) {
        drain_stdin_commands();
        drain_notifications();

        const auto now = std::chrono::steady_clock::now();
        if (now - last_bind >= std::chrono::milliseconds(500)) {
            last_bind = now;
            const int bound = LF_BindApp(g_app);
            if (bound > 0) {
                std::fprintf(stderr, "[service] bind: %d new client(s)\n", bound);
            }
        }

        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }

    std::fprintf(stderr, "[service] shutting down\n");

    // Flush notifications that were queued right before shutdown.
    drain_notifications();

    exit_code = 0;
    cleanup();
    std::fprintf(stderr, "[service] shutdown complete\n");
    return exit_code;
}