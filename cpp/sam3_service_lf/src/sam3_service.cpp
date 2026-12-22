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
#include <condition_variable>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <iostream>
#include <memory>
#include <mutex>
#include <queue>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <unordered_map>
#include <utility>
#include <vector>

#ifdef _WIN32
#include <windows.h>
#endif

namespace {

// ---------------------------------------------------------------------------
// Portable (copy-anywhere) path helpers.
//
// Every resource the service needs - the GGUF weights and the tokenizer BPE -
// is addressed relative to the directory that holds this executable. That is
// what makes "copy the folder anywhere and run" work without a single absolute
// path baked into the binary.
// ---------------------------------------------------------------------------
std::string executable_directory() {
#ifdef _WIN32
    char buf[MAX_PATH * 4];
    const DWORD n = GetModuleFileNameA(nullptr, buf, static_cast<DWORD>(sizeof(buf)));
    if (n > 0 && n < sizeof(buf)) {
        std::string p(buf, static_cast<size_t>(n));
        const size_t s = p.find_last_of("\\/");
        if (s != std::string::npos) return p.substr(0, s);
    }
    return std::string(".");
#else
    return std::string(".");
#endif
}

bool is_absolute_path(const std::string& p) {
    if (p.empty()) return false;
#ifdef _WIN32
    if (p.size() >= 2 && p[1] == ':') return true;
#endif
    return p[0] == '/' || p[0] == '\\';
}

std::string resolve_near_exe(const std::string& p) {
    if (p.empty() || is_absolute_path(p)) return p;
    return executable_directory() + "\\" + p;
}

bool file_exists(const std::string& p) {
    if (p.empty()) return false;
    FILE* f = std::fopen(p.c_str(), "rb");
    if (!f) return false;
    std::fclose(f);
    return true;
}

}  // namespace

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

    // Rich-path telemetry, ignored by the legacy JSON encoders.
    float        presence     = 0.0f;
    float        threshold    = 0.0f;
    uint32_t     max_keep     = 0;
    uint32_t     session_id   = 0;
    bool         session_hit  = false;
    uint64_t     encode_ms    = 0;
    int          semantic_w   = 0;
    int          semantic_h   = 0;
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
// Cached vision features, one entry per open "sam3_rich" session.
static std::unordered_map<uint32_t, std::unique_ptr<sam3::Sam3ImageSession>> g_sessions;
static uint32_t          g_next_session_id = 1;
static std::mutex        g_cmd_mutex;
static std::queue<std::string> g_cmds;
static std::mutex        g_notify_mutex;
static std::queue<NotifyJob> g_notify_jobs;
static void*             g_app = nullptr;
static std::string       g_app_name = "sam3_api";

// Service telemetry exposed through the "sam3_info" API. The Pascal client
// polls it to show model/busy state without starting a real inference job.
static std::string       g_model_path;
static std::string       g_listen_addr;
static std::string       g_host_addr;
static std::chrono::steady_clock::time_point g_start_time = std::chrono::steady_clock::now();
static std::atomic<uint64_t> g_request_count{0};
static std::atomic<uint64_t> g_last_duration_ms{0};
static std::atomic<bool>     g_infer_busy{false};

// ---------------------------------------------------------------------------
// Permanent service + inference queue.
//
// The service is a resident daemon: it starts, prints its state, and never
// exits on its own. Closing every client does NOT stop it - a model load costs
// seconds, and the demos are started and stopped all the time.
//
// Every inference API (sam3_text_segment / sam3_segment / sam3_rich) is
// dispatched through ONE FIFO queue served by ONE worker thread:
//
//   LF callback thread        worker thread
//   ------------------        -------------
//   read payload bytes  -->   pop front -> parse -> run pipeline
//   push job, wait done       enqueue notify artifacts
//   write JSON answer         mark done, wake the caller
//
// The callback keeps the answers inline (the LF data handle is only valid for
// the duration of the call), so the queue is a true ordered pipeline: jobs are
// computed strictly one at a time, in arrival order, no matter how many
// clients call at once, and no client can starve another.
//
// "sam3_info" is deliberately NOT queued: it is a cheap status probe, and the
// demos call it before every job to show queue depth / busy state. Queuing it
// would turn a monitor into a 60 s block.
// ---------------------------------------------------------------------------
static std::atomic<bool>  g_linked{false};
static std::mutex         g_peers_mutex;
static std::vector<lf::P2PUID> g_peers;

enum class JobKind { TextSegment, Segment, Rich };

struct Job {
    JobKind                 kind{JobKind::Rich};
    std::vector<uint8_t>    payload;
    lf::P2PUID              sender{};
    std::chrono::steady_clock::time_point enqueued{};
    int                     depth_on_arrival{0};
    bool                    done{false};
    std::string             result_json;
    std::mutex              mutex;
    std::condition_variable cv;
};

static std::mutex                     g_queue_mutex;
static std::condition_variable        g_queue_cv;
static std::deque<std::shared_ptr<Job>> g_queue;
static std::atomic<int>               g_queue_depth{0};    // waiting + running
static std::atomic<uint64_t>          g_queue_seq{0};      // jobs ever enqueued
static std::atomic<uint64_t>          g_queue_max_depth{0};
static std::thread                    g_worker_thread;
static std::atomic<int>               g_gpu_index{-1};     // -1 = default device
static std::atomic<bool>              g_gpu_active{false};  // weights on an accelerator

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

