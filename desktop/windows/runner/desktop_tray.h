#ifndef RUNNER_DESKTOP_TRAY_H_
#define RUNNER_DESKTOP_TRAY_H_

#include <windows.h>

#include <optional>

// Owns only the desktop window's notification icon, never the Ackwrap service.
class DesktopTray {
 public:
  static constexpr UINT kShowPanelMessage = WM_APP + 2;

  void Start(HWND window) noexcept;
  void Stop() noexcept;
  std::optional<LRESULT> HandleMessage(UINT message, LPARAM lparam) noexcept;

 private:
  void AddIcon() noexcept;
  void ShowWindowFromTray() noexcept;
  void ShowMenu() noexcept;

  HWND window_ = nullptr;
  UINT taskbar_created_ = 0;
  bool installed_ = false;
  bool quitting_ = false;
};

#endif  // RUNNER_DESKTOP_TRAY_H_
