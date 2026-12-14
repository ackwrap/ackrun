#ifndef RUNNER_DESKTOP_TRAY_H_
#define RUNNER_DESKTOP_TRAY_H_

#include <windows.h>

#include <optional>
#include <string>

// Owns only the desktop window's notification icon, never the Ackwrap service.
class DesktopTray {
 public:
  static constexpr UINT kShowPanelMessage = WM_APP + 2;
  static constexpr UINT kStopCoreMessage = WM_APP + 5;

  void Start(HWND window) noexcept;
  void Stop() noexcept;
  void SetLabels(std::wstring open, std::wstring stop, std::wstring quit) noexcept;
  std::optional<LRESULT> HandleMessage(UINT message, LPARAM lparam) noexcept;

 private:
  void AddIcon() noexcept;
  void ShowWindowFromTray() noexcept;
  void ShowMenu() noexcept;
  void Quit() noexcept;

  HWND window_ = nullptr;
  UINT taskbar_created_ = 0;
  bool installed_ = false;
  bool quitting_ = false;
  std::wstring open_label_;
  std::wstring stop_label_;
  std::wstring quit_label_;
};

#endif  // RUNNER_DESKTOP_TRAY_H_
