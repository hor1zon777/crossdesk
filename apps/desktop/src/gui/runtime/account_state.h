/*
 * 账号登录状态：同一账号下的设备可互相查看并免密码控制。
 * 信令回调线程写入，UI 线程读取；所有访问都经过同一把锁。
 *
 * 账号凭据是服务器签发的会话令牌（设备密钥为可选项）：连接同账号设备时，
 * 密码字段携带 "acct-v1:<令牌>"，由服务器校验令牌与目标设备的账号是否一致。
 */

#ifndef _ACCOUNT_STATE_H_
#define _ACCOUNT_STATE_H_

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <mutex>
#include <nlohmann/json.hpp>
#include <string>
#include <vector>

namespace crossdesk {

class AccountState {
 public:
  using Clock = std::chrono::steady_clock;
  static constexpr char kJoinPrefix[] = "acct-v1:";
  struct Device {
    std::string id, name, platform;
    bool online = false, self = false;
  };
  struct Snapshot {
    uint64_t version = 0;
    bool loaded = false;     // 已收到过服务器的账号状态
    bool logged_in = false;
    bool busy = false;       // 登录/注册/退出/修改密码/移除设备请求进行中
    bool device_bound = false;
    std::string username;
    std::string error;       // 服务器 error_code，或 TIMEOUT / SIGNAL_DISCONNECTED
    std::string notice;      // PASSWORD_CHANGED / DEVICE_REMOVED
    int retry_after = 0;
    std::vector<Device> devices;
  };
  // 需要持久化的凭据；token 为空表示未登录。
  struct Credential {
    std::string username, token;
  };

  // 启动或切换信令服务器时恢复该服务器保存的令牌（随后通过 Refresh 向服务器确认）。
  void Restore(const Credential& credential) {
    std::lock_guard lock(mutex_);
    loaded_ = logged_in_ = busy_ = device_bound_ = false;
    devices_.clear();
    error_.clear();
    notice_.clear();
    refresh_id_.clear();
    username_ = credential.username;
    token_ = credential.token;
    credential_changed_ = false;
    ++version_;
  }

  // 凭据变化时返回 true 并清除标记，调用方负责写盘。
  bool TakeCredentialChange(Credential* credential) {
    std::lock_guard lock(mutex_);
    if (!credential_changed_) return false;
    credential_changed_ = false;
    *credential = {token_.empty() ? std::string() : username_, token_};
    return true;
  }

  // 生成登录或注册请求；已有请求进行中时返回 null。
  nlohmann::json Login(const std::string& username, const std::string& password,
                       bool registration, const std::string& device_name,
                       Clock::time_point now = Clock::now()) {
    std::lock_guard lock(mutex_);
    if (busy_) return nullptr;
    StartLocked(now, Pending::Login);
    return {{"type", registration ? "account_register" : "account_login"},
            {"request_id", request_id_}, {"username", username},
            {"password", password}, {"device_name", device_name},
            {"bind_device", true}, {"client", "desktop"}};
  }

  nlohmann::json Logout(Clock::time_point now = Clock::now()) {
    std::lock_guard lock(mutex_);
    if (busy_) return nullptr;
    StartLocked(now, Pending::Logout);
    nlohmann::json request{{"type", "account_logout"}, {"request_id", request_id_}};
    if (!token_.empty()) request["account_token"] = token_;
    return request;
  }

  nlohmann::json ChangePassword(const std::string& old_password,
                                const std::string& new_password,
                                Clock::time_point now = Clock::now()) {
    std::lock_guard lock(mutex_);
    if (busy_) return nullptr;
    StartLocked(now, Pending::ChangePassword);
    nlohmann::json request{{"type", "account_change_password"}, {"request_id", request_id_},
                           {"old_password", old_password}, {"new_password", new_password}};
    if (!token_.empty()) request["account_token"] = token_;
    return request;
  }

  nlohmann::json RemoveDevice(const std::string& device_id,
                              Clock::time_point now = Clock::now()) {
    std::lock_guard lock(mutex_);
    if (busy_) return nullptr;
    StartLocked(now, Pending::RemoveDevice);
    nlohmann::json request{{"type", "account_remove_device"}, {"request_id", request_id_},
                           {"device_id", device_id}};
    if (!token_.empty()) request["account_token"] = token_;
    return request;
  }

  nlohmann::json Refresh(const std::string& device_name) {
    std::lock_guard lock(mutex_);
    refresh_id_ = "list-" + std::to_string(++sequence_);
    nlohmann::json request{{"type", "account_devices"}, {"request_id", refresh_id_},
                           {"device_name", device_name}};
    if (!token_.empty()) request["account_token"] = token_;
    return request;
  }

  // 请求未能发出（信令断开等）。
  void SendFailed() {
    std::lock_guard lock(mutex_);
    if (!busy_) return;
    busy_ = false;
    error_ = "SIGNAL_DISCONNECTED";
    ++version_;
  }

  void ClearError() {
    std::lock_guard lock(mutex_);
    if (error_.empty() && notice_.empty()) return;
    error_.clear();
    notice_.clear();
    retry_after_ = 0;
    ++version_;
  }

