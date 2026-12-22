#pragma once

#include "LingoFuse.hpp"
#include "LingoFuse.h"

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <stdexcept>
#include <string>
#include <vector>

namespace lf {

    struct P2PUID {
        uint8_t b[32] = { 0 };

        bool is_null() const {
            for (int i = 0; i < 32; ++i) if (b[i] != 0) return false;
            return true;
        }

        std::string hex() const {
            static const char* H = "0123456789abcdef";
            std::string s(64, '0');
            for (int i = 0; i < 32; ++i) {
                s[2 * i] = H[(b[i] >> 4) & 0x0F];
                s[2 * i + 1] = H[b[i] & 0x0F];
            }
            return s;
        }
    };

    static_assert(sizeof(P2PUID) == 32, "P2PUID must be 32 bytes");
    static_assert(sizeof(TP2P_UID) == 32, "TP2P_UID must be 32 bytes (LingoFuse.h)");

    class DataHandle {
    public:
        DataHandle() = default;
        ~DataHandle() { if (owned_ && hnd_) LF_FreeData(hnd_); }

        DataHandle(DataHandle&& o) noexcept : hnd_(o.hnd_), owned_(o.owned_) {
            o.hnd_ = nullptr; o.owned_ = false;
        }

        DataHandle& operator=(DataHandle&& o) noexcept {
            if (this != &o) {
                if (owned_ && hnd_) LF_FreeData(hnd_);
                hnd_ = o.hnd_;
                owned_ = o.owned_;
                o.hnd_ = nullptr; o.owned_ = false;
            }
            return *this;
        }

        DataHandle(const DataHandle&) = delete;
        DataHandle& operator=(const DataHandle&) = delete;

        static DataHandle create(const std::string& api_name) {
            void* h = LF_CreateData(api_name.c_str());
            if (!h) throw std::runtime_error("LF_CreateData returned null for api: " + api_name);
            return wrap(h, true);
        }

        static DataHandle wrap(void* raw, bool owned) {
            DataHandle d;
            d.hnd_ = raw;
            d.owned_ = owned;
            return d;
        }

        static DataHandle from_call(void* raw) {
            return wrap(raw, true);
        }

        void* raw()   const { return hnd_; }
        bool    owned() const { return owned_; }
        explicit operator bool() const { return hnd_ != nullptr; }

        uint64_t size() const {
            return hnd_ ? static_cast<uint64_t>(LF_GetSize(hnd_)) : 0;
        }

        std::vector<uint8_t> read_bytes() const {
            if (!hnd_) return {};
            LF_SetPos(hnd_, 0);
            const int64_t n = LF_GetSize(hnd_);
            if (n <= 0) return {};
            const void* p = LF_GetBuffer(hnd_);
            if (!p) throw std::runtime_error("LF_GetBuffer returned null while size > 0");
            std::vector<uint8_t> out(static_cast<size_t>(n));
            std::memcpy(out.data(), p, static_cast<size_t>(n));
            return out;
        }

        void write_bytes(const void* data, size_t len) {
            if (!hnd_) return;
            LF_SetPos(hnd_, 0);
            LF_SetSize(hnd_, 0);
            LF_SetSize(hnd_, static_cast<int64_t>(len));
            void* p = LF_GetBuffer(hnd_);
            if (!p && len > 0) throw std::runtime_error("LF_GetBuffer returned null after SetSize");
            if (len > 0) std::memcpy(p, data, len);
            LF_SetPos(hnd_, 0);
        }

    private:
        void* hnd_ = nullptr;
        bool  owned_ = false;
    };

    inline P2PUID get_p2p_uid(void* input_hnd) {
        P2PUID out;
        if (!input_hnd) return out;
        const TP2P_UID* p = LF_Get_P2P_UID(input_hnd);
        if (p) std::memcpy(out.b, p->bytes, 32);
        return out;
    }

    inline std::string get_p2p_name(void* input_hnd) {
        if (!input_hnd) return {};
        const char* p = LF_Get_P2P_Name(input_hnd);
        return p ? std::string(p) : std::string{};
    }

    inline DataHandle call(const char* app_name, const DataHandle& input, uint64_t timeout_ms) {
        void* raw = LF_Call(app_name, input.raw(), timeout_ms);
        return DataHandle::from_call(raw);
    }

    inline void uid_notify(const P2PUID& uid, void* input) {
        TP2P_UID tp{};
        std::memcpy(tp.bytes, uid.b, 32);
        LF_UID_Notify(tp, input);
    }

    namespace proto {

        constexpr uint32_t kMagicSegment = 0x53414753u;
        constexpr uint32_t kMagicTextSegment = 0x53414754u;
        constexpr uint32_t kMagicNotify = 0x53414E50u;

