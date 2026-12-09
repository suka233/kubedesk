#include "desktop_shortcuts.h"

#include <bcrypt.h>
#include <gdiplus.h>
#include <propkey.h>
#include <propvarutil.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <algorithm>
#include <array>
#include <fstream>

#include "utils.h"

namespace {

using Microsoft::WRL::ComPtr;
namespace fs = std::filesystem;

constexpr std::string_view kAppLinkPrefix = "kubedesk://app/";
constexpr char kHex[] = "0123456789ABCDEF";
constexpr size_t kMaxPngSize = 8 * 1024 * 1024;
constexpr wchar_t kShortcutFolder[] = L"KubeDesk \u5E94\u7528";

bool Unreserved(unsigned char value) {
  return (value >= 'A' && value <= 'Z') || (value >= 'a' && value <= 'z') ||
         (value >= '0' && value <= '9') || value == '-' || value == '.' ||
         value == '_' || value == '~';
}

int HexValue(unsigned char digit) {
  if (digit >= '0' && digit <= '9') return digit - '0';
  if (digit >= 'A' && digit <= 'F') return digit - 'A' + 10;
  if (digit >= 'a' && digit <= 'f') return digit - 'a' + 10;
  return -1;
}

bool AppendComponent(std::string_view component, std::string* canonical) {
  if (component.empty()) return false;
  std::string decoded;
  for (size_t i = 0; i < component.size(); ++i) {
    unsigned char ch = component[i];
    if (ch == '%' && i + 2 < component.size()) {
      const int high = HexValue(component[i + 1]);
      const int low = HexValue(component[i + 2]);
      if (high < 0 || low < 0) return false;
      ch = static_cast<unsigned char>(high * 16 + low);
      i += 2;
    } else if (!Unreserved(ch)) {
      return false;
    }
    if (ch < 32 || ch == 127 || ch == '/' || ch == '\\') return false;
    decoded.push_back(static_cast<char>(ch));
  }
  if (decoded == "." || decoded == ".." || DesktopWide(decoded).empty()) return false;
  for (unsigned char ch : decoded) {
    if (Unreserved(ch)) {
      canonical->push_back(static_cast<char>(ch));
    } else {
      canonical->push_back('%');
      canonical->push_back(kHex[ch >> 4]);
      canonical->push_back(kHex[ch & 15]);
    }
  }
  return true;
}

HRESULT SetString(IPropertyStore* store, REFPROPERTYKEY key, const std::wstring& text) {
  PROPVARIANT value = {};
  value.vt = VT_LPWSTR;
  value.pwszVal = const_cast<PWSTR>(text.c_str());
  return store->SetValue(key, value);
}

// ICO entries can contain PNG data. Normalize the source to a square image so
// the shell can extract the same icon at Start menu and taskbar sizes.
HRESULT WriteIcon(const fs::path& path, const std::vector<uint8_t>& png) {
  if (png.size() > kMaxPngSize) return E_INVALIDARG;
  ULONG_PTR token = 0;
  Gdiplus::GdiplusStartupInput settings;
  if (Gdiplus::GdiplusStartup(&token, &settings, nullptr) != Gdiplus::Ok) return E_FAIL;
  struct Shutdown {
    ULONG_PTR token;
    ~Shutdown() { Gdiplus::GdiplusShutdown(token); }
  } shutdown{token};
  ComPtr<IStream> input;
  input.Attach(SHCreateMemStream(png.data(), static_cast<UINT>(png.size())));
  if (!input) return E_OUTOFMEMORY;
  Gdiplus::Bitmap image(input.Get());
  GUID format = {};
  if (image.GetLastStatus() != Gdiplus::Ok || image.GetRawFormat(&format) != Gdiplus::Ok ||
      format != Gdiplus::ImageFormatPNG || !image.GetWidth() || !image.GetHeight() ||
      image.GetWidth() > 4096 || image.GetHeight() > 4096) return E_INVALIDARG;

  Gdiplus::Bitmap square(256, 256, PixelFormat32bppARGB);
  {
    Gdiplus::Graphics drawing(&square);
    drawing.Clear(Gdiplus::Color(0, 0, 0, 0));
    drawing.SetInterpolationMode(Gdiplus::InterpolationModeHighQualityBicubic);
    const float scale = 256.f / static_cast<float>(std::max(image.GetWidth(), image.GetHeight()));
    const float width = static_cast<float>(image.GetWidth()) * scale;
    const float height = static_cast<float>(image.GetHeight()) * scale;
    if (drawing.DrawImage(&image, (256.f - width) / 2, (256.f - height) / 2,
                          width, height) != Gdiplus::Ok) return E_FAIL;
  }
  ComPtr<IStream> output;
  HRESULT hr = CreateStreamOnHGlobal(nullptr, TRUE, &output);
  if (FAILED(hr)) return hr;
  constexpr CLSID png_encoder{0x557cf406, 0x1a04, 0x11d3,
                              {0x9a, 0x73, 0, 0, 0xf8, 0x1e, 0xf3, 0x2e}};
  if (square.Save(output.Get(), &png_encoder, nullptr) != Gdiplus::Ok) return E_FAIL;
  STATSTG length = {};
  if (FAILED(hr = output->Stat(&length, STATFLAG_NONAME))) return hr;
  if (length.cbSize.HighPart || !length.cbSize.LowPart) return E_FAIL;
  std::vector<char> bytes(length.cbSize.LowPart);
  ULONG read = 0;
  if (FAILED(hr = output->Seek({}, STREAM_SEEK_SET, nullptr)) ||
      FAILED(hr = output->Read(bytes.data(), static_cast<ULONG>(bytes.size()), &read))) return hr;
  if (read != bytes.size()) return E_FAIL;

  // A single 256 x 256, 32-bit entry. The two zero dimensions encode 256.
  constexpr std::array<unsigned char, 14> header{0, 0, 1, 0, 1, 0, 0, 0,
                                                 0, 0, 1, 0, 32, 0};
  const DWORD offset = 22;
  const fs::path temp = path.wstring() + L".tmp";
  std::ofstream file(temp, std::ios::binary | std::ios::trunc);
  file.write(reinterpret_cast<const char*>(header.data()), header.size());
  file.write(reinterpret_cast<const char*>(&read), sizeof(read));
  file.write(reinterpret_cast<const char*>(&offset), sizeof(offset));
  file.write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
  file.close();
  hr = S_OK;
  if (!file) hr = E_FAIL;
  else if (!MoveFileExW(temp.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING)) hr = HRESULT_FROM_WIN32(GetLastError());
  if (FAILED(hr)) DeleteFileW(temp.c_str());
  return hr;
}

HRESULT CreateShellLink(ComPtr<IShellLinkW>* link, ComPtr<IPersistFile>* file,
                        ComPtr<IPropertyStore>* properties) {
  HRESULT hr = CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(link->ReleaseAndGetAddressOf()));
  if (SUCCEEDED(hr)) hr = link->As(file);
  if (SUCCEEDED(hr)) hr = link->As(properties);
  return hr;
}

