#include "ocs_desktop_host.h"

#include <bcrypt.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <tlhelp32.h>
#include <winver.h>

#include <algorithm>
#include <cctype>
#include <cwchar>
#include <cwctype>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <sstream>
#include <unordered_map>
#include <utility>
#include <vector>

namespace {

constexpr wchar_t kHostClassName[] = L"XIYUAN_OCS_DESKTOP_HOST";
// 与 vendor_ocs_desktop.py 中管理窗口的 hookWindowMessage 对应。
constexpr UINT kSetOcsWindowMovable = WM_APP + 0x5A1;
constexpr wchar_t kOcsWindowClass[] = L"Chrome_WidgetWin_1";
constexpr wchar_t kIntegrityFile[] = L"ocs_integrity.txt";

std::wstring Win32Message(DWORD code) {
  wchar_t* buffer = nullptr;
  const DWORD size = FormatMessageW(
      FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM |
          FORMAT_MESSAGE_IGNORE_INSERTS,
      nullptr, code, MAKELANGID(LANG_NEUTRAL, SUBLANG_DEFAULT),
      reinterpret_cast<LPWSTR>(&buffer), 0, nullptr);
  if (size == 0 || buffer == nullptr) {
    return L"错误码 " + std::to_wstring(code);
  }
  std::wstring message(buffer, size);
  LocalFree(buffer);
  while (!message.empty() &&
         (message.back() == L'\r' || message.back() == L'\n' ||
          message.back() == L' ')) {
    message.pop_back();
  }
  return message;
}

bool IsHexHash(const std::wstring& text) {
  if (text.size() != 64) return false;
  return std::all_of(text.begin(), text.end(), [](wchar_t ch) {
    return std::iswxdigit(ch) != 0;
  });
}

bool ComputeSha256(const std::filesystem::path& path, std::wstring* hex) {
  HANDLE file = CreateFileW(path.c_str(), GENERIC_READ,
                            FILE_SHARE_READ | FILE_SHARE_WRITE |
                                FILE_SHARE_DELETE,
                            nullptr, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN,
                            nullptr);
  if (file == INVALID_HANDLE_VALUE) return false;

  BCRYPT_ALG_HANDLE algorithm = nullptr;
  BCRYPT_HASH_HANDLE hash = nullptr;
  std::vector<BYTE> hash_object;
  std::vector<BYTE> digest(32);
  std::vector<BYTE> buffer(1024 * 1024);
  bool ok = false;

  do {
    if (!BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(
            &algorithm, BCRYPT_SHA256_ALGORITHM, nullptr, 0))) {
      break;
    }
    DWORD object_size = 0;
    DWORD result_size = 0;
    if (!BCRYPT_SUCCESS(BCryptGetProperty(
            algorithm, BCRYPT_OBJECT_LENGTH,
            reinterpret_cast<PUCHAR>(&object_size), sizeof(object_size),
            &result_size, 0))) {
      break;
    }
    hash_object.resize(object_size);
    if (!BCRYPT_SUCCESS(BCryptCreateHash(
            algorithm, &hash, hash_object.data(), object_size, nullptr, 0,
            0))) {
      break;
    }
    for (;;) {
      DWORD read = 0;
      if (!ReadFile(file, buffer.data(), static_cast<DWORD>(buffer.size()),
                    &read, nullptr)) {
        break;
      }
      if (read == 0) {
        ok = true;
        break;
      }
      if (!BCRYPT_SUCCESS(BCryptHashData(hash, buffer.data(), read, 0))) {
        break;
      }
    }
    if (!ok) break;
    if (!BCRYPT_SUCCESS(BCryptFinishHash(hash, digest.data(),
                                        static_cast<ULONG>(digest.size()), 0))) {
      ok = false;
      break;
    }
    static constexpr wchar_t kHex[] = L"0123456789abcdef";
    hex->clear();
    hex->reserve(64);
    for (BYTE byte : digest) {
      hex->push_back(kHex[(byte >> 4) & 0x0F]);
      hex->push_back(kHex[byte & 0x0F]);
    }
  } while (false);

