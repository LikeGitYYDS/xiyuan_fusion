#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <utility>

#include "flutter/generated_plugin_registrant.h"

#include "network_adapter.h"
#include "ocs_desktop_host.h"
#include "user_verification.h"

#include <shellapi.h>

#include <string>
#include <vector>

namespace {

std::string WideToUtf8(const std::wstring& text) {
  if (text.empty()) return std::string();
  const int size = ::WideCharToMultiByte(CP_UTF8, 0, text.data(),
                                        static_cast<int>(text.size()), nullptr, 0,
                                        nullptr, nullptr);
  std::string out(static_cast<size_t>(size), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                        out.data(), size, nullptr, nullptr);
  return out;
}

std::wstring Utf8ToWide(const std::string& text) {
  if (text.empty()) return std::wstring();
  const int size = ::MultiByteToWideChar(CP_UTF8, 0, text.data(),
                                         static_cast<int>(text.size()), nullptr, 0);
  std::wstring out(static_cast<size_t>(size), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                        out.data(), size);
  return out;
}

const flutter::EncodableMap* AsMap(const flutter::EncodableValue* value) {
  return value == nullptr ? nullptr : std::get_if<flutter::EncodableMap>(value);
}

std::wstring MapString(const flutter::EncodableMap* map, const char* key) {
  if (map == nullptr) return std::wstring();
  const auto found = map->find(flutter::EncodableValue(key));
  if (found == map->end()) return std::wstring();
  const auto* value = std::get_if<std::string>(&found->second);
  return value == nullptr ? std::wstring() : Utf8ToWide(*value);
}

int MapInt(const flutter::EncodableMap* map, const char* key, int fallback) {
  if (map == nullptr) return fallback;
  const auto found = map->find(flutter::EncodableValue(key));
  if (found == map->end()) return fallback;
  if (const auto* value = std::get_if<int32_t>(&found->second)) return *value;
  if (const auto* value = std::get_if<int64_t>(&found->second)) {
    return static_cast<int>(*value);
  }
  return fallback;
}

flutter::EncodableMap OcsStatus(OcsDesktopHost* host) {
  flutter::EncodableMap status;
  if (host == nullptr) {
    status[flutter::EncodableValue("running")] = flutter::EncodableValue(false);
    return status;
  }
  status[flutter::EncodableValue("running")] =
      flutter::EncodableValue(host->running());
  status[flutter::EncodableValue("ready")] =
      flutter::EncodableValue(host->ready());
  status[flutter::EncodableValue("embedded")] =
      flutter::EncodableValue(host->embedded());
  status[flutter::EncodableValue("windowFound")] =
      flutter::EncodableValue(host->window_found());
  status[flutter::EncodableValue("browserCount")] =
      flutter::EncodableValue(host->browser_count());
  status[flutter::EncodableValue("componentVersion")] =
      flutter::EncodableValue(WideToUtf8(host->component_version()));
  status[flutter::EncodableValue("dataRoot")] =
      flutter::EncodableValue(WideToUtf8(host->data_root()));
  status[flutter::EncodableValue("processId")] =
      flutter::EncodableValue(static_cast<int64_t>(host->process_id()));
  status[flutter::EncodableValue("exitCode")] =
      flutter::EncodableValue(static_cast<int64_t>(host->exit_code()));
  status[flutter::EncodableValue("error")] =
      flutter::EncodableValue(WideToUtf8(host->last_error()));
  return status;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             bool start_hidden)
    : project_(project), start_hidden_(start_hidden) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  SetupDesktopShellBridge();
  ocs_host_ = std::make_unique<OcsDesktopHost>(GetHandle());
  SetupOcsDesktopBridge();

