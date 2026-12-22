#pragma once

#include "sam3/dummy_prompt.h"
#include "sam3/geometry_encoder.h"
#include "sam3/encoder_fusion.h"
#include "sam3/decoder.h"
#include "sam3/gguf_model.h"
#include "sam3/grounding_head.h"
#include "sam3/segmentation_head.h"
#include "sam3/text_encoder.h"
#include "sam3/tokenizer.h"
#include "sam3/vision_neck.h"
#include "sam3/vision_trunk.h"

#include <cstddef>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace sam3 {

    void set_log_level(int level);

    struct Sam3Prediction {
        int32_t width = 0;
        int32_t height = 0;
        int32_t count = 0;
        std::vector<float> scores;
        std::vector<float> boxes_xyxy;
        std::vector<float> masks;       // count * height * width, probabilities

        // Presence gate: sigmoid of the decoder presence head for this prompt.
        // Nearly free to compute (already part of the score) and the cleanest
        // answer to "does this concept exist in the image at all".
        float presence = 0.0f;

        // Prompt-conditioned semantic map (one channel), sigmoid applied.
        // Produced by segmentation_head.semantic_seg_head; previously discarded.
        int32_t semantic_width = 0;
        int32_t semantic_height = 0;
        std::vector<float> semantic;
    };

    /// One prompt bundle: any combination of text tokens, points (with
    /// positive/negative labels) and boxes (with positive/negative labels).
    /// Everything is normalized to [0, 1]; boxes are (cx, cy, w, h).
    struct Sam3PromptSpec {
        std::vector<int32_t> tokens;
        std::vector<float>   points_xy;
        std::vector<int32_t> point_labels;
        std::vector<float>   boxes_cxcywh;
        std::vector<int32_t> box_labels;

        bool has_text() const { return !tokens.empty(); }
        bool has_points() const { return !points_xy.empty(); }
        bool has_boxes() const { return !boxes_cxcywh.empty(); }
        bool has_geometry() const { return has_points() || has_boxes(); }
        bool empty() const { return !has_text() && !has_geometry(); }
    };

    struct Sam3RunOptions {
        /// Detection threshold on the final score. < 0 selects the legacy
        /// per-modality default (text 0.5, points 0.01, boxes 0.3).
        float threshold = -1.0f;
        /// Keep at most this many detections (highest score first). 0 = all.
        int32_t max_keep = 0;
        /// Fill Sam3Prediction::semantic. Costs one already-computed conv.
        bool want_semantic = false;
        /// Fill Sam3Prediction::masks (per-detection full-resolution masks).
        bool want_detection_masks = true;
    };

    struct Sam3ImageSessionImpl;

    /// Cached vision features for one image. Opening a session runs the trunk
    /// and the neck once, so N prompts on the same picture pay for the encoder
    /// a single time instead of N times (trunk is ~30% of GPU time and ~78% of
    /// CPU time).
    class Sam3ImageSession {
    public:
        ~Sam3ImageSession();
        Sam3ImageSession(Sam3ImageSession&&) noexcept;
        Sam3ImageSession& operator=(Sam3ImageSession&&) noexcept;
        Sam3ImageSession(const Sam3ImageSession&) = delete;
        Sam3ImageSession& operator=(const Sam3ImageSession&) = delete;

        Sam3Prediction run(const Sam3PromptSpec& spec, const Sam3RunOptions& options = {}) const;

        int32_t image_width() const;
        int32_t image_height() const;

    private:
        friend class Sam3ImagePipeline;
        explicit Sam3ImageSession(std::unique_ptr<Sam3ImageSessionImpl> impl);

        std::unique_ptr<Sam3ImageSessionImpl> impl_;
    };

    class Sam3ImagePipeline {
    public:
        Sam3ImagePipeline(const std::string& gguf_path, bool prefer_gpu = true, const std::string& bpe_path = {},
                      int gpu_index = -1);

        // --- legacy single-modality entry points (kept bit-compatible) ---
        Sam3Prediction predict(const std::string& image_path, const std::string& prompt) const;
        Sam3Prediction predict_tokens(const std::string& image_path, const std::vector<int32_t>& tokens) const;

        Sam3Prediction predict_points(const std::string& image_path,
            const float* points_xy, const int32_t* labels, int32_t count) const;

        Sam3Prediction predict_box(const std::string& image_path,
            float x1, float y1, float x2, float y2) const;

        Sam3Prediction predict_memory(
            const uint8_t* image_bytes, size_t image_size,
            const std::string& prompt) const;

        Sam3Prediction predict_tokens_memory(
            const uint8_t* image_bytes, size_t image_size,
            const std::vector<int32_t>& tokens) const;

        Sam3Prediction predict_points_memory(
            const uint8_t* image_bytes, size_t image_size,
            const float* points_xy, const int32_t* labels, int32_t count) const;

        Sam3Prediction predict_box_memory(
            const uint8_t* image_bytes, size_t image_size,
            float x1, float y1, float x2, float y2) const;

        // --- unified prompt entry points ---
        Sam3Prediction predict_spec(const std::string& image_path,
            const Sam3PromptSpec& spec, const Sam3RunOptions& options = {}) const;

        Sam3Prediction predict_spec_memory(const uint8_t* image_bytes, size_t image_size,
            const Sam3PromptSpec& spec, const Sam3RunOptions& options = {}) const;

        // --- cached-image sessions ---
        std::unique_ptr<Sam3ImageSession> open_session(const std::string& image_path) const;
        std::unique_ptr<Sam3ImageSession> open_session_memory(
            const uint8_t* image_bytes, size_t image_size) const;

        /// Tokenize a text prompt the same way predict() does (32 token cap).
        std::vector<int32_t> tokenize(const std::string& prompt) const;

    private:
        GgufModel model_;
        SimpleTokenizer tokenizer_;
    };

}  // namespace sam3
