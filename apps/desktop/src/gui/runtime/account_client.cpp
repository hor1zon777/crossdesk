#include "runtime/account_client.h"

#include <algorithm>
#include <cctype>

namespace crossdesk {
namespace {
using nlohmann::json;
constexpr auto kRequestTimeout = std::chrono::seconds(20);

bool IsCredentialAction(const std::string& action) {
  return action == "login" || action == "register" || action == "logout";
}
}  // namespace

bool AccountClient::ValidUsername(const std::string& username) {
  return username.size() >= 3 && username.size() <= 32 &&
         std::all_of(username.begin(), username.end(), [](unsigned char c) {
           return std::isalnum(c) || c == '_' || c == '-' || c == '.' || c == '@';
         });
}

bool AccountClient::ValidPassword(const std::string& password) {
  return password.size() >= 8 && password.size() <= 128 &&
         password.find('\0') == std::string::npos;
}

AccountClient::Snapshot AccountClient::Get() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return state_;
}

uint64_t AccountClient::Version() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return state_.version;
}

std::vector<std::string> AccountClient::DeviceIds() const {
  std::lock_guard<std::mutex> lock(mutex_);
  std::vector<std::string> ids;
  for (const auto& device : state_.devices)
    if (!device.self) ids.push_back(device.id);
  return ids;
}

bool AccountClient::HasDevice(const std::string& device_id) const {
  std::lock_guard<std::mutex> lock(mutex_);
  if (!state_.signed_in) return false;
  return std::any_of(state_.devices.begin(), state_.devices.end(),
                     [&](const Device& device) { return !device.self && device.id == device_id; });
}

void AccountClient::SetConnected(bool connected) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (state_.connected == connected) return;
  state_.connected = connected;
  outgoing_.clear();
  in_flight_.clear();
  state_.busy = false;
  state_.devices_loading = false;
  // 重新连接后以服务器状态为准；断开期间保留最后已知的账号以便显示。
  if (connected) Queue({{"type", "account_status"}});
  Changed();
}

void AccountClient::Reset() {
  std::lock_guard<std::mutex> lock(mutex_);
  const auto version = state_.version + 1;
  state_ = {};
  state_.version = version;
  outgoing_.clear();
  in_flight_.clear();
}

void AccountClient::Queue(json message) {
  // 无界面宿主不会发送账号请求，限制队列长度避免累积。
  if (outgoing_.size() >= 16) outgoing_.pop_front();
  message["request_id"] = "account-" + std::to_string(++serial_);
  outgoing_.push_back(std::move(message));
}

bool AccountClient::Credential(const char* type, const std::string& username,
                               const std::string& password,
                               const std::string& device_name) {
  std::lock_guard<std::mutex> lock(mutex_);
  state_.retry_after = 0;
  if (!state_.connected) state_.error_code = "NOT_CONNECTED";
  else if (state_.busy) state_.error_code = "BUSY";
  else if (!ValidUsername(username)) state_.error_code = "INVALID_USERNAME";
  else if (!ValidPassword(password)) state_.error_code = "INVALID_PASSWORD";
  else state_.error_code.clear();
  if (!state_.error_code.empty()) {
    Changed();
    return false;
  }
  Queue({{"type", type}, {"username", username}, {"password", password},
         {"device_name", device_name}});
  state_.busy = true;
  Changed();
  return true;
}

bool AccountClient::Login(const std::string& username, const std::string& password,
                          const std::string& device_name) {
  return Credential("account_login", username, password, device_name);
}

bool AccountClient::Register(const std::string& username,
                             const std::string& password,
                             const std::string& device_name) {
  return Credential("account_register", username, password, device_name);
}

bool AccountClient::Logout() {
  std::lock_guard<std::mutex> lock(mutex_);
  if (!state_.connected || state_.busy || !state_.signed_in) return false;
  state_.error_code.clear();
  Queue({{"type", "account_logout"}});
  state_.busy = true;
  Changed();
  return true;
}

void AccountClient::RefreshDevices() {
  std::lock_guard<std::mutex> lock(mutex_);
  if (!state_.connected || !state_.signed_in || state_.devices_loading) return;
  Queue({{"type", "account_devices"}});
  state_.devices_loading = true;
  Changed();
}

bool AccountClient::RemoveDevice(const std::string& device_id) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (!state_.connected || !state_.signed_in || device_id.empty()) return false;
  Queue({{"type", "account_remove_device"}, {"device_id", device_id}});
  state_.devices_loading = true;
  Changed();
  return true;
}