  // 返回 true 表示消息属于账号协议并已处理；needs_refresh 表示需要重新拉取设备列表。
  bool Receive(const nlohmann::json& message, bool* needs_refresh = nullptr) {
    const auto type = message.value("type", "");
    if (type.rfind("account_", 0) != 0) return false;
    const auto request_id = message.value("request_id", "");
    const bool success = message.value("status", "") == "success";
    const auto code = message.value("error_code", "");
    std::lock_guard lock(mutex_);
    if (type == "account_devices") {
      if (request_id != refresh_id_) return true;
      if (success) {
        loaded_ = true;
        logged_in_ = message.value("logged_in", false);
        device_bound_ = message.value("device_bound", false);
        if (logged_in_) username_ = message.value("username", username_);
        devices_.clear();
        const auto list = message.find("devices");
        if (logged_in_ && list != message.end() && list->is_array()) {
          for (const auto& item : *list) {
            if (!item.is_object() || !item.contains("id") || !item["id"].is_string()) continue;
            Device device;
            device.id = item["id"].get<std::string>();
            device.name = item.value("name", "");
            device.platform = item.value("platform", "");
            device.online = item.value("online", false);
            device.self = item.value("self", false);
            devices_.push_back(std::move(device));
          }
        }
      } else if (code == "ACCOUNT_SESSION_INVALID") {
        // 令牌被撤销、过期或账号已删除：本地退出登录。
        SignedOutLocked();
        loaded_ = true;
        error_ = code;
      }
      ++version_;
      return true;
    }
    if (!busy_ || request_id != request_id_) return true;
    busy_ = false;
    if (success) {
      error_.clear();
      retry_after_ = 0;
      switch (pending_) {
        case Pending::Logout:
          SignedOutLocked();
          break;
        case Pending::Login:
          logged_in_ = true;
          username_ = message.value("username", username_);
          token_ = message.value("account_token", "");
          device_bound_ = message.value("device_bound", false);
          credential_changed_ = true;
          break;
        case Pending::ChangePassword:
          notice_ = "PASSWORD_CHANGED";
          break;
        case Pending::RemoveDevice:
          notice_ = "DEVICE_REMOVED";
          break;
        case Pending::None:
          break;
      }
      loaded_ = true;
      if (needs_refresh) *needs_refresh = true;
    } else {
      error_ = code.empty() ? "SERVER_ERROR" : code;
      retry_after_ = message.value("retry_after", 0);
      if (code == "ACCOUNT_SESSION_INVALID") SignedOutLocked();
    }
    ++version_;
    return true;
  }

  // 在线状态推送（presence / presence_update）。
  void SetOnline(const std::string& id, bool online) {
    std::lock_guard lock(mutex_);
    for (auto& device : devices_) {
      if (device.id == id && device.online != online) {
        device.online = online;
        ++version_;
      }
    }
  }

  // 信令断开后，下次连接需要重新拉取；保留列表以便离线时仍可展示。
  void Disconnected() {
    std::lock_guard lock(mutex_);
    refresh_id_.clear();
    if (busy_) {
      busy_ = false;
      error_ = "SIGNAL_DISCONNECTED";
      ++version_;
    }
  }

  // 目标设备与本机在同一账号下，可以发送账号授权的连接请求。
  bool Authorizes(const std::string& remote_id) const {
    std::lock_guard lock(mutex_);
    return logged_in_ && std::any_of(devices_.begin(), devices_.end(),
        [&](const Device& device) { return device.id == remote_id && !device.self; });
  }

  // 账号授权连接使用的密码字段：有令牌时携带令牌，否则为空（设备密钥方式）。
  std::string JoinPassword() const {
    std::lock_guard lock(mutex_);
    return token_.empty() ? std::string() : kJoinPrefix + token_;
  }

  std::vector<std::string> DeviceIds() const {
    std::lock_guard lock(mutex_);
    std::vector<std::string> ids;
    for (const auto& device : devices_)
      if (!device.self) ids.push_back(device.id);
    return ids;
  }

  Snapshot Get(Clock::time_point now = Clock::now()) {
    std::lock_guard lock(mutex_);
    // 旧服务器不认识账号消息时不会回复，超时后恢复可操作状态。
    if (busy_ && now - started_ > std::chrono::seconds(15)) {
      busy_ = false;
      error_ = "TIMEOUT";
      ++version_;
    }
    return {version_, loaded_, logged_in_, busy_, device_bound_, username_, error_,
            notice_, retry_after_, devices_};
  }

 private:
  enum class Pending { None, Login, Logout, ChangePassword, RemoveDevice };

  void StartLocked(Clock::time_point now, Pending pending) {
    busy_ = true;
    pending_ = pending;
    started_ = now;
    error_.clear();
    notice_.clear();
    retry_after_ = 0;
    request_id_ = "account-" + std::to_string(++sequence_);
    ++version_;
  }

  void SignedOutLocked() {
    logged_in_ = false;
    device_bound_ = false;
    devices_.clear();
    if (!token_.empty() || !username_.empty()) credential_changed_ = true;
    token_.clear();
    username_.clear();
  }

  mutable std::mutex mutex_;
  uint64_t version_ = 1, sequence_ = 0;
  bool loaded_ = false, logged_in_ = false, busy_ = false, device_bound_ = false;
  bool credential_changed_ = false;
  Pending pending_ = Pending::None;
  std::string username_, token_, error_, notice_, request_id_, refresh_id_;
  int retry_after_ = 0;
  Clock::time_point started_{};
  std::vector<Device> devices_;
};

}  // namespace crossdesk

#endif
