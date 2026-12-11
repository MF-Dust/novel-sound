#include "heic_image_channel.h"

#include <flutter/standard_method_codec.h>

#include <chrono>
#include <string>
#include <utility>

#include "wic_heic_decoder.h"

namespace heic_image {
namespace {

constexpr size_t kQueuedByteLimit = 2 * wic_heic::kMaxEncodedBytes;

uint32_t ReadDimensionArg(const flutter::EncodableMap& args, const char* key) {
  const auto it = args.find(flutter::EncodableValue(key));
  if (it == args.end()) return 0;
  int64_t value = 0;
  if (const auto* i32 = std::get_if<int32_t>(&it->second)) {
    value = *i32;
  } else if (const auto* i64 = std::get_if<int64_t>(&it->second)) {
    value = *i64;
  } else {
    return 0;
  }
  if (value <= 0) return 0;
  if (value > static_cast<int64_t>(wic_heic::kMaxSidePixels)) {
    return wic_heic::kMaxSidePixels;
  }
  return static_cast<uint32_t>(value);
}

const std::vector<uint8_t>* BytesArg(const flutter::EncodableMap& args,
                                     const char* key) {
  const auto it = args.find(flutter::EncodableValue(key));
  if (it == args.end()) return nullptr;
  return std::get_if<std::vector<uint8_t>>(&it->second);
}

const char* CodeFor(wic_heic::Status status) {
  switch (status) {
    case wic_heic::Status::kOk:
      return "ok";
    case wic_heic::Status::kInvalidArguments:
      return "invalid_image";
    case wic_heic::Status::kUnsupported:
      return "unsupported_image";
    case wic_heic::Status::kDecodeFailed:
      return "decode_failed";
    case wic_heic::Status::kTooLarge:
      return "image_too_large";
  }
  return "decode_failed";
}

const char* MessageFor(wic_heic::Status status) {
  switch (status) {
    case wic_heic::Status::kOk:
      return "";
    case wic_heic::Status::kInvalidArguments:
      return "插图数据无效";
    case wic_heic::Status::kUnsupported:
      return "系统缺少 HEIF 图像扩展或 HEVC 视频扩展，无法解码该插图";
    case wic_heic::Status::kDecodeFailed:
      return "插图解码失败";
    case wic_heic::Status::kTooLarge:
      return "插图尺寸超出限制";
  }
  return "插图解码失败";
}

}  // namespace

struct Channel::Job {
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result;
  std::vector<uint8_t> payload;
  uint32_t max_width = 0;
  uint32_t max_height = 0;

  wic_heic::Status status = wic_heic::Status::kDecodeFailed;
  std::vector<uint8_t> png;
};

Channel::Channel(HWND window, flutter::BinaryMessenger* messenger)
    : window_(window) {
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "fqapp/heic_images",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "decode") {
          OnDecode(call, std::move(result));
          return;
        }
        result->NotImplemented();
      });
  worker_ = std::thread([this]() { WorkerMain(); });
}

Channel::~Channel() { Shutdown(); }

void Channel::Shutdown() {
  std::vector<std::shared_ptr<Job>> outstanding;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    if (shut_down_) return;
    shut_down_ = true;
    stopping_ = true;
    if (ready_) outstanding.push_back(std::move(ready_));
    for (auto& job : jobs_) outstanding.push_back(std::move(job));
    jobs_.clear();
    queued_bytes_ = 0;
    if (active_) {
      outstanding.push_back(std::move(active_));
      active_.reset();
    }
  }
  wake_.notify_all();

  for (const auto& job : outstanding) Reject(job, "cancelled", "窗口已关闭");

  if (worker_.joinable()) worker_.join();

  if (channel_) {
    channel_->SetMethodCallHandler(nullptr);
    channel_.reset();
  }
}

void Channel::OnDecode(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const auto* args = call.arguments() == nullptr
                         ? nullptr
                         : std::get_if<flutter::EncodableMap>(call.arguments());
  if (args == nullptr) {
    result->Error("invalid_arguments", "缺少插图数据");
    return;
  }
  const std::vector<uint8_t>* bytes = BytesArg(*args, "bytes");
  if (bytes == nullptr || bytes->empty()) {
    result->Error("invalid_arguments", "缺少插图数据");
    return;
  }
  if (bytes->size() > wic_heic::kMaxEncodedBytes) {
    result->Error("image_too_large", "插图尺寸超出限制");
    return;
  }
  if (!wic_heic::LooksLikeHeif(bytes->data(), bytes->size())) {
    result->Error("unsupported_image", MessageFor(wic_heic::Status::kUnsupported));
    return;
  }

  {
    std::lock_guard<std::mutex> lock(mutex_);
    if (stopping_) {
      result->Error("cancelled", "窗口已关闭");
      return;
    }
    if (jobs_.size() >= kMaxQueued ||
        bytes->size() > kQueuedByteLimit - queued_bytes_) {
      result->Error("busy", "插图解码排队中，请稍后再试");
      return;
    }
    auto job = std::make_shared<Job>();
    job->max_width = ReadDimensionArg(*args, "maxWidth");
    job->max_height = ReadDimensionArg(*args, "maxHeight");
    job->payload.assign(bytes->begin(), bytes->end());
    job->result = std::move(result);
    jobs_.push_back(std::move(job));
    queued_bytes_ += bytes->size();
  }
  wake_.notify_one();
}

void Channel::WorkerMain() {
  for (;;) {
    std::shared_ptr<Job> job;
    {
      std::unique_lock<std::mutex> lock(mutex_);
      wake_.wait(lock, [this] {
        return stopping_ || (!ready_ && !jobs_.empty());
      });
      if (stopping_) return;
      job = std::move(jobs_.front());
      jobs_.pop_front();
      queued_bytes_ -= job->payload.size();
      active_ = job;
    }

    job->status = wic_heic::EncodeFirstFramePng(
        job->payload.data(), job->payload.size(), job->max_width,
        job->max_height, &job->png);
    std::vector<uint8_t>().swap(job->payload);

    std::unique_lock<std::mutex> lock(mutex_);
    if (stopping_) return;
    ready_ = std::move(active_);
    while (!stopping_ && !::PostMessageW(window_, kDecodeDoneMessage, 0, 0)) {
      if (::GetLastError() == ERROR_INVALID_WINDOW_HANDLE) return;
      wake_.wait_for(lock, std::chrono::milliseconds(20),
                     [this] { return stopping_; });
    }
  }
}

bool Channel::HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) {
  (void)wparam;
  (void)lparam;
  if (message != kDecodeDoneMessage) return false;
  ReplyToReadyJob();
  return true;
}

void Channel::ReplyToReadyJob() {
  std::shared_ptr<Job> job;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    job = std::move(ready_);
  }
  if (!job) return;
  Answer(job);
  wake_.notify_one();
}

void Channel::Answer(const std::shared_ptr<Job>& job) {
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result =
      std::move(job->result);
  if (!result) return;

  if (job->status != wic_heic::Status::kOk) {
    result->Error(CodeFor(job->status), MessageFor(job->status));
    return;
  }

  flutter::EncodableMap payload;
  payload[flutter::EncodableValue("png")] =
      flutter::EncodableValue(std::move(job->png));
  result->Success(flutter::EncodableValue(std::move(payload)));
}

void Channel::Reject(const std::shared_ptr<Job>& job, const char* code,
                     const char* message) {
  if (!job->result) return;
  job->result->Error(code, message);
  job->result.reset();
}

}  // namespace heic_image
