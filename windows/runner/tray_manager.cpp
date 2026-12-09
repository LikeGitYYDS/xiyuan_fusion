#include "tray_manager.h"

#include <shellapi.h>

#include <string>

#include "resource.h"

namespace {

constexpr wchar_t kTrayWindowClass[] = L"FLUTTER_RUNNER_TRAY_WINDOW";
constexpr UINT kTrayCallbackMessage = WM_APP + 2;
constexpr UINT kTrayIconId = 1;

constexpr wchar_t kSettingsKey[] = L"Software\\XiyuanPocket";
constexpr wchar_t kCloseToTrayValue[] = L"CloseToTray";
constexpr wchar_t kRunKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kRunValue[] = L"XiyuanPocket";

// 读取 HKCU\\Software\\XiyuanPocket\\CloseToTray，缺省为 true（关窗进托盘）。
bool ReadCloseToTray() {
  DWORD value = 1;
  DWORD size = sizeof(value);
  const LSTATUS status =
      RegGetValueW(HKEY_CURRENT_USER, kSettingsKey, kCloseToTrayValue,
                   RRF_RT_REG_DWORD, nullptr, &value, &size);
  if (status != ERROR_SUCCESS) {
    return true;
  }
  return value != 0;
}

void WriteCloseToTray(bool enabled) {
  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, kSettingsKey, 0, nullptr, 0,
                      KEY_SET_VALUE, nullptr, &key, nullptr) != ERROR_SUCCESS) {
    return;
  }
  const DWORD value = enabled ? 1 : 0;
  RegSetValueExW(key, kCloseToTrayValue, 0, REG_DWORD,
                 reinterpret_cast<const BYTE*>(&value), sizeof(value));
  RegCloseKey(key);
}

std::wstring ExecutablePath() {
  wchar_t buffer[MAX_PATH] = {};
  const DWORD length = GetModuleFileNameW(nullptr, buffer, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) {
    return std::wstring();
  }
  return std::wstring(buffer, length);
}

}  // namespace

TrayManager::TrayManager() = default;

TrayManager::~TrayManager() { Destroy(); }

bool TrayManager::Create(HINSTANCE instance,
                         std::function<void(TrayCommand)> on_command) {
  instance_ = instance;
  on_command_ = std::move(on_command);
  close_to_tray_ = ReadCloseToTray();

  WNDCLASSEXW wc = {};
  wc.cbSize = sizeof(wc);
  wc.lpfnWndProc = TrayManager::WndProc;
  wc.hInstance = instance_;
  wc.lpszClassName = kTrayWindowClass;
  RegisterClassExW(&wc);

  hwnd_ = CreateWindowExW(0, kTrayWindowClass, L"", WS_OVERLAPPED, 0, 0, 0, 0,
                          nullptr, nullptr, instance_, this);
  if (hwnd_ == nullptr) {
    return false;
  }

  icon_ = LoadIconW(instance_, MAKEINTRESOURCEW(IDI_APP_ICON));
  if (icon_ == nullptr) {
    icon_ = LoadIconW(nullptr, IDI_APPLICATION);
  }

  NOTIFYICONDATAW data = {};
  data.cbSize = sizeof(data);
  data.hWnd = hwnd_;
  data.uID = kTrayIconId;
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  data.uCallbackMessage = kTrayCallbackMessage;
  data.hIcon = icon_;
  wcsncpy_s(data.szTip, tooltip_.c_str(), _TRUNCATE);
  icon_added_ = Shell_NotifyIconW(NIM_ADD, &data) != FALSE;

  return icon_added_;
}

void TrayManager::SetTooltip(const std::wstring& text) {
  tooltip_ = text;
  if (!icon_added_) {
    return;
  }
  NOTIFYICONDATAW data = {};
  data.cbSize = sizeof(data);
  data.hWnd = hwnd_;
  data.uID = kTrayIconId;
  data.uFlags = NIF_TIP;
  wcsncpy_s(data.szTip, tooltip_.c_str(), _TRUNCATE);
  Shell_NotifyIconW(NIM_MODIFY, &data);
}

void TrayManager::SetCloseToTray(bool enabled) {
  close_to_tray_ = enabled;
  WriteCloseToTray(enabled);
}

