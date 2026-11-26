#include "window_chrome.h"

#include <commctrl.h>
#include <dwmapi.h>
#include <flutter_windows.h>
#include <windowsx.h>

namespace {

// Logical pixels, shared with lib/ui/window_title_bar.dart. The controls
// occupy the right end; the remaining strip handles native Windows move/snap.
constexpr int kCaptionHeight = 34;
constexpr int kControlsWidth = 84;
constexpr UINT_PTR kChromeSubclass = 1;

int AtDpi(int logical, UINT dpi) {
  return MulDiv(logical, dpi, USER_DEFAULT_SCREEN_DPI);
}

int MetricAtDpi(int metric, UINT dpi) {
  using GetMetric = int(WINAPI*)(int, UINT);
  static const auto get_metric = reinterpret_cast<GetMetric>(GetProcAddress(
      GetModuleHandleW(L"user32.dll"), "GetSystemMetricsForDpi"));
  return get_metric ? get_metric(metric, dpi) : GetSystemMetrics(metric);
}

LRESULT HitTest(HWND window, LPARAM lparam) {
  POINT point{GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
  RECT client{};
  if (!ScreenToClient(window, &point) || !GetClientRect(window, &client) ||
      !PtInRect(&client, point)) {
    return HTNOWHERE;
  }
  const UINT dpi = FlutterDesktopGetDpiForMonitor(
      MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST));
  if (!IsZoomed(window)) {
    const int padding = MetricAtDpi(SM_CXPADDEDBORDER, dpi);
    const int border_x = MetricAtDpi(SM_CXSIZEFRAME, dpi) + padding;
    const int border_y = MetricAtDpi(SM_CYSIZEFRAME, dpi) + padding;
    const bool left = point.x < border_x;
    const bool right = point.x >= client.right - border_x;
    if (point.y < border_y) {
      return left ? HTTOPLEFT : right ? HTTOPRIGHT : HTTOP;
    }
    if (point.y >= client.bottom - border_y) {
      return left ? HTBOTTOMLEFT : right ? HTBOTTOMRIGHT : HTBOTTOM;
    }
    if (left || right) {
      return left ? HTLEFT : HTRIGHT;
    }
  }
  return point.y < AtDpi(kCaptionHeight, dpi) &&
                 point.x < client.right - AtDpi(kControlsWidth, dpi)
             ? HTCAPTION
             : HTCLIENT;
}

LRESULT CALLBACK ViewSubclass(HWND view, UINT message, WPARAM wparam,
                              LPARAM lparam, UINT_PTR id, DWORD_PTR data) {
  if (message == WM_NCHITTEST) {
    const auto hit = HitTest(reinterpret_cast<HWND>(data), lparam);
    if (hit != HTCLIENT && hit != HTNOWHERE) {
      // Continue the hit test on the top-level window on the same UI thread.
      return HTTRANSPARENT;
    }
  } else if (message == WM_NCDESTROY) {
    RemoveWindowSubclass(view, ViewSubclass, id);
  }
  return DefSubclassProc(view, message, wparam, lparam);
}

void ExtendFrame(HWND window) {
  const MARGINS margins{0, 0, 1, 0};
  DwmExtendFrameIntoClientArea(window, &margins);
}

}  // namespace

bool WindowChrome::Attach(HWND window, HWND view) noexcept {
  if (!SetWindowSubclass(view, ViewSubclass, kChromeSubclass,
                         reinterpret_cast<DWORD_PTR>(window))) {
    return false;
  }
  view_ = view;
  ExtendFrame(window);

  // These hints are supported on Windows 11. Failure on Windows 10 leaves
  // the normal compositor shadow/border, not a second caption.
  constexpr auto corner = static_cast<DWMWINDOWATTRIBUTE>(33);
  constexpr auto border = static_cast<DWMWINDOWATTRIBUTE>(34);
  const DWORD rounded = 2;  // DWMWCP_ROUND
  const COLORREF no_accent_border = 0xFFFFFFFE;  // DWMWA_COLOR_NONE
  DwmSetWindowAttribute(window, corner, &rounded, sizeof(rounded));
  DwmSetWindowAttribute(window, border, &no_accent_border,
                        sizeof(no_accent_border));
  if (!SetWindowPos(window, nullptr, 0, 0, 0, 0,
                    SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE |
                        SWP_NOZORDER | SWP_NOACTIVATE)) {
    Detach();
    return false;
  }
  return true;
}

void WindowChrome::Detach() noexcept {
  if (view_) {
    RemoveWindowSubclass(view_, ViewSubclass, kChromeSubclass);
    view_ = nullptr;
  }
}

std::optional<LRESULT> WindowChrome::HandleMessage(HWND window, UINT message,
                                                  WPARAM wparam,
                                                  LPARAM lparam) noexcept {
  if (!enabled()) {
    return std::nullopt;
  }
  switch (message) {
    case WM_NCCALCSIZE: {
      auto& bounds = wparam
                         ? reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam)->rgrc[0]
                         : *reinterpret_cast<RECT*>(lparam);
      if (IsZoomed(window)) {
        // A maximized overlapped window extends past its monitor work area
        // by the invisible resize borders. Don't clip Flutter or the taskbar.
        MONITORINFO monitor{};
        monitor.cbSize = sizeof(monitor);
        const HMONITOR target =
            MonitorFromRect(&bounds, MONITOR_DEFAULTTONEAREST);
        RECT usable{};
        if (GetMonitorInfo(target, &monitor) &&
            IntersectRect(&usable, &bounds, &monitor.rcWork)) {
          bounds = usable;
        }
      }
      return 0;
    }
    case WM_NCHITTEST:
      return HitTest(window, lparam);
    case WM_NCACTIVATE:
      // Update the activation without asking DefWindowProc to repaint the
      // removed non-client caption.
      return DefWindowProc(window, message, wparam, -1);
    case WM_DWMCOMPOSITIONCHANGED:
      ExtendFrame(window);
      break;
  }
  return std::nullopt;
}
