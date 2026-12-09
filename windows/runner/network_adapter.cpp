#include "network_adapter.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <windows.h>

#include <memory>

namespace {

std::string Ipv4ToString(const SOCKADDR* addr) {
  if (addr == nullptr || addr->sa_family != AF_INET) return std::string();
  const auto* in = reinterpret_cast<const sockaddr_in*>(addr);
  char buf[INET_ADDRSTRLEN] = {0};
  if (::inet_ntop(AF_INET, &in->sin_addr, buf, sizeof(buf)) == nullptr) return std::string();
  return std::string(buf);
}

// 运行命令并等待结束（隐藏窗口），返回进程退出码；失败返回 -1。
int RunHidden(const std::wstring& command_line) {
  std::wstring cmd = L"cmd.exe /c " + command_line;
  STARTUPINFOW si = {};
  si.cb = sizeof(si);
  si.dwFlags = STARTF_USESHOWWINDOW;
  si.wShowWindow = SW_HIDE;
  PROCESS_INFORMATION pi = {};
  std::vector<wchar_t> buffer(cmd.begin(), cmd.end());
  buffer.push_back(L'\0');
  if (!::CreateProcessW(nullptr, buffer.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW,
                       nullptr, nullptr, &si, &pi)) {
    return -1;
  }
  ::WaitForSingleObject(pi.hProcess, 20000);
  DWORD code = 1;
  ::GetExitCodeProcess(pi.hProcess, &code);
  ::CloseHandle(pi.hThread);
  ::CloseHandle(pi.hProcess);
  return static_cast<int>(code);
}

std::wstring QuoteArg(const std::wstring& value) {
  std::wstring out = L"\"";
  for (const wchar_t ch : value) {
    if (ch == L'\"') out += L'\\';
    out += ch;
  }
  out += L"\"";
  return out;
}

}  // namespace

std::vector<NetworkAdapterInfo> EnumerateNetworkAdapters() {
  std::vector<NetworkAdapterInfo> adapters;
  ULONG size = 16 * 1024;
  std::unique_ptr<unsigned char[]> buffer;
  ULONG result = ERROR_BUFFER_OVERFLOW;
  for (int attempt = 0; attempt < 3 && result == ERROR_BUFFER_OVERFLOW; ++attempt) {
    buffer = std::make_unique<unsigned char[]>(size);
    auto* addresses = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.get());
    result = ::GetAdaptersAddresses(
        AF_UNSPEC,
        GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_INCLUDE_GATEWAYS,
        nullptr, addresses, &size);
  }
  if (result != NO_ERROR) return adapters;

  auto* addresses = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.get());
  for (auto* item = addresses; item != nullptr; item = item->Next) {
    if (item->IfType == IF_TYPE_SOFTWARE_LOOPBACK) continue;
    NetworkAdapterInfo info;
    info.name = item->FriendlyName != nullptr ? item->FriendlyName : L"";
    info.description = item->Description != nullptr ? item->Description : L"";
    info.wireless = item->IfType == IF_TYPE_IEEE80211;
    info.up = item->OperStatus == IfOperStatusUp;
    for (auto* unicast = item->FirstUnicastAddress; unicast != nullptr;
         unicast = unicast->Next) {
      if (unicast->Address.lpSockaddr == nullptr) continue;
      if (unicast->Address.lpSockaddr->sa_family != AF_INET) continue;
      info.ipv4 = Ipv4ToString(unicast->Address.lpSockaddr);
      if (!info.ipv4.empty()) break;
    }
    for (auto* gateway = item->FirstGatewayAddress; gateway != nullptr;
         gateway = gateway->Next) {
      info.gateway = Ipv4ToString(gateway->Address.lpSockaddr);
      if (!info.gateway.empty()) break;
    }
    for (auto* dns = item->FirstDnsServerAddress; dns != nullptr; dns = dns->Next) {
      const std::string server = Ipv4ToString(dns->Address.lpSockaddr);
      if (!server.empty()) info.dns.push_back(server);
    }
    adapters.push_back(std::move(info));
  }
  return adapters;
}

bool SetAdapterDnsStatic(const std::wstring& name,
                         const std::vector<std::wstring>& servers,
                         std::wstring* error) {
  if (servers.empty()) {
    if (error != nullptr) *error = L"DNS 服务器列表不能为空";
    return false;
  }
  for (size_t i = 0; i < servers.size(); ++i) {
    std::wstring command = L"netsh interface ipv4 ";
    if (i == 0) {
      command += L"set dnsservers " + QuoteArg(name) + L" static " + servers[i] +
                 L" primary validate=no";
    } else {
      command += L"add dnsservers " + QuoteArg(name) + L" address=" + servers[i] +
                 L" index=" + std::to_wstring(i + 1) + L" validate=no";
    }
    if (RunHidden(command) != 0) {
      if (error != nullptr) *error = L"netsh 设置 DNS 失败：" + command;
      return false;
    }
  }
  return true;
}

bool SetAdapterDnsDhcp(const std::wstring& name, std::wstring* error) {
  const std::wstring command =
      L"netsh interface ipv4 set dnsservers " + QuoteArg(name) + L" source=dhcp";
  if (RunHidden(command) != 0) {
    if (error != nullptr) *error = L"netsh 恢复 DNS 失败：" + command;
    return false;
  }
  return true;
}