  if (hash != nullptr) BCryptDestroyHash(hash);
  if (algorithm != nullptr) BCryptCloseAlgorithmProvider(algorithm, 0);
  CloseHandle(file);
  return ok;
}

std::wstring FileVersion(const std::filesystem::path& exe) {
  DWORD ignored = 0;
  const DWORD size = GetFileVersionInfoSizeW(exe.c_str(), &ignored);
  if (size == 0) return std::wstring();
  std::vector<BYTE> data(size);
  if (!GetFileVersionInfoW(exe.c_str(), 0, size, data.data())) {
    return std::wstring();
  }
  VS_FIXEDFILEINFO* info = nullptr;
  UINT length = 0;
  if (!VerQueryValueW(data.data(), L"\\", reinterpret_cast<LPVOID*>(&info),
                      &length) ||
      info == nullptr) {
    return std::wstring();
  }
  std::wostringstream stream;
  stream << HIWORD(info->dwFileVersionMS) << L'.'
         << LOWORD(info->dwFileVersionMS) << L'.'
         << HIWORD(info->dwFileVersionLS) << L'.'
         << LOWORD(info->dwFileVersionLS);
  return stream.str();
}

bool PickFreeLoopbackPort(int* port) {
  WSADATA winsock{};
  if (WSAStartup(MAKEWORD(2, 2), &winsock) != 0) return false;
  SOCKET socket_handle = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
  if (socket_handle == INVALID_SOCKET) {
    WSACleanup();
    return false;
  }
  sockaddr_in address{};
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  address.sin_port = 0;
  int selected = 0;
  if (bind(socket_handle, reinterpret_cast<sockaddr*>(&address),
           sizeof(address)) == 0) {
    sockaddr_in bound{};
    int length = sizeof(bound);
    if (getsockname(socket_handle, reinterpret_cast<sockaddr*>(&bound),
                    &length) == 0) {
      selected = ntohs(bound.sin_port);
    }
  }
  closesocket(socket_handle);
  WSACleanup();
  if (selected <= 0) return false;
  *port = selected;
  return true;
}

bool IsSkippedEnvironmentKey(const std::wstring& entry) {
  const size_t equal = entry.find(L'=');
  if (equal == std::wstring::npos || equal == 0) return false;
  std::wstring key = entry.substr(0, equal);
  std::transform(key.begin(), key.end(), key.begin(),
                 [](wchar_t ch) { return std::towupper(ch); });
  // ELECTRON_RUN_AS_NODE / NODE_OPTIONS 绝不能传给 Electron：会让客户端按
  // Node 解释器启动，窗口永远不出现（开发终端常见）。
  if (key == L"ELECTRON_RUN_AS_NODE" || key == L"NODE_OPTIONS") return true;
  // 父进程的 OCS 变量属于父进程的实例，必须由本宿主重新给定。
  return key.rfind(L"XIYUAN_OCS_", 0) == 0;
}

std::wstring BuildEnvironment(const std::wstring& data_root,
                              const std::wstring& ready_file,
                              int port) {
  std::wstring block;
  wchar_t* environment = GetEnvironmentStringsW();
  if (environment != nullptr) {
    for (wchar_t* cursor = environment; *cursor != L'\0';
         cursor += std::wcslen(cursor) + 1) {
      std::wstring entry(cursor);
      if (IsSkippedEnvironmentKey(entry)) continue;
      block.append(entry);
      block.push_back(L'\0');
    }
    FreeEnvironmentStringsW(environment);
  }
  const std::vector<std::pair<std::wstring, std::wstring>> extra = {
      {L"XIYUAN_OCS_DATA_ROOT", data_root},
      {L"XIYUAN_OCS_READY_FILE", ready_file},
      {L"XIYUAN_OCS_PORT", std::to_wstring(port)},
      {L"XIYUAN_OCS_EMBEDDED", L"1"},
  };
  for (const auto& [key, value] : extra) {
    block.append(key);
    block.push_back(L'=');
    block.append(value);
    block.push_back(L'\0');
  }
  block.push_back(L'\0');
  return block;
}

