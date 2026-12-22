#include "sam3/pipeline.h"

#include "stb_image.h"

#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "stb_image_write.h"

#include <cctype>
#include <cstddef>
#include <cstdint>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

struct Detection {
    float score = 0.0f;
    float box[4] = {0.0f, 0.0f, 0.0f, 0.0f};
    int mask_area = 0;
    int mask_bbox[4] = {0, 0, 0, 0};
};

struct LabelResult {
    std::string label;
    std::vector<Detection> detections;
};

struct ImageBuffer {
    int width = 0;
    int height = 0;
    std::vector<uint8_t> data;
};

struct Color {
    uint8_t r = 255;
    uint8_t g = 0;
    uint8_t b = 0;
};

ImageBuffer load_image(const std::string & path) {
    int w = 0;
    int h = 0;
    int c = 0;
    uint8_t * raw = stbi_load(path.c_str(), &w, &h, &c, 3);
    if (raw == nullptr) {
        throw std::runtime_error("failed to load image: " + path);
    }
    ImageBuffer img;
    img.width = w;
    img.height = h;
    img.data.assign(raw, raw + static_cast<size_t>(w) * h * 3);
    stbi_image_free(raw);
    return img;
}

std::string trim(const std::string & s) {
    size_t begin = 0;
    while (begin < s.size() && std::isspace(static_cast<unsigned char>(s[begin]))) {
        ++begin;
    }
    size_t end = s.size();
    while (end > begin && std::isspace(static_cast<unsigned char>(s[end - 1]))) {
        --end;
    }
    return s.substr(begin, end - begin);
}

std::vector<std::string> split_labels(const std::string & text) {
    std::vector<std::string> out;
    std::string cur;
    for (char ch : text) {
        if (ch == ',') {
            const std::string t = trim(cur);
            if (!t.empty()) {
                out.push_back(t);
            }
            cur.clear();
        } else {
            cur.push_back(ch);
        }
    }
    const std::string t = trim(cur);
    if (!t.empty()) {
        out.push_back(t);
    }
    return out;
}

Color pick_color(int index) {
    static const Color palette[] = {
        {255, 0, 0},
        {0, 180, 255},
        {0, 220, 120},
        {255, 180, 0},
        {180, 0, 255},
        {0, 255, 255},
        {255, 0, 255},
        {255, 255, 0},
    };
    constexpr size_t n = sizeof(palette) / sizeof(palette[0]);
    return palette[static_cast<size_t>(index) % n];
}

Detection analyze_mask(
    const float * mask,
    int width,
    int height,
    float threshold,
    float score,
    const float * box
) {
    Detection det;
    det.score = score;
    for (int i = 0; i < 4; ++i) {
        det.box[i] = box[i];
    }
    int min_x = width;
    int min_y = height;
    int max_x = -1;
    int max_y = -1;
    int area = 0;
    const size_t hw = static_cast<size_t>(width) * static_cast<size_t>(height);
    for (size_t p = 0; p < hw; ++p) {
        if (mask[p] > threshold) {
            ++area;
            const int x = static_cast<int>(p % static_cast<size_t>(width));
            const int y = static_cast<int>(p / static_cast<size_t>(width));
            if (x < min_x) min_x = x;
            if (y < min_y) min_y = y;
            if (x > max_x) max_x = x;
            if (y > max_y) max_y = y;
        }
    }
    det.mask_area = area;
    if (area > 0) {
        det.mask_bbox[0] = min_x;
        det.mask_bbox[1] = min_y;
        det.mask_bbox[2] = max_x;
        det.mask_bbox[3] = max_y;
    }
    return det;
}

void write_json_string(std::ostream & os, const std::string & s) {
    os << '"';
    for (char ch : s) {
        switch (ch) {
            case '\\': os << "\\\\"; break;
            case '"':  os << "\\\""; break;
            case '\n': os << "\\n"; break;
            case '\r': os << "\\r"; break;
            case '\t': os << "\\t"; break;
            default:   os << ch; break;
        }
    }
    os << '"';
}

void write_json(
    const std::string & path,
    const std::string & model_path,
    const std::string & image_path,
    int width,
    int height,
    const std::vector<LabelResult> & results
) {
    std::ofstream out(path);
    if (!out) {
        throw std::runtime_error("failed to open JSON output: " + path);
    }
    out << std::fixed << std::setprecision(6);
    out << "{\n";
    out << "  \"model\": ";
    write_json_string(out, model_path);
    out << ",\n";
    out << "  \"image\": ";
    write_json_string(out, image_path);
    out << ",\n";
    out << "  \"width\": " << width << ",\n";
    out << "  \"height\": " << height << ",\n";
    out << "  \"labels\": [\n";
    for (size_t i = 0; i < results.size(); ++i) {
        const LabelResult & r = results[i];
        out << "    {\n";
        out << "      \"name\": ";
        write_json_string(out, r.label);
        out << ",\n";
        out << "      \"count\": " << r.detections.size() << ",\n";
        out << "      \"detections\": [\n";
        for (size_t j = 0; j < r.detections.size(); ++j) {
            const Detection & d = r.detections[j];
            out << "        {\n";
            out << "          \"score\": " << d.score << ",\n";
            out << "          \"box_xyxy\": [" << d.box[0] << ", " << d.box[1] << ", " << d.box[2] << ", " << d.box[3] << "],\n";
            out << "          \"mask_area\": " << d.mask_area << ",\n";
            out << "          \"mask_bbox\": [" << d.mask_bbox[0] << ", " << d.mask_bbox[1] << ", " << d.mask_bbox[2] << ", " << d.mask_bbox[3] << "]\n";
            out << "        }";
            if (j + 1 < r.detections.size()) {
                out << ",";
            }
            out << "\n";
        }
        out << "      ]\n";
        out << "    }";
        if (i + 1 < results.size()) {
            out << ",";
        }
        out << "\n";
    }
    out << "  ]\n";
    out << "}\n";
    if (!out) {
        throw std::runtime_error("failed to write JSON output: " + path);
    }
}

