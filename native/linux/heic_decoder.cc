#include "heic_decoder.h"

#include "common.h"

#include <algorithm>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstring>
#include <deque>
#include <gdk-pixbuf/gdk-pixbuf.h>
#include <mutex>
#include <thread>
#include <vector>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/error.h>
#include <libavutil/imgutils.h>
#include <libavutil/mem.h>
#include <libavutil/pixfmt.h>
#include <libswscale/swscale.h>
}

namespace fqapp {
namespace {

constexpr size_t kMaxQueuedJobs = 128;
constexpr size_t kQueuedByteLimit = 2 * kHeicMaxEncodedBytes;
constexpr size_t kAvioBufferSize = 32 * 1024;
constexpr size_t kWorkerCount = 2;

bool BrandEquals(const uint8_t* p, const char* brand) {
  return std::memcmp(p, brand, 4) == 0;
}

uint32_t ReadBigEndian32(const uint8_t* p) {
  return (static_cast<uint32_t>(p[0]) << 24) |
         (static_cast<uint32_t>(p[1]) << 16) |
         (static_cast<uint32_t>(p[2]) << 8) | static_cast<uint32_t>(p[3]);
}

bool IsHevcHeifBrand(const uint8_t* brand) {
  return BrandEquals(brand, "heic") || BrandEquals(brand, "heix") ||
         BrandEquals(brand, "heim") || BrandEquals(brand, "heis") ||
         BrandEquals(brand, "hevc") || BrandEquals(brand, "hevx") ||
         BrandEquals(brand, "hevm") || BrandEquals(brand, "hevs");
}

bool IsAvifBrand(const uint8_t* brand) {
  return BrandEquals(brand, "avif") || BrandEquals(brand, "avis");
}

bool IsGenericHeifBrand(const uint8_t* brand) {
  return BrandEquals(brand, "mif1") || BrandEquals(brand, "mif2") ||
         BrandEquals(brand, "msf1");
}

uint32_t FitDimension(uint32_t max_dimension, uint32_t fallback) {
  const uint32_t requested = max_dimension == 0 ? fallback : max_dimension;
  return std::min(requested, kHeicMaxSidePixels);
}

struct MemoryReader {
  const uint8_t* data;
  size_t size;
  size_t pos;
};

int ReadMemoryPacket(void* opaque, uint8_t* buf, int buf_size) {
  auto* reader = static_cast<MemoryReader*>(opaque);
  if (!reader || buf_size <= 0) return AVERROR_EOF;
  if (reader->pos >= reader->size) return AVERROR_EOF;
  const size_t remaining = reader->size - reader->pos;
  const size_t to_read =
      std::min(remaining, static_cast<size_t>(buf_size));
  std::memcpy(buf, reader->data + reader->pos, to_read);
  reader->pos += to_read;
  return static_cast<int>(to_read);
}

int64_t SeekMemoryPacket(void* opaque, int64_t offset, int whence) {
  auto* reader = static_cast<MemoryReader*>(opaque);
  if (!reader) return AVERROR(EINVAL);
  if (whence == AVSEEK_SIZE) {
    return static_cast<int64_t>(reader->size);
  }
  int64_t base = 0;
  switch (whence & ~AVSEEK_FORCE) {
    case SEEK_SET:
      base = 0;
      break;
    case SEEK_CUR:
      base = static_cast<int64_t>(reader->pos);
      break;
    case SEEK_END:
      base = static_cast<int64_t>(reader->size);
      break;
    default:
      return AVERROR(EINVAL);
  }
  if (offset > 0 && base > INT64_MAX - offset) return AVERROR(EINVAL);
  if (offset < 0 && base < -offset) return AVERROR(EINVAL);
  const int64_t next = base + offset;
  if (next < 0 || static_cast<uint64_t>(next) > reader->size) {
    return AVERROR(EINVAL);
  }
  reader->pos = static_cast<size_t>(next);
  return next;
}

/// Maps deprecated full-range YUVJ* formats to standard formats plus range so
/// sws_getContext avoids deprecation warnings on newer FFmpeg.
AVPixelFormat NormalizePixelFormat(AVPixelFormat fmt, int* color_range) {
  switch (fmt) {
    case AV_PIX_FMT_YUVJ420P:
      *color_range = AVCOL_RANGE_JPEG;
      return AV_PIX_FMT_YUV420P;
    case AV_PIX_FMT_YUVJ422P:
      *color_range = AVCOL_RANGE_JPEG;
      return AV_PIX_FMT_YUV422P;
    case AV_PIX_FMT_YUVJ444P:
      *color_range = AVCOL_RANGE_JPEG;
      return AV_PIX_FMT_YUV444P;
    case AV_PIX_FMT_YUVJ440P:
      *color_range = AVCOL_RANGE_JPEG;
      return AV_PIX_FMT_YUV440P;
    default:
      return fmt;
  }
}

struct AvioDeleter {
  void operator()(AVIOContext* ctx) const {
    if (ctx) {
      av_freep(&ctx->buffer);
      avio_context_free(&ctx);
    }
  }
};

struct AvFormatCloser {
  void operator()(AVFormatContext* ctx) const {
    if (ctx) avformat_close_input(&ctx);
  }
};

struct AvCodecDeleter {
  void operator()(AVCodecContext* ctx) const {
    if (ctx) avcodec_free_context(&ctx);
  }
};

struct AvFrameDeleter {
  void operator()(AVFrame* frame) const {
    if (frame) av_frame_free(&frame);
  }
};

struct AvPacketDeleter {
  void operator()(AVPacket* pkt) const {
    if (pkt) av_packet_free(&pkt);
  }
};

struct SwsDeleter {
  void operator()(SwsContext* ctx) const {
    if (ctx) sws_freeContext(ctx);
  }
};

const char* CodeFor(HeicStatus status) {
  switch (status) {
    case HeicStatus::kOk:
      return "ok";
    case HeicStatus::kInvalidArguments:
      return "invalid_image";
    case HeicStatus::kUnsupported:
      return "unsupported_image";
    case HeicStatus::kDecodeFailed:
      return "decode_failed";
    case HeicStatus::kTooLarge:
      return "image_too_large";
  }
  return "decode_failed";
}

const char* MessageFor(HeicStatus status) {
  switch (status) {
    case HeicStatus::kOk:
      return "";
    case HeicStatus::kInvalidArguments:
      return "图片数据无效";
    case HeicStatus::kUnsupported:
      return "系统缺少 HEVC/HEIF 解码支持，无法解码该图片";
    case HeicStatus::kDecodeFailed:
      return "图片解码失败";
    case HeicStatus::kTooLarge:
      return "图片尺寸超出限制";
  }
  return "图片解码失败";
}

uint32_t ReadDimensionArg(FlValue* args, const char* key) {
  FlValue* v = field(args, key);
  if (!v || fl_value_get_type(v) != FL_VALUE_TYPE_INT) return 0;
  const int64_t raw = fl_value_get_int(v);
  if (raw <= 0) return 0;
  if (raw > static_cast<int64_t>(kHeicMaxSidePixels)) {
    return kHeicMaxSidePixels;
  }
  return static_cast<uint32_t>(raw);
}

struct Job {
  FlMethodCall* method_call = nullptr;
  std::vector<uint8_t> payload;
  uint32_t max_width = 0;
  uint32_t max_height = 0;
};

class LinuxHeicDecoder final : public HeicDecoder {
 public:
  LinuxHeicDecoder() {
    for (size_t i = 0; i < kWorkerCount; ++i) {
      workers_.emplace_back([this]() { WorkerLoop(); });
    }
  }

