#include "user_verification.h"

#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Security.Credentials.UI.h>
#include <winrt/base.h>

#include <mutex>
#include <thread>
#include <unordered_map>

namespace {

std::mutex g_results_mutex;
std::unordered_map<std::wstring, UserVerificationResult> g_results;

void StoreResult(const std::wstring& request_id,
                 const UserVerificationResult& result) {
  std::lock_guard<std::mutex> lock(g_results_mutex);
  g_results[request_id] = result;
}

std::wstring AvailabilityMessage(
    winrt::Windows::Security::Credentials::UI::UserConsentVerifierAvailability
        availability) {
  using Availability =
      winrt::Windows::Security::Credentials::UI::
      UserConsentVerifierAvailability;
  switch (availability) {
    case Availability::Available:
      return L"";
    case Availability::DeviceNotPresent:
      return L"设备没有可用的 Windows Hello 验证方式";
    case Availability::NotConfiguredForUser:
      return L"当前用户尚未设置 Windows Hello（PIN / 指纹 / 人脸）";
    case Availability::DisabledByPolicy:
      return L"Windows Hello 已被系统策略禁用";
    case Availability::DeviceBusy:
      return L"Windows Hello 设备忙碌，请稍后重试";
    default:
      return L"Windows Hello 不可用";
  }
}

}  // namespace

void StartUserVerification(const std::wstring& request_id,
                           const std::wstring& message) {
  std::thread([request_id, message]() {
    UserVerificationResult result;
    result.done = true;
    try {
      winrt::init_apartment(winrt::apartment_type::multi_threaded);
      using winrt::Windows::Security::Credentials::UI::UserConsentVerifier;
      using winrt::Windows::Security::Credentials::UI::
          UserConsentVerifierAvailability;
      using winrt::Windows::Security::Credentials::UI::
          UserConsentVerificationResult;

      const auto availability =
          UserConsentVerifier::CheckAvailabilityAsync().get();
      if (availability != UserConsentVerifierAvailability::Available) {
        result.available = false;
        result.message = AvailabilityMessage(availability);
        winrt::uninit_apartment();
        StoreResult(request_id, result);
        return;
      }
      result.available = true;
      const auto verification =
          UserConsentVerifier::RequestVerificationAsync(winrt::hstring(message))
              .get();
      switch (verification) {
        case UserConsentVerificationResult::Verified:
          result.verified = true;
          result.message = L"验证通过";
          break;
        case UserConsentVerificationResult::Canceled:
          result.message = L"已取消验证";
          break;
        case UserConsentVerificationResult::RetriesExhausted:
          result.message = L"验证失败次数过多";
          break;
        default:
          result.message = L"Windows Hello 验证未通过";
          break;
      }
      winrt::uninit_apartment();
    } catch (...) {
      result.available = false;
      result.verified = false;
      result.message = L"Windows Hello 验证异常";
    }
    StoreResult(request_id, result);
  }).detach();
}

UserVerificationResult PollUserVerification(const std::wstring& request_id) {
  std::lock_guard<std::mutex> lock(g_results_mutex);
  const auto it = g_results.find(request_id);
  if (it == g_results.end()) {
    return UserVerificationResult();
  }
  UserVerificationResult result = it->second;
  g_results.erase(it);
  return result;
}