std::string sanitize_filename(const std::string & s) {
    std::string out;
    out.reserve(s.size());
    for (char ch : s) {
        if (std::isalnum(static_cast<unsigned char>(ch)) || ch == '_' || ch == '-') {
            out.push_back(ch);
        } else {
            out.push_back('_');
        }
    }
    if (out.empty()) {
        out = "label";
    }
    return out;
}

}

int main(int argc, char ** argv) {
    if (argc < 5) {
        std::cerr << "usage: sam3-verify <model.gguf> <image> <labels> <output-prefix> [--cpu]\n";
        std::cerr << "  labels: comma-separated, e.g. scratch,dent,stain\n";
        return 1;
    }

    const std::string model_path = argv[1];
    const std::string image_path = argv[2];
    const std::string labels_arg = argv[3];
    const std::string out_prefix = argv[4];

    bool prefer_gpu = true;
    for (int i = 5; i < argc; ++i) {
        const std::string arg = argv[i];
        if (arg == "--cpu") {
            prefer_gpu = false;
            continue;
        }
        std::cerr << "unknown argument: " << arg << "\n";
        return 1;
    }

    const std::vector<std::string> labels = split_labels(labels_arg);
    if (labels.empty()) {
        std::cerr << "no labels provided\n";
        return 1;
    }

    try {
        const ImageBuffer image = load_image(image_path);
        const int width = image.width;
        const int height = image.height;
        if (width <= 0 || height <= 0) {
            throw std::runtime_error("invalid image dimensions");
        }

        sam3::Sam3ImagePipeline pipeline(model_path, prefer_gpu);

        constexpr float kMaskThreshold = 0.5f;

        std::vector<LabelResult> results;
        results.reserve(labels.size());

        std::vector<std::vector<uint8_t>> per_label_masks;
        per_label_masks.reserve(labels.size());

        for (const std::string & label : labels) {
            const sam3::Sam3Prediction pred = pipeline.predict(image_path, label);

            LabelResult result;
            result.label = label;

            std::vector<uint8_t> merged(static_cast<size_t>(width) * static_cast<size_t>(height), 0);
            const size_t hw = merged.size();

            for (int32_t i = 0; i < pred.count; ++i) {
                const float * mask = pred.masks.data() + static_cast<size_t>(i) * hw;
                const float * box = pred.boxes_xyxy.data() + static_cast<size_t>(i) * 4;
                Detection det = analyze_mask(
                    mask,
                    width,
                    height,
                    kMaskThreshold,
                    pred.scores[static_cast<size_t>(i)],
                    box);
                result.detections.push_back(det);
                for (size_t p = 0; p < hw; ++p) {
                    if (mask[p] > kMaskThreshold) {
                        merged[p] = 255;
                    }
                }
            }

            std::cout << "label '" << label << "': " << result.detections.size() << " detections\n";
            results.push_back(std::move(result));
            per_label_masks.push_back(std::move(merged));
        }

        write_json(out_prefix + ".json", model_path, image_path, width, height, results);

        std::vector<uint8_t> overlay = image.data;

        for (size_t li = 0; li < results.size(); ++li) {
            const Color color = pick_color(static_cast<int>(li));
            const std::vector<uint8_t> & mask = per_label_masks[li];
            const size_t pixels = mask.size();
            for (size_t p = 0; p < pixels; ++p) {
                if (mask[p] == 0) {
                    continue;
                }
                const size_t base = p * 3;
                overlay[base + 0] = static_cast<uint8_t>((static_cast<int>(overlay[base + 0]) + static_cast<int>(color.r)) / 2);
                overlay[base + 1] = static_cast<uint8_t>((static_cast<int>(overlay[base + 1]) + static_cast<int>(color.g)) / 2);
                overlay[base + 2] = static_cast<uint8_t>((static_cast<int>(overlay[base + 2]) + static_cast<int>(color.b)) / 2);
            }
        }

        const std::string overlay_path = out_prefix + ".overlay.png";
        if (stbi_write_png(overlay_path.c_str(), width, height, 3, overlay.data(), width * 3) == 0) {
            throw std::runtime_error("failed to write overlay PNG: " + overlay_path);
        }

        for (size_t li = 0; li < results.size(); ++li) {
            const std::string mask_path = out_prefix + "." + sanitize_filename(results[li].label) + ".mask.png";
            if (stbi_write_png(mask_path.c_str(), width, height, 1, per_label_masks[li].data(), width) == 0) {
                throw std::runtime_error("failed to write label mask PNG: " + mask_path);
            }
        }

        std::cout << "json: " << out_prefix << ".json\n";
        std::cout << "overlay: " << out_prefix << ".overlay.png\n";
        for (const LabelResult & r : results) {
            std::cout << "mask " << r.label << ": " << out_prefix << "." << sanitize_filename(r.label) << ".mask.png\n";
        }
    } catch (const std::exception & e) {
        std::cerr << "error: " << e.what() << "\n";
        return 3;
    }

    return 0;
}