struct WindowSearch {
  std::vector<DWORD> process_ids;
  HWND best = nullptr;
  long long best_area = -1;
};

bool IsInProcessTree(const std::vector<DWORD>& process_ids, DWORD process_id) {
  return std::find(process_ids.begin(), process_ids.end(), process_id) !=
         process_ids.end();
}

BOOL CALLBACK FindWindowForProcess(HWND window, LPARAM parameter) {
  auto* search = reinterpret_cast<WindowSearch*>(parameter);
  DWORD process_id = 0;
  GetWindowThreadProcessId(window, &process_id);
  if (!IsInProcessTree(search->process_ids, process_id)) return TRUE;

  wchar_t class_name[128] = {};
  if (GetClassNameW(window, class_name,
                    static_cast<int>(std::size(class_name))) == 0) {
    return TRUE;
  }
  if (_wcsicmp(class_name, kOcsWindowClass) != 0) return TRUE;
  if (GetWindow(window, GW_OWNER) != nullptr) return TRUE;
  const LONG_PTR ex_style = GetWindowLongPtrW(window, GWL_EXSTYLE);
  if ((ex_style & WS_EX_TOOLWINDOW) != 0) return TRUE;

  RECT bounds{};
  if (!GetWindowRect(window, &bounds)) return TRUE;
  const long long width = bounds.right - bounds.left;
  const long long height = bounds.bottom - bounds.top;
  const long long area = width * height;
  if (area > search->best_area) {
    search->best_area = area;
    search->best = window;
  }
  return TRUE;
}

// Electron 在 Windows 上会由启动器进程再拉起实际浏览器进程，窗口属于子进程，
// 不是 CreateProcess 返回的那个 PID。宿主只认本次进程树，既不会抓到用户桌面
// 上的独立 OCS，也不依赖窗口标题。
std::vector<DWORD> ProcessTree(DWORD root_process_id) {
  std::vector<DWORD> result{root_process_id};
  HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) return result;
  std::unordered_map<DWORD, std::vector<DWORD>> children;
  PROCESSENTRY32W entry{};
  entry.dwSize = sizeof(entry);
  if (Process32FirstW(snapshot, &entry)) {
    do {
      children[entry.th32ParentProcessID].push_back(entry.th32ProcessID);
    } while (Process32NextW(snapshot, &entry));
  }
  CloseHandle(snapshot);
  for (size_t index = 0; index < result.size(); ++index) {
    const auto found = children.find(result[index]);
    if (found == children.end()) continue;
    for (DWORD child : found->second) {
      if (std::find(result.begin(), result.end(), child) == result.end()) {
        result.push_back(child);
      }
    }
  }
  return result;
}

long long WindowArea(HWND window) {
  RECT bounds{};
  if (window == nullptr || !GetWindowRect(window, &bounds)) return 0;
  return static_cast<long long>(bounds.right - bounds.left) *
         static_cast<long long>(bounds.bottom - bounds.top);
}

int CountBrowserProcesses(DWORD root_process_id) {
  HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) return 0;
  std::unordered_map<DWORD, std::vector<DWORD>> children;
  std::unordered_map<DWORD, std::wstring> names;
  PROCESSENTRY32W entry{};
  entry.dwSize = sizeof(entry);
  if (Process32FirstW(snapshot, &entry)) {
    do {
      names[entry.th32ProcessID] = entry.szExeFile;
      children[entry.th32ParentProcessID].push_back(entry.th32ProcessID);
    } while (Process32NextW(snapshot, &entry));
  }
  CloseHandle(snapshot);

  int count = 0;
  std::vector<DWORD> pending{root_process_id};
  while (!pending.empty()) {
    const DWORD parent = pending.back();
    pending.pop_back();
    const auto found = children.find(parent);
    if (found == children.end()) continue;
    for (DWORD child : found->second) {
      const auto name = names.find(child);
      if (name != names.end() && _wcsicmp(name->second.c_str(), L"chrome.exe") == 0) {
        ++count;
      }
      pending.push_back(child);
    }
  }
  return count;
}

}  // namespace