        constexpr const char* kNotifyApiName = "sam3_notify_from_service";

        struct SegmentRequest {
            uint64_t             task_id = 0;
            uint8_t              mode = 0;
            std::string          coords;
            std::vector<uint8_t> image;
        };

        struct TextSegmentRequest {
            uint64_t             task_id = 0;
            std::string          prompt;
            std::vector<uint8_t> image;
        };

        struct NotifyPayload {
            uint64_t             task_id = 0;
            std::string          name;
            std::vector<uint8_t> data;
        };

        struct DetectionSummary {
            float   score = 0.0f;
            float   box_xyxy[4] = { 0,0,0,0 };
            int64_t mask_area = 0;
            int64_t mask_bbox[4] = { 0,0,0,0 };
            int32_t mask_index = 0;
        };

        class ByteReader {
        public:
            explicit ByteReader(const std::vector<uint8_t>& b) : b_(b) {}

            uint8_t u8() {
                check(1);
                return b_[p_++];
            }

            uint32_t u32() {
                check(4);
                uint32_t v = 0;
                for (int i = 0; i < 4; ++i) v |= static_cast<uint32_t>(b_[p_++]) << (8 * i);
                return v;
            }

            uint64_t u64() {
                check(8);
                uint64_t v = 0;
                for (int i = 0; i < 8; ++i) v |= static_cast<uint64_t>(b_[p_++]) << (8 * i);
                return v;
            }

            void read(size_t n, void* out) {
                check(n);
                std::memcpy(out, &b_[p_], n);
                p_ += n;
            }

            void skip(size_t n) {
                check(n);
                p_ += n;
            }

            bool   at_end()    const { return p_ == b_.size(); }
            size_t remaining() const { return b_.size() - p_; }

        private:
            void check(size_t n) const {
                if (p_ + n > b_.size())
                    throw std::runtime_error("proto: truncated payload");
            }
            const std::vector<uint8_t>& b_;
            size_t p_ = 0;
        };

        inline void append_u32(std::vector<uint8_t>& v, uint32_t x) {
            for (int i = 0; i < 4; ++i) v.push_back(static_cast<uint8_t>((x >> (8 * i)) & 0xFF));
        }

        inline void append_u64(std::vector<uint8_t>& v, uint64_t x) {
            for (int i = 0; i < 8; ++i) v.push_back(static_cast<uint8_t>((x >> (8 * i)) & 0xFF));
        }

        inline void append_bytes(std::vector<uint8_t>& v, const void* p, size_t n) {
            if (n == 0) return;
            const uint8_t* b = static_cast<const uint8_t*>(p);
            v.insert(v.end(), b, b + n);
        }

        inline void append_str(std::vector<uint8_t>& v, const std::string& s) {
            append_u32(v, static_cast<uint32_t>(s.size()));
            append_bytes(v, s.data(), s.size());
        }

        inline SegmentRequest parse_segment(const std::vector<uint8_t>& buf) {
            ByteReader r(buf);
            if (r.u32() != kMagicSegment) throw std::runtime_error("proto: bad magic (segment)");
            SegmentRequest req;
            req.task_id = r.u64();
            req.mode = r.u8();
            r.skip(3);
            uint32_t clen = r.u32();
            if (r.remaining() < clen) throw std::runtime_error("proto: truncated coords");
            req.coords.resize(clen);
            if (clen) r.read(clen, req.coords.data());
            uint32_t ilen = r.u32();
            if (r.remaining() < ilen) throw std::runtime_error("proto: truncated image");
            req.image.resize(ilen);
            if (ilen) r.read(ilen, req.image.data());
            if (!r.at_end()) throw std::runtime_error("proto: trailing bytes after segment payload");
            return req;
        }

        // Convenience overload for callers that already hold the raw bytes.
        inline SegmentRequest parse_segment(const DataHandle& in) {
            return parse_segment(in.read_bytes());
        }

        inline TextSegmentRequest parse_text_segment(const std::vector<uint8_t>& buf) {
            ByteReader r(buf);
            if (r.u32() != kMagicTextSegment) throw std::runtime_error("proto: bad magic (text_segment)");
            TextSegmentRequest req;
            req.task_id = r.u64();
            uint32_t plen = r.u32();
            if (r.remaining() < plen) throw std::runtime_error("proto: truncated prompt");
            req.prompt.resize(plen);
            if (plen) r.read(plen, req.prompt.data());
            uint32_t ilen = r.u32();
            if (r.remaining() < ilen) throw std::runtime_error("proto: truncated image");
            req.image.resize(ilen);
            if (ilen) r.read(ilen, req.image.data());
            if (!r.at_end()) throw std::runtime_error("proto: trailing bytes after text_segment payload");
            return req;
        }

