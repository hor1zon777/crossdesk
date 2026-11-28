/*
 * 账号协议的纯逻辑：输入校验、请求构造、响应解析、令牌存储格式与错误文案。
 * 不依赖 MiniRTC 和终端 IO，便于单元测试；网络收发见 account_client.h，
 * 命令入口见 account_commands.h。
 *
 * 协议说明：同一账号下的设备可免密连接，连接时把密码字段换成
 * "acct-v1:<令牌>"。CLI 只是控制端，登录必须带 bind_device=false、client="cli"。
 * 令牌与密码不得写入日志或标准输出。
 */

#ifndef _ACCOUNT_LOGIC_H_
#define _ACCOUNT_LOGIC_H_

#include <algorithm>
#include <cstdint>
#include <ctime>
#include <map>
#include <nlohmann/json.hpp>
#include <optional>
#include <string>
#include <vector>

namespace crossdesk::cli::account {

constexpr char kJoinPrefix[] = "acct-v1:";
constexpr char kClientLabel[] = "cli";
constexpr char kDeviceName[] = "CrossDesk CLI";
constexpr size_t kTokenLength = 64;

// 需要持久化的凭据。expires_at 为服务器给出的 Unix 秒，0 表示未知。
struct Credential {
  std::string username, token;
  int64_t expires_at = 0;
};

struct Device {
  std::string id, name, platform, version;
  bool online = false;
};

// 服务器令牌是 64 位小写十六进制；拒绝其他内容，避免把异常数据写入磁盘或密码字段。
inline bool ValidToken(const std::string &token) {
  return token.size() == kTokenLength &&
         std::all_of(token.begin(), token.end(), [](unsigned char c) {
           return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
         });
}

// 用户名 3-32 位 [A-Za-z0-9_.@-]（服务器不区分大小写）。
inline bool ValidUsername(const std::string &name) {
  return name.size() >= 3 && name.size() <= 32 &&
         std::all_of(name.begin(), name.end(), [](unsigned char c) {
           return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') ||
                  (c >= 'A' && c <= 'Z') || c == '_' || c == '.' || c == '@' ||
                  c == '-';
         });
}

// 密码 8-128 字节，且不含 NUL。
inline bool ValidPassword(const std::string &password) {
  return password.size() >= 8 && password.size() <= 128 &&
         password.find('\0') == std::string::npos;
}

// 设备 ID 只用于请求字段；限制字符集和长度，避免终端转义或超长输入。
inline bool ValidDeviceId(const std::string &id) {
  return !id.empty() && id.size() <= 32 &&
         std::all_of(id.begin(), id.end(), [](unsigned char c) {
           return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') ||
                  (c >= 'A' && c <= 'Z') || c == '_' || c == '-';
         });
}

// 令牌与信令服务器 host:port 绑定；主机名不区分大小写。
inline std::string StoreKey(std::string host, int port) {
  std::transform(host.begin(), host.end(), host.begin(), [](unsigned char c) {
    return static_cast<char>(c >= 'A' && c <= 'Z' ? c - 'A' + 'a' : c);
  });
  return host + ":" + std::to_string(port);
}

// 连接同账号设备时放进密码字段的内容；令牌不合法时返回空。
inline std::string JoinPassword(const std::string &token) {
  return ValidToken(token) ? std::string(kJoinPrefix) + token : std::string();
}

inline bool Expired(const Credential &credential, int64_t now) {
  return credential.expires_at > 0 && credential.expires_at <= now;
}

// 去掉控制字符（含 ESC），防止其他设备的名称在终端里注入转义序列。
inline std::string PlainText(const std::string &text, size_t limit = 64) {
  std::string result;
  for (unsigned char c : text) {
    if (c < 0x20 || c == 0x7f)
      continue;
    result += static_cast<char>(c);
  }
  if (result.size() > limit) {
    size_t end = limit;
    while (end > 0 && (static_cast<unsigned char>(result[end]) & 0xc0) == 0x80)
      --end;
    result.resize(end);
  }
  return result;
}

// ---- 令牌存储（每个信令服务器一条记录）----

class CredentialStore {
public:
  static constexpr int kVersion = 1;

  // 容错解析：格式错误或令牌非法的记录一律丢弃，不抛异常。
  static CredentialStore Parse(const std::string &text) {
    CredentialStore store;
    const auto root = nlohmann::json::parse(text, nullptr, false);
    if (!root.is_object() || !root.contains("servers") ||
        !root["servers"].is_object())
      return store;
    for (const auto &item : root["servers"].items()) {
      const auto &value = item.value();
      if (!value.is_object())
        continue;
      Credential credential;
      const auto user = value.find("username");
      const auto token = value.find("token");
      if (user == value.end() || !user->is_string() || token == value.end() ||
          !token->is_string())
        continue;
      credential.username = user->get<std::string>();
      credential.token = token->get<std::string>();
      const auto expires = value.find("expires_at");
      if (expires != value.end() && expires->is_number_integer())
        credential.expires_at = expires->get<int64_t>();
      if (ValidUsername(credential.username) && ValidToken(credential.token))
        store.entries_[item.key()] = std::move(credential);
    }
    return store;
  }

