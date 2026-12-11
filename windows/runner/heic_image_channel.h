#ifndef RUNNER_HEIC_IMAGE_CHANNEL_H_
#define RUNNER_HEIC_IMAGE_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <condition_variable>
#include <cstdint>
#include <deque>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

namespace heic_image {

class Channel {
 public:
  static constexpr UINT kDecodeDoneMessage = WM_APP + 0x51;
  static constexpr size_t kMaxQueued = 64;

  Channel(HWND window, flutter::BinaryMessenger* messenger);
  ~Channel();

  Channel(const Channel&) = delete;
  Channel& operator=(const Channel&) = delete;

  void Shutdown();
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  struct Job;

  void OnDecode(const flutter::MethodCall<flutter::EncodableValue>& call,
                std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                    result);
  void WorkerMain();
  void ReplyToReadyJob();
  void Answer(const std::shared_ptr<Job>& job);
  void Reject(const std::shared_ptr<Job>& job, const char* code,
              const char* message);

  HWND window_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;

  std::mutex mutex_;
  std::condition_variable wake_;
  std::deque<std::shared_ptr<Job>> jobs_;
  size_t queued_bytes_ = 0;
  std::shared_ptr<Job> active_;
  std::shared_ptr<Job> ready_;
  std::thread worker_;
  bool stopping_ = false;
  bool shut_down_ = false;
};

}  // namespace heic_image

#endif  // RUNNER_HEIC_IMAGE_CHANNEL_H_
