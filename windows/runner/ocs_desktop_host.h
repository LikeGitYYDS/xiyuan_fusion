#ifndef RUNNER_OCS_DESKTOP_HOST_H_
#define RUNNER_OCS_DESKTOP_HOST_H_

#include <windows.h>

#include <string>

// 托管随包 OCS Desktop（Electron）的原生宿主。
//
// 只管理本实例创建的子进程：用 PID 找窗口，不按标题找用户桌面上的独立
// OCS；SetParent 到本窗口内的子窗口，实现同窗承载。进程句柄和 Job Object
// 一起保存，退出时连同它启动的浏览器一起清掉，避免残留后台进程。
class OcsDesktopHost {
 public:
  explicit OcsDesktopHost(HWND parent);
  ~OcsDesktopHost();

  OcsDesktopHost(const OcsDesktopHost&) = delete;
  OcsDesktopHost& operator=(const OcsDesktopHost&) = delete;

  bool Start(const std::wstring& component_dir,
             const std::wstring& data_root,
             std::wstring* error);

  // 管理界面加载完成并找到本进程的主窗口后，把它嵌进内容区。
  bool Attach(std::wstring* error);
  void SetBounds(int x, int y, int width, int height);
  void Show();
  void Hide();
  void Focus();

  bool PresentExternal();

  // 正常关闭：WM_CLOSE → 等退出 → 兜底结束整个 Job。
  void Stop();

  bool running();
  bool ready() const;
  bool embedded() const;
  bool window_found() const;
  int browser_count() const;

  DWORD process_id() const { return process_id_; }
  DWORD exit_code() const { return exit_code_; }
  const std::wstring& component_version() const { return component_version_; }
  const std::wstring& data_root() const { return data_root_; }
  const std::wstring& last_error() const { return last_error_; }

  HWND host_window() const { return host_window_; }

 private:
  bool ValidateComponent(const std::wstring& component_dir,
                         std::wstring* error);
  bool FindMainWindow(HWND* window);
  void ApplyEmbeddedStyle();
  void RaiseHostWindow();
  void RestoreTopLevelStyle();
  void CleanupProcess();
  void SetError(const std::wstring& error);

  HWND parent_ = nullptr;
  HWND host_window_ = nullptr;
  HWND ocs_window_ = nullptr;

  HANDLE process_ = nullptr;
  HANDLE job_ = nullptr;
  DWORD process_id_ = 0;
  DWORD exit_code_ = STILL_ACTIVE;
  ULONGLONG start_tick_ = 0;

  std::wstring component_dir_;
  std::wstring component_version_;
  std::wstring data_root_;
  std::wstring ready_file_;
  std::wstring last_error_;
  bool validated_ = false;
  bool embedded_ = false;
  bool external_presented_ = false;

  LONG_PTR saved_style_ = 0;
  LONG_PTR saved_ex_style_ = 0;
  bool saved_style_valid_ = false;
};

#endif  // RUNNER_OCS_DESKTOP_HOST_H_