  std::string Serialize() const {
    nlohmann::json servers = nlohmann::json::object();
    for (const auto &[key, credential] : entries_)
      servers[key] = {{"username", credential.username},
                      {"token", credential.token},
                      {"expires_at", credential.expires_at}};
    return nlohmann::json{{"version", kVersion}, {"servers", servers}}.dump(2) +
           "\n";
  }

  std::optional<Credential> Find(const std::string &key) const {
    const auto found = entries_.find(key);
    if (found == entries_.end())
      return std::nullopt;
    return found->second;
  }
  void Set(const std::string &key, Credential credential) {
    entries_[key] = std::move(credential);
  }
  bool Remove(const std::string &key) { return entries_.erase(key) != 0; }
  bool Empty() const { return entries_.empty(); }

private:
  std::map<std::string, Credential> entries_;
};

// ---- 请求构造（均不含 request_id 之外的状态）----

inline nlohmann::json LoginRequest(const std::string &request_id,
                                   const std::string &username,
                                   const std::string &password,
                                   bool registration) {
  return {{"type", registration ? "account_register" : "account_login"},
          {"request_id", request_id},
          {"username", username},
          {"password", password},
          {"bind_device", false},
          {"client", kClientLabel},
          {"device_name", kDeviceName}};
}

inline nlohmann::json LogoutRequest(const std::string &request_id,
                                    const std::string &token) {
  return {{"type", "account_logout"},
          {"request_id", request_id},
          {"account_token", token},
          {"unbind_device", false}};
}

inline nlohmann::json DevicesRequest(const std::string &request_id,
                                     const std::string &token) {
  return {{"type", "account_devices"},
          {"request_id", request_id},
          {"account_token", token}};
}

inline nlohmann::json ChangePasswordRequest(const std::string &request_id,
                                            const std::string &token,
                                            const std::string &old_password,
                                            const std::string &new_password) {
  return {{"type", "account_change_password"},
          {"request_id", request_id},
          {"account_token", token},
          {"old_password", old_password},
          {"new_password", new_password}};
}

inline nlohmann::json RemoveDeviceRequest(const std::string &request_id,
                                          const std::string &token,
                                          const std::string &device_id) {
  return {{"type", "account_remove_device"},
          {"request_id", request_id},
          {"account_token", token},
          {"device_id", device_id}};
}

// ---- 响应解析 ----

inline bool Succeeded(const nlohmann::json &reply) {
  return reply.is_object() && reply.value("status", "") == "success";
}

inline std::string ErrorCode(const nlohmann::json &reply) {
  if (!reply.is_object())
    return "SERVER_ERROR";
  const auto code = reply.value("error_code", "");
  return code.empty() ? "SERVER_ERROR" : code;
}

inline int RetryAfter(const nlohmann::json &reply) {
  const auto it = reply.find("retry_after");
  if (it == reply.end() || !it->is_number_integer())
    return 0;
  return static_cast<int>(std::clamp<int64_t>(it->get<int64_t>(), 0, 86400));
}

inline bool SessionInvalid(const nlohmann::json &reply) {
  return !Succeeded(reply) && ErrorCode(reply) == "ACCOUNT_SESSION_INVALID";
}

// 解析登录/注册成功响应；令牌缺失或非法时返回空。
inline std::optional<Credential> ParseLogin(const nlohmann::json &reply,
                                            const std::string &fallback_user) {
  if (!Succeeded(reply))
    return std::nullopt;
  Credential credential;
  credential.username = reply.value("username", fallback_user);
  credential.token = reply.value("account_token", "");
  const auto expires = reply.find("token_expires_at");
  if (expires != reply.end() && expires->is_number_integer())
    credential.expires_at = expires->get<int64_t>();
  if (!ValidUsername(credential.username) || !ValidToken(credential.token))
    return std::nullopt;
  return credential;
}

// 解析设备列表；不显示自身绑定标记（CLI 不是可被控设备）。
inline std::vector<Device> ParseDevices(const nlohmann::json &reply) {
  std::vector<Device> devices;
  if (!reply.is_object())
    return devices;
  const auto list = reply.find("devices");
  if (list == reply.end() || !list->is_array())
    return devices;
  for (const auto &item : *list) {
    if (!item.is_object() || !item.contains("id") || !item["id"].is_string())
      continue;
    Device device;
    device.id = PlainText(item["id"].get<std::string>(), 32);
    device.name = PlainText(item.value("name", ""));
    device.platform = PlainText(item.value("platform", ""), 16);
    device.version = PlainText(item.value("version", ""), 16);
    device.online = item.value("online", false);
    if (!device.id.empty())
      devices.push_back(std::move(device));
  }
  return devices;
}

// ---- 展示 ----

// 错误码 -> 面向用户的英文提示。password_change 表示“当前密码错误”的语境。
inline std::string DescribeError(const std::string &code, int retry_after = 0,
                                 bool password_change = false) {
  if (code == "INVALID_USERNAME")
    return "Username must be 3-32 characters: letters, digits, or _ . @ -";
  if (code == "INVALID_PASSWORD")
    return "Password must be 8-128 characters.";
  if (code == "ACCOUNT_EXISTS")
    return "That username is already registered.";
  if (code == "AUTHENTICATION_FAILED")
    return password_change ? "The current password is incorrect."
                           : "Incorrect username or password.";
  if (code == "AUTHENTICATION_THROTTLED" || code == "CREDENTIAL_RATE_LIMITED")
    return "Too many attempts" +
           (retry_after > 0
                ? "; try again in " + std::to_string(retry_after) + " seconds."
                : "; try again later.");
  if (code == "CREDENTIAL_SERVICE_BUSY")
    return "The server is busy; try again later.";
  if (code == "REGISTRATION_DISABLED")
    return "This server has disabled account registration.";
  if (code == "DEVICE_LIMIT")
    return "This account has reached its device limit.";
  if (code == "ACCOUNT_SESSION_INVALID")
    return "Your sign-in has expired; sign in again with "
           "'crossdesk-cli account login <username>'.";
  if (code == "NOT_SIGNED_IN")
    return "Not signed in; use 'crossdesk-cli account login <username>'.";
  if (code == "DEVICE_NOT_FOUND")
    return "That device is no longer in this account.";
  if (code == "TIMEOUT")
    return "The server did not respond; it may not support accounts yet.";
  if (code == "CONNECT_TIMEOUT")
    return "Timed out connecting to the signaling server.";
  if (code == "SIGNAL_FAILED")
    return "Could not sign in to the signaling server; check the server, "
           "port and network.";
  if (code == "SIGNAL_DISCONNECTED")
    return "Lost the connection to the signaling server.";
  if (code == "TLS_ERROR")
    return "TLS certificate verification failed for the signaling server.";
  if (code == "INTERRUPTED")
    return "Interrupted.";
  return "The operation failed; try again later.";
}

// 把 Unix 秒格式化为 UTC 日期 YYYY-MM-DD；无效值返回 "unknown"。
inline std::string FormatDate(int64_t epoch) {
  if (epoch <= 0)
    return "unknown";
  const std::time_t t = static_cast<std::time_t>(epoch);
  std::tm tm{};
#ifdef _WIN32
  if (gmtime_s(&tm, &t) != 0)
    return "unknown";
#else
  if (!gmtime_r(&t, &tm))
    return "unknown";
#endif
  char buffer[16];
  if (!std::strftime(buffer, sizeof(buffer), "%Y-%m-%d", &tm))
    return "unknown";
  return buffer;
}

// 设备表格：ID / NAME / PLATFORM / STATUS，按列宽左对齐。
inline std::string FormatDevices(const std::vector<Device> &devices) {
  if (devices.empty())
    return "No devices in this account yet.\n";
  size_t id = 2, name = 4, platform = 8;
  for (const auto &d : devices) {
    id = std::max(id, d.id.size());
    name = std::max(name, d.name.size());
    platform = std::max(platform, d.platform.size());
  }
  const auto pad = [](std::string text, size_t width) {
    if (text.size() < width)
      text.append(width - text.size(), ' ');
    return text;
  };
  std::string out = pad("ID", id) + "  " + pad("NAME", name) + "  " +
                    pad("PLATFORM", platform) + "  STATUS\n";
  for (const auto &d : devices)
    out += pad(d.id, id) + "  " + pad(d.name, name) + "  " +
           pad(d.platform, platform) + "  " + (d.online ? "online" : "offline") +
           "\n";
  return out;
}

// 脚本使用的设备列表 JSON；不包含令牌。
inline nlohmann::json DevicesJson(const std::string &username,
                                  const std::vector<Device> &devices) {
  nlohmann::json list = nlohmann::json::array();
  for (const auto &d : devices)
    list.push_back({{"id", d.id},
                    {"name", d.name},
                    {"platform", d.platform},
                    {"version", d.version},
                    {"online", d.online}});
  return {{"username", username}, {"devices", list}};
}

} // namespace crossdesk::cli::account

#endif
