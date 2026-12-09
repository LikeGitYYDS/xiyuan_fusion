// 网络适配器枚举与系统 DNS 切换（Windows 专用）。
// 通过 IP Helper API 读取适配器/IP/网关/DNS，通过 netsh 修改系统 DNS。
#pragma once

#include <string>
#include <vector>

struct NetworkAdapterInfo {
  std::wstring name;         // 连接名称（netsh 使用）
  std::wstring description;  // 适配器描述
  bool wireless = false;     // 是否无线网卡
  bool up = false;           // 是否已连接
  std::string ipv4;          // 首个 IPv4 地址（点分十进制）
  std::string gateway;       // 首个 IPv4 默认网关
  std::vector<std::string> dns;  // 已配置的 DNS 服务器
};

// 枚举物理/虚拟适配器（排除回环）。
std::vector<NetworkAdapterInfo> EnumerateNetworkAdapters();

// 把适配器 DNS 设为静态服务器列表（第一个为主 DNS）。
bool SetAdapterDnsStatic(const std::wstring& name,
                         const std::vector<std::wstring>& servers,
                         std::wstring* error);

// 把适配器 DNS 恢复为 DHCP 自动获取。
bool SetAdapterDnsDhcp(const std::wstring& name, std::wstring* error);
