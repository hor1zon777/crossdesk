/*
 * @Author: DI JUNKUN
 * @Date: 2026-10-30
 * Copyright (c) 2026 by DI JUNKUN, All Rights Reserved.
 */

#ifndef _TERMINAL_IO_H_
#define _TERMINAL_IO_H_

#include <atomic>
#include <csignal>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <string>

namespace crossdesk::cli {
static_assert(std::atomic<int>::is_always_lock_free);
extern std::atomic<int> interrupted;
void InitializeIo();
const char *Platform();
bool IsTty(int fd);
std::ptrdiff_t Read(int fd, void *buffer, size_t size);
std::ptrdiff_t Write(int fd, const void *buffer, size_t size);
void Close(int fd);
int Duplicate(int fd);
int Redirect(int from, int to);
int OpenLog(const std::string &path);
bool WaitReadable(int fd, int timeout_ms);
void WaitIo(int input_fd, int output_fd, int timeout_ms);
// 无回显读取一行秘密；提示语只写入控制终端，不经过标准输出。
std::string Password(const char *prompt = "Remote password: ");
std::string Logs();
// 当前用户的 CrossDesk CLI 配置目录（不创建）：
// Windows %APPDATA%\crossdesk-cli，macOS ~/Library/Application Support/crossdesk-cli，
// 其他 POSIX $XDG_CONFIG_HOME 或 ~/.config 下的 crossdesk-cli。
std::string ConfigDir();
// 读取小文件（上限 1MiB）。文件不存在返回 false，其他错误抛异常。
bool ReadPrivateFile(const std::string &path, std::string &content);
// 原子写入仅当前用户可访问的文件：必要时创建父目录（POSIX 目录 0700、文件 0600；
// Windows 文件 DACL 仅 SYSTEM 与所有者），先写临时文件再替换。
void WritePrivateFile(const std::string &path, const std::string &content);
struct TerminalSize {
  int columns = 80, rows = 25, pixel_width = 0, pixel_height = 0;
};
TerminalSize GetTerminalSize(int fd);

// One private, uniquely named pixel buffer. Keep it alive until the terminal
// acknowledges reading it; Reset also unlinks objects the terminal left behind.
class SharedImage {
public:
  SharedImage();
  ~SharedImage();
  bool Assign(const uint8_t *data, size_t size);
  void Reset();
  const std::string &Name() const;

private:
  struct State;
  std::unique_ptr<State> state_;
};

class NonBlocking {
public:
  explicit NonBlocking(int fd, bool output = false);
  ~NonBlocking();
  NonBlocking(const NonBlocking &) = delete;
  NonBlocking &operator=(const NonBlocking &) = delete;

private:
  struct State;
  std::unique_ptr<State> state_;
};

class RawTerminal {
public:
  RawTerminal(int input, int output);
  ~RawTerminal();
  RawTerminal(const RawTerminal &) = delete;
  RawTerminal &operator=(const RawTerminal &) = delete;

private:
  struct State;
  std::unique_ptr<State> state_;
};
} // namespace crossdesk::cli

#endif
