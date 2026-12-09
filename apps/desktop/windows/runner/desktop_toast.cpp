#include "desktop_toast.h"

#include <NotificationActivationCallback.h>
#include <shlobj.h>
#include <shlwapi.h>
#include <unknwn.h>
#include <wininet.h>
#include <winrt/windows.data.xml.dom.h>
#include <winrt/windows.ui.notifications.h>

#include <cstring>
#include <fstream>
#include <optional>
#include <utility>

#include "desktop_shortcuts.h"
#include "utils.h"

namespace {

namespace fs = std::filesystem;
using winrt::Windows::Data::Xml::Dom::XmlDocument;
using winrt::Windows::UI::Notifications::ToastNotification;
using winrt::Windows::UI::Notifications::ToastNotificationManager;

const std::optional<GUID>& ActivatorId() {
  // The installer and the runner derive the same CLSID for this product.
  static const auto id = []() -> std::optional<GUID> {
    const auto digest = Sha256Hex("DesktopToast:" KD_APPLICATION_ID);
    if (!digest) return std::nullopt;
    const auto& h = *digest;
    const auto text = L"{" + h.substr(0, 8) + L"-" + h.substr(8, 4) + L"-" + h.substr(12, 4) +
                      L"-" + h.substr(16, 4) + L"-" + h.substr(20, 12) + L"}";
    GUID guid{};
    if (FAILED(CLSIDFromString(text.c_str(), &guid))) return std::nullopt;
    return guid;
  }();
  return id;
}

std::wstring ActivatorKey(const GUID& guid) {
  wchar_t text[39]{};
  if (!StringFromGUID2(guid, text, 39)) return {};
  return std::wstring(L"Software\\Classes\\CLSID\\") + text;
}

std::wstring ActivatorCommand() {
  const auto exe = ExecutablePath();
  return exe.empty() ? std::wstring() : L"\"" + exe.wstring() + L"\" --toast-activated";
}

class ActivationCallback
    : public winrt::implements<ActivationCallback, INotificationActivationCallback, winrt::non_agile> {
 public:
  explicit ActivationCallback(std::function<void(std::string)> on_click)
      : on_click_(std::move(on_click)) {}

  HRESULT STDMETHODCALLTYPE Activate(LPCWSTR app, LPCWSTR arguments,
                                     const NOTIFICATION_USER_INPUT_DATA*, ULONG) noexcept override {
    if (!app || _wcsicmp(app, kDesktopAppId) != 0 || !arguments) return E_INVALIDARG;
    try {
      auto id = Utf8FromUtf16(arguments);
      if (id.empty() || id.size() > kMaxAppLinkLength) return E_INVALIDARG;
      on_click_(std::move(id));
      return S_OK;
    } catch (...) {
      return winrt::to_hresult();
    }
  }

 private:
  std::function<void(std::string)> on_click_;
};

class ActivationFactory : public winrt::implements<ActivationFactory, IClassFactory, winrt::non_agile> {
 public:
  explicit ActivationFactory(std::function<void(std::string)> on_click)
      : on_click_(std::move(on_click)) {}

  HRESULT STDMETHODCALLTYPE CreateInstance(IUnknown* outer, REFIID iid, void** object) noexcept override {
    *object = nullptr;
    if (outer) return CLASS_E_NOAGGREGATION;
    try {
      return winrt::make_self<ActivationCallback>(on_click_)->QueryInterface(iid, object);
    } catch (...) {
      return winrt::to_hresult();
    }
  }

  HRESULT STDMETHODCALLTYPE LockServer(BOOL) noexcept override { return S_OK; }

 private:
  std::function<void(std::string)> on_click_;
};

std::wstring XmlText(const std::wstring& value) {
  std::wstring escaped;
  for (wchar_t ch : value) {
    switch (ch) {
      case L'&': escaped += L"&amp;"; break;
      case L'<': escaped += L"&lt;"; break;
      case L'>': escaped += L"&gt;"; break;
      case L'\"': escaped += L"&quot;"; break;
      case L'\r': escaped += L"&#13;"; break;
      case L'\n': escaped += L"&#10;"; break;
      case L'\t': escaped += L"&#9;"; break;
      default:
        if (ch >= 32 && ch != 0xfffe && ch != 0xffff) escaped.push_back(ch);
    }
  }
  return escaped;
}

bool ValidActivationId(const std::wstring& id) {
  if (id.empty()) return false;
  for (wchar_t ch : id) {
    if ((ch < 32 && ch != L'\r' && ch != L'\n' && ch != L'\t') || ch == 0xfffe || ch == 0xffff) return false;
  }
  return true;
}

HRESULT ToastImageUrl(const std::vector<uint8_t>& png, std::wstring* url) {
  constexpr unsigned char signature[] = {137, 'P', 'N', 'G', 13, 10, 26, 10};
  if (png.size() < sizeof(signature) || png.size() > 8 * 1024 * 1024 ||
      memcmp(png.data(), signature, sizeof(signature)) != 0) return E_INVALIDARG;
  const auto hash = Sha256Hex({reinterpret_cast<const char*>(png.data()), png.size()});
  const auto root = DesktopDataDirectory();
  if (!hash || root.empty()) return E_FAIL;
  const auto directory = root / L"notification-icons";
  std::error_code error;
  fs::create_directories(directory, error);
  if (error) return HRESULT_FROM_WIN32(error.value());
  const auto path = directory / (*hash + L".png");
  if (!fs::exists(path, error)) {
    if (error) return HRESULT_FROM_WIN32(error.value());
    const fs::path temp = path.wstring() + L".tmp";
    std::ofstream file(temp, std::ios::binary | std::ios::trunc);
    file.write(reinterpret_cast<const char*>(png.data()), static_cast<std::streamsize>(png.size()));
    file.close();
    if (!file || !MoveFileExW(temp.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING)) {
      const auto hr = file ? HRESULT_FROM_WIN32(GetLastError()) : E_FAIL;
      DeleteFileW(temp.c_str());
      return hr;
    }
  }
  wchar_t buffer[INTERNET_MAX_URL_LENGTH]{};
  DWORD length = INTERNET_MAX_URL_LENGTH;
  const HRESULT hr = UrlCreateFromPathW(path.c_str(), buffer, &length, 0);
  if (SUCCEEDED(hr)) *url = buffer;
  return hr;
}

}  // namespace

