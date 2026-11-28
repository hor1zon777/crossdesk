#include "account_commands.h"
#include "account_client.h"
#include "account_logic.h"
#include "terminal_io.h"
#include <chrono>
#include <controller_session.h>
#include <cstdlib>
#include <filesystem>
#include <iostream>
#include <memory>
#include <stdexcept>

namespace crossdesk::cli {
namespace {
using nlohmann::json;
namespace acct = account;

constexpr char kPasswordEnv[] = "CROSSDESK_ACCOUNT_PASSWORD";
constexpr char kNewPasswordEnv[] = "CROSSDESK_ACCOUNT_NEW_PASSWORD";
constexpr char kConfigEnv[] = "CROSSDESK_CLI_CONFIG_DIR";

// 面向用户的命令错误；code 为服务器错误码或本地错误码。
struct CommandError : std::runtime_error {
  std::string code;
  bool diagnostics;
  explicit CommandError(const std::string &message, std::string c = {},
                        bool d = false)
      : std::runtime_error(message), code(std::move(c)), diagnostics(d) {}
};

std::string Env(const char *name) {
  const auto *value = std::getenv(name);
  return value ? value : "";
}

// 尽力清除内存中的秘密（不保证编译器之外的拷贝）。
void Scrub(std::string &secret) {
  volatile char *p = secret.empty() ? nullptr : &secret[0];
  for (size_t i = 0; i < secret.size(); ++i)
    p[i] = 0;
  secret.clear();
}
struct SecretGuard {
  std::string &value;
  ~SecretGuard() { Scrub(value); }
};

// 保存真实的标准输出/错误。网络命令会把库的输出重定向到日志，结果只经这里输出。
struct Console {
  int out, err;
  Console() : out(Duplicate(1)), err(Duplicate(2)) {
    if (out < 0 || err < 0)
      throw std::runtime_error("cannot preserve output channel");
  }
  ~Console() {
    Close(out);
    Close(err);
  }
  static void Put(int fd, const std::string &text) {
    size_t offset = 0;
    while (offset < text.size()) {
      const auto n = Write(fd, text.data() + offset, text.size() - offset);
      if (n <= 0)
        break;
      offset += size_t(n);
    }
  }
  void Out(const std::string &text) const { Put(out, text); }
  void Err(const std::string &text) const { Put(err, text); }
};

struct Args {
  std::string host = SessionOptions{}.host;
  int port = SessionOptions{}.port;
  bool registration = false, password_stdin = false, json = false;
  std::vector<std::string> positional;
};

Args ParseArgs(int argc, char **argv, int first, const char *command) {
  Args args;
  const std::string name = command;
  for (int i = first; i < argc; ++i) {
    const std::string a = argv[i];
    if (a == "--register" && name == "login")
      args.registration = true;
    else if (a == "--password-stdin" && (name == "login" || name == "passwd"))
      args.password_stdin = true;
    else if (a == "--json" && (name == "devices" || name == "status"))
      args.json = true;
    else if (a == "--server" || a == "--port") {
      if (i + 1 >= argc)
        throw CommandError("option value missing");
      const std::string value = argv[++i];
      if (a == "--server") {
        args.host = value;
      } else {
        size_t used = 0;
        int port = 0;
        try {
          port = std::stoi(value, &used);
        } catch (const std::exception &) {
          used = 0;
        }
        if (used != value.size() || port < 1 || port > 65535)
          throw CommandError("numeric option out of range");
        args.port = port;
      }
    } else if (a.rfind("--", 0) == 0)
      throw CommandError("unsupported option for account " + name + ": " + a);
    else
      args.positional.push_back(a);
  }
  return args;
}

std::string StorePath() {
  const auto directory = Env(kConfigEnv);
  return (directory.empty() ? ConfigDir() : directory) + "/account.json";
}
acct::CredentialStore LoadStore() {
  std::string text;
  if (!ReadPrivateFile(StorePath(), text))
    return {};
  return acct::CredentialStore::Parse(text);
}
void SaveStore(const acct::CredentialStore &store) {
  WritePrivateFile(StorePath(), store.Serialize());
}

// 读取一行标准输入（用于脚本），去掉行尾的 CR/LF。
std::string StdinLine() {
  std::string line;
  if (!std::getline(std::cin, line))
    throw CommandError("no password on standard input");
  if (!line.empty() && line.back() == '\r')
    line.pop_back();
  if (line.size() > 256)
    throw CommandError("password input is too long");
  return line;
}

// 按优先级读取秘密：标准输入（--password-stdin）> 环境变量 > 终端无回显提示。
// prompted 记录是否走了交互提示，用于决定是否要求确认输入。
std::string ReadSecret(const Args &args, const char *prompt, const char *env,
                       bool &prompted) {
  if (args.password_stdin)
    return StdinLine();
  auto value = Env(env);
  if (!value.empty())
    return value;
  try {
    auto secret = Password(prompt);
    prompted = true;
    return secret;
  } catch (const std::exception &e) {
    if (interrupted)
      throw CommandError("Interrupted.", "INTERRUPTED");
    throw CommandError(std::string(e.what()) + "; for non-interactive use, pass --password-stdin or set " + env);
  }
}

// 网络命令的一次短连接：库日志写入私有临时目录，成功后尽力清理。
class Session {
public:
  explicit Session(const Args &args) {
    log_directory_ = Logs();
    const int log = OpenLog(log_directory_ + "/account.log");
    if (log < 0 || Redirect(log, 1) < 0 || Redirect(log, 2) < 0) {
      if (log >= 0)
        Close(log);
      throw std::runtime_error("cannot open diagnostic log");
    }
    Close(log);
    client_ = std::make_unique<AccountClient>(args.host, args.port,
                                              log_directory_);
  }
  ~Session() {
    client_.reset();
    if (!keep_logs_) {
      std::error_code ignored;
      std::filesystem::remove_all(std::filesystem::u8path(log_directory_),
                                  ignored);
    }
  }
  // 连接类错误保留日志并附上目录，其余错误原样抛出。
  [[noreturn]] void Rethrow(const CommandError &e) {
    if (!e.diagnostics)
      throw;
    keep_logs_ = true;
    throw CommandError(std::string(e.what()) + "\nDiagnostics: " +
                           log_directory_,
                       e.code, false);
  }

