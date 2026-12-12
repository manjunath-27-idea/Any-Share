#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);

  // Keep the initial window inside the monitor work area. At 125%+ display
  // scaling a fixed 1280x720 logical window can end up larger than the screen,
  // pushing the native minimise/close buttons off-screen.
  RECT work_area{};
  ::SystemParametersInfo(SPI_GETWORKAREA, 0, &work_area, 0);
  HDC screen_dc = ::GetDC(nullptr);
  double dpi_scale = ::GetDeviceCaps(screen_dc, LOGPIXELSX) / 96.0;
  ::ReleaseDC(nullptr, screen_dc);
  if (dpi_scale <= 0) {
    dpi_scale = 1.0;
  }
  const int work_width =
      static_cast<int>((work_area.right - work_area.left) / dpi_scale);
  const int work_height =
      static_cast<int>((work_area.bottom - work_area.top) / dpi_scale);
  const int width = std::min(1280, std::max(640, work_width - 48));
  const int height = std::min(720, std::max(480, work_height - 48));
  Win32Window::Point origin(std::max(0, (work_width - width) / 2),
                            std::max(0, (work_height - height) / 2));
  Win32Window::Size size(width, height);
  if (!window.Create(L"PeerShare", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
