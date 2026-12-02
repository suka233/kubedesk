// Flutter initializes its Windows accessibility tree on WM_GETOBJECT.
// Use the system window proxy by default to avoid crashes tracked in
// flutter/flutter#175041 and flutter/flutter#195399. Remove this workaround
// once the upstream fixes reach the app's Flutter stable release.

#include "accessibility_gate.h"

#include <commctrl.h>
#include <tlhelp32.h>

namespace {

constexpr UINT_PTR kAccessibilityGateSubclassId = 2;
constexpr ULONGLONG kDetectionCacheMs = 3000;
// UiaRootObjectId from the Windows SDK's UIAutomationCoreApi.h.
constexpr DWORD kUiaRootObjectId = static_cast<DWORD>(-25);

bool DetectAssistiveTechnology() {
  BOOL screen_reader = FALSE;
  if (SystemParametersInfoW(SPI_GETSCREENREADER, 0, &screen_reader, 0) &&
      screen_reader) {
    return true;
  }

  const HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) {
    return false;
  }

  PROCESSENTRY32W process{};
  process.dwSize = sizeof(process);
  bool narrator_running = false;
  for (BOOL found = Process32FirstW(snapshot, &process); found;
       found = Process32NextW(snapshot, &process)) {
    if (CompareStringOrdinal(process.szExeFile, -1, L"Narrator.exe", -1,
                             TRUE) == CSTR_EQUAL) {
      narrator_running = true;
      break;
    }
  }
  CloseHandle(snapshot);
  return narrator_running;
}

bool IsAssistiveTechnologyActive() {
  // Views on the same window thread share the detection result.
  thread_local ULONGLONG expires_at = 0;
  thread_local bool active = false;
  const ULONGLONG now = GetTickCount64();
  if (now >= expires_at) {
    active = DetectAssistiveTechnology();
    expires_at = now + kDetectionCacheMs;
  }
  return active;
}

LRESULT CALLBACK AccessibilityGateProc(HWND hwnd, UINT message, WPARAM wparam,
                                       LPARAM lparam, UINT_PTR subclass_id,
                                       DWORD_PTR) {
  if (message == WM_GETOBJECT) {
    const DWORD object_id = static_cast<DWORD>(static_cast<DWORD_PTR>(lparam));
    if ((object_id == static_cast<DWORD>(OBJID_CLIENT) ||
         object_id == kUiaRootObjectId) &&
        !IsAssistiveTechnologyActive()) {
      return DefWindowProcW(hwnd, message, wparam, lparam);
    }
  } else if (message == WM_NCDESTROY) {
    RemoveWindowSubclass(hwnd, AccessibilityGateProc, subclass_id);
  }
  return DefSubclassProc(hwnd, message, wparam, lparam);
}

}  // namespace

void InstallAccessibilityGate(HWND view) {
  SetWindowSubclass(view, AccessibilityGateProc, kAccessibilityGateSubclassId,
                    0);
}