  ~LinuxHeicDecoder() override {
    std::deque<std::shared_ptr<Job>> dropped;
    {
      std::lock_guard<std::mutex> lock(mu_);
      *alive_ = false;
      stopping_ = true;
      dropped.swap(jobs_);
      queued_bytes_ = 0;
    }
    cv_.notify_all();
    for (auto& t : workers_) {
      if (t.joinable()) t.join();
    }
    // Note: ~HeicDecoder runs during fqapp_linux_bridge_free on the GTK main
    // thread while the Flutter channel is still alive. Reject queued jobs
    // cleanly before clearing the handler.
    for (const auto& job : dropped) {
      if (job->method_call) {
        fail(job->method_call, "cancelled", "窗口已关闭");
        g_object_unref(job->method_call);
        job->method_call = nullptr;
      }
    }
  }

  void call(FlMethodCall* call) override {
    if (std::string(fl_method_call_get_name(call)) != "decode") {
      fl_method_call_respond_not_implemented(call, nullptr);
      return;
    }
    FlValue* args = fl_method_call_get_args(call);
    FlValue* bytes_val = field(args, "bytes");
    if (!bytes_val || fl_value_get_type(bytes_val) != FL_VALUE_TYPE_UINT8_LIST) {
      fail(call, "invalid_arguments", "缺少图片数据");
      return;
    }
    const size_t len = fl_value_get_length(bytes_val);
    const uint8_t* ptr = fl_value_get_uint8_list(bytes_val);
    if (!ptr || len == 0) {
      fail(call, "invalid_arguments", "缺少图片数据");
      return;
    }
    if (len > kHeicMaxEncodedBytes) {
      fail(call, "image_too_large", "图片尺寸超出限制");
      return;
    }
    if (!LooksLikeHeif(ptr, len)) {
      fail(call, "unsupported_image", MessageFor(HeicStatus::kUnsupported));
      return;
    }

    auto job = std::make_shared<Job>();
    job->max_width = ReadDimensionArg(args, "maxWidth");
    job->max_height = ReadDimensionArg(args, "maxHeight");
    job->payload.assign(ptr, ptr + len);
    job->method_call = FL_METHOD_CALL(g_object_ref(call));

    {
      std::lock_guard<std::mutex> lock(mu_);
      if (stopping_) {
        g_object_unref(job->method_call);
        fail(call, "cancelled", "窗口已关闭");
        return;
      }
      if (jobs_.size() >= kMaxQueuedJobs ||
          len > kQueuedByteLimit - queued_bytes_) {
        g_object_unref(job->method_call);
        fail(call, "busy", "图片解码排队中，请稍后再试");
        return;
      }
      queued_bytes_ += len;
      jobs_.push_back(std::move(job));
    }
    cv_.notify_one();
  }