// ---------------------------------------------------------------------------
// "sam3_rich" wire format. Own little-endian layout, kept separate from the
// legacy SAGS/SAGT payloads so every existing client keeps working unchanged:
//
//   u32 magic 'SAGR' | u64 task
//   u32 prompt_len + bytes
//   u32 point_count + u32 labels[n] + f32 xy[2n]
//   u32 box_count   + u32 labels[n] + f32 cxcywh[4n]
//   f32 threshold | u32 max_keep | u32 flags | u32 session_mode | u32 session_id
//   u32 image_len + bytes
//
// flags bits: 1 want detection masks, 2 want semantic map, 4 want overlay,
//             8 want per-instance mask PNG (default 1|4|8 when flags == 0)
// session_mode: 0 = no cache, 1 = open/reuse a cached image session,
//               2 = close the session and do nothing else
// ---------------------------------------------------------------------------
constexpr uint32_t kMagicRich = 0x53414752u;  // 'SAGR'

constexpr uint32_t kRichWantMasks      = 1u;
constexpr uint32_t kRichWantSemantic   = 2u;
constexpr uint32_t kRichWantOverlay    = 4u;
constexpr uint32_t kRichWantDetPng     = 8u;

struct RichRequest {
    uint64_t             task_id = 0;
    std::string          prompt;
    std::vector<float>   points_xy;
    std::vector<int32_t> point_labels;
    std::vector<float>   boxes_cxcywh;
    std::vector<int32_t> box_labels;
    float                threshold = -1.0f;
    uint32_t             max_keep = 0;
    uint32_t             flags = 0;
    uint32_t             session_mode = 0;
    uint32_t             session_id = 0;
    std::vector<uint8_t> image;
};

struct RichReader {
    const std::vector<uint8_t>& b;
    size_t p = 0;

    void need(size_t n) const {
        if (p + n > b.size()) throw std::runtime_error("proto: truncated rich payload");
    }
    uint32_t u32() {
        need(4);
        const uint32_t v = static_cast<uint32_t>(b[p]) |
                           (static_cast<uint32_t>(b[p + 1]) << 8) |
                           (static_cast<uint32_t>(b[p + 2]) << 16) |
                           (static_cast<uint32_t>(b[p + 3]) << 24);
        p += 4;
        return v;
    }
    uint64_t u64() {
        const uint64_t lo = u32();
        const uint64_t hi = u32();
        return lo | (hi << 32);
    }
    float f32() {
        const uint32_t v = u32();
        float f = 0.0f;
        std::memcpy(&f, &v, sizeof(f));
        return f;
    }
    void raw(size_t n, void* out) {
        need(n);
        std::memcpy(out, b.data() + p, n);
        p += n;
    }
};

RichRequest parse_rich(const std::vector<uint8_t>& buf) {
    RichReader r{ buf };
    if (r.u32() != kMagicRich) throw std::runtime_error("proto: bad magic (rich)");
    RichRequest req;
    req.task_id = r.u64();

    uint32_t plen = r.u32();
    req.prompt.resize(plen);
    if (plen) r.raw(plen, req.prompt.data());

    const uint32_t point_count = r.u32();
    if (point_count > 4096) throw std::runtime_error("proto: too many points");
    req.point_labels.resize(point_count);
    req.points_xy.resize(static_cast<size_t>(point_count) * 2);
    for (uint32_t i = 0; i < point_count; ++i) req.point_labels[i] = static_cast<int32_t>(r.u32());
    for (uint32_t i = 0; i < point_count * 2; ++i) req.points_xy[i] = r.f32();

    const uint32_t box_count = r.u32();
    if (box_count > 1024) throw std::runtime_error("proto: too many boxes");
    req.box_labels.resize(box_count);
    req.boxes_cxcywh.resize(static_cast<size_t>(box_count) * 4);
    for (uint32_t i = 0; i < box_count; ++i) req.box_labels[i] = static_cast<int32_t>(r.u32());
    for (uint32_t i = 0; i < box_count * 4; ++i) req.boxes_cxcywh[i] = r.f32();

    req.threshold = r.f32();
    req.max_keep = r.u32();
    req.flags = r.u32();
    req.session_mode = r.u32();
    req.session_id = r.u32();
    if (req.flags == 0) req.flags = kRichWantMasks | kRichWantOverlay | kRichWantDetPng;

    const uint32_t ilen = r.u32();
    req.image.resize(ilen);
    if (ilen) r.raw(ilen, req.image.data());
    if (r.p != buf.size()) throw std::runtime_error("proto: trailing bytes after rich payload");
    return req;
}