  flutter_controller_->engine()->SetNextFrameCallback([this]() {
    // 开机自启时直接留在托盘，不弹出主窗口。
    if (!start_hidden_) {
      this->Show();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  tray_.reset();
  channel_.reset();
  ocs_host_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

bool FlutterWindow::OnCloseRequested() {
  // 托盘「退出」：真正关闭。否则在「关闭窗口后继续后台运行」开启时隐藏窗口。
  if (force_close_ || !tray_ || !tray_->close_to_tray()) {
    if (!force_close_ && ocs_host_ && ocs_host_->running()) {
      // 内置 OCS 可能已经打开了浏览器/正在跑脚本；静默结束会造成“无提示丢失”。
      const int answer = MessageBoxW(
          GetHandle(),
          L"内置 OCS Desktop 仍在运行，退出掌上锡院会结束它及其启动的浏览器。\n\n"
          L"要返回继续使用，请点“否”。",
          L"退出掌上锡院", MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2);
      if (answer != IDYES) {
        return true;
      }
      ocs_host_->Stop();
    }
    return false;
  }
  ShowWindow(GetHandle(), SW_HIDE);
  return true;
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

void FlutterWindow::SetupDesktopShellBridge() {
  flutter::BinaryMessenger* messenger = flutter_controller_->engine()->messenger();
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "xiyuan_pocket/desktop_shell",
      &flutter::StandardMethodCodec::GetInstance());

  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string& method = call.method_name();
        if (method == "getSettings") {
          flutter::EncodableMap settings;
          settings[flutter::EncodableValue("traySupported")] =
              flutter::EncodableValue(tray_ != nullptr);
          settings[flutter::EncodableValue("closeToTray")] =
              flutter::EncodableValue(tray_ != nullptr &&
                                      tray_->close_to_tray());
          settings[flutter::EncodableValue("autoStart")] =
              flutter::EncodableValue(TrayManager::AutoStartEnabled());
          result->Success(flutter::EncodableValue(settings));
          return;
        }

        bool enabled = true;
        const flutter::EncodableValue* arguments = call.arguments();
        if (arguments != nullptr) {
          const bool* value = std::get_if<bool>(arguments);
          if (value != nullptr) {
            enabled = *value;
          }
        }

        if (method == "setAutoStart") {
          TrayManager::SetAutoStart(enabled);
          result->Success(
              flutter::EncodableValue(TrayManager::AutoStartEnabled()));
          return;
        }
        if (method == "setCloseToTray") {
          if (tray_) {
            tray_->SetCloseToTray(enabled);
          }
          result->Success(flutter::EncodableValue(
              tray_ != nullptr && tray_->close_to_tray()));
          return;
        }
        if (method == "listNetworkAdapters") {
          flutter::EncodableList adapters;
          for (const auto& adapter : EnumerateNetworkAdapters()) {
            flutter::EncodableMap entry;
            entry[flutter::EncodableValue("name")] =
                flutter::EncodableValue(WideToUtf8(adapter.name));
            entry[flutter::EncodableValue("description")] =
                flutter::EncodableValue(WideToUtf8(adapter.description));
            entry[flutter::EncodableValue("wireless")] =
                flutter::EncodableValue(adapter.wireless);
            entry[flutter::EncodableValue("up")] =
                flutter::EncodableValue(adapter.up);
            entry[flutter::EncodableValue("ipv4")] =
                flutter::EncodableValue(adapter.ipv4);
            entry[flutter::EncodableValue("gateway")] =
                flutter::EncodableValue(adapter.gateway);
            flutter::EncodableList dns;
            for (const auto& server : adapter.dns) {
              dns.push_back(flutter::EncodableValue(server));
            }
            entry[flutter::EncodableValue("dns")] = flutter::EncodableValue(dns);
            adapters.push_back(flutter::EncodableValue(entry));
          }
          result->Success(flutter::EncodableValue(adapters));
          return;
        }

        if (method == "setAdapterDns" || method == "setAdapterDnsDhcp") {
          std::wstring name;
          std::vector<std::wstring> servers;
          if (arguments != nullptr) {
            const auto* map = std::get_if<flutter::EncodableMap>(arguments);
            if (map != nullptr) {
              const auto name_it = map->find(flutter::EncodableValue("name"));
              if (name_it != map->end()) {
                const auto* value = std::get_if<std::string>(&name_it->second);
                if (value != nullptr) name = Utf8ToWide(*value);
              }
              const auto servers_it =
                  map->find(flutter::EncodableValue("servers"));
              if (servers_it != map->end()) {
                const auto* list =
                    std::get_if<flutter::EncodableList>(&servers_it->second);
                if (list != nullptr) {
                  for (const auto& item : *list) {
                    const auto* value = std::get_if<std::string>(&item);
                    if (value != nullptr) servers.push_back(Utf8ToWide(*value));
                  }
                }
              }
            }
          }
          std::wstring error;
          const bool ok = method == "setAdapterDns"
                              ? SetAdapterDnsStatic(name, servers, &error)
                              : SetAdapterDnsDhcp(name, &error);
          flutter::EncodableMap response;
          response[flutter::EncodableValue("ok")] = flutter::EncodableValue(ok);
          response[flutter::EncodableValue("message")] =
              flutter::EncodableValue(WideToUtf8(error));
          result->Success(flutter::EncodableValue(response));
          return;
        }

        if (method == "verifyUserStart") {
          std::wstring request_id;
          std::wstring message;
          if (arguments != nullptr) {
            const auto* map = std::get_if<flutter::EncodableMap>(arguments);
            if (map != nullptr) {
              const auto id_it =
                  map->find(flutter::EncodableValue("requestId"));
              if (id_it != map->end()) {
                const auto* value = std::get_if<std::string>(&id_it->second);
                if (value != nullptr) request_id = Utf8ToWide(*value);
              }
              const auto message_it =
                  map->find(flutter::EncodableValue("message"));
              if (message_it != map->end()) {
                const auto* value =
                    std::get_if<std::string>(&message_it->second);
                if (value != nullptr) message = Utf8ToWide(*value);
              }
            }
          }
          if (!request_id.empty()) {
            StartUserVerification(request_id, message);
          }
          result->Success(flutter::EncodableValue());
          return;
        }
        if (method == "verifyUserPoll") {
          std::wstring request_id;
          if (arguments != nullptr) {
            const auto* map = std::get_if<flutter::EncodableMap>(arguments);
            if (map != nullptr) {
              const auto id_it =
                  map->find(flutter::EncodableValue("requestId"));
              if (id_it != map->end()) {
                const auto* value = std::get_if<std::string>(&id_it->second);
                if (value != nullptr) request_id = Utf8ToWide(*value);
              }
            }
          }
          const UserVerificationResult verification =
              PollUserVerification(request_id);
          flutter::EncodableMap response;
          response[flutter::EncodableValue("done")] =
              flutter::EncodableValue(verification.done);
          response[flutter::EncodableValue("available")] =
              flutter::EncodableValue(verification.available);
          response[flutter::EncodableValue("verified")] =
              flutter::EncodableValue(verification.verified);
          response[flutter::EncodableValue("message")] =
              flutter::EncodableValue(WideToUtf8(verification.message));
          result->Success(flutter::EncodableValue(response));
          return;
        }

        result->NotImplemented();
      });

  tray_ = std::make_unique<TrayManager>();
  if (!tray_->Create(GetModuleHandle(nullptr), [this](TrayCommand command) {
        HandleTrayCommand(command);
      })) {
    // 托盘图标创建失败时不留半可用状态：关窗仍是退出，避免窗口藏起来却无法恢复。
    tray_.reset();
  }
}

void FlutterWindow::SetupOcsDesktopBridge() {
  flutter::BinaryMessenger* messenger = flutter_controller_->engine()->messenger();
  auto channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "xiyuan_pocket/ocs_desktop",
      &flutter::StandardMethodCodec::GetInstance());

  channel->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (!ocs_host_) {
          result->Error("ocs_unavailable", "OCS 宿主没有初始化");
          return;
        }
        const std::string& method = call.method_name();
        const auto* arguments = AsMap(call.arguments());

        if (method == "start") {
          const std::wstring component = MapString(arguments, "componentDir");
          const std::wstring data_root = MapString(arguments, "dataRoot");
          if (component.empty() || data_root.empty()) {
            result->Error("invalid_args", "缺少 OCS 组件目录或数据目录");
            return;
          }
          std::wstring error;
          if (!ocs_host_->Start(component, data_root, &error)) {
            result->Error("ocs_start_failed", WideToUtf8(error));
            return;
          }
          result->Success(flutter::EncodableValue(OcsStatus(ocs_host_.get())));
          return;
        }

        if (method == "status") {
          result->Success(flutter::EncodableValue(OcsStatus(ocs_host_.get())));
          return;
        }

        if (method == "hide") {
          ocs_host_->Hide();
          result->Success(flutter::EncodableValue(OcsStatus(ocs_host_.get())));
          return;
        }

        if (method == "show") {
          ocs_host_->Show();
          result->Success(flutter::EncodableValue(OcsStatus(ocs_host_.get())));
          return;
        }

        if (method == "focus") {
          ocs_host_->Focus();
          result->Success(flutter::EncodableValue());
          return;
        }

        if (method == "bounds") {
          ocs_host_->SetBounds(MapInt(arguments, "x", 0),
                               MapInt(arguments, "y", 0),
                               MapInt(arguments, "width", 0),
                               MapInt(arguments, "height", 0));
          result->Success(flutter::EncodableValue());
          return;
        }

        if (method == "embed") {
          ocs_host_->SetBounds(MapInt(arguments, "x", 0),
                               MapInt(arguments, "y", 0),
                               MapInt(arguments, "width", 0),
                               MapInt(arguments, "height", 0));
          std::wstring error;
          if (!ocs_host_->Attach(&error)) {
            result->Error("ocs_embed_failed", WideToUtf8(error));
            return;
          }
          result->Success(flutter::EncodableValue(OcsStatus(ocs_host_.get())));
          return;
        }

        if (method == "presentExternal") {
          if (!ocs_host_->PresentExternal()) {
            result->Error("ocs_external_failed",
                          WideToUtf8(ocs_host_->last_error()));
            return;
          }
          result->Success(flutter::EncodableValue(OcsStatus(ocs_host_.get())));
          return;
        }

        if (method == "stop") {
          ocs_host_->Stop();
          result->Success(flutter::EncodableValue(OcsStatus(ocs_host_.get())));
          return;
        }

        if (method == "openDataFolder") {
          const std::wstring folder = ocs_host_->data_root();
          if (folder.empty()) {
            result->Error("no_data_folder", "OCS 还没有启动过");
            return;
          }
          const HINSTANCE launched =
              ShellExecuteW(nullptr, L"open", folder.c_str(), nullptr, nullptr,
                            SW_SHOWNORMAL);
          result->Success(flutter::EncodableValue(
              reinterpret_cast<INT_PTR>(launched) > 32));
          return;
        }

        result->NotImplemented();
      });

  ocs_channel_ = std::move(channel);
}

void FlutterWindow::HandleTrayCommand(TrayCommand command) {  switch (command) {
    case TrayCommand::kShowWindow:
      ShowFromTray();
      break;
    case TrayCommand::kQuickLogin:
      NotifyDartTrayAction("quickLogin");
      break;
    case TrayCommand::kExit:
      force_close_ = true;
      PostMessage(GetHandle(), WM_CLOSE, 0, 0);
      break;
  }
}

void FlutterWindow::ShowFromTray() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) {
    return;
  }
  if (IsIconic(hwnd)) {
    ShowWindow(hwnd, SW_RESTORE);
  } else {
    ShowWindow(hwnd, SW_SHOW);
  }
  SetForegroundWindow(hwnd);
}

void FlutterWindow::NotifyDartTrayAction(const std::string& action) {
  if (!channel_) {
    return;
  }
  channel_->InvokeMethod("onTrayAction",
                         std::make_unique<flutter::EncodableValue>(action));
}