void TrayManager::Destroy() {
  if (icon_added_ && hwnd_ != nullptr) {
    NOTIFYICONDATAW data = {};
    data.cbSize = sizeof(data);
    data.hWnd = hwnd_;
    data.uID = kTrayIconId;
    Shell_NotifyIconW(NIM_DELETE, &data);
    icon_added_ = false;
  }
  if (hwnd_ != nullptr) {
    DestroyWindow(hwnd_);
    hwnd_ = nullptr;
  }
  on_command_ = nullptr;
}

bool TrayManager::AutoStartEnabled() {
  wchar_t buffer[1024] = {};
  DWORD size = sizeof(buffer);
  const LSTATUS status =
      RegGetValueW(HKEY_CURRENT_USER, kRunKey, kRunValue, RRF_RT_REG_SZ,
                   nullptr, buffer, &size);
  return status == ERROR_SUCCESS;
}

void TrayManager::SetAutoStart(bool enabled) {
  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, kRunKey, 0, nullptr, 0,
                      KEY_SET_VALUE, nullptr, &key, nullptr) != ERROR_SUCCESS) {
    return;
  }
  if (!enabled) {
    RegDeleteValueW(key, kRunValue);
    RegCloseKey(key);
    return;
  }
  const std::wstring exe = ExecutablePath();
  if (exe.empty()) {
    RegCloseKey(key);
    return;
  }
  const std::wstring command = L"\"" + exe + L"\" --autostart";
  RegSetValueExW(
      key, kRunValue, 0, REG_SZ,
      reinterpret_cast<const BYTE*>(command.c_str()),
      static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t)));
  RegCloseKey(key);
}

LRESULT CALLBACK TrayManager::WndProc(HWND hwnd, UINT message, WPARAM wparam,
                                      LPARAM lparam) {
  TrayManager* self = nullptr;
  if (message == WM_NCCREATE) {
    auto* create = reinterpret_cast<CREATESTRUCTW*>(lparam);
    self = static_cast<TrayManager*>(create->lpCreateParams);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                      reinterpret_cast<LONG_PTR>(self));
    if (self != nullptr) {
      self->hwnd_ = hwnd;
    }
  } else {
    self = reinterpret_cast<TrayManager*>(
        GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  }

  if (self != nullptr && message == kTrayCallbackMessage) {
    self->HandleTrayEvent(wparam, lparam);
    return 0;
  }
  return DefWindowProcW(hwnd, message, wparam, lparam);
}

void TrayManager::HandleTrayEvent(WPARAM, LPARAM lparam) {
  switch (LOWORD(lparam)) {
    case WM_LBUTTONUP:
    case WM_LBUTTONDBLCLK:
      if (on_command_) {
        on_command_(TrayCommand::kShowWindow);
      }
      break;
    case WM_RBUTTONUP:
      ShowContextMenu();
      break;
    default:
      break;
  }
}

void TrayManager::ShowContextMenu() {
  HMENU menu = CreatePopupMenu();
  if (menu == nullptr) {
    return;
  }
  AppendMenuW(menu, MF_STRING, 1, L"\u663E\u793A\u638C\u4E0A\u9521\u9662");
  AppendMenuW(menu, MF_STRING, 2,
              L"\u5FEB\u6377\u767B\u5F55\u6821\u56ED\u7F51");
  AppendMenuW(menu,
              MF_STRING | (AutoStartEnabled() ? MF_CHECKED : MF_UNCHECKED), 3,
              L"\u5F00\u673A\u81EA\u52A8\u542F\u52A8");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, 4, L"\u9000\u51FA");

  POINT cursor = {};
  GetCursorPos(&cursor);
  SetForegroundWindow(hwnd_);
  const UINT command = TrackPopupMenu(
      menu, TPM_RETURNCMD | TPM_NONOTIFY, cursor.x, cursor.y, 0, hwnd_, nullptr);
  PostMessageW(hwnd_, WM_NULL, 0, 0);
  DestroyMenu(menu);

  switch (command) {
    case 1:
      if (on_command_) {
        on_command_(TrayCommand::kShowWindow);
      }
      break;
    case 2:
      if (on_command_) {
        on_command_(TrayCommand::kQuickLogin);
      }
      break;
    case 3:
      SetAutoStart(!AutoStartEnabled());
      break;
    case 4:
      if (on_command_) {
        on_command_(TrayCommand::kExit);
      }
      break;
    default:
      break;
  }
}
