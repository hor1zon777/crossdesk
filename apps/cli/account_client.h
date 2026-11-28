/*
 * 账号请求专用的短连接信令客户端。
 *
 * ControllerSession（libs/controller，供多端共用）不转发自定义信令消息，
 * 因此账号命令使用一个独立、短生命周期的 MiniRTC Peer（user_id="cli"，与连接设备
 * 时相同的临时控制端身份）：登录信令后发送请求、按 request_id 等待响应，随后销毁。
 */

#ifndef _ACCOUNT_CLIENT_H_
#define _ACCOUNT_CLIENT_H_

#include <chrono>
#include <memory>
#include <nlohmann/json.hpp>
#include <string>

namespace crossdesk::cli {

class AccountClient {
public:
  AccountClient(std::string host, int port, std::string log_directory);
  ~AccountClient();
  AccountClient(const AccountClient &) = delete;
  AccountClient &operator=(const AccountClient &) = delete;

  // 连接信令并等待登录成功。成功返回空串，失败返回错误码
  // （CONNECT_TIMEOUT / SIGNAL_FAILED / SIGNAL_DISCONNECTED / TLS_ERROR / INTERRUPTED）。
  std::string Connect(std::chrono::seconds timeout = std::chrono::seconds(20));

  // 发送请求并等待与 request_id 匹配的响应。无响应返回 error_code=TIMEOUT，
  // 信令中断返回对应错误码，格式与服务器的失败响应一致。
  nlohmann::json Request(const nlohmann::json &request,
                         std::chrono::seconds timeout = std::chrono::seconds(15));

private:
  struct State;
  std::unique_ptr<State> state_;
};

} // namespace crossdesk::cli

#endif
