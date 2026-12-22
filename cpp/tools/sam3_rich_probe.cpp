// sam3-rich-probe - command line harness for the extended pipeline surface.
//
// It exercises, in one process, everything the "sam3_rich" service API and the
// Pascal TSam3_Client.Segment_Rich entry expose:
//
//   * text prompt with presence + semantic map
//   * single positive point
//   * single box (this is what the boxes_pool_project fix targets)
//   * text + box combined prompt
//   * positive + negative point
//   * cached-image session (three prompts on one trunk pass)
//
// Every stage prints presence, detection count, best mask area and score, so a
// run before/after a change is directly comparable. Box pooling can be switched
// between implementations with SAM3CPP_BOX_POOL (0/1/2), which makes the A/B a
// matter of three invocations.
//
// usage: sam3-rich-probe <model.gguf> <bpe.txt.gz> <image> [--cpu]

#include "sam3/pipeline.h"

#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

namespace {

struct Stats {
    double best_area_pct = 0.0;
    int    best_area_px = 0;
    double best_score = 0.0;
    int    count = 0;
    float  presence = 0.0f;
    double mean_prob = 0.0;
};

Stats summarise(const sam3::Sam3Prediction& p) {
    Stats s;
    s.count = p.count;
    s.presence = p.presence;
    const int hw = p.width * p.height;
    if (p.count <= 0 || hw <= 0) {
        return s;
    }
    int best_i = 0;
    for (int i = 0; i < p.count; ++i) {
        if (p.scores[static_cast<size_t>(i)] > p.scores[static_cast<size_t>(best_i)]) best_i = i;
    }
    s.best_score = p.scores[static_cast<size_t>(best_i)];
    int area = 0;
    double sum = 0.0;
    const float* m = p.masks.data() + static_cast<size_t>(best_i) * hw;
    for (int k = 0; k < hw; ++k) {
        if (m[k] > 0.5f) { ++area; sum += m[k]; }
    }
    s.best_area_px = area;
    s.best_area_pct = 100.0 * static_cast<double>(area) / static_cast<double>(hw);
    if (area > 0) s.mean_prob = sum / area;
    return s;
}

const float* best_mask(const sam3::Sam3Prediction& p) {
    if (p.count <= 0) return nullptr;
    int best_i = 0;
    for (int i = 0; i < p.count; ++i) {
        if (p.scores[static_cast<size_t>(i)] > p.scores[static_cast<size_t>(best_i)]) best_i = i;
    }
    const int hw = p.width * p.height;
    return p.masks.data() + static_cast<size_t>(best_i) * hw;
}

double mask_iou(const sam3::Sam3Prediction& a, const sam3::Sam3Prediction& b) {
    const float* ma = best_mask(a);
    const float* mb = best_mask(b);
    if (ma == nullptr || mb == nullptr || a.width != b.width || a.height != b.height) return 0.0;
    const int hw = a.width * a.height;
    long inter = 0, uni = 0;
    for (int i = 0; i < hw; ++i) {
        const bool pa = ma[i] > 0.5f;
        const bool pb = mb[i] > 0.5f;
        if (pa && pb) ++inter;
        if (pa || pb) ++uni;
    }
    return uni == 0 ? 0.0 : static_cast<double>(inter) / static_cast<double>(uni);
}

double ms_since(std::chrono::steady_clock::time_point t0) {
    return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
}

void report(const char* tag, const sam3::Sam3Prediction& p, double ms) {
    const Stats s = summarise(p);
    std::printf("%-24s presence=%.4f count=%2d score=%.4f area=%7d (%6.2f%%) mean_p=%.3f sem=%dx%d ms=%.0f\n",
                tag, static_cast<double>(s.presence), s.count, s.best_score,
                s.best_area_px, s.best_area_pct, s.mean_prob,
                p.semantic_width, p.semantic_height, ms);
    std::fflush(stdout);
}

}  // namespace