JobResult build_job_result(const sam3::Sam3Prediction& pred, const DecodedImage& di,
                            size_t max_keep, bool want_masks = true) {
    JobResult res;
    res.width  = di.width;
    res.height = di.height;

    if (pred.width != di.width || pred.height != di.height) {
        res.error = "pipeline returned mismatched image dimensions";
        return res;
    }

    // A point prompt makes the pipeline return its whole proposal set (hundreds
    // of masks). Sending all of them costs seconds of PNG encoding and floods
    // the client, so keep only the highest scoring ones. Text prompts are
    // already filtered by the model and normally yield one or two masks.
    std::vector<int32_t> order;
    order.reserve(static_cast<size_t>(pred.count));
    for (int32_t i = 0; i < pred.count; ++i)
        order.push_back(i);
    std::stable_sort(order.begin(), order.end(), [&pred](int32_t a, int32_t b) {
        return pred.scores[static_cast<size_t>(a)] > pred.scores[static_cast<size_t>(b)];
    });
    if (max_keep > 0 && order.size() > max_keep)
        order.resize(max_keep);

    std::vector<uint8_t> overlay = di.rgb;
    constexpr float kMaskThreshold = 0.5f;
    const size_t hw = static_cast<size_t>(di.width) * static_cast<size_t>(di.height);

    for (size_t oi = 0; oi < order.size(); ++oi) {
        const int32_t i = order[oi];

        lf::proto::DetectionSummary ds;
        ds.score = pred.scores[static_cast<size_t>(i)];
        ds.mask_index = -1;

        // A caller may ask for boxes and scores only (kRichWantMasks off). The
        // pipeline then leaves the mask stack empty, so every mask lookup below
        // has to be skipped instead of reading past the end of the buffer.
        const bool has_mask =
            want_masks && !pred.masks.empty() &&
            pred.masks.size() >= (static_cast<size_t>(i) + 1) * hw;

        const float* box = pred.boxes_xyxy.data() + static_cast<size_t>(i) * 4;
        for (int k = 0; k < 4; ++k) ds.box_xyxy[k] = box[k];
        if (!has_mask) {
            res.detections.push_back(ds);
            continue;
        }

        const float* mask = pred.masks.data() + static_cast<size_t>(i) * hw;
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

    res.presence = pred.presence;

    // The semantic head is always computed inside segmentation_head; the rich
    // path simply stops throwing it away.
    if (!pred.semantic.empty() && pred.semantic_width > 0 && pred.semantic_height > 0) {
        std::vector<uint8_t> sem(static_cast<size_t>(pred.semantic_width) * static_cast<size_t>(pred.semantic_height));
        for (size_t i = 0; i < sem.size() && i < pred.semantic.size(); ++i) {
            float v = pred.semantic[i];
            v = v < 0.0f ? 0.0f : (v > 1.0f ? 1.0f : v);
            sem[i] = static_cast<uint8_t>(v * 255.0f + 0.5f);
        }
        std::vector<uint8_t> png;
        stbi_write_png_to_func(png_write_func, &png,
                               pred.semantic_width, pred.semantic_height, 1,
                               sem.data(), pred.semantic_width);
        if (!png.empty()) {
            res.semantic_w = pred.semantic_width;
            res.semantic_h = pred.semantic_height;
            res.artifacts.push_back({ "semantic.png", std::move(png) });
        }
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
        return build_job_result(pred, di, 16);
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

            // The upstream box encoder is weak on this checkpoint. Measured on a
            // 904x600 photo, even a full-frame box (0,0,903,599) comes back with
            // masks of ~900..1100 px and scores 0.29..0.33 - i.e. the proposals
            // straddle kBoxThreshold and the surviving ones are noise, not the
            // object. Reject results whose best mask covers < 0.5 % of the frame
            // instead of handing a client a few speckles.
            if (pred.count > 0) {
                constexpr float kMaskThreshold = 0.5f;
                const size_t hw = static_cast<size_t>(di.width) * static_cast<size_t>(di.height);
                int best_area = 0;
                for (int32_t i = 0; i < pred.count; ++i) {
                    const float* m = pred.masks.data() + static_cast<size_t>(i) * hw;
                    int area = 0;
                    for (size_t p = 0; p < hw; ++p) {
                        if (m[p] > kMaskThreshold) ++area;
                    }
                    if (area > best_area) best_area = area;
                }
                const int min_area = static_cast<int>(hw / 200);  // 0.5 % of the frame
                if (best_area < min_area) {
                    std::fprintf(stderr,
                                 "[service] box masks degenerate (best area=%d px, need %d), "
                                 "retrying with centre point\n", best_area, min_area);
                    pred.count = 0;
                    pred.scores.clear();
                    pred.masks.clear();
                    pred.boxes_xyxy.clear();
                }
            }

            // The upstream box encoder is weak on this checkpoint: most boxes
            // come back with no proposal above kBoxThreshold, while a point at
            // the same place segments fine. Rather than returning an empty
            // result, fall back to a point prompt at the box centre and say so
            // in the log, so a caller can tell the two paths apart.
            if (pred.count == 0) {
                const float cx = (box[0] + box[2]) * 0.5f;
                const float cy = (box[1] + box[3]) * 0.5f;
                std::vector<float> pt{
                    cx / static_cast<float>(di.width),
                    cy / static_cast<float>(di.height)};
                std::vector<int32_t> labels{1};
                std::fprintf(stderr,
                             "[service] box prompt empty, retrying with centre point %.1f,%.1f\n",
                             static_cast<double>(cx), static_cast<double>(cy));
                pred = pipeline.predict_points_memory(image.data(), image.size(),
                                                       pt.data(), labels.data(), 1);
            }
        } else {
            res.error = "unknown mode (0=point, 1=box)";
            return res;
        }

        return build_job_result(pred, di, 3);
    } catch (const std::exception& e) {
        res.error = e.what();
        return res;
    }
}

// Rich path: any mix of text / points / boxes / negative labels, optional
// semantic map, explicit threshold + top-k, and an optional cached-image
// session. Sessions live for the lifetime of the process and are keyed by a
// client supplied (or auto allocated) id.
bool g_rich_verbose = false;

