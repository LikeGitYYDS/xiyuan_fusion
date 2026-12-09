#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>

#include "tray_manager.h"
#include "win32_window.h"

class OcsDesktopHost;

// A window that hosts a Flutter view and wires up the Windows desktop shell
// (system tray, close-to-tray, autostart) through a MethodChannel.
class FlutterWindow : public Win32Window {
 public:
  // |start_hidden| is used by the autostart entry point: the process starts
  // directly in the system tray without showing the main window.
  explicit FlutterWindow(const flutter::DartProject& project,
                         bool start_hidden = false);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  bool OnCloseRequested() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void SetupDesktopShellBridge();
  void SetupOcsDesktopBridge();
  void HandleTrayCommand(TrayCommand command);
  void ShowFromTray();
  void NotifyDartTrayAction(const std::string& action);

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // MethodChannel to the Dart side: window/tray settings and tray actions.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;

  // 随包 OCS Desktop 的原生宿主；Dart 侧通过 xiyuan_pocket/ocs_desktop 驱动。
  std::unique_ptr<OcsDesktopHost> ocs_host_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      ocs_channel_;

  // System tray icon. Null when tray creation failed.
  std::unique_ptr<TrayManager> tray_;

  bool start_hidden_ = false;
  // Set when the user picked the tray menu's "exit" item: close for real.
  bool force_close_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
