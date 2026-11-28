// AccountState 单元测试：令牌登录、设备列表、账号授权连接、修改密码、移除设备、令牌失效。
#include <iostream>
#include <string>

#include "account_state.h"

namespace {

int failures = 0;

void Expect(bool condition, const char* message) {
  if (condition) return;
  std::cerr << "FAIL: " << message << '\n';
  ++failures;
}

}  // namespace

int main() {
  using crossdesk::AccountState;
  using nlohmann::json;
  const auto start = AccountState::Clock::time_point{} + std::chrono::hours(1);
  const std::string token(64, 'a');

  AccountState account;
  Expect(!account.Get(start).loaded && !account.Authorizes("123456789"),
         "a new state is not loaded and authorizes nothing");
  Expect(account.JoinPassword().empty(), "no token means the device-key join path");

  // 登录请求生成与并发保护
  const auto login = account.Login("alice", "password123", false, "PC", start);
  Expect(login.value("type", "") == "account_login" &&
             login.value("username", "") == "alice" && login.value("bind_device", false) &&
             login.value("device_name", "") == "PC" && login.contains("request_id"),
         "login builds an account_login request that binds this desktop");
  Expect(account.Login("alice", "password123", true, "PC", start).is_null(),
         "a second request is refused while one is pending");

  account.Receive({{"type", "account_login"}, {"request_id", "other"}, {"status", "success"}});
  Expect(account.Get(start).busy, "a mismatched response does not finish the request");

  account.Receive({{"type", "account_login"}, {"request_id", login["request_id"]},
                   {"status", "failed"}, {"error_code", "AUTHENTICATION_FAILED"}});
  auto snapshot = account.Get(start);
  Expect(!snapshot.busy && !snapshot.logged_in && snapshot.error == "AUTHENTICATION_FAILED",
         "failure response records the error code");

  // 成功响应保存令牌并要求持久化
  const auto retry = account.Login("alice", "password123", false, "PC", start);
  bool refresh = false;
  account.Receive({{"type", "account_login"}, {"request_id", retry["request_id"]},
                   {"status", "success"}, {"username", "alice"}, {"account_token", token},
                   {"device_bound", true}}, &refresh);
  snapshot = account.Get(start);
  AccountState::Credential saved;
  Expect(refresh && snapshot.logged_in && snapshot.device_bound && snapshot.username == "alice",
         "successful login updates the state and requests a refresh");
  Expect(account.TakeCredentialChange(&saved) && saved.token == token && saved.username == "alice",
         "a new token is reported for persistence");
  Expect(!account.TakeCredentialChange(&saved), "credential changes are reported once");
  Expect(account.JoinPassword() == "acct-v1:" + token, "joins carry the account token");

  // 设备列表请求携带令牌
  const auto list = account.Refresh("PC");
  Expect(list.value("type", "") == "account_devices" && list.value("account_token", "") == token,
         "refresh carries the token");
  account.Receive({{"type", "account_devices"}, {"request_id", list["request_id"]},
                   {"status", "success"}, {"logged_in", true}, {"username", "alice"},
                   {"device_bound", true},
                   {"devices", json::array({
                       {{"id", "111111111"}, {"name", "PC"}, {"online", true}, {"self", true}},
                       {{"id", "222222222"}, {"name", "Laptop"}, {"platform", "macos"},
                        {"online", false}, {"self", false}},
                       {{"name", "invalid"}}})}});
  snapshot = account.Get(start);
  Expect(snapshot.loaded && snapshot.devices.size() == 2, "device list keeps valid entries only");
  Expect(account.Authorizes("222222222"), "another account device is authorized");
  Expect(!account.Authorizes("111111111"), "the local device is never authorized");
  Expect(!account.Authorizes("333333333"), "devices outside the account are not authorized");
  Expect(account.DeviceIds().size() == 1 && account.DeviceIds()[0] == "222222222",
         "presence subscription contains only remote account devices");

  const auto stale = list["request_id"].get<std::string>();
  account.Refresh("PC");
  account.Receive({{"type", "account_devices"}, {"request_id", stale},
                   {"status", "success"}, {"logged_in", false}});
  Expect(account.Get(start).logged_in, "a stale device list response is ignored");

  const auto before = account.Get(start).version;
  account.SetOnline("222222222", true);
  snapshot = account.Get(start);
  Expect(snapshot.version != before && snapshot.devices[1].online,
         "presence updates change device online state");

  // 修改密码
  const auto change = account.ChangePassword("password123", "new-password", start);
  Expect(change.value("type", "") == "account_change_password" &&
             change.value("account_token", "") == token &&
             change.value("new_password", "") == "new-password",
         "change password builds a request with the token");
  account.Receive({{"type", "account_change_password"}, {"request_id", change["request_id"]},
                   {"status", "success"}});
  snapshot = account.Get(start);
  Expect(snapshot.logged_in && snapshot.notice == "PASSWORD_CHANGED" &&
             account.JoinPassword() == "acct-v1:" + token,
         "a password change keeps the current token and reports a notice");

  // 移除设备
  const auto remove = account.RemoveDevice("222222222", start);
  Expect(remove.value("type", "") == "account_remove_device" &&
             remove.value("device_id", "") == "222222222",
         "remove device builds a request");
  refresh = false;
  account.Receive({{"type", "account_remove_device"}, {"request_id", remove["request_id"]},
                   {"status", "success"}}, &refresh);
  Expect(refresh && account.Get(start).notice == "DEVICE_REMOVED",
         "device removal reports a notice and requests a refresh");

  // 超时
  account.Logout(start);
  snapshot = account.Get(start + std::chrono::seconds(16));
  Expect(!snapshot.busy && snapshot.error == "TIMEOUT", "unanswered requests time out");

  // 令牌失效：本地退出并清除凭据
  const auto check = account.Refresh("PC");
  account.Receive({{"type", "account_devices"}, {"request_id", check["request_id"]},
                   {"status", "failed"}, {"error_code", "ACCOUNT_SESSION_INVALID"}});
  snapshot = account.Get(start);
  Expect(!snapshot.logged_in && snapshot.error == "ACCOUNT_SESSION_INVALID" &&
             account.JoinPassword().empty() && !account.Authorizes("222222222"),
         "an invalid token signs the client out");
  Expect(account.TakeCredentialChange(&saved) && saved.token.empty(),
         "an invalidated token is removed from storage");

  // 恢复已保存的令牌（例如启动或切换服务器）
  account.Restore({"bob", token});
  snapshot = account.Get(start);
  Expect(!snapshot.loaded && !snapshot.logged_in && account.JoinPassword() == "acct-v1:" + token &&
             !account.TakeCredentialChange(&saved),
         "restoring a credential waits for server confirmation");
  const auto logout = account.Logout(start);
  Expect(logout.value("account_token", "") == token, "logout revokes the stored token");
  account.Receive({{"type", "account_logout"}, {"request_id", logout["request_id"]},
                   {"status", "success"}});
  Expect(!account.Get(start).logged_in && account.TakeCredentialChange(&saved) &&
             saved.token.empty(),
         "logout clears the stored credential");

  // 断开连接时结束进行中的请求
  account.Login("alice", "password123", false, "PC", start);
  account.Disconnected();
  snapshot = account.Get(start);
  Expect(!snapshot.busy && snapshot.error == "SIGNAL_DISCONNECTED",
         "disconnect finishes a pending request");
  account.ClearError();
  Expect(account.Get(start).error.empty(), "errors can be cleared");

  Expect(!account.Receive({{"type", "presence"}}), "non-account messages are not consumed");

  if (failures) std::cerr << failures << " failure(s)\n";
  return failures ? 1 : 0;
}
