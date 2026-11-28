// AccountState 与 ConnectionAuthState 账号授权路径的单元测试。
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

  AccountState account;
  Expect(!account.Get(start).loaded && !account.Authorizes("123456789"),
         "a new state is not loaded and authorizes nothing");

  // 登录请求生成与并发保护
  const auto login = account.Login("alice", "password123", false, "PC", start);
  Expect(login.value("type", "") == "account_login" &&
             login.value("username", "") == "alice" &&
             login.value("device_name", "") == "PC" && login.contains("request_id"),
         "login builds an account_login request");
  Expect(account.Login("alice", "password123", true, "PC", start).is_null(),
         "a second request is refused while one is pending");
  Expect(account.Get(start).busy, "login marks the state busy");

  // 不匹配的响应被忽略
  Expect(account.Receive({{"type", "account_login"}, {"request_id", "other"},
                          {"status", "success"}}),
         "account messages are consumed even with another request id");
  Expect(account.Get(start).busy, "a mismatched response does not finish the request");

  // 失败响应
  Expect(account.Receive({{"type", "account_login"}, {"request_id", login["request_id"]},
                          {"status", "failed"}, {"error_code", "AUTHENTICATION_FAILED"}}),
         "failure response is consumed");
  auto snapshot = account.Get(start);
  Expect(!snapshot.busy && !snapshot.logged_in &&
             snapshot.error == "AUTHENTICATION_FAILED",
         "failure response records the error code");

  // 成功响应触发设备列表刷新
  const auto retry = account.Login("alice", "password123", false, "PC", start);
  bool refresh = false;
  account.Receive({{"type", "account_login"}, {"request_id", retry["request_id"]},
                   {"status", "success"}, {"username", "alice"}}, &refresh);
  snapshot = account.Get(start);
  Expect(refresh && snapshot.logged_in && snapshot.username == "alice" &&
             snapshot.error.empty(),
         "successful login updates the state and requests a refresh");

  // 设备列表
  const auto list = account.Refresh("PC");
  Expect(list.value("type", "") == "account_devices", "refresh builds an account_devices request");
  account.Receive({{"type", "account_devices"}, {"request_id", list["request_id"]},
                   {"status", "success"}, {"logged_in", true}, {"username", "alice"},
                   {"devices", json::array({
                       {{"id", "111111111"}, {"name", "PC"}, {"online", true}, {"self", true}},
                       {{"id", "222222222"}, {"name", "Laptop"}, {"platform", "macos"},
                        {"online", false}, {"self", false}},
                       {{"name", "invalid"}}})}});
  snapshot = account.Get(start);
  Expect(snapshot.loaded && snapshot.devices.size() == 2,
         "device list keeps valid entries only");
  Expect(account.Authorizes("222222222"), "another account device is authorized");
  Expect(!account.Authorizes("111111111"), "the local device is never authorized");
  Expect(!account.Authorizes("333333333"), "devices outside the account are not authorized");
  Expect(account.DeviceIds().size() == 1 && account.DeviceIds()[0] == "222222222",
         "presence subscription contains only remote account devices");

  // 过期的刷新响应被忽略
  const auto stale = list["request_id"].get<std::string>();
  account.Refresh("PC");
  account.Receive({{"type", "account_devices"}, {"request_id", stale},
                   {"status", "success"}, {"logged_in", false}});
  Expect(account.Get(start).logged_in, "a stale device list response is ignored");

  // 在线状态推送
  const auto before = account.Get(start).version;
  account.SetOnline("222222222", true);
  snapshot = account.Get(start);
  Expect(snapshot.version != before && snapshot.devices[1].online,
         "presence updates change device online state");

  // 超时
  const auto logout = account.Logout(start);
  Expect(logout.value("type", "") == "account_logout", "logout builds an account_logout request");
  snapshot = account.Get(start + std::chrono::seconds(16));
  Expect(!snapshot.busy && snapshot.error == "TIMEOUT", "unanswered requests time out");

  // 退出登录
  const auto logout2 = account.Logout(start);
  account.Receive({{"type", "account_logout"}, {"request_id", logout2["request_id"]},
                   {"status", "success"}});
  snapshot = account.Get(start);
  Expect(!snapshot.logged_in && snapshot.devices.empty() && !account.Authorizes("222222222"),
         "logout clears the account and its devices");

  // 断开连接时结束进行中的请求
  account.Login("alice", "password123", false, "PC", start);
  account.Disconnected();
  snapshot = account.Get(start);
  Expect(!snapshot.busy && snapshot.error == "SIGNAL_DISCONNECTED",
         "disconnect finishes a pending request");
  account.ClearError();
  Expect(account.Get(start).error.empty(), "errors can be cleared");

  // 非账号消息不处理
  Expect(!account.Receive({{"type", "presence"}}), "non-account messages are not consumed");

  if (failures) std::cerr << failures << " failure(s)\n";
  return failures ? 1 : 0;
}