 private:
  void WorkerLoop() {
    for (;;) {
      std::shared_ptr<Job> job;
      {
        std::unique_lock<std::mutex> lock(mu_);
        cv_.wait(lock, [this]() { return stopping_ || !jobs_.empty(); });
        if (stopping_) return;
        job = std::move(jobs_.front());
        jobs_.pop_front();
        queued_bytes_ -= job->payload.size();
      }

      std::vector<uint8_t> png;
      const HeicStatus status = DecodeHeifToPng(
          job->payload.data(), job->payload.size(), job->max_width,
          job->max_height, &png);
      std::vector<uint8_t>().swap(job->payload);

      auto alive = alive_;
      FlMethodCall* method_call = job->method_call;
      job->method_call = nullptr;
      main_task([alive, method_call, status, png = std::move(png)]() mutable {
        if (*alive) {
          if (status == HeicStatus::kOk) {
            g_autoptr(FlValue) map = fl_value_new_map();
            put(map, "png", fl_value_new_uint8_list(png.data(), png.size()));
            reply(method_call, map);
          } else {
            fail(method_call, CodeFor(status), MessageFor(status));
          }
        }
        g_object_unref(method_call);
      });
    }
  }

  std::shared_ptr<bool> alive_ = std::make_shared<bool>(true);
  std::mutex mu_;
  std::condition_variable cv_;
  std::deque<std::shared_ptr<Job>> jobs_;
  size_t queued_bytes_ = 0;
  bool stopping_ = false;
  std::vector<std::thread> workers_;
};

}  // namespace

bool LooksLikeHeif(const uint8_t* data, size_t size) {
  if (data == nullptr || size < 16) return false;
  if (!BrandEquals(data + 4, "ftyp")) return false;

  const uint32_t box_size = ReadBigEndian32(data);
  if (box_size < 16 || box_size > size) return false;
  const size_t end = box_size;

  if (IsAvifBrand(data + 8)) return false;
  if (IsHevcHeifBrand(data + 8)) return true;
  if (!IsGenericHeifBrand(data + 8)) return false;

  for (size_t offset = 16; offset + 4 <= end; offset += 4) {
    if (IsHevcHeifBrand(data + offset)) return true;
  }
  return false;
}

HeicStatus DecodeHeifToPng(const uint8_t* data, size_t size,
                           uint32_t max_width, uint32_t max_height,
                           std::vector<uint8_t>* png) {
  if (data == nullptr || png == nullptr || size < 16) {
    return HeicStatus::kInvalidArguments;
  }
  if (size > kHeicMaxEncodedBytes) return HeicStatus::kTooLarge;
  if (!LooksLikeHeif(data, size)) return HeicStatus::kUnsupported;

  MemoryReader reader{data, size, 0};
  auto* avio_buf = static_cast<uint8_t*>(av_malloc(kAvioBufferSize));
  if (!avio_buf) return HeicStatus::kDecodeFailed;

  std::unique_ptr<AVIOContext, AvioDeleter> avio_ctx(avio_alloc_context(
      avio_buf, static_cast<int>(kAvioBufferSize), 0, &reader,
      &ReadMemoryPacket, nullptr, &SeekMemoryPacket));
  if (!avio_ctx) {
    av_free(avio_buf);
    return HeicStatus::kDecodeFailed;
  }

  AVFormatContext* raw_fmt = avformat_alloc_context();
  if (!raw_fmt) return HeicStatus::kDecodeFailed;
  raw_fmt->pb = avio_ctx.get();
  raw_fmt->flags |= AVFMT_FLAG_CUSTOM_IO;

  if (avformat_open_input(&raw_fmt, "", nullptr, nullptr) < 0) {
    // avformat_open_input frees raw_fmt on failure.
    return HeicStatus::kDecodeFailed;
  }
  std::unique_ptr<AVFormatContext, AvFormatCloser> fmt_ctx(raw_fmt);

  if (avformat_find_stream_info(fmt_ctx.get(), nullptr) < 0) {
    return HeicStatus::kDecodeFailed;
  }

  const AVCodec* decoder = nullptr;
  const int stream_index = av_find_best_stream(
      fmt_ctx.get(), AVMEDIA_TYPE_VIDEO, -1, -1, &decoder, 0);
  if (stream_index < 0) {
    return HeicStatus::kUnsupported;
  }
  if (!decoder) {
    decoder = avcodec_find_decoder(
        fmt_ctx->streams[stream_index]->codecpar->codec_id);
  }
  if (!decoder) {
    return HeicStatus::kUnsupported;
  }

  std::unique_ptr<AVCodecContext, AvCodecDeleter> codec_ctx(
      avcodec_alloc_context3(decoder));
  if (!codec_ctx) return HeicStatus::kDecodeFailed;
  if (avcodec_parameters_to_context(
          codec_ctx.get(), fmt_ctx->streams[stream_index]->codecpar) < 0) {
    return HeicStatus::kDecodeFailed;
  }
  if (avcodec_open2(codec_ctx.get(), decoder, nullptr) < 0) {
    return HeicStatus::kUnsupported;
  }

  std::unique_ptr<AVPacket, AvPacketDeleter> pkt(av_packet_alloc());
  std::unique_ptr<AVFrame, AvFrameDeleter> frame(av_frame_alloc());
  if (!pkt || !frame) return HeicStatus::kDecodeFailed;

  bool got_frame = false;
  while (av_read_frame(fmt_ctx.get(), pkt.get()) >= 0) {
    if (pkt->stream_index == stream_index) {
      if (avcodec_send_packet(codec_ctx.get(), pkt.get()) >= 0) {
        const int r = avcodec_receive_frame(codec_ctx.get(), frame.get());
        if (r >= 0) {
          got_frame = true;
          av_packet_unref(pkt.get());
          break;
        }
      }
    }
    av_packet_unref(pkt.get());
  }
  if (!got_frame) {
    if (avcodec_send_packet(codec_ctx.get(), nullptr) >= 0) {
      if (avcodec_receive_frame(codec_ctx.get(), frame.get()) >= 0) {
        got_frame = true;
      }
    }
  }
  if (!got_frame || frame->width <= 0 || frame->height <= 0) {
    return HeicStatus::kDecodeFailed;
  }

  const uint32_t source_width = static_cast<uint32_t>(frame->width);
  const uint32_t source_height = static_cast<uint32_t>(frame->height);
  if (static_cast<uint64_t>(source_width) * source_height >
      kHeicMaxSourcePixels) {
    return HeicStatus::kTooLarge;
  }

  const uint32_t limit_width = FitDimension(max_width, 2048u);
  const uint32_t limit_height = FitDimension(max_height, 4096u);

  double scale = 1.0;
  if (source_width > limit_width) {
    scale = std::min(scale, static_cast<double>(limit_width) / source_width);
  }
  if (source_height > limit_height) {
    scale = std::min(scale, static_cast<double>(limit_height) / source_height);
  }
  const double pixels = static_cast<double>(source_width) * source_height;
  if (pixels * scale * scale > static_cast<double>(kHeicMaxPixels)) {
    scale = std::sqrt(static_cast<double>(kHeicMaxPixels) / pixels);
  }
  uint32_t width = static_cast<uint32_t>(
      std::max(1.0, static_cast<double>(source_width) * scale));
  uint32_t height = static_cast<uint32_t>(
      std::max(1.0, static_cast<double>(source_height) * scale));
  if (static_cast<uint64_t>(width) * height > kHeicMaxPixels) {
    if (width >= height) {
      width = static_cast<uint32_t>(kHeicMaxPixels / height);
    } else {
      height = static_cast<uint32_t>(kHeicMaxPixels / width);
    }
    width = std::max(1u, width);
    height = std::max(1u, height);
  }

  int color_range = frame->color_range;
  const AVPixelFormat src_fmt = NormalizePixelFormat(
      static_cast<AVPixelFormat>(frame->format), &color_range);
  if (src_fmt == AV_PIX_FMT_NONE) return HeicStatus::kDecodeFailed;

  std::unique_ptr<SwsContext, SwsDeleter> sws_ctx(sws_getContext(
      frame->width, frame->height, src_fmt, static_cast<int>(width),
      static_cast<int>(height), AV_PIX_FMT_RGBA, SWS_BILINEAR, nullptr,
      nullptr, nullptr));
  if (!sws_ctx) return HeicStatus::kDecodeFailed;

  if (color_range == AVCOL_RANGE_JPEG) {
    int* inv_table = nullptr;
    int* table = nullptr;
    int src_range = 0;
    int dst_range = 0;
    int brightness = 0;
    int contrast = 0;
    int saturation = 0;
    if (sws_getColorspaceDetails(sws_ctx.get(), &inv_table, &src_range,
                                 &table, &dst_range, &brightness, &contrast,
                                 &saturation) >= 0) {
      sws_setColorspaceDetails(sws_ctx.get(), inv_table, 1, table, dst_range,
                               brightness, contrast, saturation);
    }
  }

  const int dst_stride = static_cast<int>(width) * 4;
  std::vector<uint8_t> rgba(static_cast<size_t>(dst_stride) * height);
  uint8_t* dst_data[4] = {rgba.data(), nullptr, nullptr, nullptr};
  int dst_linesize[4] = {dst_stride, 0, 0, 0};

  if (sws_scale(sws_ctx.get(), frame->data, frame->linesize, 0, frame->height,
                dst_data, dst_linesize) <= 0) {
    return HeicStatus::kDecodeFailed;
  }

  GdkPixbuf* pixbuf = gdk_pixbuf_new_from_data(
      rgba.data(), GDK_COLORSPACE_RGB, TRUE, 8, static_cast<int>(width),
      static_cast<int>(height), dst_stride, nullptr, nullptr);
  if (!pixbuf) return HeicStatus::kDecodeFailed;

  gchar* png_buf = nullptr;
  gsize png_len = 0;
  GError* gerr = nullptr;
  const gboolean saved = gdk_pixbuf_save_to_buffer(
      pixbuf, &png_buf, &png_len, "png", &gerr, nullptr);
  g_object_unref(pixbuf);
  if (gerr) g_error_free(gerr);

  if (!saved || !png_buf || png_len == 0) {
    if (png_buf) g_free(png_buf);
    return HeicStatus::kDecodeFailed;
  }
  if (png_len > kHeicMaxPngBytes) {
    g_free(png_buf);
    return HeicStatus::kTooLarge;
  }
  png->assign(reinterpret_cast<const uint8_t*>(png_buf),
              reinterpret_cast<const uint8_t*>(png_buf) + png_len);
  g_free(png_buf);
  return HeicStatus::kOk;
}

std::unique_ptr<HeicDecoder> make_heic_decoder() {
  return std::make_unique<LinuxHeicDecoder>();
}

}  // namespace fqapp