        // Convenience overload for callers that already hold the raw bytes.
        inline TextSegmentRequest parse_text_segment(const DataHandle& in) {
            return parse_text_segment(in.read_bytes());
        }

        inline NotifyPayload parse_notify(const DataHandle& in) {
            auto buf = in.read_bytes();
            ByteReader r(buf);
            if (r.u32() != kMagicNotify) throw std::runtime_error("proto: bad magic (notify)");
            NotifyPayload out;
            out.task_id = r.u64();
            uint32_t nlen = r.u32();
            if (r.remaining() < nlen) throw std::runtime_error("proto: truncated notify name");
            out.name.resize(nlen);
            if (nlen) r.read(nlen, out.name.data());
            uint32_t dlen = r.u32();
            if (r.remaining() < dlen) throw std::runtime_error("proto: truncated notify data");
            out.data.resize(dlen);
            if (dlen) r.read(dlen, out.data.data());
            if (!r.at_end()) throw std::runtime_error("proto: trailing bytes after notify payload");
            return out;
        }

        inline DataHandle build_notify(uint64_t task_id, const std::string& name,
            const void* data, size_t len) {
            std::vector<uint8_t> payload;
            payload.reserve(4 + 8 + 4 + name.size() + 4 + len);
            append_u32(payload, kMagicNotify);
            append_u64(payload, task_id);
            append_str(payload, name);
            append_u32(payload, static_cast<uint32_t>(len));
            append_bytes(payload, data, len);

            DataHandle h = DataHandle::create(kNotifyApiName);
            h.write_bytes(payload.data(), payload.size());
            return h;
        }

        inline DataHandle build_segment_input(uint64_t task_id, uint8_t mode,
            const std::string& coords,
            const void* image_bytes, size_t image_size) {
            std::vector<uint8_t> payload;
            payload.reserve(4 + 8 + 1 + 3 + 4 + coords.size() + 4 + image_size);
            append_u32(payload, kMagicSegment);
            append_u64(payload, task_id);
            payload.push_back(mode);
            payload.push_back(0);
            payload.push_back(0);
            payload.push_back(0);
            append_str(payload, coords);
            append_u32(payload, static_cast<uint32_t>(image_size));
            append_bytes(payload, image_bytes, image_size);

            DataHandle h = DataHandle::create("sam3_segment");
            h.write_bytes(payload.data(), payload.size());
            return h;
        }

        inline DataHandle build_text_segment_input(uint64_t task_id,
            const std::string& prompt,
            const void* image_bytes, size_t image_size) {
            std::vector<uint8_t> payload;
            payload.reserve(4 + 8 + 4 + prompt.size() + 4 + image_size);
            append_u32(payload, kMagicTextSegment);
            append_u64(payload, task_id);
            append_str(payload, prompt);
            append_u32(payload, static_cast<uint32_t>(image_size));
            append_bytes(payload, image_bytes, image_size);

            DataHandle h = DataHandle::create("sam3_text_segment");
            h.write_bytes(payload.data(), payload.size());
            return h;
        }

        inline std::string json_escape(const std::string& s) {
            std::string out;
            out.reserve(s.size() + 8);
            char b[8];
            for (unsigned char c : s) {
                switch (c) {
                case '"':  out += "\\\""; break;
                case '\\': out += "\\\\"; break;
                case '\n': out += "\\n";  break;
                case '\r': out += "\\r";  break;
                case '\t': out += "\\t";  break;
                case '\b': out += "\\b";  break;
                case '\f': out += "\\f";  break;
                default:
                    if (c < 0x20) {
                        std::snprintf(b, sizeof(b), "\\u%04x", static_cast<unsigned>(c));
                        out += b;
                    }
                    else {
                        out += static_cast<char>(c);
                    }
                }
            }
            return out;
        }

        inline std::string encode_error(uint64_t task_id, const std::string& msg) {
            return "{\"ok\":false,\"task_id\":" + std::to_string(task_id)
                + ",\"error\":\"" + json_escape(msg) + "\"}";
        }

        inline std::string encode_ok(uint64_t task_id, int width, int height,
            const std::vector<DetectionSummary>& dets,
            int notify_attempted) {
            std::string s = "{\"ok\":true,\"task_id\":" + std::to_string(task_id)
                + ",\"width\":" + std::to_string(width)
                + ",\"height\":" + std::to_string(height)
                + ",\"detections\":[";
            char fb[256];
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
            s += "],\"notify_attempted\":" + std::to_string(notify_attempted) + "}";
            return s;
        }

    }  // namespace proto
}  // namespace lf
