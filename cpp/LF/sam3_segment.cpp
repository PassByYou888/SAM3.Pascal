#include "sam3/pipeline.h"

#include "stb_image.h"

#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "stb_image_write.h"

#include <algorithm>
#include <array>
#include <cctype>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

    struct Detection {
        float score = 0.0f;
        float box[4] = { 0.0f, 0.0f, 0.0f, 0.0f };
        int mask_area = 0;
        int mask_bbox[4] = { 0, 0, 0, 0 };
        bool kept = false;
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

    ImageBuffer load_image(const std::string& path) {
        int w = 0;
        int h = 0;
        int c = 0;
        uint8_t* raw = stbi_load(path.c_str(), &w, &h, &c, 3);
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

    Color pick_color(int index) {
        static const Color palette[] = {
            {255, 0, 0}, {0, 180, 255}, {0, 220, 120}, {255, 180, 0},
            {180, 0, 255}, {0, 255, 255}, {255, 0, 255}, {255, 255, 0},
        };
        constexpr size_t n = sizeof(palette) / sizeof(palette[0]);
        return palette[static_cast<size_t>(index) % n];
    }

    void draw_point(std::vector<uint8_t>& data, int width, int height, int cx, int cy, Color color) {
        const int r = 6;
        for (int y = -r; y <= r; ++y) {
            for (int x = -r; x <= r; ++x) {
                if (x * x + y * y <= r * r) {
                    const int px = cx + x;
                    const int py = cy + y;
                    if (px >= 0 && px < width && py >= 0 && py < height) {
                        const size_t idx = (static_cast<size_t>(py) * width + px) * 3;
                        data[idx] = color.r;
                        data[idx + 1] = color.g;
                        data[idx + 2] = color.b;
                    }
                }
            }
        }
    }

    void draw_rect(std::vector<uint8_t>& data, int width, int height, int x1, int y1, int x2, int y2, Color color) {
        const int sx1 = std::min(x1, x2);
        const int sx2 = std::max(x1, x2);
        const int sy1 = std::min(y1, y2);
        const int sy2 = std::max(y1, y2);
        const int t = 3;
        for (int t_thick = 0; t_thick < t; ++t_thick) {
            for (int x = sx1; x <= sx2; ++x) {
                const int py1 = sy1 + t_thick;
                const int py2 = sy2 - t_thick;
                if (x >= 0 && x < width && py1 >= 0 && py1 < height) {
                    const size_t idx = (static_cast<size_t>(py1) * width + x) * 3;
                    data[idx] = color.r; data[idx + 1] = color.g; data[idx + 2] = color.b;
                }
                if (x >= 0 && x < width && py2 >= 0 && py2 < height) {
                    const size_t idx = (static_cast<size_t>(py2) * width + x) * 3;
                    data[idx] = color.r; data[idx + 1] = color.g; data[idx + 2] = color.b;
                }
            }
            for (int y = sy1; y <= sy2; ++y) {
                const int px1 = sx1 + t_thick;
                const int px2 = sx2 - t_thick;
                if (y >= 0 && y < height && px1 >= 0 && px1 < width) {
                    const size_t idx = (static_cast<size_t>(y) * width + px1) * 3;
                    data[idx] = color.r; data[idx + 1] = color.g; data[idx + 2] = color.b;
                }
                if (y >= 0 && y < height && px2 >= 0 && px2 < width) {
                    const size_t idx = (static_cast<size_t>(y) * width + px2) * 3;
                    data[idx] = color.r; data[idx + 1] = color.g; data[idx + 2] = color.b;
                }
            }
        }
    }

    Detection analyze_mask(
        const float* mask,
        int width,
        int height,
        float threshold,
        float score,
        const float* box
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

    void write_json_string(std::ostream& os, const std::string& s) {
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
        const std::string& path,
        const std::string& model_path,
        const std::string& image_path,
        int width,
        int height,
        const std::string& mode,
        const std::string& coords_input,
        float min_score,
        int total,
        int kept,
        const std::vector<Detection>& detections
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
        out << "  \"mode\": ";
        write_json_string(out, mode);
        out << ",\n";
        out << "  \"coords_input\": ";
        write_json_string(out, coords_input);
        out << ",\n";
        out << "  \"min_score\": " << min_score << ",\n";
        out << "  \"total_detections\": " << total << ",\n";
        out << "  \"kept_detections\": " << kept << ",\n";
        out << "  \"detections\": [\n";
        for (size_t i = 0; i < detections.size(); ++i) {
            const Detection& d = detections[i];
            out << "    {\n";
            out << "      \"score\": " << d.score << ",\n";
            out << "      \"box_xyxy\": [" << d.box[0] << ", " << d.box[1] << ", " << d.box[2] << ", " << d.box[3] << "],\n";
            out << "      \"mask_area\": " << d.mask_area << ",\n";
            out << "      \"mask_bbox\": [" << d.mask_bbox[0] << ", " << d.mask_bbox[1] << ", " << d.mask_bbox[2] << ", " << d.mask_bbox[3] << "],\n";
            out << "      \"kept\": " << (d.kept ? "true" : "false") << "\n";
            out << "    }";
            if (i + 1 < detections.size()) {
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

    std::vector<float> parse_points_px(const std::string& text) {
        std::vector<float> values;
        const char* p = text.c_str();
        while (*p != '\0') {
            const unsigned char ch = static_cast<unsigned char>(*p);
            if (std::isspace(ch) || *p == ',' || *p == ';') {
                ++p;
                continue;
            }
            char* end = nullptr;
            const float v = std::strtof(p, &end);
            if (end == p) {
                throw std::runtime_error(std::string("invalid point token near: ") + p);
            }
            values.push_back(v);
            p = end;
        }
        if (values.empty() || (values.size() % 2) != 0) {
            throw std::runtime_error("point mode requires one or more 'x,y' pairs");
        }
        return values;
    }

    std::array<float, 4> parse_box_px(const std::string& text) {
        std::vector<float> values;
        const char* p = text.c_str();
        while (*p != '\0') {
            const unsigned char ch = static_cast<unsigned char>(*p);
            if (std::isspace(ch) || *p == ',') {
                ++p;
                continue;
            }
            char* end = nullptr;
            const float v = std::strtof(p, &end);
            if (end == p) {
                throw std::runtime_error(std::string("invalid box token near: ") + p);
            }
            values.push_back(v);
            p = end;
        }
        if (values.size() != 4) {
            throw std::runtime_error("box mode requires exactly 4 floats: x1,y1,x2,y2");
        }
        if (values[0] > values[2]) {
            std::swap(values[0], values[2]);
        }
        if (values[1] > values[3]) {
            std::swap(values[1], values[3]);
        }
        return { values[0], values[1], values[2], values[3] };
    }

}

int main(int argc, char** argv) {
    if (argc < 6) {
        std::cerr << "usage: sam3-segment <model.gguf> <image> <mode> <coords> <output-prefix> [--cpu] [--min-score S]\n";
        std::cerr << "  mode:   point | box\n";
        std::cerr << "  coords: pixel coordinates\n";
        std::cerr << "          point: \"x1,y1;x2,y2;...\"   one or more positive points\n";
        std::cerr << "          box:   \"x1,y1,x2,y2\"        single box\n";
        std::cerr << "  --min-score: post-filter threshold, default 0.5\n";
        return 1;
    }

    const std::string model_path = argv[1];
    const std::string image_path = argv[2];
    const std::string mode = argv[3];
    const std::string coords_input = argv[4];
    const std::string out_prefix = argv[5];

    bool prefer_gpu = true;
    float min_score = 0.5f;
    for (int i = 6; i < argc; ++i) {
        const std::string arg = argv[i];
        if (arg == "--cpu") {
            prefer_gpu = false;
            continue;
        }
        if (arg == "--min-score" && i + 1 < argc) {
            min_score = std::stof(argv[++i]);
            continue;
        }
        std::cerr << "unknown argument: " << arg << "\n";
        return 1;
    }

    if (mode != "point" && mode != "box") {
        std::cerr << "mode must be 'point' or 'box', got: " << mode << "\n";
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

        sam3::Sam3Prediction pred;
        std::vector<uint8_t> overlay = image.data;
        const Color prompt_color = { 0, 255, 0 };

        if (mode == "point") {
            const std::vector<float> points_px = parse_points_px(coords_input);
            const int32_t count = static_cast<int32_t>(points_px.size() / 2);
            std::vector<float> points_norm(points_px.size());
            for (size_t i = 0; i < points_px.size(); i += 2) {
                points_norm[i] = points_px[i] / static_cast<float>(width);
                points_norm[i + 1] = points_px[i + 1] / static_cast<float>(height);
            }
            std::vector<int32_t> labels(static_cast<size_t>(count), 1);

            std::cout << "mode: point\n";
            for (int32_t i = 0; i < count; ++i) {
                const int px = static_cast<int>(points_px[static_cast<size_t>(i) * 2]);
                const int py = static_cast<int>(points_px[static_cast<size_t>(i) * 2 + 1]);
                std::cout << "  point[" << i << "] px=(" << px << ", " << py << ") norm=("
                    << points_norm[static_cast<size_t>(i) * 2] << ", "
                    << points_norm[static_cast<size_t>(i) * 2 + 1] << ")\n";
                draw_point(overlay, width, height, px, py, prompt_color);
            }

            pred = pipeline.predict_points(image_path, points_norm.data(), labels.data(), count);
        }
        else {
            const std::array<float, 4> box = parse_box_px(coords_input);
            std::cout << "mode: box\n";
            std::cout << "  box px=(" << box[0] << ", " << box[1] << ", " << box[2] << ", " << box[3] << ")\n";

            draw_rect(overlay, width, height, static_cast<int>(box[0]), static_cast<int>(box[1]), static_cast<int>(box[2]), static_cast<int>(box[3]), prompt_color);

            pred = pipeline.predict_box(image_path, box[0], box[1], box[2], box[3]);
        }

        constexpr float kMaskThreshold = 0.5f;
        const size_t hw = static_cast<size_t>(width) * static_cast<size_t>(height);

        std::vector<Detection> detections;
        detections.reserve(static_cast<size_t>(pred.count));
        std::vector<std::vector<uint8_t>> kept_masks;
        int kept = 0;

        for (int32_t i = 0; i < pred.count; ++i) {
            const float* mask = pred.masks.data() + static_cast<size_t>(i) * hw;
            const float* box = pred.boxes_xyxy.data() + static_cast<size_t>(i) * 4;
            Detection det = analyze_mask(
                mask,
                width,
                height,
                kMaskThreshold,
                pred.scores[static_cast<size_t>(i)],
                box);
            det.kept = det.score > min_score;
            if (det.kept) {
                ++kept;
                std::vector<uint8_t> binary(hw, 0);
                for (size_t p = 0; p < hw; ++p) {
                    if (mask[p] > kMaskThreshold) {
                        binary[p] = 255;
                    }
                }
                kept_masks.push_back(std::move(binary));
            }
            detections.push_back(det);
        }

        std::cout << "kept " << kept << " / total " << pred.count
            << " detections (min-score = " << min_score << ")\n";
        for (size_t i = 0; i < detections.size(); ++i) {
            const Detection& d = detections[i];
            std::cout << "  det[" << i << "]: score=" << d.score
                << " kept=" << (d.kept ? "true" : "false")
                << " mask_area=" << d.mask_area << "\n";
        }

        write_json(
            out_prefix + ".json",
            model_path,
            image_path,
            width,
            height,
            mode,
            coords_input,
            min_score,
            pred.count,
            kept,
            detections);

        int kept_idx = 0;
        for (const Detection& d : detections) {
            if (!d.kept) {
                continue;
            }
            const Color color = pick_color(kept_idx);
            const std::vector<uint8_t>& mask = kept_masks[static_cast<size_t>(kept_idx)];
            for (size_t p = 0; p < hw; ++p) {
                if (mask[p] == 0) {
                    continue;
                }
                const size_t base = p * 3;
                overlay[base + 0] = static_cast<uint8_t>((static_cast<int>(overlay[base + 0]) + static_cast<int>(color.r)) / 2);
                overlay[base + 1] = static_cast<uint8_t>((static_cast<int>(overlay[base + 1]) + static_cast<int>(color.g)) / 2);
                overlay[base + 2] = static_cast<uint8_t>((static_cast<int>(overlay[base + 2]) + static_cast<int>(color.b)) / 2);
            }
            ++kept_idx;
        }

        const std::string overlay_path = out_prefix + ".overlay.png";
        if (stbi_write_png(overlay_path.c_str(), width, height, 3, overlay.data(), width * 3) == 0) {
            throw std::runtime_error("failed to write overlay PNG: " + overlay_path);
        }

        for (size_t i = 0; i < kept_masks.size(); ++i) {
            const std::string mask_path = out_prefix + ".det_" + std::to_string(i) + ".mask.png";
            if (stbi_write_png(mask_path.c_str(), width, height, 1, kept_masks[i].data(), width) == 0) {
                throw std::runtime_error("failed to write detection mask PNG: " + mask_path);
            }
        }

        std::cout << "json: " << out_prefix << ".json\n";
        std::cout << "overlay: " << out_prefix << ".overlay.png\n";
        for (size_t i = 0; i < kept_masks.size(); ++i) {
            std::cout << "mask[" << i << "]: " << out_prefix << ".det_" << i << ".mask.png\n";
        }
    }
    catch (const std::exception& e) {
        std::cerr << "error: " << e.what() << "\n";
        return 3;
    }

    return 0;
}