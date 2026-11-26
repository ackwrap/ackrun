#ifndef RUNNER_WINDOW_CHROME_H_
#define RUNNER_WINDOW_CHROME_H_

#include <windows.h>

#include <optional>

// Replaces only the caption, preserving the real overlapped Win32 window.
class WindowChrome {
 public:
  bool Attach(HWND window, HWND view) noexcept;
  void Detach() noexcept;
  bool enabled() const noexcept { return view_ != nullptr; }
  std::optional<LRESULT> HandleMessage(HWND window, UINT message, WPARAM wparam,
                                       LPARAM lparam) noexcept;

 private:
  HWND view_ = nullptr;
};

#endif  // RUNNER_WINDOW_CHROME_H_