bool HasIdentity(IPropertyStore* properties, const wchar_t* id) {
  PROPVARIANT stored = {};
  const bool matches = SUCCEEDED(properties->GetValue(PKEY_AppUserModel_ID, &stored)) &&
                       stored.vt == VT_LPWSTR && stored.pwszVal && wcscmp(stored.pwszVal, id) == 0;
  PropVariantClear(&stored);
  return matches;
}

bool OwnsLink(const fs::path& path, const RemoteLaunch& launch) {
  ComPtr<IShellLinkW> link;
  ComPtr<IPersistFile> file;
  ComPtr<IPropertyStore> properties;
  return SUCCEEDED(CreateShellLink(&link, &file, &properties)) &&
         SUCCEEDED(file->Load(path.c_str(), STGM_READ)) && HasIdentity(properties.Get(), launch.app_id.c_str());
}

std::wstring ShortcutName(std::wstring name) {
  for (wchar_t& c : name) {
    if (c < 32 || std::wstring_view(L"<>:\"/\\|?*").find(c) != std::wstring_view::npos) c = L'_';
  }
  if (name.size() > 128) {
    name.resize(128);
    if (name.back() >= 0xd800 && name.back() <= 0xdbff) name.pop_back();
  }
  const auto last = name.find_last_not_of(L". ");
  if (last == std::wstring::npos) return {};
  name.resize(last + 1);
  const auto stem = name.substr(0, name.find(L'.'));
  constexpr const wchar_t* reserved[] = {L"CON", L"PRN", L"AUX", L"NUL", L"COM1", L"COM2", L"COM3",
      L"COM4", L"COM5", L"COM6", L"COM7", L"COM8", L"COM9", L"LPT1", L"LPT2", L"LPT3", L"LPT4",
      L"LPT5", L"LPT6", L"LPT7", L"LPT8", L"LPT9", L"COM\u00b9", L"COM\u00b2", L"COM\u00b3",
      L"LPT\u00b9", L"LPT\u00b2", L"LPT\u00b3"};
  for (const auto* device : reserved) {
    if (_wcsicmp(stem.c_str(), device) == 0) return L"_" + name;
  }
  return name;
}

