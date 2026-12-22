#include "desktop_tray.h"

#include <shellapi.h>
#include <utility>

#include "resource.h"

namespace {

constexpr UINT kTrayCallback = WM_APP + 1;
// Sent by the installed backend's service-remove command, even when hidden.
constexpr UINT kQuitPanelMessage = WM_APP + 6;
constexpr UINT kIconId = 1;
constexpr UINT kShowPanel = 1;
constexpr UINT kQuitClient = 2;
constexpr UINT kStopCore = 3;
constexpr int kFirstAiCommand = 100;

NOTIFYICONDATAW IconData(HWND window) {
  NOTIFYICONDATAW data{};
  data.cbSize = static_cast<DWORD>(sizeof(data));
  data.hWnd = window;
  data.uID = kIconId;
  return data;
}

}  // namespace

void DesktopTray::Start(HWND window) noexcept {
  window_ = window;
  taskbar_created_ = RegisterWindowMessageW(L"TaskbarCreated");
  AddIcon();
}

void DesktopTray::AddIcon() noexcept {
  auto data = IconData(window_);
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
  data.uCallbackMessage = kTrayCallback;
  data.hIcon =
      LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  lstrcpynW(data.szTip, L"Ackwrap Desktop",
            static_cast<int>(ARRAYSIZE(data.szTip)));
  installed_ = data.hIcon && Shell_NotifyIconW(NIM_ADD, &data);
  if (installed_) {
    data.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &data);
  }
}

void DesktopTray::Stop() noexcept {
  if (installed_) {
    auto data = IconData(window_);
    Shell_NotifyIconW(NIM_DELETE, &data);
  }
  installed_ = false;
  window_ = nullptr;
}

void DesktopTray::SetLabels(std::wstring open, std::wstring stop,
                            std::wstring quit) noexcept {
  open_label_ = std::move(open);
  stop_label_ = std::move(stop);
  quit_label_ = std::move(quit);
}

void DesktopTray::SetAiMenu(std::wstring title, AiMenu items,
                            std::function<void(std::string)> action) {
  ai_title_ = std::move(title);
  ai_items_ = std::move(items);
  ai_action_ = std::move(action);
  if (ai_items_.empty()) ai_notice_target_.clear();
}

bool DesktopTray::Notify(const std::wstring& title, const std::wstring& body,
                         const std::string& target) {
  if (!installed_) return false;
  auto data = IconData(window_);
  data.uFlags = NIF_INFO;
  data.dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
  lstrcpynW(data.szInfoTitle, title.c_str(), static_cast<int>(ARRAYSIZE(data.szInfoTitle)));
  lstrcpynW(data.szInfo, body.c_str(), static_cast<int>(ARRAYSIZE(data.szInfo)));
  ai_notice_target_ = target;
  return Shell_NotifyIconW(NIM_MODIFY, &data) != FALSE;
}

std::optional<LRESULT> DesktopTray::HandleMessage(UINT message,
                                                  LPARAM lparam) noexcept {
  if (!window_) {
    return std::nullopt;
  }
  if (message == kShowPanelMessage) {
    ShowWindowFromTray();
    return 0;
  }
  if (message == kQuitPanelMessage) {
    Quit();
    return 0;
  }
  if (taskbar_created_ != 0 && message == taskbar_created_) {
    // Explorer restarted and discarded its icons. If the icon cannot be
    // put back, make the window reachable rather than leaving it hidden.
    AddIcon();
    if (!installed_ && !IsWindowVisible(window_)) {
      ShowWindowFromTray();
    }
    return 0;
  }
  if (message == WM_CLOSE && installed_ && !quitting_) {
    ShowWindow(window_, SW_HIDE);
    return 0;
  }
  if (message != kTrayCallback || !installed_) {
    return std::nullopt;
  }

  switch (LOWORD(lparam)) {
    case NIN_BALLOONUSERCLICK:
      if (ai_action_ && !ai_notice_target_.empty()) {
        ShowWindowFromTray();
        ai_action_(ai_notice_target_);
      }
      break;
    case NIN_SELECT:
    case NIN_KEYSELECT:
    case WM_LBUTTONUP:
      ShowWindowFromTray();
      break;
    case WM_CONTEXTMENU:
    case WM_RBUTTONUP:
      ShowMenu();
      break;
  }
  return 0;
}

void DesktopTray::ShowWindowFromTray() noexcept {
  ShowWindow(window_, IsIconic(window_) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(window_);
}

void DesktopTray::ShowMenu() noexcept {
  if (open_label_.empty() || quit_label_.empty()) {
    return;
  }
  const HWND window = window_;
  POINT position{};
  if (!GetCursorPos(&position)) {
    return;
  }
  const HMENU menu = CreatePopupMenu();
  if (!menu) {
    return;
  }
  AppendMenuW(menu, MF_STRING, kShowPanel, open_label_.c_str());
  // The nested popup loop can receive Dart updates. Keep the original
  // commands so an old click cannot select a new item at the same position.
  const auto snapshot = ai_items_;
  if (!snapshot.empty()) {
    if (HMENU submenu = CreatePopupMenu()) {
      int id = kFirstAiCommand;
      for (const auto& item : snapshot) {
        std::wstring text;
        for (const auto ch : item.first) {
          if (ch == L'&') text += L'&';
          text += ch;
        }
        AppendMenuW(submenu, MF_STRING | (item.second.empty() ? MF_GRAYED : 0),
                    static_cast<UINT_PTR>(id++), text.c_str());
      }
      if (!AppendMenuW(menu, MF_POPUP, reinterpret_cast<UINT_PTR>(submenu),
                       ai_title_.c_str())) DestroyMenu(submenu);
    }
  }
  if (!stop_label_.empty()) {
    AppendMenuW(menu, MF_STRING, kStopCore, stop_label_.c_str());
  }
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kQuitClient, quit_label_.c_str());
  SetForegroundWindow(window);
  const int command =
      TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON,
                     position.x, position.y, 0, window, nullptr);
  DestroyMenu(menu);
  PostMessageW(window, WM_NULL, 0, 0);
  if (command >= kFirstAiCommand && window_ && ai_action_ &&
      static_cast<size_t>(command - kFirstAiCommand) < snapshot.size()) {
    const auto& op = snapshot[command - kFirstAiCommand].second;
    if (!op.empty()) {
      if (op.front() == 'o') ShowWindowFromTray();
      ai_action_(op);
    }
  } else if (command == kShowPanel && window_) {
    ShowWindowFromTray();
  } else if (command == kStopCore && window_) {
    ShowWindowFromTray();
    PostMessageW(window, kStopCoreMessage, 0, 0);
  } else if (command == kQuitClient && window_) {
    Quit();
  }
}

void DesktopTray::Quit() noexcept {
  quitting_ = true;
  PostMessageW(window_, WM_CLOSE, 0, 0);
}
