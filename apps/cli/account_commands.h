/*
 * `crossdesk-cli account ...` 命令与已保存令牌的读取。
 * 令牌保存在用户配置目录的 account.json（仅当前用户可访问），按信令服务器
 * host:port 区分；令牌与密码不会写入标准输出或日志。
 */

#ifndef _ACCOUNT_COMMANDS_H_
#define _ACCOUNT_COMMANDS_H_

#include <optional>
#include <string>

namespace crossdesk::cli {

// argv[index] 为 account 之后的子命令。返回进程退出码。
int AccountCommand(int argc, char **argv, int index);

// 已登录且令牌未过期时返回连接密码字段 "acct-v1:<令牌>"；否则返回空。
// 读取失败（文件损坏、无权限）同样返回空，由调用方回落到密码提示。
std::optional<std::string> StoredJoinPassword(const std::string &host,
                                              int port);

// 追加到主帮助中的 account 用法说明。
const char *AccountHelp();

} // namespace crossdesk::cli

#endif
