#pragma once

#include <string>

// 敏感操作验证（Windows Hello / 设备凭据）的结果快照。
struct UserVerificationResult {
  bool done = false;
  bool available = false;
  bool verified = false;
  std::wstring message;
};

// 在后台线程发起一次 Windows Hello 验证；立即返回，结果用 Poll 读取。
void StartUserVerification(const std::wstring& request_id,
                           const std::wstring& message);

// 读取并移除一次验证结果；尚未完成时 done=false。
UserVerificationResult PollUserVerification(const std::wstring& request_id);