  void Connect() {
    const auto code = client_->Connect();
    if (!code.empty())
      throw CommandError(acct::DescribeError(code), code,
                         code != "INTERRUPTED");
  }
  json Request(const json &request, int timeout_seconds = 15) {
    return client_->Request(request, std::chrono::seconds(timeout_seconds));
  }
  std::string NextId() { return "account-" + std::to_string(++sequence_); }

private:
  std::string log_directory_;
  std::unique_ptr<AccountClient> client_;
  bool keep_logs_ = false;
  int sequence_ = 0;
};

// 把失败响应转成异常。
[[noreturn]] void ThrowReply(const json &reply, bool password_change = false) {
  const auto code = acct::ErrorCode(reply);
  const bool network = code == "TIMEOUT" || code == "SIGNAL_DISCONNECTED" ||
                       code == "SIGNAL_FAILED" || code == "TLS_ERROR";
  throw CommandError(
      acct::DescribeError(code, acct::RetryAfter(reply), password_change), code,
      network);
}

std::string Server(const Args &args) {
  return acct::StoreKey(args.host, args.port);
}

// 取已保存的凭据；没有则提示先登录。
acct::Credential RequireCredential(const acct::CredentialStore &store,
                                   const Args &args) {
  const auto credential = store.Find(Server(args));
  if (!credential)
    throw CommandError(acct::DescribeError("NOT_SIGNED_IN"), "NOT_SIGNED_IN");
  return *credential;
}

// 令牌已被服务器判定失效：清除本地记录。
void ForgetCredential(acct::CredentialStore &store, const Args &args) {
  if (store.Remove(Server(args))) {
    try {
      SaveStore(store);
    } catch (const std::exception &) {
      // 无法写盘时仍向用户报告失效，不掩盖原始错误。
    }
  }
}

int Login(const Args &args, const Console &console) {
  if (args.positional.size() != 1)
    throw CommandError("usage: crossdesk-cli account login [--register] "
                       "[--password-stdin] [--server host] [--port n] <username>");
  const auto &username = args.positional[0];
  if (!acct::ValidUsername(username))
    throw CommandError(acct::DescribeError("INVALID_USERNAME"));
  bool prompted = false;
  std::string password = ReadSecret(args, "Account password: ", kPasswordEnv,
                                    prompted);
  SecretGuard guard{password};
  if (args.registration) {
    if (!acct::ValidPassword(password))
      throw CommandError(acct::DescribeError("INVALID_PASSWORD"));
    if (prompted) {
      bool ignored = false;
      std::string confirm =
          ReadSecret(args, "Confirm password: ", kPasswordEnv, ignored);
      SecretGuard confirm_guard{confirm};
      if (confirm != password)
        throw CommandError("The two passwords do not match.");
    }
  } else if (password.empty()) {
    throw CommandError(acct::DescribeError("AUTHENTICATION_FAILED"));
  }
  // 先读取现有存储，存储不可用时在联网前就报错。
  auto store = LoadStore();
  const auto previous = store.Find(Server(args));
  Session session(args);
  try {
    session.Connect();
    auto request = acct::LoginRequest(session.NextId(), username, password,
                                      args.registration);
    const auto reply = session.Request(request);
    Scrub(request["password"].get_ref<std::string &>());
    const auto credential = acct::ParseLogin(reply, username);
    if (!credential) {
      if (acct::Succeeded(reply))
        throw CommandError("The server returned an invalid sign-in response.");
      ThrowReply(reply);
    }
    store.Set(Server(args), *credential);
    try {
      SaveStore(store);
    } catch (const std::exception &) {
      // 令牌无法保存就不留下孤立的服务器会话。
      session.Request(acct::LogoutRequest(session.NextId(), credential->token),
                      5);
      throw;
    }
    // 替换旧令牌后撤销旧会话（尽力而为）。
    if (previous && previous->token != credential->token)
      session.Request(acct::LogoutRequest(session.NextId(), previous->token),
                      5);
    console.Out(std::string(args.registration ? "Registered and signed in as "
                                              : "Signed in as ") +
                credential->username + " on " + Server(args) + ".\n");
    return 0;
  } catch (const CommandError &e) {
    session.Rethrow(e);
  }
}

int Logout(const Args &args, const Console &console) {
  if (!args.positional.empty())
    throw CommandError("usage: crossdesk-cli account logout [--server host] [--port n]");
  auto store = LoadStore();
  const auto credential = store.Find(Server(args));
  if (!credential) {
    console.Out("Not signed in on " + Server(args) + ".\n");
    return 0;
  }
  // 无论服务器是否可达都先清除本地令牌，再尽力撤销服务器会话。
  store.Remove(Server(args));
  SaveStore(store);
  console.Out("Signed out " + credential->username + " on " + Server(args) +
              ".\n");
  try {
    Session session(args);
    session.Connect();
    const auto reply = session.Request(
        acct::LogoutRequest(session.NextId(), credential->token), 10);
    if (!acct::Succeeded(reply))
      console.Err("Warning: the server did not confirm the sign-out; the "
                  "session will expire on its own.\n");
  } catch (const std::exception &) {
    console.Err("Warning: could not reach the server to end the session; the "
                "local sign-in was removed and the session will expire on its "
                "own.\n");
  }
  return 0;
}

int Status(const Args &args, const Console &console) {
  if (!args.positional.empty())
    throw CommandError("usage: crossdesk-cli account status [--json] [--server host] [--port n]");
  const auto store = LoadStore();
  const auto credential = store.Find(Server(args));
  const auto now = static_cast<int64_t>(std::time(nullptr));
  const bool signed_in = credential && !acct::Expired(*credential, now);
  if (args.json) {
    json out = {{"server", Server(args)}, {"signed_in", signed_in}};
    if (credential) {
      out["username"] = credential->username;
      out["expires_at"] = credential->expires_at;
    }
    console.Out(out.dump() + "\n");
  } else if (!credential) {
    console.Out("Not signed in on " + Server(args) + ".\n");
  } else if (!signed_in) {
    console.Out("Sign-in for " + credential->username + " on " + Server(args) +
                " expired on " + acct::FormatDate(credential->expires_at) +
                " (UTC); sign in again.\n");
  } else {
    console.Out("Signed in as " + credential->username + "\nServer:  " +
                Server(args) + "\nExpires: " +
                acct::FormatDate(credential->expires_at) + " (UTC)\n");
  }
  return signed_in ? 0 : 1;
}

int Devices(const Args &args, const Console &console) {
  if (!args.positional.empty())
    throw CommandError("usage: crossdesk-cli account devices [--json] [--server host] [--port n]");
  auto store = LoadStore();
  const auto credential = RequireCredential(store, args);
  Session session(args);
  try {
    session.Connect();
    const auto reply = session.Request(
        acct::DevicesRequest(session.NextId(), credential.token));
    if (acct::SessionInvalid(reply))
      ForgetCredential(store, args);
    if (!acct::Succeeded(reply))
      ThrowReply(reply);
    if (!reply.value("logged_in", false))
      throw CommandError(acct::DescribeError("ACCOUNT_SESSION_INVALID"),
                         "ACCOUNT_SESSION_INVALID");
    const auto devices = acct::ParseDevices(reply);
    const auto username = reply.value("username", credential.username);
    if (args.json)
      console.Out(acct::DevicesJson(username, devices).dump() + "\n");
    else
      console.Out("Account: " + acct::PlainText(username, 32) + "\n\n" +
                  acct::FormatDevices(devices));
    return 0;
  } catch (const CommandError &e) {
    session.Rethrow(e);
  }
}

int ChangePassword(const Args &args, const Console &console) {
  if (!args.positional.empty())
    throw CommandError("usage: crossdesk-cli account passwd [--password-stdin] [--server host] [--port n]");
  auto store = LoadStore();
  const auto credential = RequireCredential(store, args);
  bool prompted = false;
  std::string old_password =
      ReadSecret(args, "Current password: ", kPasswordEnv, prompted);
  SecretGuard old_guard{old_password};
  bool new_prompted = false;
  std::string new_password =
      ReadSecret(args, "New password: ", kNewPasswordEnv, new_prompted);
  SecretGuard new_guard{new_password};
  if (!acct::ValidPassword(new_password))
    throw CommandError(acct::DescribeError("INVALID_PASSWORD"));
  if (new_prompted) {
    bool ignored = false;
    std::string confirm =
        ReadSecret(args, "Confirm new password: ", kNewPasswordEnv, ignored);
    SecretGuard confirm_guard{confirm};
    if (confirm != new_password)
      throw CommandError("The two passwords do not match.");
  }
  Session session(args);
  try {
    session.Connect();
    auto request = acct::ChangePasswordRequest(session.NextId(),
                                               credential.token, old_password,
                                               new_password);
    const auto reply = session.Request(request);
    Scrub(request["old_password"].get_ref<std::string &>());
    Scrub(request["new_password"].get_ref<std::string &>());
    if (acct::SessionInvalid(reply))
      ForgetCredential(store, args);
    if (!acct::Succeeded(reply))
      ThrowReply(reply, true);
    console.Out("Password changed. Other signed-in clients were signed out.\n");
    return 0;
  } catch (const CommandError &e) {
    session.Rethrow(e);
  }
}

int Remove(const Args &args, const Console &console) {
  if (args.positional.size() != 1)
    throw CommandError("usage: crossdesk-cli account remove [--server host] [--port n] <device-id>");
  const auto &device = args.positional[0];
  if (!acct::ValidDeviceId(device))
    throw CommandError("Invalid device ID.");
  auto store = LoadStore();
  const auto credential = RequireCredential(store, args);
  Session session(args);
  try {
    session.Connect();
    const auto reply = session.Request(
        acct::RemoveDeviceRequest(session.NextId(), credential.token, device));
    if (acct::SessionInvalid(reply))
      ForgetCredential(store, args);
    if (!acct::Succeeded(reply))
      ThrowReply(reply);
    console.Out("Removed device " + device + " from the account.\n");
    return 0;
  } catch (const CommandError &e) {
    session.Rethrow(e);
  }
}
} // namespace

const char *AccountHelp() {
  return R"(crossdesk-cli account login [--register] [--password-stdin] [--server host] [--port 9099] <username>
crossdesk-cli account logout|status|devices [--json] [--server host] [--port 9099]
crossdesk-cli account passwd [--password-stdin] [--server host] [--port 9099]
crossdesk-cli account remove [--server host] [--port 9099] <device-id>

Account: sign in once to connect to devices in the same account without an ID password.
The token is stored per server in the user config directory (owner-only); passwords are
read hidden from the terminal, from --password-stdin (one line; passwd reads current then new),
or from CROSSDESK_ACCOUNT_PASSWORD / CROSSDESK_ACCOUNT_NEW_PASSWORD. Use --no-account when
connecting to ignore the signed-in account and ask for the device password.
)";
}

