#include "managed_panel_connection.h"

#include <windows.h>
#include <sddl.h>

#include <array>
#include <filesystem>
#include <memory>
#include <vector>

namespace {

DWORD RunningServicePID() {
  const SC_HANDLE manager = OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT);
  if (!manager) return 0;
  const SC_HANDLE service = OpenServiceW(manager, L"Ackwrap", SERVICE_QUERY_STATUS);
  CloseServiceHandle(manager);
  if (!service) return 0;

  SERVICE_STATUS_PROCESS status{};
  DWORD needed = 0;
  const BOOL queried = QueryServiceStatusEx(
      service, SC_STATUS_PROCESS_INFO, reinterpret_cast<BYTE*>(&status),
      sizeof(status), &needed);
  CloseServiceHandle(service);
  return queried && status.dwCurrentState == SERVICE_RUNNING
             ? status.dwProcessId
             : 0;
}

std::wstring CurrentAccountSID() {
  HANDLE handle = nullptr;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &handle)) return {};
  const std::unique_ptr<void, decltype(&CloseHandle)> token(handle, CloseHandle);
  DWORD size = 0;
  GetTokenInformation(handle, TokenUser, nullptr, 0, &size);
  if (size == 0) return {};
  std::vector<BYTE> information(size);
  if (!GetTokenInformation(handle, TokenUser, information.data(), size, &size)) {
    return {};
  }
  const auto* user = reinterpret_cast<const TOKEN_USER*>(information.data());
  LPWSTR sid = nullptr;
  if (!ConvertSidToStringSidW(user->User.Sid, &sid)) return {};
  std::wstring result(sid);
  LocalFree(sid);
  return result;
}

}  // namespace

std::optional<ManagedPanelConnection> ReadManagedPanelConnection() {
  const DWORD pid = RunningServicePID();
  if (pid == 0) return std::nullopt;
  const std::wstring account = CurrentAccountSID();
  if (account.empty()) return std::nullopt;
  std::wstring executable(32768, L'\0');
  const DWORD size = GetModuleFileNameW(
      nullptr, executable.data(), static_cast<DWORD>(executable.size()));
  if (size == 0 || size == executable.size()) return std::nullopt;
  executable.resize(size);
  // The installer puts the panel in Ackwrap\Panel\<version>.
  const auto root =
      std::filesystem::path(executable).parent_path().parent_path().parent_path();
  const auto path = root / L"PanelConnections" / (account + L".json");
  const HANDLE file = CreateFileW(path.c_str(), GENERIC_READ,
                                  FILE_SHARE_READ | FILE_SHARE_DELETE, nullptr,
                                  OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return std::nullopt;
  const std::unique_ptr<void, decltype(&CloseHandle)> input(file, CloseHandle);
  std::array<char, 1024> bytes{};
  DWORD read = 0;
  if (!ReadFile(file, bytes.data(), static_cast<DWORD>(bytes.size()), &read,
                nullptr) ||
      read == 0 || read == bytes.size()) {
    return std::nullopt;
  }
  return ManagedPanelConnection{pid, std::string(bytes.data(), read)};
}