HRESULT SaveRemoteLink(const fs::path& path, const RemoteLaunch& launch,
                       const std::wstring& name, bool update) {
  ComPtr<IShellLinkW> link;
  ComPtr<IPersistFile> file;
  ComPtr<IPropertyStore> properties;
  HRESULT hr = CreateShellLink(&link, &file, &properties);
  if (FAILED(hr) || FAILED(hr = link->SetPath(launch.executable.c_str())) ||
      FAILED(hr = link->SetArguments(launch.arguments.c_str())) ||
      FAILED(hr = link->SetWorkingDirectory(launch.executable.parent_path().c_str())) ||
      FAILED(hr = link->SetDescription(name.c_str())) ||
      FAILED(hr = link->SetIconLocation(launch.icon.c_str(), 0)) ||
      FAILED(hr = SetString(properties.Get(), PKEY_AppUserModel_ID, launch.app_id)) ||
      FAILED(hr = properties->Commit())) return hr;
  GUID id{};
  wchar_t token[39]{};
  if (FAILED(hr = CoCreateGuid(&id)) || !StringFromGUID2(id, token, 39)) return E_FAIL;
  const fs::path temp = path.parent_path() / (std::wstring(token) + L".lnk");
  hr = file->Save(temp.c_str(), TRUE);
  if (SUCCEEDED(hr) && !MoveFileExW(temp.c_str(), path.c_str(), update ? MOVEFILE_REPLACE_EXISTING : 0)) {
    hr = HRESULT_FROM_WIN32(GetLastError());
  }
  if (FAILED(hr)) DeleteFileW(temp.c_str());
  return hr;
}

HRESULT UpdateLinkInFolder(const fs::path& folder, const std::wstring& name,
                           const RemoteLaunch& launch, bool remove) {
  if (folder.empty()) return E_FAIL;
  const auto suffix = launch.app_id.substr(launch.app_id.size() - 12);
  const fs::path paths[] = {folder / (name + L".lnk"), folder / (name + L" (" + suffix + L").lnk")};
  fs::path target;
  for (const auto& path : paths) {
    const DWORD attributes = GetFileAttributesW(path.c_str());
    if (attributes == INVALID_FILE_ATTRIBUTES) {
      const auto error = GetLastError();
      if (error != ERROR_FILE_NOT_FOUND && error != ERROR_PATH_NOT_FOUND) return HRESULT_FROM_WIN32(error);
      if (target.empty()) target = path;
      continue;
    }
    if ((attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) || !OwnsLink(path, launch)) continue;
    if (remove) {
      if (!DeleteFileW(path.c_str())) return HRESULT_FROM_WIN32(GetLastError());
      SHChangeNotify(SHCNE_DELETE, SHCNF_PATHW, path.c_str(), nullptr);
    } else {
      target = path;
      break;
    }
  }
  if (remove) return S_OK;
  if (target.empty()) return HRESULT_FROM_WIN32(ERROR_ALREADY_EXISTS);
  std::error_code error;
  fs::create_directories(folder, error);
  if (error) return HRESULT_FROM_WIN32(error.value());
  const bool updating = GetFileAttributesW(target.c_str()) != INVALID_FILE_ATTRIBUTES;
  if (updating && !OwnsLink(target, launch)) return HRESULT_FROM_WIN32(ERROR_ALREADY_EXISTS);
  const HRESULT hr = SaveRemoteLink(target, launch, name, updating);
  if (SUCCEEDED(hr)) SHChangeNotify(updating ? SHCNE_UPDATEITEM : SHCNE_CREATE,
                                    SHCNF_PATHW, target.c_str(), nullptr);
  return hr;
}

}  // namespace

