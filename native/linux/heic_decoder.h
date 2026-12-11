#pragma once

#include <cstddef>
#include <cstdint>
#include <memory>
#include <vector>

#include <flutter_linux/flutter_linux.h>

namespace fqapp {

enum class HeicStatus {
  kOk = 0,
  kInvalidArguments,
  kUnsupported,
  kDecodeFailed,
  kTooLarge,
};

constexpr uint64_t kHeicMaxPixels = 2048ull * 4096ull;
constexpr uint32_t kHeicMaxSidePixels = 16384u;
constexpr uint64_t kHeicMaxSourcePixels = 64ull * 1024ull * 1024ull;
constexpr size_t kHeicMaxEncodedBytes = 24u * 1024u * 1024u;
constexpr size_t kHeicMaxPngBytes = 64u * 1024u * 1024u;

/// True when [data] starts with an ISO BMFF `ftyp` box carrying an HEVC HEIF
/// brand (rejects AVIF, MP4 video, and unrelated payloads).
bool LooksLikeHeif(const uint8_t* data, size_t size);

/// Decodes the first frame of an HEVC-coded HEIF payload using FFmpeg and
/// encodes it as PNG (scaled down proportionally to fit max_width x max_height).
HeicStatus DecodeHeifToPng(const uint8_t* data, size_t size,
                           uint32_t max_width, uint32_t max_height,
                           std::vector<uint8_t>* png);

/// Asynchronous `fqapp/heic_images` handler backed by a bounded worker pool.
class HeicDecoder {
 public:
  virtual ~HeicDecoder() = default;
  virtual void call(FlMethodCall* call) = 0;
};

std::unique_ptr<HeicDecoder> make_heic_decoder();

}  // namespace fqapp
