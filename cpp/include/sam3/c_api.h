#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct sam3_handle sam3_handle;
typedef struct sam3_session sam3_session;

typedef struct sam3_result {
    int32_t width;
    int32_t height;
    int32_t count;
    float * scores;
    float * boxes_xyxy;
    float * masks;            // count * height * width, probabilities

    // Presence gate for the prompt (sigmoid). Near 0 means "this concept is
    // not in the image"; the score of every detection already includes it.
    float   presence;

    // Prompt-conditioned semantic map (sigmoid), always one channel.
    // Only filled when the request asks for it.
    int32_t semantic_width;
    int32_t semantic_height;
    float * semantic;         // semantic_height * semantic_width
} sam3_result;

/// One prompt bundle: any combination of text tokens, points and boxes.
/// Coordinates are normalized to [0, 1]; boxes are (cx, cy, w, h).
typedef struct sam3_prompt_spec {
    const int32_t * tokens;
    int32_t         token_count;

    const float   * points_xy;
    const int32_t * point_labels;   // 1 = positive, 0 = negative
    int32_t         point_count;

    const float   * boxes_cxcywh;
    const int32_t * box_labels;     // 1 = positive, 0 = negative
    int32_t         box_count;
} sam3_prompt_spec;

typedef struct sam3_run_options {
    float   threshold;              // < 0 = per-modality default
    int32_t max_keep;               // 0 = keep all
    int32_t want_semantic;          // 0/1
    int32_t want_detection_masks;   // 0/1
} sam3_run_options;

/// Control ggml log verbosity. 0 = silent (default), 1+ = ggml default logging.
/// Call before sam3_create to see Metal init messages, or after to re-silence.
void sam3_set_log_level(int level);

sam3_handle * sam3_create(const char * gguf_path, const char * bpe_path, int prefer_gpu);
void sam3_destroy(sam3_handle * handle);

int sam3_predict(sam3_handle * handle, const char * image_path, const char * prompt, sam3_result * out_result);
int sam3_predict_tokens(
    sam3_handle * handle,
    const char * image_path,
    const int32_t * tokens,
    int32_t token_count,
    sam3_result * out_result);

int sam3_predict_points(
    sam3_handle * handle,
    const char * image_path,
    const float * points_xy,
    const int32_t * labels,
    int32_t point_count,
    sam3_result * out_result);

int sam3_predict_box(
    sam3_handle * handle,
    const char * image_path,
    float x1, float y1, float x2, float y2,
    sam3_result * out_result);

/// Unified prompt entry: image bytes + any mix of text/points/boxes.
int sam3_predict_ex(
    sam3_handle * handle,
    const void * image_bytes,
    size_t image_size,
    const sam3_prompt_spec * spec,
    const sam3_run_options * options,
    sam3_result * out_result);

/// Encode a text prompt into tokens the pipeline accepts (32 token cap).
/// Returns the token count, or -1 on error.
int sam3_tokenize(sam3_handle * handle, const char * prompt, int32_t * tokens, int32_t capacity);

/// Cached-image session: open once (runs trunk+neck), then run any number of
/// prompts on the same picture without paying the encoder again.
sam3_session * sam3_session_open(sam3_handle * handle, const void * image_bytes, size_t image_size);
int sam3_session_predict(
    sam3_session * session,
    const sam3_prompt_spec * spec,
    const sam3_run_options * options,
    sam3_result * out_result);
int sam3_session_width(sam3_session * session);
int sam3_session_height(sam3_session * session);
void sam3_session_close(sam3_session * session);

void sam3_result_free(sam3_result * result);
const char * sam3_get_last_error(void);

#ifdef __cplusplus
}
#endif