std::optional<std::string> CanonicalAppLink(std::string_view link) {
  if (link.size() > kMaxAppLinkLength || link.substr(0, kAppLinkPrefix.size()) != kAppLinkPrefix) {
    return std::nullopt;
  }
  const auto path = link.substr(kAppLinkPrefix.size());
  const auto slash = path.find('/');
  if (slash == std::string_view::npos) return std::nullopt;
  std::string canonical(kAppLinkPrefix);
  if (!AppendComponent(path.substr(0, slash), &canonical)) return std::nullopt;
  canonical += '/';
  if (!AppendComponent(path.substr(slash + 1), &canonical)) return std::nullopt;
  return canonical;
}

std::wstring DesktopWide(std::string_view text) {
  if (text.empty() || text.size() > INT_MAX) return {};
  const int length = static_cast<int>(text.size());
  const int chars = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), length, nullptr, 0);
  if (!chars) return {};
  std::wstring value(chars, L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), length, value.data(), chars);
  return value;
}

std::filesystem::path KnownFolder(const GUID& folder) {
  PWSTR raw = nullptr;
  const HRESULT hr = SHGetKnownFolderPath(folder, 0, nullptr, &raw);
  const fs::path path = SUCCEEDED(hr) && raw ? fs::path(raw) : fs::path();
  CoTaskMemFree(raw);
  return path;
}

std::filesystem::path DesktopDataDirectory() {
  const DWORD length = GetEnvironmentVariableW(L"KD_DATA_DIR", nullptr, 0);
  if (length) {
    std::wstring value(length, L'\0');
    const DWORD copied = GetEnvironmentVariableW(L"KD_DATA_DIR", value.data(), length);
    if (!copied || copied >= length) return {};
    value.resize(copied);
    return fs::path(value) / L"desktop-integration";
  }
  const auto data = KnownFolder(FOLDERID_RoamingAppData);
  return data.empty() ? fs::path() : data / L"" KD_PRODUCT_NAME / L"desktop-integration";
}

std::optional<std::wstring> Sha256Hex(std::string_view data) {
  BCRYPT_ALG_HANDLE provider = nullptr;
  if (data.size() > ULONG_MAX || BCryptOpenAlgorithmProvider(&provider, BCRYPT_SHA256_ALGORITHM, nullptr, 0) < 0) {
    return std::nullopt;
  }
  std::array<unsigned char, 32> hash{};
  const NTSTATUS status = BCryptHash(provider, nullptr, 0,
      reinterpret_cast<PUCHAR>(const_cast<char*>(data.data())), static_cast<ULONG>(data.size()),
      hash.data(), static_cast<ULONG>(hash.size()));
  BCryptCloseAlgorithmProvider(provider, 0);
  if (status < 0) return std::nullopt;
  std::wstring hex;
  for (unsigned char byte : hash) {
    hex.push_back(static_cast<wchar_t>(kHex[byte >> 4]));
    hex.push_back(static_cast<wchar_t>(kHex[byte & 15]));
  }
  return hex;
}

HRESULT MakeRemoteLaunch(std::string_view link, const std::vector<uint8_t>* png, RemoteLaunch* launch) {
  const auto canonical = CanonicalAppLink(link);
  if (!canonical) return E_INVALIDARG;
  const auto identity = Sha256Hex(*canonical);
  if (!identity) return E_FAIL;
  launch->app_id = std::wstring(kDesktopAppId) + L".Remote." + *identity;
  launch->arguments = L"--open \"" + DesktopWide(*canonical) + L"\"";
  launch->executable = ExecutablePath();
  if (launch->executable.empty()) return E_FAIL;
  launch->icon = launch->executable;
  if (!png || png->empty()) return S_OK;
  if (png->size() > kMaxPngSize) return E_INVALIDARG;
  const fs::path root = DesktopDataDirectory();
  const auto hash = Sha256Hex({reinterpret_cast<const char*>(png->data()), png->size()});
  if (root.empty() || !hash) return E_FAIL;
  const fs::path icons = root / L"icons";
  std::error_code error;
  fs::create_directories(icons, error);
  if (error) return HRESULT_FROM_WIN32(error.value());
  launch->icon = icons / (*hash + L".ico");
  const bool exists = fs::exists(launch->icon, error);
  if (error) return HRESULT_FROM_WIN32(error.value());
  return exists ? S_OK : WriteIcon(launch->icon, *png);
}

