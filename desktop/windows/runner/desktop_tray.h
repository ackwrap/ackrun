#ifndef RUNNER_DESKTOP_TRAY_H_
#define RUNNER_DESKTOP_TRAY_H_

#include <windows.h>

#include <optional>
#include <functional>
#include <string>
#include <utility>
#include <vector>

// Owns only the desktop window's notification icon, never the Ackwrap service.
class DesktopTray {
 public:
  static constexpr UINT kShowPanelMessage = WM_APP + 2;
  static constexpr UINT kStopCoreMessage = WM_APP + 5;

  using AiMenu = std::vector<std::pair<std::wstring, std::string>>;
  void SetAiMenu(std::wstring title, AiMenu items,
                 std::function<void(std::string)> action);
  bool Notify(const std::wstring& title, const std::wstring& body,
              const std::string& target);
  void ShowWindowFromTray() noexcept;
  void Start(HWND window) noexcept;
  void Stop() noexcept;
  void SetLabels(std::wstring open, std::wstring stop, std::wstring quit) noexcept;
  std::optional<LRESULT> HandleMessage(UINT message, LPARAM lparam) noexcept;

 private:
  void AddIcon() noexcept;
  std::wstring ai_title_;
  AiMenu ai_items_;
  std::function<void(std::string)> ai_action_;
  std::string ai_notice_target_;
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
