#ifndef RUNNER_TRAY_MANAGER_H_
#define RUNNER_TRAY_MANAGER_H_

#include <windows.h>

#include <functional>
#include <string>

// 托盘菜单触发的动作。
enum class TrayCommand {
  kShowWindow,
  kQuickLogin,
  kExit,
};

// Windows 托盘图标 + 「关闭窗口后继续后台运行」设置 + 开机自启动注册表读写。
//
// 托盘使用一个隐藏的 message-only 窗口接收 shell 回调；应用主窗口关闭时由
// FlutterWindow 询问 close_to_tray()，为 true 则隐藏窗口而不是退出进程。
class TrayManager {
 public:
  TrayManager();
  ~TrayManager();

  // 创建托盘图标。on_command 在用户点击菜单项时回调（主线程）。
  bool Create(HINSTANCE instance, std::function<void(TrayCommand)> on_command);

  // 更新鼠标悬停提示。
  void SetTooltip(const std::wstring& text);

  // 「关闭窗口后在后台运行」开关；持久化在 HKCU\Software\XiyuanPocket。
  bool close_to_tray() const { return close_to_tray_; }
  void SetCloseToTray(bool enabled);

  // 移除托盘图标并销毁隐藏窗口。
  void Destroy();

  // 开机自启动（HKCU\...\Run\XiyuanPocket，带 --autostart 参数）。
  static bool AutoStartEnabled();
  static void SetAutoStart(bool enabled);

 private:
  static LRESULT CALLBACK WndProc(HWND hwnd, UINT message, WPARAM wparam,
                                  LPARAM lparam);
  void HandleTrayEvent(WPARAM event, LPARAM lparam);
  void ShowContextMenu();

  HINSTANCE instance_ = nullptr;
  HWND hwnd_ = nullptr;
  HICON icon_ = nullptr;
  bool icon_added_ = false;
  bool close_to_tray_ = true;
  std::wstring tooltip_ = L"\u638C\u4E0A\u9521\u9662";
  std::function<void(TrayCommand)> on_command_;
};

#endif  // RUNNER_TRAY_MANAGER_H_