JobResult run_rich_job(const sam3::Sam3ImagePipeline& pipeline,
                       const RichRequest& req,
                       uint32_t* out_session_id,
                       bool* out_session_hit) {
    JobResult res;
    *out_session_id = req.session_id;
    *out_session_hit = false;
    try {
        const auto t0 = std::chrono::steady_clock::now();

        // Close-only request: drop the cached session and answer with an empty
        // success so the caller can tell "closed" from "not found".
        if (req.session_mode == 2) {
            if (req.session_id != 0) g_sessions.erase(req.session_id);
            res.ok = true;
            res.encode_ms = 0;
            return res;
        }

        sam3::Sam3PromptSpec spec;
        if (!req.prompt.empty()) {
            spec.tokens = pipeline.tokenize(req.prompt);
        }
        spec.points_xy = req.points_xy;
        spec.point_labels = req.point_labels;
        spec.boxes_cxcywh = req.boxes_cxcywh;
        spec.box_labels = req.box_labels;
        if (spec.empty()) {
            throw std::runtime_error("rich request has no prompt (text/points/boxes all empty)");
        }

        sam3::Sam3RunOptions opts;
        opts.threshold = req.threshold;
        opts.max_keep = static_cast<int32_t>(req.max_keep);
        opts.want_semantic = (req.flags & kRichWantSemantic) != 0;
        opts.want_detection_masks = (req.flags & kRichWantMasks) != 0;

        sam3::Sam3Prediction pred;
        uint32_t session_id = req.session_id;

        if (req.session_mode == 1) {
            auto it = g_sessions.end();
            if (session_id != 0) it = g_sessions.find(session_id);
            if (it != g_sessions.end()) {
                pred = it->second->run(spec, opts);
                *out_session_hit = true;
            } else {
                std::unique_ptr<sam3::Sam3ImageSession> session =
                    pipeline.open_session_memory(req.image.data(), req.image.size());
                pred = session->run(spec, opts);
                if (session_id == 0) session_id = g_next_session_id++;
                g_sessions[session_id] = std::move(session);
            }
            *out_session_id = session_id;
        } else {
            pred = pipeline.predict_spec_memory(req.image.data(), req.image.size(), spec, opts);
        }

        const DecodedImage di = decode_image_rgb(req.image);
        res = build_job_result(pred, di, static_cast<size_t>(req.max_keep),
                               opts.want_detection_masks);
        res.threshold = req.threshold;
        res.max_keep = req.max_keep;
        res.session_id = *out_session_id;
        res.session_hit = *out_session_hit;
        res.encode_ms = static_cast<uint64_t>(
            std::chrono::duration_cast<std::chrono::milliseconds>(
                std::chrono::steady_clock::now() - t0).count());

        // Honour the requested artifact subset.
        if ((req.flags & kRichWantOverlay) == 0 || (req.flags & kRichWantDetPng) == 0) {
            std::vector<Artifact> kept;
            for (auto& art : res.artifacts) {
                if ((req.flags & kRichWantOverlay) == 0 && art.name == "overlay.png") continue;
                if ((req.flags & kRichWantDetPng) == 0 && art.name.rfind("det_", 0) == 0) continue;
                kept.push_back(std::move(art));
            }
            res.artifacts.swap(kept);
        }
    } catch (const std::exception& e) {
        res.ok = false;
        res.error = e.what();
    }
    return res;
}

void append_detections_json(std::string& s, const std::vector<lf::proto::DetectionSummary>& dets) {
    char fb[256];
    s += "\"detections\":[";
    for (size_t i = 0; i < dets.size(); ++i) {
        if (i) s += ",";
        const auto& d = dets[i];
        std::snprintf(fb, sizeof(fb), "%.6f", static_cast<double>(d.score));
        s += "{\"score\":"; s += fb;
        std::snprintf(fb, sizeof(fb), "[%.3f,%.3f,%.3f,%.3f]",
            static_cast<double>(d.box_xyxy[0]), static_cast<double>(d.box_xyxy[1]),
            static_cast<double>(d.box_xyxy[2]), static_cast<double>(d.box_xyxy[3]));
        s += ",\"box_xyxy\":"; s += fb;
        s += ",\"mask_area\":" + std::to_string(d.mask_area);
        s += ",\"mask_bbox\":[" + std::to_string(d.mask_bbox[0]) + ","
            + std::to_string(d.mask_bbox[1]) + ","
            + std::to_string(d.mask_bbox[2]) + ","
            + std::to_string(d.mask_bbox[3]) + "]";
        s += ",\"mask_index\":" + std::to_string(d.mask_index);
        s += "}";
    }
    s += "]";
}