ToastActivator::~ToastActivator() {
  if (registration_) CoRevokeClassObject(registration_);
}

HRESULT ToastActivator::Start(std::function<void(std::string)> on_click) {
  const auto id = ActivatorId();
  if (!id) return E_FAIL;
  try {
    auto factory = winrt::make_self<ActivationFactory>(std::move(on_click));
    return CoRegisterClassObject(*id, factory.get(), CLSCTX_LOCAL_SERVER, REGCLS_MULTIPLEUSE,
                                 &registration_);
  } catch (...) {
    return winrt::to_hresult();
  }
}

HRESULT InstallToastRegistration(const std::filesystem::path& shortcut) {
  const auto id = ActivatorId();
  if (!id) return E_FAIL;
  const auto key = ActivatorKey(*id) + L"\\LocalServer32";
  const auto command = ActivatorCommand();
  if (command.empty()) return E_FAIL;
  HKEY registration = nullptr;
  LSTATUS status = RegCreateKeyExW(HKEY_LOCAL_MACHINE, key.c_str(), 0, nullptr, 0,
                                    KEY_SET_VALUE | KEY_WOW64_64KEY, nullptr, &registration, nullptr);
  if (status != ERROR_SUCCESS) return HRESULT_FROM_WIN32(status);
  status = RegSetValueExW(registration, nullptr, 0, REG_SZ,
                          reinterpret_cast<const BYTE*>(command.c_str()),
                          static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t)));
  RegCloseKey(registration);
  if (status != ERROR_SUCCESS) return HRESULT_FROM_WIN32(status);
  return SetNotificationShortcut(shortcut, *id);
}

HRESULT RemoveToastRegistration() {
  const auto id = ActivatorId();
  if (!id) return E_FAIL;
  const auto key = ActivatorKey(*id);
  const auto server_key = key + L"\\LocalServer32";
  const auto command = ActivatorCommand();
  std::wstring registered(command.size() + 1, L'\0');
  DWORD bytes = static_cast<DWORD>(registered.size() * sizeof(wchar_t));
  const LSTATUS status = RegGetValueW(HKEY_LOCAL_MACHINE, server_key.c_str(), nullptr,
      RRF_RT_REG_SZ | RRF_SUBKEY_WOW6464KEY, nullptr, registered.data(), &bytes);
  if (status == ERROR_FILE_NOT_FOUND || status == ERROR_MORE_DATA) return S_OK;
  if (status != ERROR_SUCCESS) return HRESULT_FROM_WIN32(status);
  if (_wcsicmp(command.c_str(), registered.c_str()) != 0) return S_OK;
  const auto deleted = RegDeleteKeyExW(HKEY_LOCAL_MACHINE, server_key.c_str(), KEY_WOW64_64KEY, 0);
  if (deleted != ERROR_SUCCESS && deleted != ERROR_FILE_NOT_FOUND) return HRESULT_FROM_WIN32(deleted);
  const auto parent = RegDeleteKeyExW(HKEY_LOCAL_MACHINE, key.c_str(), KEY_WOW64_64KEY, 0);
  return parent == ERROR_FILE_NOT_FOUND ? S_OK : HRESULT_FROM_WIN32(parent);
}

HRESULT ShowDesktopToast(const std::string& id, const std::string& title,
                         const std::string& body, const std::vector<uint8_t>* png) {
  const auto activation = DesktopWide(id);
  if (id.size() > kMaxAppLinkLength || !ValidActivationId(activation)) return E_INVALIDARG;
  const auto clsid = ActivatorId();
  if (!clsid) return E_FAIL;
  const auto programs = KnownFolder(FOLDERID_CommonPrograms);
  constexpr wchar_t product[] = L"" KD_PRODUCT_NAME;
  if (programs.empty() || !IsNotificationShortcut(programs / product / (std::wstring(product) + L".lnk"), *clsid)) {
    return HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND);
  }
  std::wstring image;
  if (png && !png->empty()) {
    if (const auto hr = ToastImageUrl(*png, &image); FAILED(hr)) return hr;
  }
  try {
    std::wstring xml = L"<toast launch=\"" + XmlText(activation) + L"\"><visual><binding template=\"ToastGeneric\">";
    if (!image.empty()) xml += L"<image placement=\"appLogoOverride\" src=\"" + XmlText(image) + L"\"/>";
    xml += L"<text>" + XmlText(DesktopWide(title)) + L"</text><text>" + XmlText(DesktopWide(body)) +
           L"</text></binding></visual></toast>";
    XmlDocument document;
    document.LoadXml(xml);
    const auto notifier = ToastNotificationManager::CreateToastNotifier(kDesktopAppId);
    notifier.Show(ToastNotification(document));
    return S_OK;
  } catch (...) {
    return winrt::to_hresult();
  }
}