OcsDesktopHost::OcsDesktopHost(HWND parent) : parent_(parent) {
  const HINSTANCE instance = GetModuleHandleW(nullptr);
  WNDCLASSEXW existing{};
  existing.cbSize = sizeof(existing);
  if (!GetClassInfoExW(instance, kHostClassName, &existing)) {
    WNDCLASSEXW window_class{};
    window_class.cbSize = sizeof(window_class);
    window_class.hInstance = instance;
    window_class.lpfnWndProc = DefWindowProcW;
    window_class.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    window_class.hbrBackground =
        reinterpret_cast<HBRUSH>(static_cast<INT_PTR>(COLOR_WINDOW + 1));
    window_class.lpszClassName = kHostClassName;
    RegisterClassExW(&window_class);
  }
  host_window_ =
      CreateWindowExW(0, kHostClassName, L"", WS_CHILD | WS_CLIPCHILDREN |
                                                  WS_CLIPSIBLINGS,
                      0, 0, 0, 0, parent_, nullptr, instance, nullptr);
}

OcsDesktopHost::~OcsDesktopHost() {
  Stop();
  if (host_window_ != nullptr) {
    DestroyWindow(host_window_);
    host_window_ = nullptr;
  }
}

void OcsDesktopHost::SetError(const std::wstring& error) {
  last_error_ = error;
}

bool OcsDesktopHost::ValidateComponent(const std::wstring& component_dir,
                                       std::wstring* error) {
  const std::filesystem::path root(component_dir);
  const std::filesystem::path manifest = root / kIntegrityFile;
  if (!std::filesystem::is_regular_file(manifest)) {
    *error =
        L"OCS 组件不完整：缺少完整性清单。请重新安装掌上锡院，或使用独立版 OCS。";
    return false;
  }
  std::ifstream input(manifest);
  if (!input.is_open()) {
    *error = L"OCS 组件完整性清单无法读取。";
    return false;
  }
  bool saw_exe = false;
  bool saw_asar = false;
  std::string line;
  size_t verified = 0;
  while (std::getline(input, line)) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (line.empty()) continue;
    const size_t tab = line.find('\t');
    if (tab == std::string::npos || tab != 64) {
      *error = L"OCS 组件完整性清单格式错误。";
      return false;
    }
    const std::wstring expected(line.begin(), line.begin() + tab);
    if (!IsHexHash(expected)) {
      *error = L"OCS 组件完整性清单含非法摘要。";
      return false;
    }
    const std::string raw_relative = line.substr(tab + 1);
    const std::wstring wide_relative(raw_relative.begin(), raw_relative.end());
    const std::filesystem::path relative(wide_relative);
    if (relative.empty() || relative.is_absolute() ||
        relative.has_root_name() || relative.has_root_directory() ||
        wide_relative.find(L"..") != std::wstring::npos) {
      *error = L"OCS 组件完整性清单含非法路径。";
      return false;
    }
    const std::filesystem::path file = root / relative;
    std::wstring actual;
    if (!std::filesystem::is_regular_file(file) ||
        !ComputeSha256(file, &actual)) {
      *error = L"OCS 组件文件缺失或无法读取：" + wide_relative;
      return false;
    }
    if (actual != expected) {
      *error = L"OCS 组件校验失败，文件已被修改：" + wide_relative +
               L"。为防止运行被篡改的客户端，已拒绝启动。";
      return false;
    }
    if (_wcsicmp(wide_relative.c_str(), L"OCS Desktop.exe") == 0) {
      saw_exe = true;
    } else if (_wcsicmp(wide_relative.c_str(),
                        L"resources\\app.asar") == 0 ||
               _wcsicmp(wide_relative.c_str(), L"resources/app.asar") == 0) {
      saw_asar = true;
    }
    ++verified;
  }
  if (verified == 0 || !saw_exe || !saw_asar) {
    *error = L"OCS 组件完整性清单没有覆盖主程序和 app.asar。";
    return false;
  }
  return true;
}