std::string encode_rich_ok(uint64_t task_id, const JobResult& res,
                           int notify_attempted, int64_t infer_ms) {
    char fb[256];
    std::string s = "{\"ok\":true,\"task_id\":" + std::to_string(task_id)
        + ",\"width\":" + std::to_string(res.width)
        + ",\"height\":" + std::to_string(res.height);
    std::snprintf(fb, sizeof(fb), ",\"presence\":%.6f,\"threshold\":%.4f",
        static_cast<double>(res.presence), static_cast<double>(res.threshold));
    s += fb;
    s += ",\"max_keep\":" + std::to_string(res.max_keep);
    s += ",\"session_id\":" + std::to_string(res.session_id);
    s += ",\"cached\":";
    s += res.session_hit ? "true" : "false";
    s += ",\"encode_ms\":" + std::to_string(static_cast<long long>(res.encode_ms));
    s += ",\"infer_ms\":" + std::to_string(static_cast<long long>(infer_ms));
    s += ",\"semantic_w\":" + std::to_string(res.semantic_w);
    s += ",\"semantic_h\":" + std::to_string(res.semantic_h);
    s += ",";
    append_detections_json(s, res.detections);
    s += ",\"notify_attempted\":" + std::to_string(notify_attempted) + "}";
    return s;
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

// ---------------------------------------------------------------------------
// Inference queue.
//
// submit_job() is called from an LF callback thread and blocks until the worker
// has produced the answer. It only ever waits on its own job's condition
// variable, so the LF callback thread costs nothing while the queue drains.
// ---------------------------------------------------------------------------
static bool peer_alive(const lf::P2PUID& uid) {
    TP2P_UID tp{};
    std::memcpy(tp.bytes, uid.b, sizeof(tp.bytes));
    return LF_Check_UID(tp) != 0;
}

static void note_peer(const lf::P2PUID& uid) {
    if (uid.is_null()) return;
    std::lock_guard<std::mutex> lk(g_peers_mutex);
    g_linked.store(true);
    for (const auto& p : g_peers) {
        if (std::memcmp(p.b, uid.b, sizeof(uid.b)) == 0) return;
    }
    g_peers.push_back(uid);
    std::fprintf(stderr, "[service] peer connected (total=%llu)\n",
                 static_cast<unsigned long long>(g_peers.size()));
}

static std::string run_job(const Job& job);
static void worker_thread_fn();
static const char* job_kind_name(JobKind kind);

// Body of every queued job: parse the payload that the callback copied out of
// the LF data handle, run the pipeline, fan the artifacts out to the caller.
// Runs on the single worker thread, so it may touch g_sessions / g_pipeline
// without any extra locking.
static std::string run_job(const Job& job) {
    if (!g_pipeline) return lf::proto::encode_error(0, "pipeline not initialized");

    if (job.kind == JobKind::TextSegment) {
        const lf::proto::TextSegmentRequest req = lf::proto::parse_text_segment(job.payload);
        JobResult res = run_text_segment_job(*g_pipeline, req.image, req.prompt);
        g_request_count.fetch_add(1);
        g_last_duration_ms.store(res.encode_ms);
        if (!res.ok) {
            std::fprintf(stderr, "[service] text_segment task=%llu error=%s\n",
                         static_cast<unsigned long long>(req.task_id), res.error.c_str());
            return lf::proto::encode_error(req.task_id, res.error);
        }
        const int notify_count = static_cast<int>(res.artifacts.size());
        enqueue_notifications(job.sender, req.task_id, std::move(res.artifacts));
        std::fprintf(stderr,
                     "[service] text_segment task=%llu det=%llu ms=%llu notify=%d\n",
                     static_cast<unsigned long long>(req.task_id),
                     static_cast<unsigned long long>(res.detections.size()),
                     static_cast<unsigned long long>(res.encode_ms), notify_count);
        return lf::proto::encode_ok(req.task_id, res.width, res.height, res.detections, notify_count);
    }

    if (job.kind == JobKind::Segment) {
        const lf::proto::SegmentRequest req = lf::proto::parse_segment(job.payload);
        JobResult res = run_segment_job(*g_pipeline, req.image, req.mode, req.coords);
        g_request_count.fetch_add(1);
        g_last_duration_ms.store(res.encode_ms);
        if (!res.ok) {
            std::fprintf(stderr, "[service] segment task=%llu error=%s\n",
                         static_cast<unsigned long long>(req.task_id), res.error.c_str());
            return lf::proto::encode_error(req.task_id, res.error);
        }
        const int notify_count = static_cast<int>(res.artifacts.size());
        enqueue_notifications(job.sender, req.task_id, std::move(res.artifacts));
        std::fprintf(stderr,
                     "[service] segment task=%llu mode=%u det=%llu ms=%llu notify=%d\n",
                     static_cast<unsigned long long>(req.task_id),
                     static_cast<unsigned>(req.mode),
                     static_cast<unsigned long long>(res.detections.size()),
                     static_cast<unsigned long long>(res.encode_ms), notify_count);
        return lf::proto::encode_ok(req.task_id, res.width, res.height, res.detections, notify_count);
    }

    // Rich: text / points / boxes, presence, semantic map, cached sessions.
    const RichRequest req = parse_rich(job.payload);
    JobResult res;
    uint32_t session_id = 0;
    bool     session_hit = false;
    const auto t0 = std::chrono::steady_clock::now();
    res = run_rich_job(*g_pipeline, req, &session_id, &session_hit);
    const int64_t infer_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - t0).count();
    g_request_count.fetch_add(1);
    g_last_duration_ms.store(static_cast<uint64_t>(infer_ms));

    if (!res.ok) {
        std::fprintf(stderr, "[service] rich task=%llu error=%s\n",
                     static_cast<unsigned long long>(req.task_id), res.error.c_str());
        return lf::proto::encode_error(req.task_id, res.error);
    }

    const int notify_count = static_cast<int>(res.artifacts.size());
    enqueue_notifications(job.sender, req.task_id, std::move(res.artifacts));
    std::fprintf(stderr,
                 "[service] rich task=%llu det=%llu presence=%.4f session=%u cached=%d ms=%lld notify=%d\n",
                 static_cast<unsigned long long>(req.task_id),
                 static_cast<unsigned long long>(res.detections.size()),
                 static_cast<double>(res.presence), session_id, session_hit ? 1 : 0,
                 static_cast<long long>(infer_ms), notify_count);
    return encode_rich_ok(req.task_id, res, notify_count, infer_ms);
}

// Hand the payload to the worker and wait for its answer. The returned string
// is the JSON the callback must write back to the caller.
static std::string submit_job(JobKind kind, std::vector<uint8_t> payload, const lf::P2PUID& sender) {
    auto job      = std::make_shared<Job>();
    job->kind     = kind;
    job->payload  = std::move(payload);
    job->sender   = sender;
    job->enqueued = std::chrono::steady_clock::now();

    {
        std::lock_guard<std::mutex> lk(g_queue_mutex);
        job->depth_on_arrival = static_cast<int>(g_queue.size());
        g_queue.push_back(job);
        const uint64_t seq = g_queue_seq.fetch_add(1) + 1;
        const int queued = static_cast<int>(g_queue.size());
        const int backlog = queued + (g_infer_busy.load() ? 1 : 0);
        g_queue_depth.store(backlog);
        uint64_t prev_max = g_queue_max_depth.load();
        while (backlog > static_cast<int>(prev_max) &&
               !g_queue_max_depth.compare_exchange_weak(prev_max, static_cast<uint64_t>(backlog))) {
        }
        std::fprintf(stderr,
                     "[queue] enqueue #%llu kind=%s bytes=%llu backlog=%d\n",
                     static_cast<unsigned long long>(seq), job_kind_name(kind),
                     static_cast<unsigned long long>(job->payload.size()), backlog);
    }
    g_queue_cv.notify_one();

    std::unique_lock<std::mutex> lk(job->mutex);
    job->cv.wait(lk, [&]() { return job->done; });
    return job->result_json;
}

static const char* job_kind_name(JobKind kind) {
    switch (kind) {
        case JobKind::TextSegment: return "text_segment";
        case JobKind::Segment:     return "segment";
        case JobKind::Rich:        return "rich";
    }
    return "?";
}