HRESULT SetRemoteWindowGroup(HWND hwnd, const RemoteLaunch& launch, const std::wstring& name) {
  if (name.empty()) return E_INVALIDARG;
  ComPtr<IPropertyStore> store;
  HRESULT hr = SHGetPropertyStoreForWindow(hwnd, IID_PPV_ARGS(&store));
  // Set metadata before the AppUserModelID tells the taskbar to use it.
  const PROPVARIANT empty = {};
  // An initial '@' would make the shell interpret the remote name as a resource path.
  const auto display = name.front() == L'@' ? L" " + name : name;
  if (FAILED(hr) ||
      FAILED(hr = SetString(store.Get(), PKEY_AppUserModel_RelaunchCommand,
                            L"\"" + launch.executable.wstring() + L"\" " + launch.arguments)) ||
      FAILED(hr = SetString(store.Get(), PKEY_AppUserModel_RelaunchDisplayNameResource, display)) ||
      FAILED(hr = SetString(store.Get(), PKEY_AppUserModel_RelaunchIconResource, launch.icon.wstring() + L",0")) ||
      FAILED(hr = store->SetValue(PKEY_AppUserModel_PreventPinning, empty))) return hr;
  return SetString(store.Get(), PKEY_AppUserModel_ID, launch.app_id);
}

void ClearRemoteWindowGroup(HWND hwnd) {
  ComPtr<IPropertyStore> store;
  if (FAILED(SHGetPropertyStoreForWindow(hwnd, IID_PPV_ARGS(&store)))) return;
  const PROPVARIANT empty = {};
  for (const auto& key : {PKEY_AppUserModel_ID, PKEY_AppUserModel_PreventPinning,
                        PKEY_AppUserModel_RelaunchCommand, PKEY_AppUserModel_RelaunchDisplayNameResource,
                        PKEY_AppUserModel_RelaunchIconResource}) store->SetValue(key, empty);
}

HRESULT UpdateRemoteShortcut(const RemoteLaunch& launch, const std::wstring& name,
                             bool desktop, bool remove) {
  const auto sanitized = ShortcutName(name);
  if (sanitized.empty()) return E_INVALIDARG;
  const auto programs = KnownFolder(FOLDERID_Programs);
  if (programs.empty()) return E_FAIL;
  const HRESULT start = UpdateLinkInFolder(programs / kShortcutFolder, sanitized, launch, remove);
  if (FAILED(start) && !remove) return start;
  if (desktop || remove) {
    const HRESULT result = UpdateLinkInFolder(KnownFolder(FOLDERID_Desktop), sanitized, launch, remove);
    if (FAILED(result) && SUCCEEDED(start)) return result;
  }
  return start;
}

HRESULT SetNotificationShortcut(const std::filesystem::path& path, const GUID& activator) {
  ComPtr<IShellLinkW> link;
  ComPtr<IPersistFile> file;
  ComPtr<IPropertyStore> properties;
  HRESULT hr = CreateShellLink(&link, &file, &properties);
  if (FAILED(hr) || FAILED(hr = file->Load(path.c_str(), STGM_READWRITE)) ||
      FAILED(hr = SetString(properties.Get(), PKEY_AppUserModel_ID, kDesktopAppId))) return hr;
  PROPVARIANT clsid = {};
  clsid.vt = VT_CLSID;
  clsid.puuid = const_cast<GUID*>(&activator);
  if (FAILED(hr = properties->SetValue(PKEY_AppUserModel_ToastActivatorCLSID, clsid)) ||
      FAILED(hr = properties->Commit()) || FAILED(hr = file->Save(path.c_str(), TRUE))) return hr;
  SHChangeNotify(SHCNE_UPDATEITEM, SHCNF_PATHW, path.c_str(), nullptr);
  return S_OK;
}

bool IsNotificationShortcut(const std::filesystem::path& path, const GUID& activator) {
  ComPtr<IShellLinkW> link;
  ComPtr<IPersistFile> file;
  ComPtr<IPropertyStore> properties;
  if (FAILED(CreateShellLink(&link, &file, &properties)) || FAILED(file->Load(path.c_str(), STGM_READ)) ||
      !HasIdentity(properties.Get(), kDesktopAppId)) return false;
  PROPVARIANT clsid = {};
  const bool matches = SUCCEEDED(properties->GetValue(PKEY_AppUserModel_ToastActivatorCLSID, &clsid)) &&
                       clsid.vt == VT_CLSID && clsid.puuid && *clsid.puuid == activator;
  PropVariantClear(&clsid);
  return matches;
}