bool OcsDesktopHost::Start(const std::wstring& component_dir,
                           const std::wstring& data_root,
                           std::wstring* error) {
  last_error_.clear();
  if (running()) {
    *error = L"OCS 已在运行。";
    return false;
  }
  CleanupProcess();

  const std::filesystem::path root(component_dir);
  const std::filesystem::path exe = root / L"OCS Desktop.exe";
  if (!std::filesystem::is_regular_file(exe)) {
    *error =
        L"随包 OCS 组件缺失。请重新安装掌上锡院；安装包应包含 "
        L"components\\ocs-desktop。";
    return false;
  }

  if (!validated_ || component_dir_ != component_dir) {
    if (!ValidateComponent(component_dir, error)) return false;
    validated_ = true;
    component_dir_ = component_dir;
    component_version_ = FileVersion(exe);
  }

  std::error_code file_error;
  std::filesystem::create_directories(std::filesystem::path(data_root),
                                      file_error);
  if (!std::filesystem::is_directory(data_root)) {
    *error = L"无法创建 OCS 数据目录：" + data_root;
    return false;
  }

  ready_file_ =
      (std::filesystem::path(data_root) / L"ui-ready.json").wstring();
  std::filesystem::remove(ready_file_, file_error);

  int port = 0;
  if (!PickFreeLoopbackPort(&port)) {
    *error = L"无法为 OCS 分配本地端口。";
    return false;
  }

  const std::wstring environment = BuildEnvironment(data_root, ready_file_, port);
  // 同窗承载后 OCS 窗口变成掌上锡院的子窗口，Chromium 原生的遮挡计算会把
  // “被父窗口里的 Flutter 画布盖住”判成不可见，渲染进程随即停摆，界面上
  // 只剩一片白底。这几个开关让渲染进程始终按可见窗口工作。
  std::wstring command_line =
      L"\"" + exe.wstring() +
      L"\" --disable-backgrounding-occluded-windows"
      L" --disable-renderer-backgrounding"
      L" --disable-features=CalculateNativeWinOcclusion";
  std::vector<wchar_t> mutable_command(command_line.begin(),
                                       command_line.end());
  mutable_command.push_back(L'\0');

  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  startup.dwFlags = STARTF_USESHOWWINDOW;
  // 内嵌模式下管理窗口先隐藏，等掌上锡院找到进程窗口后再挂到内容区。
  startup.wShowWindow = SW_HIDE;
  PROCESS_INFORMATION process{};
  if (!CreateProcessW(exe.c_str(), mutable_command.data(), nullptr, nullptr,
                      FALSE, CREATE_UNICODE_ENVIRONMENT,
                      const_cast<wchar_t*>(environment.data()),
                      std::filesystem::path(component_dir).c_str(), &startup,
                      &process)) {
    *error = L"启动 OCS 失败：" + Win32Message(GetLastError());
    return false;
  }
  CloseHandle(process.hThread);
  process_ = process.hProcess;
  process_id_ = process.dwProcessId;
  exit_code_ = STILL_ACTIVE;
  start_tick_ = GetTickCount64();
  data_root_ = data_root;

  // Job 是最后的兜底：即使 OCS 主进程异常退出，也不会留下它启动的浏览器。
  job_ = CreateJobObjectW(nullptr, nullptr);
  if (job_ != nullptr) {
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    SetInformationJobObject(job_, JobObjectExtendedLimitInformation, &limits,
                            sizeof(limits));
    if (!AssignProcessToJobObject(job_, process_)) {
      CloseHandle(job_);
      job_ = nullptr;
    }
  }

  if (host_window_ != nullptr) {
    ShowWindow(host_window_, SW_HIDE);
  }
  embedded_ = false;
  external_presented_ = false;
  ocs_window_ = nullptr;
  saved_style_valid_ = false;
  return true;
}

