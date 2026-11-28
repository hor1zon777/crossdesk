// 账号逻辑（令牌存储、请求构造、响应解析、错误文案）的纯逻辑测试。
#include <account_logic.h>

#include <iostream>
#include <string>

namespace {
using namespace crossdesk::cli::account;
using nlohmann::json;

bool Expect(bool condition, const char *message) {
  if (condition)
    return true;
  std::cerr << message << '\n';
  return false;
}

const std::string kToken(64, 'a');
} // namespace

int main() {
  bool ok = true;

  // 输入校验
  ok &= Expect(ValidUsername("alice") && ValidUsername("a.b_c-d@x") &&
                   !ValidUsername("ab") && !ValidUsername(std::string(33, 'a')) &&
                   !ValidUsername("bad name") && !ValidUsername("用户名abc"),
               "username validation changed");
  ok &= Expect(ValidPassword("12345678") && !ValidPassword("1234567") &&
                   !ValidPassword(std::string(129, 'x')) &&
                   !ValidPassword(std::string("abc\0defgh", 9)),
               "password validation changed");
  ok &= Expect(ValidToken(kToken) && !ValidToken(std::string(63, 'a')) &&
                   !ValidToken(std::string(64, 'A')) &&
                   !ValidToken(std::string(63, 'a') + "g"),
               "token validation changed");
  ok &= Expect(ValidDeviceId("123456789") && !ValidDeviceId("") &&
                   !ValidDeviceId("12 3") && !ValidDeviceId(std::string(33, '1')),
               "device id validation changed");

  // 连接密码字段
  ok &= Expect(JoinPassword(kToken) == "acct-v1:" + kToken &&
                   JoinPassword("bad").empty(),
               "join password format changed");
  ok &= Expect(StoreKey("API.CrossDesk.cn", 9099) == "api.crossdesk.cn:9099",
               "store key should lowercase host");

  // 过期判断
  ok &= Expect(!Expired({"alice", kToken, 0}, 100) &&
                   !Expired({"alice", kToken, 101}, 100) &&
                   Expired({"alice", kToken, 100}, 100),
               "expiry check changed");

  // 请求构造：CLI 必须 bind_device=false、client=cli
  const auto login = LoginRequest("account-1", "alice", "secret123", false);
  ok &= Expect(login["type"] == "account_login" && login["bind_device"] == false &&
                   login["client"] == "cli" && login["request_id"] == "account-1" &&
                   login["username"] == "alice" && login["password"] == "secret123",
               "login request changed");
  ok &= Expect(LoginRequest("r", "alice", "secret123", true)["type"] ==
                   "account_register",
               "register request type changed");
  const auto logout = LogoutRequest("o1", kToken);
  ok &= Expect(logout["type"] == "account_logout" &&
                   logout["account_token"] == kToken &&
                   logout["unbind_device"] == false,
               "logout request changed");
  ok &= Expect(DevicesRequest("l1", kToken)["type"] == "account_devices",
               "devices request changed");
  const auto passwd = ChangePasswordRequest("c1", kToken, "old-pass1", "new-pass2");
  ok &= Expect(passwd["type"] == "account_change_password" &&
                   passwd["old_password"] == "old-pass1" &&
                   passwd["new_password"] == "new-pass2",
               "change password request changed");
  const auto remove = RemoveDeviceRequest("r1", kToken, "123456789");
  ok &= Expect(remove["type"] == "account_remove_device" &&
                   remove["device_id"] == "123456789",
               "remove device request changed");

  // 登录响应解析
  json reply = {{"type", "account_login"}, {"status", "success"},
                {"username", "alice"}, {"account_token", kToken},
                {"token_expires_at", 1790000000}, {"device_bound", false}};
  const auto credential = ParseLogin(reply, "fallback");
  ok &= Expect(credential && credential->username == "alice" &&
                   credential->token == kToken &&
                   credential->expires_at == 1790000000,
               "login response parse changed");
  reply["account_token"] = "short";
  ok &= Expect(!ParseLogin(reply, "alice"), "invalid token must be rejected");
  ok &= Expect(!ParseLogin({{"status", "failed"}, {"error_code", "AUTHENTICATION_FAILED"}},
                           "alice"),
               "failed login must not yield credentials");

  // 错误码与重试时间
  const json throttled = {{"status", "failed"},
                          {"error_code", "AUTHENTICATION_THROTTLED"},
                          {"retry_after", 12}};
  ok &= Expect(!Succeeded(throttled) && ErrorCode(throttled) == "AUTHENTICATION_THROTTLED" &&
                   RetryAfter(throttled) == 12 &&
                   DescribeError("AUTHENTICATION_THROTTLED", 12).find("12 seconds") !=
                       std::string::npos,
               "throttle handling changed");
  ok &= Expect(ErrorCode(json{{"status", "failed"}}) == "SERVER_ERROR",
               "missing error_code should map to SERVER_ERROR");
  ok &= Expect(SessionInvalid({{"status", "failed"}, {"error_code", "ACCOUNT_SESSION_INVALID"}}) &&
                   !SessionInvalid({{"status", "success"}}),
               "session invalid detection changed");
  ok &= Expect(DescribeError("AUTHENTICATION_FAILED", 0, true) !=
                   DescribeError("AUTHENTICATION_FAILED", 0, false),
               "password change error context changed");
  ok &= Expect(DescribeError("SOMETHING_NEW") == DescribeError("SERVER_ERROR"),
               "unknown errors should share the generic message");

  // 设备列表解析与展示：控制字符被剔除，缺字段容错
  const json list = {{"status", "success"}, {"logged_in", true},
                     {"devices",
                      {{{"id", "123456789"}, {"name", "Office\x1b[31m-PC"},
                        {"platform", "windows"}, {"version", "1.7.7"},
                        {"online", true}, {"self", false}},
                       {{"id", "987654321"}},
                       {{"name", "no id"}},
                       42}}};
  const auto devices = ParseDevices(list);
  ok &= Expect(devices.size() == 2 && devices[0].name == "Office[31m-PC" &&
                   devices[0].online && !devices[1].online,
               "device list parse changed");
  const auto table = FormatDevices(devices);
  ok &= Expect(table.find("ID") == 0 && table.find("online") != std::string::npos &&
                   table.find("offline") != std::string::npos &&
                   table.find('\x1b') == std::string::npos,
               "device table changed");
  ok &= Expect(FormatDevices({}).find("No devices") == 0, "empty table changed");
  const auto devices_json = DevicesJson("alice", devices);
  ok &= Expect(devices_json["devices"].size() == 2 &&
                   devices_json.dump().find(kToken) == std::string::npos,
               "devices json changed");

  // 令牌存储：往返、过滤非法记录、按服务器区分
  CredentialStore store;
  store.Set("api.crossdesk.cn:9099", {"alice", kToken, 1790000000});
  store.Set("self.example:9099", {"bob", std::string(64, 'b'), 0});
  const auto text = store.Serialize();
  const auto loaded = CredentialStore::Parse(text);
  const auto a = loaded.Find("api.crossdesk.cn:9099");
  ok &= Expect(a && a->username == "alice" && a->token == kToken &&
                   a->expires_at == 1790000000 &&
                   loaded.Find("self.example:9099")->username == "bob" &&
                   !loaded.Find("other:1"),
               "store round trip changed");
  ok &= Expect(CredentialStore::Parse("not json").Empty() &&
                   CredentialStore::Parse("{}").Empty() &&
                   CredentialStore::Parse(R"({"servers":{"x:1":{"username":"alice","token":"zz"}}})")
                       .Empty() &&
                   CredentialStore::Parse(R"({"servers":{"x:1":5}})").Empty(),
               "store should drop invalid data");
  CredentialStore removable = loaded;
  ok &= Expect(removable.Remove("api.crossdesk.cn:9099") &&
                   !removable.Remove("api.crossdesk.cn:9099") &&
                   !removable.Find("api.crossdesk.cn:9099") &&
                   removable.Find("self.example:9099"),
               "store remove changed");

  // 日期格式
  ok &= Expect(FormatDate(0) == "unknown" && FormatDate(1790000000) == "2026-09-21",
               "date format changed");

  return ok ? 0 : 1;
}