int main(int argc, char** argv) {
    if (argc < 4) {
        std::fprintf(stderr, "usage: sam3-rich-probe <model.gguf> <bpe.txt.gz> <image> [--cpu]\n");
        return 1;
    }
    const std::string model_path = argv[1];
    const std::string bpe_path = argv[2];
    const std::string image_path = argv[3];
    bool prefer_gpu = true;
    std::string only;   // --stage=<text|point|box|combo|neg|session> runs one stage
    for (int i = 4; i < argc; ++i) {
        if (std::strcmp(argv[i], "--cpu") == 0) { prefer_gpu = false; continue; }
        if (std::strncmp(argv[i], "--stage=", 8) == 0) { only = argv[i] + 8; continue; }
    }
    const auto want = [&only](const char* name) {
        return only.empty() || only == name;
    };

    try {
        const auto t0 = std::chrono::steady_clock::now();
        sam3::Sam3ImagePipeline pipeline(model_path, prefer_gpu, bpe_path);
        const char* pool_mode = std::getenv("SAM3CPP_BOX_POOL");
        std::printf("model loaded in %.0f ms (gpu=%d, box_pool_mode=%s)\n",
                    ms_since(t0), prefer_gpu ? 1 : 0, pool_mode ? pool_mode : "1");
        std::fflush(stdout);

        // 1. text prompt
        if (want("text")) {
            sam3::Sam3PromptSpec spec;
            spec.tokens = pipeline.tokenize("person");
            sam3::Sam3RunOptions opts;
            opts.want_semantic = true;
            const auto t = std::chrono::steady_clock::now();
            const sam3::Sam3Prediction pred = pipeline.predict_spec(image_path, spec, opts);
            report("text:person", pred, ms_since(t));
        }

        // 2. single positive point at the image centre
        if (want("point")) {
            sam3::Sam3PromptSpec spec;
            spec.points_xy = { 0.5f, 0.5f };
            spec.point_labels = { 1 };
            sam3::Sam3RunOptions opts;
            opts.threshold = 0.01f;
            opts.max_keep = 5;
            const auto t = std::chrono::steady_clock::now();
            const sam3::Sam3Prediction pred = pipeline.predict_spec(image_path, spec, opts);
            report("point:centre", pred, ms_since(t));
        }

        // 3. box prompt: middle 40% of the frame. With a working pool term this
        //    should cover a real object instead of returning ~1k px specks.
        sam3::Sam3PromptSpec box_spec;
        box_spec.boxes_cxcywh = { 0.5f, 0.5f, 0.4f, 0.4f };
        box_spec.box_labels = { 1 };
        sam3::Sam3Prediction box_pred;
        if (want("box")) {
            sam3::Sam3RunOptions opts;
            opts.threshold = 0.3f;
            opts.max_keep = 5;
            const auto t = std::chrono::steady_clock::now();
            box_pred = pipeline.predict_spec(image_path, box_spec, opts);
            report("box:centre40", box_pred, ms_since(t));
        }

        // 4. text + box in one prompt sequence
        if (want("combo")) {
            sam3::Sam3PromptSpec spec = box_spec;
            spec.tokens = pipeline.tokenize("person");
            sam3::Sam3RunOptions opts;
            opts.threshold = 0.15f;
            opts.max_keep = 5;
            const auto t = std::chrono::steady_clock::now();
            const sam3::Sam3Prediction pred = pipeline.predict_spec(image_path, spec, opts);
            report("text+box:person", pred, ms_since(t));
            std::printf("  iou(text+box, box)=%.3f\n", mask_iou(pred, box_pred));
            std::fflush(stdout);
        }

        // 5. negative point: positive at centre, negative near the bottom edge.
        if (want("neg")) {
            sam3::Sam3PromptSpec spec;
            spec.points_xy = { 0.5f, 0.5f, 0.5f, 0.85f };
            spec.point_labels = { 1, 0 };
            sam3::Sam3RunOptions opts;
            opts.threshold = 0.01f;
            opts.max_keep = 5;
            const auto t = std::chrono::steady_clock::now();
            const sam3::Sam3Prediction pred = pipeline.predict_spec(image_path, spec, opts);
            report("point:+centre -below", pred, ms_since(t));
        }

        // 6. cached session: three text prompts, trunk paid once
        if (want("session")) {
            const auto t = std::chrono::steady_clock::now();
            std::unique_ptr<sam3::Sam3ImageSession> session = pipeline.open_session(image_path);
            const double open_ms = ms_since(t);
            std::printf("session open: %dx%d in %.0f ms\n",
                        session->image_width(), session->image_height(), open_ms);
            std::fflush(stdout);
            const char* words[] = { "person", "dog", "traffic light" };
            for (const char* w : words) {
                sam3::Sam3PromptSpec spec;
                spec.tokens = pipeline.tokenize(w);
                const auto t2 = std::chrono::steady_clock::now();
                const sam3::Sam3Prediction pred = session->run(spec);
                char tag[64];
                std::snprintf(tag, sizeof(tag), "session:%s", w);
                report(tag, pred, ms_since(t2));
            }
        }
    } catch (const std::exception& e) {
        std::fprintf(stderr, "probe failed: %s\n", e.what());
        return 2;
    }
    return 0;
}
