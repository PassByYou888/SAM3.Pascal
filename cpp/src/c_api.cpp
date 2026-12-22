#include "sam3/c_api.h"
#include "sam3/pipeline.h"

#include <cstdlib>
#include <cstring>
#include <memory>
#include <new>
#include <stdexcept>
#include <string>
#include <vector>

struct sam3_handle {
    explicit sam3_handle(std::unique_ptr<sam3::Sam3ImagePipeline> && pipeline_) : pipeline(std::move(pipeline_)) {}
    std::unique_ptr<sam3::Sam3ImagePipeline> pipeline;
};

struct sam3_session {
    std::unique_ptr<sam3::Sam3ImageSession> session;
};

namespace {

thread_local std::string g_last_error;

void set_error(const std::string & error) {
    g_last_error = error;
}

int fill_result(const sam3::Sam3Prediction & pred, sam3_result * out_result) {
    if (out_result == nullptr) {
        set_error("out_result is null");
        return -1;
    }

    std::memset(out_result, 0, sizeof(*out_result));
    out_result->width = pred.width;
    out_result->height = pred.height;
    out_result->count = pred.count;
    out_result->presence = pred.presence;
    out_result->semantic_width = pred.semantic_width;
    out_result->semantic_height = pred.semantic_height;

    const size_t scores_bytes = pred.scores.size() * sizeof(float);
    const size_t boxes_bytes = pred.boxes_xyxy.size() * sizeof(float);
    const size_t masks_bytes = pred.masks.size() * sizeof(float);
    const size_t semantic_bytes = pred.semantic.size() * sizeof(float);

    out_result->scores = static_cast<float *>(std::malloc(scores_bytes > 0 ? scores_bytes : 1));
    out_result->boxes_xyxy = static_cast<float *>(std::malloc(boxes_bytes > 0 ? boxes_bytes : 1));
    out_result->masks = static_cast<float *>(std::malloc(masks_bytes > 0 ? masks_bytes : 1));
    out_result->semantic = static_cast<float *>(std::malloc(semantic_bytes > 0 ? semantic_bytes : 1));
    if (out_result->scores == nullptr || out_result->boxes_xyxy == nullptr ||
        out_result->masks == nullptr || out_result->semantic == nullptr) {
        sam3_result_free(out_result);
        set_error("allocation failed");
        return -1;
    }

    if (!pred.scores.empty()) {
        std::memcpy(out_result->scores, pred.scores.data(), scores_bytes);
    }
    if (!pred.boxes_xyxy.empty()) {
        std::memcpy(out_result->boxes_xyxy, pred.boxes_xyxy.data(), boxes_bytes);
    }
    if (!pred.masks.empty()) {
        std::memcpy(out_result->masks, pred.masks.data(), masks_bytes);
    }
    if (!pred.semantic.empty()) {
        std::memcpy(out_result->semantic, pred.semantic.data(), semantic_bytes);
    }

    return 0;
}

sam3::Sam3PromptSpec to_spec(const sam3_prompt_spec * spec) {
    if (spec == nullptr) {
        throw std::runtime_error("prompt spec is null");
    }
    sam3::Sam3PromptSpec out;
    if (spec->tokens != nullptr && spec->token_count > 0) {
        out.tokens.assign(spec->tokens, spec->tokens + spec->token_count);
    }
    if (spec->points_xy != nullptr && spec->point_count > 0) {
        out.points_xy.assign(spec->points_xy, spec->points_xy + spec->point_count * 2);
        if (spec->point_labels != nullptr) {
            out.point_labels.assign(spec->point_labels, spec->point_labels + spec->point_count);
        } else {
            out.point_labels.assign(static_cast<size_t>(spec->point_count), 1);
        }
    }
    if (spec->boxes_cxcywh != nullptr && spec->box_count > 0) {
        out.boxes_cxcywh.assign(spec->boxes_cxcywh, spec->boxes_cxcywh + spec->box_count * 4);
        if (spec->box_labels != nullptr) {
            out.box_labels.assign(spec->box_labels, spec->box_labels + spec->box_count);
        } else {
            out.box_labels.assign(static_cast<size_t>(spec->box_count), 1);
        }
    }
    if (out.empty()) {
        throw std::runtime_error("prompt spec is empty");
    }
    return out;
}

sam3::Sam3RunOptions to_options(const sam3_run_options * options) {
    sam3::Sam3RunOptions out;
    if (options == nullptr) {
        return out;
    }
    out.threshold = options->threshold;
    out.max_keep = options->max_keep;
    out.want_semantic = options->want_semantic != 0;
    out.want_detection_masks = options->want_detection_masks != 0;
    return out;
}

}  // namespace

