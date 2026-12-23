#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <memory>

#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr wchar_t kTitle[] = L"Ackwrap Desktop";

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Setup holds this from confirmed uninstall through file deletion.
  const HANDLE uninstall =
      OpenMutexW(SYNCHRONIZE, FALSE, L"Global\\AckwrapUninstall");
  if (uninstall) {
    CloseHandle(uninstall);
    return EXIT_SUCCESS;
  }
  if (GetLastError() == ERROR_ACCESS_DENIED) {
    return EXIT_SUCCESS;
  }
  const HANDLE mutex = CreateMutexW(nullptr, FALSE, L"Local\\AckwrapDesktopUI");
  const DWORD mutex_status = GetLastError();
  if (!mutex) {
    return EXIT_FAILURE;
  }
  const std::unique_ptr<void, decltype(&CloseHandle)> lock(mutex, CloseHandle);
  if (mutex_status == ERROR_ALREADY_EXISTS) {
    if (const HWND existing = FindWindowW(Win32Window::kWindowClassName, kTitle)) {
      DWORD owner = 0;
      GetWindowThreadProcessId(existing, &owner);
      if (owner != 0) {
        AllowSetForegroundWindow(owner);
      }
      PostMessageW(existing, DesktopTray::kShowPanelMessage, 0, 0);
    }
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  if (FAILED(::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) {
    return EXIT_FAILURE;
  }

  flutter::DartProject project(L"data");
  // Keep GPU acceleration via Skia. Impeller substantially increases the
  // window's peak and steady-state commit on Windows, even on an idle panel.
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(80, 80);
  Win32Window::Size restored_size(1160, 760);
  if (!window.Create(kTitle, origin, restored_size)) {
    window.Destroy();
    ::CoUninitialize();
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  BOOL result;
  while ((result = ::GetMessage(&msg, nullptr, 0, 0)) > 0) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  window.Destroy();
  ::CoUninitialize();
  return result < 0 ? EXIT_FAILURE : static_cast<int>(msg.wParam);
}
