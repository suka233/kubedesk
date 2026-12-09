#ifndef RUNNER_DESKTOP_SHORTCUTS_H_
#define RUNNER_DESKTOP_SHORTCUTS_H_

#include <windows.h>

#include <filesystem>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

inline constexpr wchar_t kDesktopAppId[] = L"" KD_APPLICATION_ID L".Desktop";
inline constexpr size_t kMaxAppLinkLength = 4096;
inline constexpr ULONG_PTR kAppLinkMessage = 0x4B444150;
inline constexpr ULONG_PTR kNotificationClickMessage = 0x4B444E43;

// Validates the URL and normalizes percent escapes before deriving identities.
std::optional<std::string> CanonicalAppLink(std::string_view link);
std::wstring DesktopWide(std::string_view text);

// The data directory is shared with the rest of the desktop app.
std::filesystem::path DesktopDataDirectory();
std::filesystem::path KnownFolder(const GUID& folder);
std::optional<std::wstring> Sha256Hex(std::string_view data);

struct RemoteLaunch {
  std::wstring app_id;
  std::wstring arguments;
  std::filesystem::path executable;
  std::filesystem::path icon;
};

HRESULT MakeRemoteLaunch(std::string_view link, const std::vector<uint8_t>* png,
                         RemoteLaunch* launch);
HRESULT SetRemoteWindowGroup(HWND hwnd, const RemoteLaunch& launch,
                             const std::wstring& name);
void ClearRemoteWindowGroup(HWND hwnd);
HRESULT UpdateRemoteShortcut(const RemoteLaunch& launch, const std::wstring& name,
                             bool desktop, bool remove);

// Adds the desktop identity and Toast activator to a shortcut created by setup.
HRESULT SetNotificationShortcut(const std::filesystem::path& path, const GUID& activator);
bool IsNotificationShortcut(const std::filesystem::path& path, const GUID& activator);

#endif  // RUNNER_DESKTOP_SHORTCUTS_H_