std::optional<std::string> StoredJoinPassword(const std::string &host,
                                              int port) {
  try {
    const auto credential = LoadStore().Find(acct::StoreKey(host, port));
    if (!credential ||
        acct::Expired(*credential, static_cast<int64_t>(std::time(nullptr))))
      return std::nullopt;
    auto join = acct::JoinPassword(credential->token);
    if (join.empty())
      return std::nullopt;
    return join;
  } catch (const std::exception &) {
    return std::nullopt;
  }
}

int AccountCommand(int argc, char **argv, int index) {
  if (index >= argc)
    throw std::invalid_argument(
        "account needs a subcommand: login, logout, status, devices, passwd "
        "or remove");
  const std::string command = argv[index];
  if (command != "login" && command != "logout" && command != "status" &&
      command != "devices" && command != "passwd" && command != "remove")
    throw std::invalid_argument("unknown account subcommand; use --help");
  Console console;
  try {
    const auto args = ParseArgs(argc, argv, index + 1, command.c_str());
    if (command == "login")
      return Login(args, console);
    if (command == "logout")
      return Logout(args, console);
    if (command == "status")
      return Status(args, console);
    if (command == "devices")
      return Devices(args, console);
    if (command == "passwd")
      return ChangePassword(args, console);
    return Remove(args, console);
  } catch (const CommandError &e) {
    if (e.code == "INTERRUPTED")
      return 130;
    console.Err("crossdesk-cli: " + std::string(e.what()) + "\n");
    return 1;
  } catch (const std::exception &e) {
    console.Err("crossdesk-cli: " + std::string(e.what()) + "\n");
    return 1;
  }
}

} // namespace crossdesk::cli
