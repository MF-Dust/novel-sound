#ifndef RUNNER_WIC_HEIC_DECODER_H_
#define RUNNER_WIC_HEIC_DECODER_H_

#include <cstddef>
#include <cstdint>
#include <vector>

// Decodes HEVC-coded HEIF (.heic) stills through the Windows Imaging Component
// and re-encodes the result as PNG.
namespace wic_heic {

enum class Status {
  kOk = 0,
  kInvalidArguments,
  kUnsupported,
  kDecodeFailed,
  kTooLarge,
};

constexpr uint64_t kMaxPixels = 2048ull * 4096ull;
constexpr uint32_t kMaxSidePixels = 16384u;
constexpr uint64_t kMaxSourcePixels = 64ull * 1024ull * 1024ull;
constexpr size_t kMaxEncodedBytes = 24u * 1024u * 1024u;
constexpr size_t kMaxPngBytes = 64u * 1024u * 1024u;

Status EncodeFirstFramePng(const uint8_t* data, size_t size,
                           uint32_t max_width, uint32_t max_height,
                           std::vector<uint8_t>* png);

bool LooksLikeHeif(const uint8_t* data, size_t size);

}  // namespace wic_heic

#endif  // RUNNER_WIC_HEIC_DECODER_H_