static void worker_thread_fn() {
    std::fprintf(stderr, "[queue] worker started\n");
    for (;;) {
        std::shared_ptr<Job> job;
        {
            std::unique_lock<std::mutex> lk(g_queue_mutex);
            g_queue_cv.wait(lk, []() { return !g_queue.empty() || !g_running.load(); });
            if (g_queue.empty()) {
                if (!g_running.load()) break;
                continue;
            }
            job = g_queue.front();
            g_queue.pop_front();
            const int waiting = static_cast<int>(g_queue.size());
            g_infer_busy.store(true);
            g_queue_depth.store(waiting + 1);  // the running job counts too
            std::fprintf(stderr, "[queue] start kind=%s ahead=%d backlog=%d\n",
                         job_kind_name(job->kind), job->depth_on_arrival, waiting + 1);
        }

        std::string result;
        try {
            result = run_job(*job);
        } catch (const std::exception& e) {
            result = lf::proto::encode_error(0, e.what());
            std::fprintf(stderr, "[queue] job exception: %s\n", e.what());
        } catch (...) {
            result = lf::proto::encode_error(0, "unknown job failure");
        }
        g_infer_busy.store(false);

        const int64_t waited_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::steady_clock::now() - job->enqueued).count();
        g_queue_depth.store(static_cast<int>(g_queue.size()));
        std::fprintf(stderr, "[queue] done kind=%s total=%lldms waiting=%d\n",
                     job_kind_name(job->kind), static_cast<long long>(waited_ms),
                     static_cast<int>(g_queue.size()));

        {
            std::lock_guard<std::mutex> lk(job->mutex);
            job->result_json = std::move(result);
            job->done = true;
        }
        job->cv.notify_one();
    }
    std::fprintf(stderr, "[queue] worker stopped\n");
}


static void write_output_json(void* output_raw, const std::string& json) {
    try {
        lf::DataHandle out = lf::DataHandle::wrap(output_raw, false);
        out.write_bytes(json.data(), json.size());
        if (g_verbose.load()) {
            std::fprintf(stderr, "[service] output written (%llu bytes)\n",
                         static_cast<unsigned long long>(json.size()));
        }
    } catch (const std::exception& e) {
        std::fprintf(stderr, "[service] write output failed: %s\n", e.what());
    }
}

// ---------------------------------------------------------------------------
// "sam3_info" - cheap status probe.
//
// Returns service identity, resolved resource paths and live counters. The
// Pascal demos call this before every inference so that a missing model or a
// busy worker is reported as a normal JSON answer instead of a timeout.
// ---------------------------------------------------------------------------
static void on_info(void* /*trigger*/, void* input_raw, void* output_raw) {
    // The probe is answered inline, never queued: it is what clients use to ask
    // "are you alive and how deep is the backlog".
    note_peer(lf::get_p2p_uid(input_raw));

    const auto uptime_s = std::chrono::duration_cast<std::chrono::seconds>(
        std::chrono::steady_clock::now() - g_start_time).count();

    std::string s = "{\"ok\":true,\"service\":\"sam3\",\"app\":\"";
    s += lf::proto::json_escape(g_app_name);
    s += "\",\"model\":\"";
    s += lf::proto::json_escape(g_model_path);
    s += "\",\"listen\":\"";
    s += lf::proto::json_escape(g_listen_addr);
    s += "\",\"host\":\"";
    s += lf::proto::json_escape(g_host_addr);
    s += "\",\"uptime_s\":" + std::to_string(static_cast<long long>(uptime_s));
    s += ",\"requests\":" + std::to_string(static_cast<unsigned long long>(g_request_count.load()));
    s += ",\"busy\":";
    s += g_infer_busy.load() ? "true" : "false";
    s += ",\"last_ms\":" + std::to_string(static_cast<unsigned long long>(g_last_duration_ms.load()));
    // Queue telemetry: depth counts the running job too, so depth=0 means idle.
    s += ",\"queue_depth\":" + std::to_string(g_queue_depth.load());
    s += ",\"queue_pending\":" + std::to_string(static_cast<long long>(g_queue.size()));
    s += ",\"queue_max\":" + std::to_string(static_cast<unsigned long long>(g_queue_max_depth.load()));
    s += ",\"queue_total\":" + std::to_string(static_cast<unsigned long long>(g_queue_seq.load()));
    s += ",\"gpu_index\":" + std::to_string(g_gpu_index.load());
    s += ",\"gpu_active\":";
    s += g_gpu_active.load() ? "true" : "false";
    s += ",\"apis\":[\"sam3_text_segment\",\"sam3_segment\",\"sam3_rich\",\"sam3_info\"]}";
    write_output_json(output_raw, s);
}

// ---------------------------------------------------------------------------
// LF entry points. Each one only lifts the payload out of the data handle,
// queues the work and writes the worker's JSON back. Nothing here touches the
// pipeline: this is what keeps LF's callback threads free while a 60 s
// inference is running, and what makes concurrent callers line up in FIFO
// order instead of fighting over a mutex.
// ---------------------------------------------------------------------------
static void dispatch(JobKind kind, void* input_raw, void* output_raw) {
    std::string out_json;
    try {
        if (!g_pipeline) {
            out_json = lf::proto::encode_error(0, "pipeline not initialized");
        } else {
            const lf::P2PUID sender = lf::get_p2p_uid(input_raw);
            if (sender.is_null()) {
                out_json = lf::proto::encode_error(0, "no p2p uid, cannot notify back");
            } else {
                note_peer(sender);
                lf::DataHandle input = lf::DataHandle::wrap(input_raw, false);
                std::vector<uint8_t> payload = input.read_bytes();
                if (payload.empty()) {
                    out_json = lf::proto::encode_error(0, "empty request payload");
                } else {
                    out_json = submit_job(kind, std::move(payload), sender);
                    std::fprintf(stderr, "[service] reply kind=%s bytes=%llu\n",
                                 job_kind_name(kind),
                                 static_cast<unsigned long long>(out_json.size()));
                }
            }
        }
    } catch (const std::exception& e) {
        out_json = lf::proto::encode_error(0, e.what());
        std::fprintf(stderr, "[service] %s dispatch failed: %s\n", job_kind_name(kind), e.what());
    }
    write_output_json(output_raw, out_json);
}