bool OcsDesktopHost::running() {
  if (process_ == nullptr) return false;
  DWORD code = STILL_ACTIVE;
  if (!GetExitCodeProcess(process_, &code)) {
    exit_code_ = GetLastError();
    CleanupProcess();
    embedded_ = false;
    ocs_window_ = nullptr;
    if (host_window_ != nullptr) ShowWindow(host_window_, SW_HIDE);
    return false;
  }
  if (code == STILL_ACTIVE) return true;
  exit_code_ = code;
  ocs_window_ = nullptr;
  CleanupProcess();
  embedded_ = false;
  if (host_window_ != nullptr) ShowWindow(host_window_, SW_HIDE);
  return false;
}

bool OcsDesktopHost::ready() const {
  if (process_ == nullptr) return false;
  if (ready_file_.empty()) return false;
  std::ifstream input{std::filesystem::path(ready_file_)};
  if (!input.is_open()) {
    // 兜底：旧组件或写标记失败时，给页面 20 秒加载窗口；超过后仍按已就绪
    // 处理，由宿主尝试挂载，避免页面永远停在“加载中”。
    return start_tick_ != 0 && GetTickCount64() - start_tick_ >= 20000;
  }
  std::string marker;
  std::getline(input, marker);
  try {
    const unsigned long pid = std::stoul(marker);
    const auto processes = ProcessTree(process_id_);
    if (IsInProcessTree(processes, static_cast<DWORD>(pid))) return true;
  } catch (...) {
    // 标记文件尚未写完时按未就绪处理，下一轮轮询再读。
  }
  return start_tick_ != 0 && GetTickCount64() - start_tick_ >= 20000;
}

bool OcsDesktopHost::embedded() const {
  return embedded_ && ocs_window_ != nullptr && IsWindow(ocs_window_);
}

bool OcsDesktopHost::window_found() const {
  return ocs_window_ != nullptr && IsWindow(ocs_window_);
}

int OcsDesktopHost::browser_count() const {
  return process_id_ == 0 ? 0 : CountBrowserProcesses(process_id_);
}

bool OcsDesktopHost::FindMainWindow(HWND* window) {
  if (process_id_ == 0) return false;
  WindowSearch search;
  search.process_ids = ProcessTree(process_id_);
  EnumWindows(FindWindowForProcess, reinterpret_cast<LPARAM>(&search));
  if (search.best == nullptr) return false;
  *window = search.best;
  return true;
}

void OcsDesktopHost::ApplyEmbeddedStyle() {
  if (ocs_window_ == nullptr) return;
  LONG_PTR style = GetWindowLongPtrW(ocs_window_, GWL_STYLE);
  style &= ~(WS_POPUP | WS_CAPTION | WS_THICKFRAME | WS_SYSMENU |
             WS_MINIMIZEBOX | WS_MAXIMIZEBOX | WS_OVERLAPPED |
             WS_OVERLAPPEDWINDOW);
  style |= WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN | WS_CLIPSIBLINGS;
  SetWindowLongPtrW(ocs_window_, GWL_STYLE, style);

  LONG_PTR ex_style = GetWindowLongPtrW(ocs_window_, GWL_EXSTYLE);
  ex_style &= ~(WS_EX_APPWINDOW | WS_EX_WINDOWEDGE | WS_EX_DLGMODALFRAME);
  SetWindowLongPtrW(ocs_window_, GWL_EXSTYLE, ex_style);
}

