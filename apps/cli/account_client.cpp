#include "account_client.h"
#include "terminal_io.h"
#include <condition_variable>
#include <cstdio>
#include <deque>
#include <minirtc.h>
#include <mutex>
#include <stdexcept>

namespace crossdesk::cli {
using nlohmann::json;
using Clock = std::chrono::steady_clock;

struct AccountClient::State {
  std::string host, log_directory;
  int port = 0;
  MiniRtcParams params{};
  MiniRtcPeerPtr *peer = nullptr;
  std::mutex mutex;
  std::condition_variable changed;
  bool connected = false;
  std::string failure; // 信令层错误码，非空后不再恢复
  std::deque<json> replies;

  void Fail(const char *code) {
    std::lock_guard lock(mutex);
    if (failure.empty())
      failure = code;
    changed.notify_all();
  }

  // 以下静态回调运行在 MiniRTC 的信令线程，只入队小对象，不得抛异常。
  static void OnSignal(MiniRtcSignalStatus status, const char *, size_t,
                       void *user) {
    auto &s = *static_cast<State *>(user);
    try {
      switch (status) {
      case MiniRtcSignalConnected: {
        std::lock_guard lock(s.mutex);
        s.connected = true;
        s.changed.notify_all();
        break;
      }
      case MiniRtcSignalFailed:
        s.Fail("SIGNAL_FAILED");
        break;
      case MiniRtcSignalTlsCertError:
        s.Fail("TLS_ERROR");
        break;
      case MiniRtcSignalReconnecting: {
        // 登录成功前的重试由连接超时兜底；登录后断线视为失败。
        bool connected;
        {
          std::lock_guard lock(s.mutex);
          connected = s.connected;
        }
        if (connected)
          s.Fail("SIGNAL_DISCONNECTED");
        break;
      }
      case MiniRtcSignalClosed:
      case MiniRtcSignalServerClosed:
        s.Fail("SIGNAL_DISCONNECTED");
        break;
      default:
        break;
      }
    } catch (...) {
    }
  }
  static void OnMessage(const char *message, size_t size, void *user) {
    auto &s = *static_cast<State *>(user);
    try {
      if (!message || !size || size > 256 * 1024)
        return;
      auto j = json::parse(message, message + size, nullptr, false);
      if (!j.is_object() || !j.contains("type") || !j["type"].is_string() ||
          j["type"].get<std::string>().rfind("account_", 0) != 0)
        return;
      std::lock_guard lock(s.mutex);
      if (s.replies.size() >= 64)
        s.replies.pop_front();
      s.replies.push_back(std::move(j));
      s.changed.notify_all();
    } catch (...) {
    }
  }
  static void OnConnection(MiniRtcConnectionStatus, const char *, size_t,
                           void *) {}
  static void OnNetwork(const char *, size_t, MiniRtcTraversalMode,
                        const MiniRtcNetTrafficStats *, const char *, size_t,
                        void *) {}
};

AccountClient::AccountClient(std::string host, int port,
                             std::string log_directory)
    : state_(std::make_unique<State>()) {
  state_->host = std::move(host);
  state_->port = port;
  state_->log_directory = std::move(log_directory);
}

AccountClient::~AccountClient() {
  // 先销毁 Peer（停止回调线程），再释放回调使用的状态。
  if (state_ && state_->peer)
    MiniRtcDestroyPeer(&state_->peer);
}

std::string AccountClient::Connect(std::chrono::seconds timeout) {
  auto &s = *state_;
  if (s.host.empty() || s.host.size() >= sizeof(s.params.signal_server_ip) ||
      s.log_directory.size() >= sizeof(s.params.log_path) || s.port < 1 ||
      s.port > 65535)
    throw std::invalid_argument("invalid server or log directory");
  auto &p = s.params;
  p = MiniRtcParams{};
  std::snprintf(p.signal_server_ip, sizeof(p.signal_server_ip), "%s",
                s.host.c_str());
  std::snprintf(p.log_path, sizeof(p.log_path), "%s", s.log_directory.c_str());
  p.signal_server_port = s.port;
  p.turn_mode = MiniRtcTurnDisabled;
  p.enable_srtp = true;
  p.on_signal_status = State::OnSignal;
  p.on_signal_message = State::OnMessage;
  p.on_connection_status = State::OnConnection;
  p.on_net_status_report = State::OnNetwork;
  // 与连接设备时一致：以 cli 申请服务端分配的临时控制端身份。
  p.user_id = "cli";
  p.user_data = &s;
  s.peer = MiniRtcCreatePeer(&p);
  if (!s.peer)
    return "SIGNAL_FAILED";
  if (MiniRtcInit(s.peer) != 0)
    return "SIGNAL_FAILED";
  const auto deadline = Clock::now() + timeout;
  std::unique_lock lock(s.mutex);
  while (!s.connected && s.failure.empty()) {
    if (interrupted)
      return "INTERRUPTED";
    if (Clock::now() >= deadline)
      return "CONNECT_TIMEOUT";
    s.changed.wait_for(lock, std::chrono::milliseconds(100));
  }
  return s.connected ? std::string() : s.failure;
}

json AccountClient::Request(const json &request,
                            std::chrono::seconds timeout) {
  auto &s = *state_;
  const auto failed = [&](const char *code) {
    return json{{"type", request.value("type", "")},
                {"status", "failed"},
                {"error_code", code}};
  };
  if (!s.peer)
    return failed("SIGNAL_DISCONNECTED");
  {
    std::lock_guard lock(s.mutex);
    s.replies.clear();
  }
  // 请求含密码或令牌：只用于发送，不写入任何日志。
  const auto payload = request.dump();
  if (MiniRtcSendSignalMessage(s.peer, payload.data(), payload.size()) != 0)
    return failed("SIGNAL_DISCONNECTED");
  const auto type = request.value("type", "");
  const auto id = request.value("request_id", "");
  const auto deadline = Clock::now() + timeout;
  std::unique_lock lock(s.mutex);
  for (;;) {
    for (auto it = s.replies.begin(); it != s.replies.end(); ++it) {
      if (it->value("type", "") == type && it->value("request_id", "") == id) {
        auto reply = std::move(*it);
        s.replies.erase(it);
        return reply;
      }
    }
    if (!s.failure.empty()) {
      const auto code = s.failure;
      return failed(code.c_str());
    }
    if (interrupted)
      return failed("INTERRUPTED");
    if (Clock::now() >= deadline)
      return failed("TIMEOUT");
    s.changed.wait_for(lock, std::chrono::milliseconds(100));
  }
}

} // namespace crossdesk::cli