static void on_text_segment(void* /*trigger*/, void* input_raw, void* output_raw) {
    dispatch(JobKind::TextSegment, input_raw, output_raw);
}

static void on_segment(void* /*trigger*/, void* input_raw, void* output_raw) {
    dispatch(JobKind::Segment, input_raw, output_raw);
}

static void on_rich(void* /*trigger*/, void* input_raw, void* output_raw) {
    dispatch(JobKind::Rich, input_raw, output_raw);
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
            "  queue                    inference queue depth / counters\n"
            "  peers                    list the remembered callers and their state\n"
            "  quit | exit              graceful shutdown\n"
            "the service never exits by itself; 'quit' is the only way out\n";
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
                  << " apis=sam3_text_segment, sam3_segment, sam3_rich\n";
    } else if (op == "bind") {
        if (g_app != nullptr) {
            const int bound = LF_BindApp(g_app);
            std::cout << "[service] bound " << bound << " client(s)\n";
        } else {
            std::cout << "[service] app not ready\n";
        }
    } else if (op == "queue") {
        std::lock_guard<std::mutex> lk(g_queue_mutex);
        std::cout << "[service] queue pending=" << g_queue.size()
                  << " depth=" << g_queue_depth.load()
                  << " max=" << g_queue_max_depth.load()
                  << " total=" << g_queue_seq.load()
                  << " busy=" << (g_infer_busy.load() ? "yes" : "no")
                  << " last_ms=" << g_last_duration_ms.load() << "\n";
    } else if (op == "peers") {
        // Diagnostics: who is remembered and whether that endpoint still lives.
        std::lock_guard<std::mutex> lk(g_peers_mutex);
        std::cout << "[service] linked=" << (g_linked.load() ? "yes" : "no")
                  << " peers=" << g_peers.size() << " (permanent, never auto-exits)\n";
        for (size_t i = 0; i < g_peers.size(); ++i) {
            std::cout << "  peer[" << i << "] alive="
                      << (peer_alive(g_peers[i]) ? "yes" : "no") << "\n";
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
        "usage: sam3_service [model.gguf] [listen] [host] [options]\n"
        "  model.gguf       weights; default 'sam3_model.gguf' next to the exe\n"
        "  listen           bind address for LF_PrepareService,\n"
        "                   default 'ipc:sam3_svc' (same profile the demos use)\n"
        "  host             advertised endpoint, must equal the client address,\n"
        "                   default 'ipc:sam3_svc' (same profile the demos use)\n"
        "                   pass '127.0.0.1:32768' to serve over TCP instead\n"
        "  --cpu            disable GPU\n"
        "  --gpu <N>        use accelerator N (0-based, see --list-gpus); the\n"
        "                   build must contain a CUDA backend for this to bind\n"
        "  --list-gpus      print the accelerators this build can see, then exit\n"
        "  --bpe <path>     tokenizer BPE gzip; default 'sam3_bpe.txt.gz'\n"
        "  --app <name>     LingoFuse app name (default: sam3_api)\n"
        "  --verbose        print per-request logs\n"
        "Relative paths are resolved against the executable directory.\n"
        "Started with no arguments (double-click) it comes up on ipc:sam3_svc\n"
        "with the CPU backend, which is exactly what Sam3Pascal_Demo expects.\n"
        "The service is permanent: it never exits when the last client leaves,\n"
        "and 'quit' on stdin (or Ctrl+C) is the only way to stop it.\n");
}

