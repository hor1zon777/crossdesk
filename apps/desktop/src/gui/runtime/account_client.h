/*
 * 账号登录状态与“我的设备”列表。
 * Copyright (c) 2026 by DI JUNKUN, All Rights Reserved.
 */

#ifndef _ACCOUNT_CLIENT_H_
#define _ACCOUNT_CLIENT_H_

#include <chrono>
#include <cstdint>
#include <deque>
#include <map>
#include <mutex>
#include <nlohmann/json.hpp>
#include <string>
#include <vector>

namespace crossdesk {

// 账号绑定到本机设备身份（设备密钥），客户端不保存账号密码或令牌。
// 登录后，同一账号下的设备互相连接时由服务端免密授权。
class AccountClient {
 public:
  using Clock = std::chrono::steady_clock;
  struct Device {
    std::string id, name, platform;
    bool online = false, self = false;
  };
  struct Snapshot {
    bool connected = false;
    bool status_known = false;  // 已从服务器获取当前登录状态
    bool signed_in = false;
    bool busy = false;  // 登录、注册或退出请求进行中
    bool devices_loading = false;
    std::string username;
    std::string error_code;  // 最近一次失败的错误码，成功或清除后为空
    int retry_after = 0;
    std::vector<Device> devices;
    uint64_t version = 0;
  };

  static bool ValidUsername(const std::string& username);
  static bool ValidPassword(const std::string& password);

  Snapshot Get() const;
  uint64_t Version() const;
  std::vector<std::string> DeviceIds() const;
  // 已登录且该设备属于当前账号（不含本机）。
  bool HasDevice(const std::string& device_id) const;

  void SetConnected(bool connected);
  void Reset();
  // 参数无效或已有请求进行中时返回 false，并设置 error_code。
  bool Login(const std::string& username, const std::string& password,
             const std::string& device_name);
  bool Register(const std::string& username, const std::string& password,
                const std::string& device_name);
  bool Logout();
  void RefreshDevices();
  bool RemoveDevice(const std::string& device_id);
  void ClearError();
  // 本地校验失败（例如两次密码不一致）时直接显示错误。
  void SetError(const std::string& code);

  // 每帧调用：处理超时并返回下一条待发送的信令消息（无则为 null）。
  nlohmann::json TakePendingRequest(Clock::time_point now = Clock::now());
  void Failed(const std::string& request_id);
  void Receive(const nlohmann::json& message);

 private:
  struct Request {
    std::string action;
    Clock::time_point deadline;
  };
  bool Credential(const char* type, const std::string& username,
                  const std::string& password, const std::string& device_name);
  void Queue(nlohmann::json message);
  void Changed() { ++state_.version; }
  void FailRequest(const std::string& action, const std::string& code,
                   int retry_after = 0);

  mutable std::mutex mutex_;
  Snapshot state_;
  std::deque<nlohmann::json> outgoing_;
  std::map<std::string, Request> in_flight_;
  uint64_t serial_ = 0;
};

}  // namespace crossdesk

#endif
