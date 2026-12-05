#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <map>
#include <memory>
#include <string>

#include "desktop_tray.h"
#include "win32_window.h"
#include "window_chrome.h"

// A native window hosting the Flutter view and its notification icon.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project,
                         HWND main_window = nullptr,
                         flutter::EncodableValue workbench_launch =
                             flutter::EncodableValue());
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  bool OpenSshWorkbench(const flutter::EncodableValue& launch);
  void SetWorkbenchLocale(const std::string& locale);
  void PrepareWorkbenchClose(HWND window);

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;
  // A workbench is an unowned top-level window. Its main HWND is only used
  // to report destruction and release ownership of the runner object.
  const HWND main_window_;
  flutter::EncodableValue workbench_launch_;
  std::map<HWND, std::unique_ptr<FlutterWindow>> workbenches_;
  bool closing_ = false;
  bool workbench_visible_ = true;
  WindowChrome chrome_;
  DesktopTray tray_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
