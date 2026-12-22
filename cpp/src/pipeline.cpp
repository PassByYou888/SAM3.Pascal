#include "sam3/pipeline.h"
#include "sam3/geometry_encoder.h"

#include "ggml.h"

#include "stb_image.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace sam3 {

    static void null_log_callback(enum ggml_log_level, const char*, void*) {}

    void set_log_level(int level) {
        if (level <= 0) {
            ggml_log_set(null_log_callback, nullptr);
        }
        else {
            ggml_log_set(nullptr, nullptr);
        }
    }

    namespace {

        constexpr int kImageSize = 1008;
        constexpr int32_t kModelDim = 256;
        constexpr float kDetectionThreshold = 0.5f;
        constexpr float kGeoThreshold = 0.01f;
        constexpr float kBoxThreshold = 0.3f;
        // Mixed text + geometry prompts sit between the two legacy defaults:
        // the text decides what, the geometry decides where, so neither the
        // strict 0.5 nor the wide-open 0.01 is right on its own.
        constexpr float kMixedThreshold = 0.15f;

        struct LoadedImage {
            int width = 0;
            int height = 0;
            std::vector<float> preprocessed_nchw;
        };

        struct VisionFeature {
            LoadedImage image;
            VisionNeckOutput neck_out;
        };

        // A prompt sequence is the single conditioning channel of the whole
        // graph: EncoderFusion, Decoder, GroundingHead and SegmentationHead all
        // consume it, and text tokens and geometry tokens share the same
        // 256-dim space. Combining them is concatenation, not a new module.
        struct PromptSeq {
            std::vector<float> data;  // [len, 256]
            std::vector<float> mask;  // [len], 1 = padding
            int64_t len = 0;
        };

        inline float sigmoid(float x) {
            return 1.0f / (1.0f + std::exp(-x));
        }

        std::vector<float> preprocess_pixels(const uint8_t* pixels, int width, int height) {
            std::vector<float> out(static_cast<size_t>(3) * kImageSize * kImageSize);
            const float x_scale = static_cast<float>(width) / static_cast<float>(kImageSize);
            const float y_scale = static_cast<float>(height) / static_cast<float>(kImageSize);
            for (int dy = 0; dy < kImageSize; ++dy) {
                const float sy = (static_cast<float>(dy) + 0.5f) * y_scale - 0.5f;
                const int y0 = std::clamp(static_cast<int>(std::floor(sy)), 0, height - 1);
                const int y1 = std::clamp(y0 + 1, 0, height - 1);
                const float wy = sy - static_cast<float>(y0);
                for (int dx = 0; dx < kImageSize; ++dx) {
                    const float sx = (static_cast<float>(dx) + 0.5f) * x_scale - 0.5f;
                    const int x0 = std::clamp(static_cast<int>(std::floor(sx)), 0, width - 1);
                    const int x1 = std::clamp(x0 + 1, 0, width - 1);
                    const float wx = sx - static_cast<float>(x0);
                    for (int c = 0; c < 3; ++c) {
                        const float p00 = static_cast<float>(pixels[(y0 * width + x0) * 3 + c]) / 255.0f;
                        const float p01 = static_cast<float>(pixels[(y0 * width + x1) * 3 + c]) / 255.0f;
                        const float p10 = static_cast<float>(pixels[(y1 * width + x0) * 3 + c]) / 255.0f;
                        const float p11 = static_cast<float>(pixels[(y1 * width + x1) * 3 + c]) / 255.0f;
                        const float top = p00 + (p01 - p00) * wx;
                        const float bottom = p10 + (p11 - p10) * wx;
                        const float value = top + (bottom - top) * wy;
                        out[static_cast<size_t>((c * kImageSize + dy) * kImageSize + dx)] = (value - 0.5f) / 0.5f;
                    }
                }
            }
            return out;
        }

        LoadedImage load_image_rgb(const std::string& path) {
            int width = 0;
            int height = 0;
            int channels = 0;
            std::unique_ptr<uint8_t, decltype(&stbi_image_free)> image(
                stbi_load(path.c_str(), &width, &height, &channels, 3),
                stbi_image_free);
            if (!image) {
                throw std::runtime_error("failed to load image: " + path);
            }
            return LoadedImage{ width, height, preprocess_pixels(image.get(), width, height) };
        }

        LoadedImage load_image_rgb_from_memory(const uint8_t* bytes, size_t size) {
            if (bytes == nullptr || size == 0) {
                throw std::runtime_error("empty image buffer");
            }
            if (size > static_cast<size_t>(std::numeric_limits<int>::max())) {
                throw std::runtime_error("image buffer too large for stb_image");
            }
            int width = 0;
            int height = 0;
            int channels = 0;
            std::unique_ptr<uint8_t, decltype(&stbi_image_free)> image(
                stbi_load_from_memory(bytes, static_cast<int>(size), &width, &height, &channels, 3),
                stbi_image_free);
            if (!image) {
                throw std::runtime_error("failed to decode image from memory");
            }
            return LoadedImage{ width, height, preprocess_pixels(image.get(), width, height) };
        }

        std::vector<float> make_text_mask(const std::vector<int32_t>& tokens) {
            std::vector<float> mask(tokens.size(), 0.0f);
            for (size_t i = 0; i < tokens.size(); ++i) {
                mask[i] = tokens[i] == 0 ? 1.0f : 0.0f;
            }
            return mask;
        }

        std::vector<float> resize_logits_bilinear(
            const float* src,
            int src_h,
            int src_w,
            int dst_h,
            int dst_w
        ) {
            std::vector<float> out(static_cast<size_t>(dst_h * dst_w));
            const float x_scale = static_cast<float>(src_w) / static_cast<float>(dst_w);
            const float y_scale = static_cast<float>(src_h) / static_cast<float>(dst_h);
            for (int dy = 0; dy < dst_h; ++dy) {
                const float sy = (static_cast<float>(dy) + 0.5f) * y_scale - 0.5f;
                const int y0 = std::clamp(static_cast<int>(std::floor(sy)), 0, src_h - 1);
                const int y1 = std::clamp(y0 + 1, 0, src_h - 1);
                const float wy = sy - static_cast<float>(y0);
                for (int dx = 0; dx < dst_w; ++dx) {
                    const float sx = (static_cast<float>(dx) + 0.5f) * x_scale - 0.5f;
                    const int x0 = std::clamp(static_cast<int>(std::floor(sx)), 0, src_w - 1);
                    const int x1 = std::clamp(x0 + 1, 0, src_w - 1);
                    const float wx = sx - static_cast<float>(x0);
                    const float p00 = src[y0 * src_w + x0];
                    const float p01 = src[y0 * src_w + x1];
                    const float p10 = src[y1 * src_w + x0];
                    const float p11 = src[y1 * src_w + x1];
                    const float top = p00 + (p01 - p00) * wx;
                    const float bottom = p10 + (p11 - p10) * wx;
                    out[static_cast<size_t>(dy * dst_w + dx)] = top + (bottom - top) * wy;
                }
            }
            return out;
        }

        void cxcywh_to_xyxy_inplace(std::vector<float>& boxes, float width, float height) {
            for (size_t i = 0; i + 3 < boxes.size(); i += 4) {
                const float cx = boxes[i + 0];
                const float cy = boxes[i + 1];
                const float bw = boxes[i + 2];
                const float bh = boxes[i + 3];
                boxes[i + 0] = (cx - 0.5f * bw) * width;
                boxes[i + 1] = (cy - 0.5f * bh) * height;
                boxes[i + 2] = (cx + 0.5f * bw) * width;
                boxes[i + 3] = (cy + 0.5f * bh) * height;
            }
        }

        VisionFeature compute_vision_features(const GgufModel& model, const LoadedImage& image) {
            VisionTrunk trunk(model);
            const VisionTrunkOutput trunk_out = trunk.run(image.preprocessed_nchw, { 1, 3, kImageSize, kImageSize });

            VisionNeck neck(model);
            VisionNeckOutput neck_out = neck.run(trunk_out.trunk_nchw, trunk_out.shape_nchw);
            if (neck_out.levels.size() < 3 || neck_out.positions.size() < 3) {
                throw std::runtime_error("vision neck returned insufficient levels");
            }

            VisionFeature vf;
            vf.image = image;
            vf.neck_out = std::move(neck_out);
            return vf;
        }

        VisionFeature compute_vision_features_from_path(const GgufModel& model, const std::string& path) {
            const LoadedImage image = load_image_rgb(path);
            return compute_vision_features(model, image);
        }

        VisionFeature compute_vision_features_from_memory(const GgufModel& model, const uint8_t* bytes, size_t size) {
            const LoadedImage image = load_image_rgb_from_memory(bytes, size);
            return compute_vision_features(model, image);
        }

        PromptSeq prompt_from_text(
            const GgufModel& model,
            const VisionNeckOutput& neck_out,
            const std::vector<int32_t>& tokens
        ) {
            TextEncoder text(model);
            const TextEncodeOutput text_out = text.encode(tokens);
            const std::vector<float> text_mask = make_text_mask(tokens);

            DummyPromptEncoder prompt_encoder(model);
            const DummyPromptOutput prompt_out = prompt_encoder.run(
                neck_out.levels[2], neck_out.shapes[2],
                neck_out.positions[2], neck_out.position_shapes[2],
                text_out.memory, { text_out.seq_len, 1, text_out.hidden_dim },
                text_mask, { 1, static_cast<int64_t>(text_mask.size()) });

            PromptSeq s;
            s.data = prompt_out.prompt;
            s.mask = prompt_out.prompt_mask;
            s.len = prompt_out.prompt_seq_len;
            return s;
        }

        PromptSeq prompt_from_geo(const GeometryEncoderOutput& geo_out) {
            PromptSeq s;
            s.data = geo_out.geo_tokens;
            s.mask = geo_out.geo_mask;
            s.len = geo_out.geo_seq_len;
            return s;
        }

        PromptSeq concat_prompts(const PromptSeq& text, const PromptSeq& geo) {
            // Order switch kept for the A/B of text+geometry prompts.
            bool geo_first = false;
            const char* env = std::getenv("SAM3CPP_PROMPT_ORDER");
            if (env != nullptr && env[0] == 'g') {
                geo_first = true;
            }
            const PromptSeq& first = geo_first ? geo : text;
            const PromptSeq& second = geo_first ? text : geo;

            PromptSeq s;
            s.len = first.len + second.len;
            s.data.resize(static_cast<size_t>(s.len) * kModelDim);
            s.mask.resize(static_cast<size_t>(s.len));
            std::memcpy(s.data.data(), first.data.data(), first.data.size() * sizeof(float));
            std::memcpy(s.data.data() + first.data.size(), second.data.data(), second.data.size() * sizeof(float));
            std::memcpy(s.mask.data(), first.mask.data(), first.mask.size() * sizeof(float));
            std::memcpy(s.mask.data() + first.mask.size(), second.mask.data(), second.mask.size() * sizeof(float));
            return s;
        }

        float default_threshold(const Sam3PromptSpec& spec) {
            if (spec.has_text() && spec.has_geometry()) return kMixedThreshold;
            if (spec.has_boxes()) return kBoxThreshold;
            if (spec.has_points()) return kGeoThreshold;
            return kDetectionThreshold;
        }

        // The whole downstream chain for one prompt sequence. Legacy entry
        // points and the unified entry point all funnel through here, so they
        // cannot drift apart again.
        Sam3Prediction run_chain(
            const GgufModel& model,
            const VisionFeature& vf,
            const PromptSeq& prompt,
            float threshold,
            const Sam3RunOptions& options
        ) {
            const VisionNeckOutput& neck_out = vf.neck_out;

            EncoderFusion encoder(model);
            const EncoderFusionOutput encoder_out = encoder.run(
                neck_out.levels[2], neck_out.shapes[2],
                neck_out.positions[2], neck_out.position_shapes[2],
                prompt.data, { prompt.len, 1, kModelDim },
                prompt.mask, { 1, prompt.len });

            Decoder decoder(model);
            const DecoderOutput decoder_out = decoder.run(
                encoder_out.memory, { encoder_out.image_seq_len, 1, encoder_out.hidden_dim },
                encoder_out.pos_embed, { encoder_out.image_seq_len, 1, encoder_out.hidden_dim },
                prompt.data, { prompt.len, 1, kModelDim },
                prompt.mask, { 1, prompt.len });

            GroundingHead grounding(model);
            const GroundingHeadOutput grounding_out = grounding.run(
                decoder_out.hs,
                decoder_out.reference_boxes,
                prompt.data, { prompt.len, 1, kModelDim },
                prompt.mask, { 1, prompt.len });

            SegmentationHead segmentation(model);
            const SegmentationHeadOutput seg_out = segmentation.run(
                { neck_out.levels[0], neck_out.levels[1], neck_out.levels[2] },
                { neck_out.shapes[0], neck_out.shapes[1], neck_out.shapes[2] },
                encoder_out.memory,
                { encoder_out.image_seq_len, 1, encoder_out.hidden_dim },
                prompt.data,
                { prompt.len, 1, kModelDim },
                prompt.mask,
                { 1, prompt.len },
                decoder_out.hs.back(),
                { decoder_out.num_queries, 1, decoder_out.hidden_dim });

            const std::vector<float>& logits = grounding_out.pred_logits.back();
            std::vector<float> boxes = grounding_out.pred_boxes.back();
            const float presence = sigmoid(decoder_out.presence_logits.back().empty() ? 0.0f : decoder_out.presence_logits.back()[0]);

            std::vector<int32_t> order;
            std::vector<float> scores;
            order.reserve(logits.size());
            scores.reserve(logits.size());
            for (size_t i = 0; i < logits.size(); ++i) {
                const float score = sigmoid(logits[i]) * presence;
                if (score > threshold) {
                    order.push_back(static_cast<int32_t>(i));
                    scores.push_back(score);
                }
            }

            // Highest score first, then honour the caller's cap. Point prompts
            // otherwise return hundreds of proposals.
            {
                std::vector<size_t> idx(order.size());
                for (size_t i = 0; i < idx.size(); ++i) idx[i] = i;
                std::stable_sort(idx.begin(), idx.end(), [&scores](size_t a, size_t b) {
                    return scores[a] > scores[b];
                });
                std::vector<int32_t> sorted_order;
                std::vector<float> sorted_scores;
                sorted_order.reserve(idx.size());
                sorted_scores.reserve(idx.size());
                for (size_t i : idx) {
                    sorted_order.push_back(order[i]);
                    sorted_scores.push_back(scores[i]);
                }
                order.swap(sorted_order);
                scores.swap(sorted_scores);
            }
            if (options.max_keep > 0 && order.size() > static_cast<size_t>(options.max_keep)) {
                order.resize(static_cast<size_t>(options.max_keep));
                scores.resize(static_cast<size_t>(options.max_keep));
            }

            Sam3Prediction pred;
            pred.width = vf.image.width;
            pred.height = vf.image.height;
            pred.count = static_cast<int32_t>(order.size());
            pred.presence = presence;
            pred.scores = std::move(scores);

            const int32_t count = pred.count;
            pred.boxes_xyxy.resize(static_cast<size_t>(count) * 4);
            for (int32_t out_i = 0; out_i < count; ++out_i) {
                const int32_t q = order[static_cast<size_t>(out_i)];
                std::memcpy(
                    pred.boxes_xyxy.data() + static_cast<size_t>(out_i) * 4,
                    boxes.data() + static_cast<size_t>(q) * 4,
                    4 * sizeof(float));
            }
            cxcywh_to_xyxy_inplace(pred.boxes_xyxy, static_cast<float>(pred.width), static_cast<float>(pred.height));

            if (options.want_detection_masks && count > 0) {
                pred.masks.resize(static_cast<size_t>(count) * pred.height * pred.width);
                const int src_h = static_cast<int>(seg_out.height);
                const int src_w = static_cast<int>(seg_out.width);
                const size_t mask_stride = static_cast<size_t>(src_h) * static_cast<size_t>(src_w);
                for (int32_t out_i = 0; out_i < count; ++out_i) {
                    const int32_t q = order[static_cast<size_t>(out_i)];
                    const float* src_mask = seg_out.pred_masks.data() + static_cast<size_t>(q) * mask_stride;
                    std::vector<float> resized = resize_logits_bilinear(src_mask, src_h, src_w, pred.height, pred.width);
                    float* dst = pred.masks.data() + static_cast<size_t>(out_i) * pred.height * pred.width;
                    for (size_t i = 0; i < resized.size(); ++i) {
                        dst[i] = sigmoid(resized[i]);
                    }
                }
            }

            // The semantic head was always computed and always thrown away.
            if (options.want_semantic && !seg_out.semantic_seg.empty()) {
                pred.semantic_width = static_cast<int32_t>(seg_out.width);
                pred.semantic_height = static_cast<int32_t>(seg_out.height);
                pred.semantic.resize(seg_out.semantic_seg.size());
                for (size_t i = 0; i < seg_out.semantic_seg.size(); ++i) {
                    pred.semantic[i] = sigmoid(seg_out.semantic_seg[i]);
                }
            }

            (void)grounding_out;
            return pred;
        }

        Sam3Prediction predict_tokens_impl(
            const GgufModel& model,
            const VisionFeature& vf,
            const std::vector<int32_t>& tokens
        ) {
            if (tokens.empty()) {
                throw std::runtime_error("no tokens provided");
            }
            Sam3RunOptions options;
            options.threshold = kDetectionThreshold;
            return run_chain(model, vf, prompt_from_text(model, vf.neck_out, tokens), kDetectionThreshold, options);
        }

        Sam3Prediction predict_geo_impl(
            const GgufModel& model,
            const VisionFeature& vf,
            const GeometryEncoderOutput& geo_out,
            float threshold
        ) {
            Sam3RunOptions options;
            options.threshold = threshold;
            return run_chain(model, vf, prompt_from_geo(geo_out), threshold, options);
        }

        GeometryEncoderOutput run_geometry_points(
            const GgufModel& model,
            const VisionFeature& vf,
            const float* points_xy,
            const int32_t* labels,
            int32_t count
        ) {
            const VisionNeckOutput& neck_out = vf.neck_out;
            GeometryEncoder geo(model);
            return geo.run(
                points_xy, labels, count,
                nullptr, nullptr, 0,
                neck_out.levels[2], neck_out.shapes[2],
                neck_out.positions[2], neck_out.position_shapes[2]);
        }

        GeometryEncoderOutput run_geometry_box(
            const GgufModel& model,
            const VisionFeature& vf,
            const float box_cxcywh[4]
        ) {
            const VisionNeckOutput& neck_out = vf.neck_out;
            const int32_t label = 1;
            GeometryEncoder geo(model);
            return geo.run(
                nullptr, nullptr, 0,
                box_cxcywh, &label, 1,
                neck_out.levels[2], neck_out.shapes[2],
                neck_out.positions[2], neck_out.position_shapes[2]);
        }

        GeometryEncoderOutput run_geometry_spec(
            const GgufModel& model,
            const VisionFeature& vf,
            const Sam3PromptSpec& spec
        ) {
            if (!spec.has_geometry()) {
                throw std::runtime_error("prompt spec has no geometry");
            }
            const int32_t point_count = static_cast<int32_t>(spec.points_xy.size() / 2);
            const int32_t box_count = static_cast<int32_t>(spec.boxes_cxcywh.size() / 4);
            if (point_count > 0 && static_cast<int32_t>(spec.point_labels.size()) != point_count) {
                throw std::runtime_error("point count and label count differ");
            }
            if (box_count > 0 && static_cast<int32_t>(spec.box_labels.size()) != box_count) {
                throw std::runtime_error("box count and label count differ");
            }

            const VisionNeckOutput& neck_out = vf.neck_out;
            GeometryEncoder geo(model);
            return geo.run(
                point_count > 0 ? spec.points_xy.data() : nullptr,
                point_count > 0 ? spec.point_labels.data() : nullptr,
                point_count,
                box_count > 0 ? spec.boxes_cxcywh.data() : nullptr,
                box_count > 0 ? spec.box_labels.data() : nullptr,
                box_count,
                neck_out.levels[2], neck_out.shapes[2],
                neck_out.positions[2], neck_out.position_shapes[2]);
        }

        Sam3Prediction predict_spec_impl(
            const GgufModel& model,
            const VisionFeature& vf,
            const Sam3PromptSpec& spec,
            const Sam3RunOptions& options
        ) {
            if (spec.empty()) {
                throw std::runtime_error("prompt spec is empty");
            }

            PromptSeq seq;
            if (spec.has_geometry()) {
                const GeometryEncoderOutput geo_out = run_geometry_spec(model, vf, spec);
                seq = prompt_from_geo(geo_out);
            }
            if (spec.has_text()) {
                PromptSeq text_seq = prompt_from_text(model, vf.neck_out, spec.tokens);
                seq = spec.has_geometry() ? concat_prompts(text_seq, seq) : std::move(text_seq);
            }

            const float threshold = options.threshold >= 0.0f ? options.threshold : default_threshold(spec);
            return run_chain(model, vf, seq, threshold, options);
        }

    }  // namespace

    struct Sam3ImageSessionImpl {
        const GgufModel* model = nullptr;
        VisionFeature vf;
        bool valid = false;
    };

    Sam3ImageSession::Sam3ImageSession(std::unique_ptr<Sam3ImageSessionImpl> impl) : impl_(std::move(impl)) {}
    Sam3ImageSession::~Sam3ImageSession() = default;
    Sam3ImageSession::Sam3ImageSession(Sam3ImageSession&&) noexcept = default;
    Sam3ImageSession& Sam3ImageSession::operator=(Sam3ImageSession&&) noexcept = default;

    Sam3Prediction Sam3ImageSession::run(const Sam3PromptSpec& spec, const Sam3RunOptions& options) const {
        if (!impl_ || !impl_->valid || impl_->model == nullptr) {
            throw std::runtime_error("session is not initialized");
        }
        return predict_spec_impl(*impl_->model, impl_->vf, spec, options);
    }

    int32_t Sam3ImageSession::image_width() const {
        return impl_ ? impl_->vf.image.width : 0;
    }

    int32_t Sam3ImageSession::image_height() const {
        return impl_ ? impl_->vf.image.height : 0;
    }

    Sam3ImagePipeline::Sam3ImagePipeline(const std::string& gguf_path, bool prefer_gpu, const std::string& bpe_path,
                                        int gpu_index)
        : tokenizer_(bpe_path) {
        set_log_level(0);
        if (!model_.load(gguf_path, prefer_gpu, {}, gpu_index)) {
            throw std::runtime_error("failed to load model: " + gguf_path);
        }
    }

    Sam3Prediction Sam3ImagePipeline::predict(const std::string& image_path, const std::string& prompt) const {
        return predict_tokens(image_path, tokenizer_.tokenize(prompt, 32));
    }

    Sam3Prediction Sam3ImagePipeline::predict_tokens(const std::string& image_path, const std::vector<int32_t>& tokens) const {
        if (tokens.empty()) {
            throw std::runtime_error("no tokens provided");
        }
        const VisionFeature vf = compute_vision_features_from_path(model_, image_path);
        return predict_tokens_impl(model_, vf, tokens);
    }

    Sam3Prediction Sam3ImagePipeline::predict_points(
        const std::string& image_path,
        const float* points_xy,
        const int32_t* labels,
        int32_t count
    ) const {
        if (count <= 0 || points_xy == nullptr || labels == nullptr) {
            throw std::runtime_error("invalid point prompt arguments");
        }
        const VisionFeature vf = compute_vision_features_from_path(model_, image_path);
        const GeometryEncoderOutput geo_out = run_geometry_points(model_, vf, points_xy, labels, count);
        return predict_geo_impl(model_, vf, geo_out, kGeoThreshold);
    }

    Sam3Prediction Sam3ImagePipeline::predict_box(
        const std::string& image_path,
        float x1, float y1, float x2, float y2
    ) const {
        const VisionFeature vf = compute_vision_features_from_path(model_, image_path);
        const float box[4] = {
            ((x1 + x2) / 2.0f) / static_cast<float>(vf.image.width),
            ((y1 + y2) / 2.0f) / static_cast<float>(vf.image.height),
            (x2 - x1) / static_cast<float>(vf.image.width),
            (y2 - y1) / static_cast<float>(vf.image.height),
        };
        const GeometryEncoderOutput geo_out = run_geometry_box(model_, vf, box);
        return predict_geo_impl(model_, vf, geo_out, kBoxThreshold);
    }

    Sam3Prediction Sam3ImagePipeline::predict_memory(
        const uint8_t* image_bytes, size_t image_size,
        const std::string& prompt
    ) const {
        return predict_tokens_memory(image_bytes, image_size, tokenizer_.tokenize(prompt, 32));
    }

    Sam3Prediction Sam3ImagePipeline::predict_tokens_memory(
        const uint8_t* image_bytes, size_t image_size,
        const std::vector<int32_t>& tokens
    ) const {
        if (tokens.empty()) {
            throw std::runtime_error("no tokens provided");
        }
        const VisionFeature vf = compute_vision_features_from_memory(model_, image_bytes, image_size);
        return predict_tokens_impl(model_, vf, tokens);
    }

    Sam3Prediction Sam3ImagePipeline::predict_points_memory(
        const uint8_t* image_bytes, size_t image_size,
        const float* points_xy,
        const int32_t* labels,
        int32_t count
    ) const {
        if (count <= 0 || points_xy == nullptr || labels == nullptr) {
            throw std::runtime_error("invalid point prompt arguments");
        }
        const VisionFeature vf = compute_vision_features_from_memory(model_, image_bytes, image_size);
        const GeometryEncoderOutput geo_out = run_geometry_points(model_, vf, points_xy, labels, count);
        return predict_geo_impl(model_, vf, geo_out, kGeoThreshold);
    }

    Sam3Prediction Sam3ImagePipeline::predict_box_memory(
        const uint8_t* image_bytes, size_t image_size,
        float x1, float y1, float x2, float y2
    ) const {
        const VisionFeature vf = compute_vision_features_from_memory(model_, image_bytes, image_size);
        const float box[4] = {
            ((x1 + x2) / 2.0f) / static_cast<float>(vf.image.width),
            ((y1 + y2) / 2.0f) / static_cast<float>(vf.image.height),
            (x2 - x1) / static_cast<float>(vf.image.width),
            (y2 - y1) / static_cast<float>(vf.image.height),
        };
        const GeometryEncoderOutput geo_out = run_geometry_box(model_, vf, box);
        return predict_geo_impl(model_, vf, geo_out, kBoxThreshold);
    }

    Sam3Prediction Sam3ImagePipeline::predict_spec(
        const std::string& image_path,
        const Sam3PromptSpec& spec,
        const Sam3RunOptions& options
    ) const {
        const VisionFeature vf = compute_vision_features_from_path(model_, image_path);
        return predict_spec_impl(model_, vf, spec, options);
    }

    Sam3Prediction Sam3ImagePipeline::predict_spec_memory(
        const uint8_t* image_bytes, size_t image_size,
        const Sam3PromptSpec& spec,
        const Sam3RunOptions& options
    ) const {
        const VisionFeature vf = compute_vision_features_from_memory(model_, image_bytes, image_size);
        return predict_spec_impl(model_, vf, spec, options);
    }

    std::unique_ptr<Sam3ImageSession> Sam3ImagePipeline::open_session(const std::string& image_path) const {
        auto impl = std::make_unique<Sam3ImageSessionImpl>();
        impl->model = &model_;
        impl->vf = compute_vision_features_from_path(model_, image_path);
        impl->valid = true;
        return std::unique_ptr<Sam3ImageSession>(new Sam3ImageSession(std::move(impl)));
    }

    std::unique_ptr<Sam3ImageSession> Sam3ImagePipeline::open_session_memory(
        const uint8_t* image_bytes, size_t image_size
    ) const {
        auto impl = std::make_unique<Sam3ImageSessionImpl>();
        impl->model = &model_;
        impl->vf = compute_vision_features_from_memory(model_, image_bytes, image_size);
        impl->valid = true;
        return std::unique_ptr<Sam3ImageSession>(new Sam3ImageSession(std::move(impl)));
    }

    std::vector<int32_t> Sam3ImagePipeline::tokenize(const std::string& prompt) const {
        return tokenizer_.tokenize(prompt, 32);
    }

}  // namespace sam3
