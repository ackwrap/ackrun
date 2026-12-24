#include "flutter_window.h"

#include <optional>
#include <utility>

#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"
#include "managed_panel_connection.h"
#include "utils.h"

namespace {

constexpr UINT kWorkbenchDestroyed = WM_APP + 3;
constexpr UINT kFinishWorkbenchClose = WM_APP + 4;
constexpr UINT_PTR kWorkbenchCloseTimer = 1;
constexpr UINT kWorkbenchCloseTimeoutMs = 12000;

// A running panel can predate a package manager's environment changes.
// Read the saved values without changing the panel's or the user's PATH.
std::string SavedPath(HKEY root, const wchar_t* key,
                      const wchar_t* name = L"Path") {
  std::wstring path(32768, L'\0');
  DWORD size = static_cast<DWORD>(path.size() * sizeof(wchar_t));
  if (RegGetValueW(root, key, name, RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ,
                   nullptr, path.data(), &size) != ERROR_SUCCESS) {
    return {};
  }
  return Utf8FromUtf16(path.c_str());
}

std::string StringArgument(const flutter::EncodableMap& values,
                           const std::string& key) {
  const auto entry = values.find(flutter::EncodableValue(key));
  const auto* text = entry == values.end()
                         ? nullptr
                         : std::get_if<std::string>(&entry->second);
  return text ? *text : std::string();
}

std::wstring Utf16Label(const std::string& text) {
  if (text.empty() || text.size() > 2048) return {};
  const int bytes = static_cast<int>(text.size());
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                        text.data(), bytes, nullptr, 0);
  if (length <= 0) return {};
  std::wstring label(static_cast<size_t>(length), L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), bytes,
                      label.data(), length);
  return label;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             HWND main_window,
                             flutter::EncodableValue workbench_launch)
    : project_(project),
      main_window_(main_window),
      workbench_launch_(std::move(workbench_launch)) {}