// Flutter 的 FLUTTERVIEW 与宿主窗口是同一个父窗口下的兄弟窗口，默认 Z 序上
// FLUTTERVIEW 在前。宿主必须显式提到最前，否则原版界面被 Flutter 的
// 不透明画布整块盖住，看起来就是“状态正常但内容空白”。
void OcsDesktopHost::RaiseHostWindow() {
  if (host_window_ == nullptr) return;
  SetWindowPos(host_window_, HWND_TOP, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
}

void OcsDesktopHost::RestoreTopLevelStyle() {
  if (ocs_window_ == nullptr) return;
  const LONG_PTR style = saved_style_valid_ ? saved_style_ : WS_OVERLAPPEDWINDOW;
  const LONG_PTR ex_style = saved_style_valid_ ? saved_ex_style_ : 0;
  SetWindowLongPtrW(ocs_window_, GWL_STYLE, style);
  SetWindowLongPtrW(ocs_window_, GWL_EXSTYLE, ex_style);
  saved_style_valid_ = false;
}

bool OcsDesktopHost::Attach(std::wstring* error) {
  if (!running()) {
    *error = L"OCS 没有在运行。";
    return false;
  }
  if (!ready()) {
    *error = L"OCS 管理界面还在加载。";
    return false;
  }
  HWND target = ocs_window_;
  if (target == nullptr || !IsWindow(target)) {
    if (!FindMainWindow(&target)) {
      *error = L"没有找到本次启动的 OCS 管理窗口。";
      return false;
    }
    ocs_window_ = target;
  }

  if (!embedded_) {
    if (IsIconic(target) || IsZoomed(target)) ShowWindow(target, SW_RESTORE);
    // 文档要求：把窗口变成另一个窗口的子窗口时，必须先清 WS_POPUP、置
    // WS_CHILD，再调用 SetParent；反过来做会让 Chromium 仍按顶层窗口走
    // DWM/DirectComposition 合成，SetParent 之后内容区渲染不出来。
    if (!saved_style_valid_) {
      saved_style_ = GetWindowLongPtrW(target, GWL_STYLE);
      saved_ex_style_ = GetWindowLongPtrW(target, GWL_EXSTYLE);
      saved_style_valid_ = true;
    }
    ApplyEmbeddedStyle();

    SetLastError(0);
    HWND previous = SetParent(target, host_window_);
    if (previous == nullptr && GetLastError() != 0) {
      RestoreTopLevelStyle();
      *error = L"把 OCS 管理窗口嵌入内容区失败：" +
               Win32Message(GetLastError()) +
               L"。可改用独立窗口，或检查系统 DPI 兼容设置。";
      return false;
    }
    PostMessageW(target, kSetOcsWindowMovable, FALSE, 0);
    embedded_ = true;
    external_presented_ = false;
  }

  RECT host_bounds{};
  GetClientRect(host_window_, &host_bounds);
  const int width = std::max(1L, host_bounds.right - host_bounds.left);
  const int height = std::max(1L, host_bounds.bottom - host_bounds.top);
  RaiseHostWindow();
  ShowWindow(host_window_, SW_SHOW);
  SetWindowPos(target, nullptr, 0, 0, width, height,
               SWP_FRAMECHANGED | SWP_NOZORDER | SWP_NOACTIVATE |
                   SWP_SHOWWINDOW);
  ShowWindow(target, SW_SHOW);
  SetFocus(target);
  return true;
}

void OcsDesktopHost::SetBounds(int x, int y, int width, int height) {
  if (host_window_ == nullptr) return;
  const int safe_width = std::max(0, width);
  const int safe_height = std::max(0, height);
  // Flutter 在窗口尺寸变化时会重排自己的视图，这里每次都把宿主提到最前，
  // 保证原版界面不会被 FLUTTERVIEW 盖住。
  SetWindowPos(host_window_, HWND_TOP, x, y, safe_width, safe_height,
               SWP_NOACTIVATE);
  if (embedded_ && ocs_window_ != nullptr && IsWindow(ocs_window_)) {
    SetWindowPos(ocs_window_, nullptr, 0, 0, std::max(1, safe_width),
                 std::max(1, safe_height),
                 SWP_NOZORDER | SWP_NOACTIVATE);
  }
}

void OcsDesktopHost::Show() {
  RaiseHostWindow();
  if (host_window_ != nullptr) ShowWindow(host_window_, SW_SHOW);
  if (embedded_ && ocs_window_ != nullptr && IsWindow(ocs_window_)) {
    ShowWindow(ocs_window_, SW_SHOW);
  }
}

void OcsDesktopHost::Hide() {
  if (host_window_ != nullptr) ShowWindow(host_window_, SW_HIDE);
}

void OcsDesktopHost::Focus() {
  if (parent_ != nullptr) SetForegroundWindow(parent_);
  if (ocs_window_ != nullptr && IsWindow(ocs_window_)) {
    SetFocus(ocs_window_);
  }
}

bool OcsDesktopHost::PresentExternal() {
  if (!running()) {
    SetError(L"OCS 没有在运行。");
    return false;
  }
  if (!ready()) {
    SetError(L"OCS 管理界面还在加载。");
    return false;
  }
  HWND target = ocs_window_;
  if (target == nullptr || !IsWindow(target)) {
    if (!FindMainWindow(&target)) {
      SetError(L"没有找到本次启动的 OCS 管理窗口。");
      return false;
    }
    ocs_window_ = target;
    external_presented_ = false;
  }
  if (embedded_) {
    SetLastError(0);
    if (SetParent(target, nullptr) == nullptr && GetLastError() != 0) {
      SetError(L"无法将 OCS 切换至独立窗口：" + Win32Message(GetLastError()));
      return false;
    }
    RestoreTopLevelStyle();
    embedded_ = false;
    external_presented_ = false;
  }
  Hide();
  if (!external_presented_) {
    PostMessageW(target, kSetOcsWindowMovable, TRUE, 0);
    const int width = 980;
    const int height = 680;
    const int x = (GetSystemMetrics(SM_CXSCREEN) - width) / 2;
    const int y = (GetSystemMetrics(SM_CYSCREEN) - height) / 2;
    SetWindowPos(target, HWND_TOP, x, y, width, height,
                 SWP_FRAMECHANGED | SWP_SHOWWINDOW);
    external_presented_ = true;
  }
  ShowWindow(target, IsIconic(target) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(target);
  last_error_.clear();
  return true;
}

void OcsDesktopHost::CleanupProcess() {
  if (job_ != nullptr) {
    // Job 内含 OCS 启动的 Chrome/渲染进程；先结束 Job 再关句柄。
    TerminateJobObject(job_, 0);
    CloseHandle(job_);
    job_ = nullptr;
  }
  if (process_ != nullptr) {
    CloseHandle(process_);
    process_ = nullptr;
  }
  process_id_ = 0;
}

void OcsDesktopHost::Stop() {
  if (ocs_window_ != nullptr && IsWindow(ocs_window_)) {
    PostMessageW(ocs_window_, WM_CLOSE, 0, 0);
  }
  if (process_ != nullptr) {
    const DWORD wait = WaitForSingleObject(process_, 6000);
    if (wait == WAIT_TIMEOUT) {
      TerminateProcess(process_, 0);
      WaitForSingleObject(process_, 2000);
    }
    DWORD code = 0;
    if (GetExitCodeProcess(process_, &code)) exit_code_ = code;
  }
  CleanupProcess();
  ocs_window_ = nullptr;
  embedded_ = false;
  saved_style_valid_ = false;
  if (host_window_ != nullptr) ShowWindow(host_window_, SW_HIDE);
}
