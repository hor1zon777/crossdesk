/*
 * 账号登录状态：同一账号下的设备可互相查看并免密码控制。
 * 信令回调线程写入，UI 线程读取；所有访问都经过同一把锁。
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
  struct Device {
    std::string id, name, platform;
    bool online = false, self = false;
  };
  struct Snapshot {
    uint64_t version = 0;
    bool loaded = false;     // 已收到过服务器的账号状态
    bool logged_in = false;
    bool busy = false;       // 登录/注册/退出请求进行中
    std::string username;
    std::string error;       // 服务器 error_code，或 TIMEOUT
    int retry_after = 0;
    std::vector<Device> devices;
  };

  // 生成登录或注册请求；已有请求进行中时返回 null。
  nlohmann::json Login(const std::string& username, const std::string& password,
                       bool registration, const std::string& device_name,
                       Clock::time_point now = Clock::now()) {
    std::lock_guard lock(mutex_);
    if (busy_) return nullptr;
    StartLocked(now);
    return {{"type", registration ? "account_register" : "account_login"},
            {"request_id", request_id_}, {"username", username},
            {"password", password}, {"device_name", device_name}};
  }

  nlohmann::json Logout(Clock::time_point now = Clock::now()) {
    std::lock_guard lock(mutex_);
    if (busy_) return nullptr;
    StartLocked(now);
    return {{"type", "account_logout"}, {"request_id", request_id_}};
  }

  nlohmann::json Refresh(const std::string& device_name) {
    std::lock_guard lock(mutex_);
    refresh_id_ = "list-" + std::to_string(++sequence_);
    return {{"type", "account_devices"}, {"request_id", refresh_id_},
            {"device_name", device_name}};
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
    if (error_.empty()) return;
    error_.clear();
    retry_after_ = 0;
    ++version_;
  }

  // 返回 true 表示消息属于账号协议并已处理；needs_refresh 表示需要重新拉取设备列表。
  bool Receive(const nlohmann::json& message, bool* needs_refresh = nullptr) {
    const auto type = message.value("type", "");
    if (type.rfind("account_", 0) != 0) return false;
    const auto request_id = message.value("request_id", "");
    const bool success = message.value("status", "") == "success";
    std::lock_guard lock(mutex_);
    if (type == "account_devices") {
      if (request_id != refresh_id_) return true;
      if (success) {
        loaded_ = true;
        logged_in_ = message.value("logged_in", false);
        username_ = logged_in_ ? message.value("username", "") : "";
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
      } else if (message.value("error_code", "") == "DEVICE_KEY_REQUIRED") {
        // 当前身份未使用设备密钥登录（或旧服务器），账号功能不可用。
        loaded_ = true;
        logged_in_ = false;
        username_.clear();
        devices_.clear();
        error_ = "DEVICE_KEY_REQUIRED";
      }
      ++version_;
      return true;
    }
    if (!busy_ || request_id != request_id_) return true;
    busy_ = false;
    if (success) {
      error_.clear();
      retry_after_ = 0;
      if (type == "account_logout") {
        logged_in_ = false;
        username_.clear();
        devices_.clear();
      } else {
        logged_in_ = true;
        username_ = message.value("username", username_);
      }
      loaded_ = true;
      if (needs_refresh) *needs_refresh = true;
    } else {
      error_ = message.value("error_code", "SERVER_ERROR");
      retry_after_ = message.value("retry_after", 0);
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

  // 目标设备与本机在同一账号下，可以发送不带密码的连接请求。
  bool Authorizes(const std::string& remote_id) const {
    std::lock_guard lock(mutex_);
    return logged_in_ && std::any_of(devices_.begin(), devices_.end(),
        [&](const Device& device) { return device.id == remote_id && !device.self; });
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
    return {version_, loaded_, logged_in_, busy_, username_, error_, retry_after_, devices_};
  }

 private:
  void StartLocked(Clock::time_point now) {
    busy_ = true;
    started_ = now;
    error_.clear();
    retry_after_ = 0;
    request_id_ = "account-" + std::to_string(++sequence_);
    ++version_;
  }

  mutable std::mutex mutex_;
  uint64_t version_ = 1, sequence_ = 0;
  bool loaded_ = false, logged_in_ = false, busy_ = false;
  std::string username_, error_, request_id_, refresh_id_;
  int retry_after_ = 0;
  Clock::time_point started_{};
  std::vector<Device> devices_;
};

}  // namespace crossdesk

#endif