extern "C" {

void sam3_set_log_level(int level) {
    sam3::set_log_level(level);
}

sam3_handle * sam3_create(const char * gguf_path, const char * bpe_path, int prefer_gpu) {
    try {
        if (gguf_path == nullptr) {
            throw std::runtime_error("gguf_path is null");
        }
        std::unique_ptr<sam3::Sam3ImagePipeline> pipeline = std::make_unique<sam3::Sam3ImagePipeline>(
            gguf_path,
            prefer_gpu != 0,
            bpe_path != nullptr ? std::string(bpe_path) : std::string());
        return new sam3_handle(std::move(pipeline));
    } catch (const std::exception & e) {
        set_error(e.what());
        return nullptr;
    }
}

void sam3_destroy(sam3_handle * handle) {
    delete handle;
}

int sam3_predict(sam3_handle * handle, const char * image_path, const char * prompt, sam3_result * out_result) {
    try {
        if (handle == nullptr || handle->pipeline == nullptr) {
            throw std::runtime_error("handle is null");
        }
        if (image_path == nullptr || prompt == nullptr) {
            throw std::runtime_error("image_path or prompt is null");
        }
        const sam3::Sam3Prediction pred = handle->pipeline->predict(image_path, prompt);
        return fill_result(pred, out_result);
    } catch (const std::exception & e) {
        set_error(e.what());
        return -1;
    }
}

int sam3_predict_tokens(
    sam3_handle * handle,
    const char * image_path,
    const int32_t * tokens,
    int32_t token_count,
    sam3_result * out_result
) {
    try {
        if (handle == nullptr || handle->pipeline == nullptr) {
            throw std::runtime_error("handle is null");
        }
        if (image_path == nullptr || tokens == nullptr || token_count <= 0) {
            throw std::runtime_error("invalid token prediction arguments");
        }
        std::vector<int32_t> token_vec(tokens, tokens + token_count);
        const sam3::Sam3Prediction pred = handle->pipeline->predict_tokens(image_path, token_vec);
        return fill_result(pred, out_result);
    } catch (const std::exception & e) {
        set_error(e.what());
        return -1;
    }
}

int sam3_predict_points(
    sam3_handle * handle,
    const char * image_path,
    const float * points_xy,
    const int32_t * labels,
    int32_t point_count,
    sam3_result * out_result
) {
    try {
        if (handle == nullptr || handle->pipeline == nullptr) {
            throw std::runtime_error("handle is null");
        }
        if (image_path == nullptr || points_xy == nullptr || labels == nullptr || point_count <= 0) {
            throw std::runtime_error("invalid point prediction arguments");
        }
        const sam3::Sam3Prediction pred = handle->pipeline->predict_points(image_path, points_xy, labels, point_count);
        return fill_result(pred, out_result);
    } catch (const std::exception & e) {
        set_error(e.what());
        return -1;
    }
}

int sam3_predict_box(
    sam3_handle * handle,
    const char * image_path,
    float x1, float y1, float x2, float y2,
    sam3_result * out_result
) {
    try {
        if (handle == nullptr || handle->pipeline == nullptr) {
            throw std::runtime_error("handle is null");
        }
        if (image_path == nullptr) {
            throw std::runtime_error("image_path is null");
        }
        const sam3::Sam3Prediction pred = handle->pipeline->predict_box(image_path, x1, y1, x2, y2);
        return fill_result(pred, out_result);
    } catch (const std::exception & e) {
        set_error(e.what());
        return -1;
    }
}

int sam3_predict_ex(
    sam3_handle * handle,
    const void * image_bytes,
    size_t image_size,
    const sam3_prompt_spec * spec,
    const sam3_run_options * options,
    sam3_result * out_result
) {
    try {
        if (handle == nullptr || handle->pipeline == nullptr) {
            throw std::runtime_error("handle is null");
        }
        if (image_bytes == nullptr || image_size == 0) {
            throw std::runtime_error("image buffer is empty");
        }
        const sam3::Sam3PromptSpec prompt = to_spec(spec);
        const sam3::Sam3RunOptions opts = to_options(options);
        const sam3::Sam3Prediction pred = handle->pipeline->predict_spec_memory(
            static_cast<const uint8_t *>(image_bytes), image_size, prompt, opts);
        return fill_result(pred, out_result);
    } catch (const std::exception & e) {
        set_error(e.what());
        return -1;
    }
}

int sam3_tokenize(sam3_handle * handle, const char * prompt, int32_t * tokens, int32_t capacity) {
    try {
        if (handle == nullptr || handle->pipeline == nullptr) {
            throw std::runtime_error("handle is null");
        }
        if (prompt == nullptr || tokens == nullptr || capacity <= 0) {
            throw std::runtime_error("invalid tokenize arguments");
        }
        const std::vector<int32_t> out = handle->pipeline->tokenize(prompt);
        const int32_t n = static_cast<int32_t>(out.size());
        if (n > capacity) {
            throw std::runtime_error("token buffer too small");
        }
        std::memcpy(tokens, out.data(), out.size() * sizeof(int32_t));
        return n;
    } catch (const std::exception & e) {
        set_error(e.what());
        return -1;
    }
}

sam3_session * sam3_session_open(sam3_handle * handle, const void * image_bytes, size_t image_size) {
    try {
        if (handle == nullptr || handle->pipeline == nullptr) {
            throw std::runtime_error("handle is null");
        }
        if (image_bytes == nullptr || image_size == 0) {
            throw std::runtime_error("image buffer is empty");
        }
        auto * out = new sam3_session();
        out->session = handle->pipeline->open_session_memory(
            static_cast<const uint8_t *>(image_bytes), image_size);
        return out;
    } catch (const std::exception & e) {
        set_error(e.what());
        return nullptr;
    }
}

int sam3_session_predict(
    sam3_session * session,
    const sam3_prompt_spec * spec,
    const sam3_run_options * options,
    sam3_result * out_result
) {
    try {
        if (session == nullptr || session->session == nullptr) {
            throw std::runtime_error("session is null");
        }
        const sam3::Sam3PromptSpec prompt = to_spec(spec);
        const sam3::Sam3RunOptions opts = to_options(options);
        const sam3::Sam3Prediction pred = session->session->run(prompt, opts);
        return fill_result(pred, out_result);
    } catch (const std::exception & e) {
        set_error(e.what());
        return -1;
    }
}

int sam3_session_width(sam3_session * session) {
    if (session == nullptr || session->session == nullptr) {
        return 0;
    }
    return session->session->image_width();
}

int sam3_session_height(sam3_session * session) {
    if (session == nullptr || session->session == nullptr) {
        return 0;
    }
    return session->session->image_height();
}

void sam3_session_close(sam3_session * session) {
    delete session;
}

void sam3_result_free(sam3_result * result) {
    if (result == nullptr) {
        return;
    }
    std::free(result->scores);
    std::free(result->boxes_xyxy);
    std::free(result->masks);
    std::free(result->semantic);
    std::memset(result, 0, sizeof(*result));
}

const char * sam3_get_last_error(void) {
    return g_last_error.c_str();
}

}  // extern "C"