FlutterWindow::~FlutterWindow() {
  Destroy();
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  const HWND view = flutter_controller_->view()->GetNativeWindow();
  SetChildContent(view);
  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "ackwrap/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    const auto& method = call.method_name();
    if (method == "aiClientPath") {
      constexpr auto machine =
          LR"(SYSTEM\CurrentControlSet\Control\Session Manager\Environment)";
      auto paths = SavedPath(HKEY_LOCAL_MACHINE, machine) + ";" +
                   SavedPath(HKEY_CURRENT_USER, L"Environment");
      auto scoop = SavedPath(HKEY_CURRENT_USER, L"Environment", L"SCOOP");
      if (scoop.empty()) {
        scoop = SavedPath(HKEY_LOCAL_MACHINE, machine, L"SCOOP");
      }
      if (!scoop.empty() && scoop.find(';') == std::string::npos) {
        paths += ";" + scoop + R"(\apps\nodejs\current\bin)";
        paths += ";" + scoop + R"(\apps\nodejs-lts\current\bin)";
      }
      result->Success(flutter::EncodableValue(paths));
      return;
    }
    const HWND window = GetHandle();
    if (method == "managedServiceConnection") {
      const auto connection = ReadManagedPanelConnection();
      if (!connection) {
        result->Success();
        return;
      }
      using flutter::EncodableValue;
      result->Success(EncodableValue(flutter::EncodableMap{
          {EncodableValue("pid"), EncodableValue(connection->pid)},
          {EncodableValue("record"), EncodableValue(connection->record)},
      }));
      return;
    }
    if (method == "openSshWorkbench" && !main_window_) {
      const auto* launch = call.arguments();
      result->Success(flutter::EncodableValue(
          launch && OpenSshWorkbench(*launch)));
      return;
    }
    if (method == "takeSshWorkbenchLaunch" && main_window_) {
      result->Success(
          std::exchange(workbench_launch_, flutter::EncodableValue()));
      return;
    }
    if (method == "showAiWindow" && !main_window_) {
      tray_.ShowWindowFromTray();
      result->Success();
      return;
    }
    if ((method == "setDesktopLanguage" || method == "aiNotify" ||
         method == "aiNotificationPermission") && !main_window_) {
      if (method == "aiNotificationPermission") {
        result->Success(flutter::EncodableValue(true));
        return;
      }
      const auto* arguments = call.arguments();
      const auto* labels = arguments
                               ? std::get_if<flutter::EncodableMap>(arguments)
                               : nullptr;
      if (!labels) {
        result->Error("invalid_arguments");
        return;
      }
      if (method == "aiNotify") {
        result->Success(flutter::EncodableValue(tray_.Notify(
            Utf16Label(StringArgument(*labels, "title")),
            Utf16Label(StringArgument(*labels, "body")),
            StringArgument(*labels, "target"))));
        return;
      }
      DesktopTray::AiMenu items;
      for (int i = 0; i < 64; ++i) {
        auto text = Utf16Label(StringArgument(*labels, "aiLabel" + std::to_string(i)));
        if (text.empty()) break;
        items.emplace_back(std::move(text), StringArgument(*labels, "aiAction" + std::to_string(i)));
      }
      tray_.SetAiMenu(Utf16Label(StringArgument(*labels, "aiTitle")), std::move(items),
                      [this](std::string op) {
        if (window_channel_) window_channel_->InvokeMethod(
            "aiAction", std::make_unique<flutter::EncodableValue>(std::move(op)));
      });
      tray_.SetLabels(Utf16Label(StringArgument(*labels, "open")),
                      Utf16Label(StringArgument(*labels, "stop")),
                      Utf16Label(StringArgument(*labels, "quit")));
      const auto locale = StringArgument(*labels, "locale");
      if (!locale.empty()) {
        for (const auto& entry : workbenches_) {
          entry.second->SetWorkbenchLocale(locale);
        }
      }
      result->Success();
      return;
    }
    if (method == "setSshWorkbenchTitle" && main_window_) {
      const auto* argument = call.arguments();
      const auto* text =
          argument ? std::get_if<std::string>(argument) : nullptr;
      if (window && text) {
        const auto title = Utf16Label(*text);
        if (!title.empty()) SetWindowTextW(window, title.c_str());
      }
      result->Success();
      return;
    }
    if (method == "enableCustomCaption") {
      const bool enabled = window && (chrome_.enabled() || chrome_.Attach(
          window, flutter_controller_->view()->GetNativeWindow()));
      result->Success(flutter::EncodableValue(enabled));
      return;
    }
    UINT message = WM_SYSCOMMAND;
    WPARAM command = 0;
    if (method == "close") {
      // Follow the same close path as Alt+F4 and the native system menu.
      message = WM_CLOSE;
    } else if (method == "minimize") {
      command = SC_MINIMIZE;
    } else if (method == "toggleMaximize") {
      command = IsZoomed(window) ? SC_RESTORE : SC_MAXIMIZE;
    } else {
      result->NotImplemented();
      return;
    }
    if (window && PostMessage(window, message, command, 0)) {
      result->Success();
    } else {
      result->Error("window_unavailable");
    }
  });
  if (!main_window_) {
    tray_.Start(GetHandle());
  }

  flutter_controller_->engine()->SetNextFrameCallback([this]() {
    if (!closing_) Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  workbenches_.clear();
  tray_.Stop();
  chrome_.Detach();
  if (window_channel_) {
    window_channel_->SetMethodCallHandler(nullptr);
  }
  window_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

bool FlutterWindow::OpenSshWorkbench(const flutter::EncodableValue& launch) {
  const HWND main = GetHandle();
  if (!main || closing_ ||
      !std::holds_alternative<flutter::EncodableMap>(launch)) {
    return false;
  }
  auto project = project_;
  const auto& arguments = std::get<flutter::EncodableMap>(launch);
  project.set_dart_entrypoint("sshWorkbenchMain");
  project.set_dart_entrypoint_arguments({StringArgument(arguments, "locale")});
  auto workbench = std::make_unique<FlutterWindow>(project, main, launch);
  const HMONITOR monitor = MonitorFromWindow(main, MONITOR_DEFAULTTONEAREST);
  const auto title = Utf16Label(StringArgument(arguments, "title"));
  if (!workbench->Create(title.empty() ? L"Ackwrap" : title, Point(56, 48),
                         Size(1120, 720), monitor)) {
    return false;
  }
  const HWND window = workbench->GetHandle();
  workbenches_.emplace(window, std::move(workbench));
  return true;
}

void FlutterWindow::SetWorkbenchLocale(const std::string& locale) {
  if (closing_ || !window_channel_) return;
  // A window that has not taken its launch data will read the latest locale
  // even if its Flutter method handler has not started yet.
  if (auto* launch = std::get_if<flutter::EncodableMap>(&workbench_launch_)) {
    launch->insert_or_assign(flutter::EncodableValue("locale"),
                             flutter::EncodableValue(locale));
    return;
  }
  window_channel_->InvokeMethod(
      "setSshWorkbenchLocale",
      std::make_unique<flutter::EncodableValue>(locale));
}

void FlutterWindow::PrepareWorkbenchClose(HWND window) {
  if (closing_) return;
  closing_ = true;
  if (!window_channel_ ||
      !SetTimer(window, kWorkbenchCloseTimer, kWorkbenchCloseTimeoutMs,
                nullptr)) {
    PostMessageW(window, kFinishWorkbenchClose, 0, 0);
    return;
  }
  const auto finish = [window]() {
    PostMessageW(window, kFinishWorkbenchClose, 0, 0);
  };
  window_channel_->InvokeMethod(
      "prepareSshWorkbenchClose", nullptr,
      std::make_unique<flutter::MethodResultFunctions<flutter::EncodableValue>>(
          [finish](const auto*) { finish(); },
          [finish](const auto&, const auto&, const auto*) { finish(); },
          finish));
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == DesktopTray::kStopCoreMessage && !main_window_ &&
      window_channel_ && !closing_) {
    window_channel_->InvokeMethod("stopCore", nullptr);
    return 0;
  }
  if (auto result = tray_.HandleMessage(message, lparam)) {
    return *result;
  }
  if (main_window_) {
    if (message == WM_CLOSE) {
      PrepareWorkbenchClose(hwnd);
      return 0;
    }
    if (message == kFinishWorkbenchClose ||
        (message == WM_TIMER && wparam == kWorkbenchCloseTimer)) {
      KillTimer(hwnd, kWorkbenchCloseTimer);
      DestroyWindow(hwnd);
      return 0;
    }
    if (message == WM_DESTROY) {
      PostMessageW(main_window_, kWorkbenchDestroyed,
                   reinterpret_cast<WPARAM>(hwnd), 0);
    }
    if (message == WM_SIZE && window_channel_ &&
        (wparam == SIZE_MINIMIZED || wparam == SIZE_RESTORED ||
         wparam == SIZE_MAXIMIZED)) {
      const bool visible = wparam != SIZE_MINIMIZED;
      if (visible != workbench_visible_) {
        workbench_visible_ = visible;
        window_channel_->InvokeMethod(
            "setSshWorkbenchVisible",
            std::make_unique<flutter::EncodableValue>(visible));
      }
    }
  } else {
    if (message == kWorkbenchDestroyed) {
      const auto it = workbenches_.find(reinterpret_cast<HWND>(wparam));
      if (it != workbenches_.end() && !it->second->GetHandle()) {
        workbenches_.erase(it);
      }
      if (closing_ && workbenches_.empty()) {
        PostMessageW(hwnd, WM_CLOSE, 0, 0);
      }
      return 0;
    }
    if (message == WM_CLOSE && !workbenches_.empty()) {
      closing_ = true;
      for (const auto& entry : workbenches_) {
        PostMessageW(entry.first, WM_CLOSE, 0, 0);
      }
      return 0;
    }
  }
  if (auto result = chrome_.HandleMessage(hwnd, message, wparam, lparam)) {
    return *result;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