void AccountClient::ClearError() {
  std::lock_guard<std::mutex> lock(mutex_);
  if (state_.error_code.empty()) return;
  state_.error_code.clear();
  state_.retry_after = 0;
  Changed();
}

void AccountClient::SetError(const std::string& code) {
  std::lock_guard<std::mutex> lock(mutex_);
  state_.error_code = code;
  state_.retry_after = 0;
  Changed();
}

json AccountClient::TakePendingRequest(Clock::time_point now) {
  std::lock_guard<std::mutex> lock(mutex_);
  for (auto it = in_flight_.begin(); it != in_flight_.end();) {
    if (now < it->second.deadline) {
      ++it;
      continue;
    }
    const auto action = it->second.action;
    it = in_flight_.erase(it);
    FailRequest(action, "TIMEOUT");
  }
  if (outgoing_.empty() || !state_.connected) return nullptr;
  auto message = std::move(outgoing_.front());
  outgoing_.pop_front();
  const auto type = message["type"].get<std::string>();
  in_flight_[message["request_id"].get<std::string>()] = {type.substr(8),
                                                          now + kRequestTimeout};
  return message;
}

void AccountClient::Failed(const std::string& request_id) {
  std::lock_guard<std::mutex> lock(mutex_);
  const auto it = in_flight_.find(request_id);
  if (it == in_flight_.end()) return;
  const auto action = it->second.action;
  in_flight_.erase(it);
  FailRequest(action, "NOT_CONNECTED");
}

void AccountClient::FailRequest(const std::string& action, const std::string& code,
                                int retry_after) {
  if (IsCredentialAction(action)) {
    state_.busy = false;
    state_.error_code = code;
    state_.retry_after = retry_after;
  } else if (action == "devices" || action == "remove_device") {
    state_.devices_loading = false;
    if (action == "remove_device") state_.error_code = code;
  }
  Changed();
}

void AccountClient::Receive(const json& message) {
  std::lock_guard<std::mutex> lock(mutex_);
  const auto type = message.value("type", "");
  if (type == "account_changed") {
    // 其他设备登录、退出或移除了本机，重新获取状态。
    if (state_.connected) Queue({{"type", "account_status"}});
    return;
  }
  if (type != "account" || !message.contains("request_id") ||
      !message["request_id"].is_string())
    return;
  const auto found = in_flight_.find(message["request_id"].get<std::string>());
  if (found == in_flight_.end()) return;
  const auto action = found->second.action;
  in_flight_.erase(found);
  if (message.value("status", "") != "success") {
    const auto code = message.value("error_code", std::string("SERVER_ERROR"));
    const int retry = message.contains("retry_after") &&
                              message["retry_after"].is_number_integer()
                          ? message["retry_after"].get<int>()
                          : 0;
    if ((action == "devices" || action == "remove_device") && code == "NOT_SIGNED_IN") {
      Queue({{"type", "account_status"}});
    }
    FailRequest(action, code, retry);
    return;
  }

  if (action == "devices" || action == "remove_device") {
    state_.devices_loading = false;
    std::vector<Device> devices;
    if (message.contains("devices") && message["devices"].is_array()) {
      for (const auto& item : message["devices"]) {
        if (!item.is_object() || !item.contains("id") || !item["id"].is_string()) continue;
        Device device;
        device.id = item["id"].get<std::string>();
        device.name = item.value("name", "");
        device.platform = item.value("platform", "");
        device.online = item.value("online", false);
        device.self = item.value("self", false);
        devices.push_back(std::move(device));
      }
    }
    // 本机排在最前，其余在线设备优先。
    std::stable_sort(devices.begin(), devices.end(), [](const Device& a, const Device& b) {
      if (a.self != b.self) return a.self;
      return a.online && !b.online;
    });
    state_.devices = std::move(devices);
    Changed();
    return;
  }

  // status / login / register / logout 都返回当前账号。
  if (IsCredentialAction(action)) {
    state_.busy = false;
    state_.error_code.clear();
    state_.retry_after = 0;
  }
  state_.status_known = true;
  const auto& account = message.contains("account") ? message["account"] : json();
  const bool signed_in = account.is_object() && account.contains("username") &&
                         account["username"].is_string();
  const auto username = signed_in ? account["username"].get<std::string>() : std::string();
  if (state_.signed_in != signed_in || state_.username != username)
    state_.devices.clear();
  state_.signed_in = signed_in;
  state_.username = username;
  if (signed_in && !state_.devices_loading) {
    Queue({{"type", "account_devices"}});
    state_.devices_loading = true;
  } else if (!signed_in) {
    state_.devices_loading = false;
  }
  Changed();
}

}  // namespace crossdesk