int main(int argc, char** argv) {
    std::string model_path;
    std::string listen_addr;
    std::string host_addr;
    std::string bpe_path;
    bool        prefer_gpu = true;
    bool        initial_verbose = false;
    bool        list_gpus = false;
    int         gpu_index = -1;

    std::vector<std::string> pos;
    for (int i = 1; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "--cpu") { prefer_gpu = false; continue; }
        if (a == "--verbose") { initial_verbose = true; continue; }
        if (a == "--list-gpus") { list_gpus = true; continue; }
        if (a == "--gpu" && i + 1 < argc) { gpu_index = std::atoi(argv[++i]); continue; }
        if (a.rfind("--gpu=", 0) == 0) { gpu_index = std::atoi(a.c_str() + 6); continue; }
        // Accepted for backwards compatibility with older launchers: the
        // service is permanent now, so both flags are no-ops.
        if (a == "--no-auto-exit") { continue; }
        if (a == "--idle-exit" && i + 1 < argc) { ++i; continue; }
        if (a == "--bpe" && i + 1 < argc) { bpe_path = argv[++i]; continue; }
        if (a == "--app" && i + 1 < argc) { g_app_name = argv[++i]; continue; }
        if (a.size() > 2 && a[0] == '-' && a[1] == '-') {
            std::fprintf(stderr, "[service] unknown option: %s\n", a.c_str());
            return 1;
        }
        pos.push_back(a);
    }

    if (gpu_index < -1) {
        std::fprintf(stderr, "[service] --gpu expects a non-negative index\n");
        return 1;
    }
    g_gpu_index.store(gpu_index);

    if (list_gpus) {
        const int n = sam3::gpu_device_count();
        std::fprintf(stderr, "[service] %d accelerator(s) visible\n", n);
        for (int i = 0; i < n; ++i) {
            std::fprintf(stderr, "  gpu[%d] %s\n", i, sam3::gpu_device_name(i).c_str());
        }
        if (n == 0) {
            std::fprintf(stderr, "  (CPU-only build: rebuild with GGML_CUDA=ON for GPU support)\n");
        }
        return 0;
    }

    // The defaults are the ones Sam3Pascal_Demo already uses, so a plain
    // double-click on the exe is enough: no command line, no environment.
    // Override positionally (model listen host) to serve over TCP or to run a
    // second instance under another IPC profile.
    model_path  = pos.size() > 0 ? pos[0] : std::string("sam3_model.gguf");
    listen_addr = pos.size() > 1 ? pos[1] : std::string("ipc:sam3_svc");
    host_addr   = pos.size() > 2 ? pos[2] : std::string("ipc:sam3_svc");
    if (bpe_path.empty()) bpe_path = "sam3_bpe.txt.gz";

    // Everything is relative to the exe: the demo folder can be copied to any
    // machine and started without touching a configuration file.
    model_path = resolve_near_exe(model_path);
    bpe_path   = resolve_near_exe(bpe_path);

    g_model_path  = model_path;
    g_listen_addr = listen_addr;
    g_host_addr   = host_addr;
    g_start_time  = std::chrono::steady_clock::now();

    if (!file_exists(model_path)) {
        std::fprintf(stderr, "[service] model not found: %s\n", model_path.c_str());
        return 2;
    }
    if (!file_exists(bpe_path)) {
        std::fprintf(stderr, "[service] tokenizer BPE not found: %s\n", bpe_path.c_str());
        return 2;
    }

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
            LF_Unregister(g_app, "sam3_rich");
            LF_Unregister(g_app, "sam3_info");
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
    std::fprintf(stderr, "[service] tokenizer BPE: %s\n", bpe_path.c_str());
    {
        const int acc = sam3::gpu_device_count();
        if (prefer_gpu && gpu_index >= 0) {
            std::fprintf(stderr, "[service] requested gpu=%d of %d visible accelerator(s)\n",
                         gpu_index, acc);
            if (gpu_index >= acc) {
                std::fprintf(stderr,
                             "[service] gpu %d is out of range (%d present); using the default device\n",
                             gpu_index, acc);
            }
        } else if (!prefer_gpu) {
            std::fprintf(stderr, "[service] --cpu: running on the CPU backend\n");
        }
    }
    try {
        g_pipeline.reset(new sam3::Sam3ImagePipeline(model_path, prefer_gpu, bpe_path, gpu_index));
    } catch (const std::exception& e) {
        std::fprintf(stderr, "[service] model load failed: %s\n", e.what());
        exit_code = 2;
        cleanup();
        return exit_code;
    }
    {
        // gpu_active reflects where the weights actually landed, not what was
        // asked for: on a CPU-only build an explicit --gpu still ends on CPU.
        const bool cpu = !prefer_gpu || sam3::gpu_device_count() == 0;
        g_gpu_active.store(!cpu);
        std::fprintf(stderr, "[service] model loaded (device=%s gpu_index=%d)\n",
                     cpu ? "cpu" : "gpu", gpu_index);
    }
    if (!prefer_gpu && gpu_index >= 0) {
        std::fprintf(stderr, "[service] note: --gpu ignored because --cpu was also given\n");
    }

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
    if (!LF_RegisterCall(g_app, "sam3_rich", "unified text/point/box prompt with presence and semantic map",
                         nullptr, on_rich)) {
        std::fprintf(stderr, "[service] register sam3_rich failed\n");
        exit_code = 5;
        cleanup();
        return exit_code;
    }
    if (!LF_RegisterCall(g_app, "sam3_info", "service status probe",
                         nullptr, on_info)) {
        std::fprintf(stderr, "[service] register sam3_info failed\n");
        exit_code = 5;
        cleanup();
        return exit_code;
    }

    // 4. Start the service. LingoFuse's "service" side only listens; the app
    //    namespace becomes reachable when a client tunnel (created here with
    //    LF_PrepareClient on the advertised address) attaches our app. This is
    //    the peer model documented in LingoFuse.h - a pure LF_BindApp service
    //    cannot work because every inbound client tunnel already hosts the
    //    remote client's own app.
    std::fprintf(stderr, "[service] prepare_service listen=%s host=%s\n",
                 listen_addr.c_str(), host_addr.c_str());
    LF_ResetPrepare();
    prepare_attempted = true;
    const int prep_rc = LF_PrepareService(listen_addr.c_str(), host_addr.c_str());
    if (prep_rc < 0) {
        std::fprintf(stderr, "[service] LF_PrepareService rejected: rc=%d\n", prep_rc);
        exit_code = 3;
        cleanup();
        return exit_code;
    }

    const int cli_rc = LF_PrepareClient(host_addr.c_str(), g_app);
    if (cli_rc < 0) {
        std::fprintf(stderr, "[service] LF_PrepareClient rejected: rc=%d\n", cli_rc);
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

    // 5. Report the namespace that is now reachable for remote callers.
    std::fprintf(stderr, "[service] ready: app=%s apis=sam3_text_segment,sam3_segment,sam3_rich,sam3_info\n",
                 g_app_name.c_str());
    std::fprintf(stderr, "[service] queue: single worker, FIFO, depth=%d\n", g_queue_depth.load());
    std::fprintf(stderr, "[service] permanent mode: no idle shutdown, 'quit' to stop\n");
    std::fprintf(stderr, "[service] type 'help' for commands\n");

    std::thread stdin_thread(stdin_thread_fn);
    stdin_thread.detach();

    // 6. Start the inference worker. It lives until g_running goes false.
    g_worker_thread = std::thread(worker_thread_fn);

    while (g_running.load()) {
        drain_stdin_commands();
        drain_notifications();
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }

    std::fprintf(stderr, "[service] shutting down\n");
    {
        // Wake the worker so it can see g_running and return from wait().
        std::lock_guard<std::mutex> lk(g_queue_mutex);
    }
    g_queue_cv.notify_all();
    if (g_worker_thread.joinable()) {
        g_worker_thread.join();
    }

    // Flush notifications that were queued right before shutdown.
    drain_notifications();

    exit_code = 0;
    cleanup();
    std::fprintf(stderr, "[service] shutdown complete\n");
    return exit_code;
}
