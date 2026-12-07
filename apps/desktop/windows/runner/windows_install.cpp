#include "windows_install.h"

#include <aclapi.h>
#include <sddl.h>
#include <shellapi.h>
#include <flutter/standard_method_codec.h>

#include <chrono>
#include <cstdlib>
#include <thread>
#include <vector>

#include "utils.h"

namespace {

namespace fs = std::filesystem;
using Map = flutter::EncodableMap;
using Value = flutter::EncodableValue;
using Handle = std::unique_ptr<void, decltype(&::CloseHandle)>;

bool IsFile(const fs::path& path) {
  const DWORD attributes = ::GetFileAttributesW(path.c_str());
  return attributes != INVALID_FILE_ATTRIBUTES &&
         !(attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT));
}

std::wstring Wide(const std::string& text) {
  if (text.empty()) return {};
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
      text.data(), static_cast<int>(text.size()), nullptr, 0);
  std::wstring out(length, L'\0');
  if (length) MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
      text.data(), static_cast<int>(text.size()), out.data(), length);
  return out;
}

template<typename T>
T Argument(const Map& args, const char* key) {
  const auto it = args.find(Value(key));
  if (it != args.end()) {
    if (const auto* value = std::get_if<T>(&it->second)) return *value;
  }
  return {};
}

std::wstring RegistryString(HKEY hive, const std::wstring& key,
                            const wchar_t* name = nullptr) {
  wchar_t path[32768];
  DWORD bytes = sizeof(path);
  if (RegGetValueW(hive, key.c_str(), name,
                   RRF_RT_REG_SZ | RRF_SUBKEY_WOW6464KEY, nullptr,
                   path, &bytes) != ERROR_SUCCESS) return {};
  return path;
}

std::wstring WindowsDirectory() {
  wchar_t path[MAX_PATH];
  const UINT size = GetWindowsDirectoryW(path, MAX_PATH);
  return size && size < MAX_PATH ? std::wstring(path, size) : L"";
}

bool SamePath(const fs::path& a, const fs::path& b) {
  if (CompareStringOrdinal(a.c_str(), -1, b.c_str(), -1, TRUE) == CSTR_EQUAL) return true;
  std::error_code error;
  return fs::equivalent(a, b, error);
}

struct Installation {
  fs::path desktop;
  fs::path uninstaller;
  bool installed = false;
};

Installation ReadInstallation(const std::wstring& app_id) {
  if (app_id.empty()) return {};
  const auto key =
      L"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\" + app_id;
  const fs::path root = RegistryString(HKEY_LOCAL_MACHINE, key, L"InstallLocation");
  if (!root.is_absolute()) return {};
  fs::path desktop = RegistryString(HKEY_LOCAL_MACHINE, key, L"DesktopExecutable");
  if (desktop.empty()) {
    // Older releases only recorded the root.
    desktop = root / L"desktop" / ExecutablePath().filename();
  }
  const fs::path uninstaller = root / L"uninstall.exe";
  if (!IsFile(uninstaller)) return {};
  DWORD complete = 1;
  DWORD size = sizeof(complete);
  RegGetValueW(HKEY_LOCAL_MACHINE, key.c_str(), L"InstallComplete",
               RRF_RT_REG_DWORD | RRF_SUBKEY_WOW6464KEY, nullptr, &complete, &size);
  return {desktop, uninstaller, complete != 0 && IsFile(desktop)};
}

fs::path PortableLauncher() {
  const auto path = ExecutablePath().parent_path().parent_path();
  const auto run_root = path.parent_path();
  if (run_root.filename() != L"run" || !IsFile(path / L"payload.sha256")) return {};

  // The installer names the parent of "run" with the package's brand.
  const auto product = run_root.parent_path().filename();
  const auto launcher = path / (product.wstring() + L" Setup.exe");
  if (!IsFile(launcher)) return {};

  // A cached launcher must understand the runner's gated install request.
  DWORD unused = 0;
  const DWORD size = GetFileVersionInfoSizeW(launcher.c_str(), &unused);
  if (!size) return {};
  std::vector<BYTE> version(size);
  if (!GetFileVersionInfoW(launcher.c_str(), 0, size, version.data())) return {};
  void* protocol = nullptr;
  UINT length = 0;
  if (!VerQueryValueW(version.data(),
          L"\\StringFileInfo\\040904b0\\InstallProtocol", &protocol, &length) ||
      length != 2 || *static_cast<const wchar_t*>(protocol) != L'1') return {};
  return launcher;
}

Handle SetupSignal(const std::wstring& name, bool event) {
  // The requesting app owns the object. An elevated administrator in the
  // same session can wait on it even when UAC used a different account.
  Handle handle(nullptr, &::CloseHandle);
  PSECURITY_DESCRIPTOR descriptor = nullptr;
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
          L"D:P(A;;GA;;;OW)(A;;0x00100000;;;BA)(A;;GA;;;SY)",
          SDDL_REVISION_1, &descriptor, nullptr)) return handle;
  SECURITY_ATTRIBUTES security{sizeof(security), descriptor, FALSE};
  SetLastError(ERROR_SUCCESS);
  handle.reset(event ? CreateEventW(&security, TRUE, FALSE, name.c_str())
                     : CreateMutexW(&security, TRUE, name.c_str()));
  const DWORD error = GetLastError();
  LocalFree(descriptor);
  if (error == ERROR_ALREADY_EXISTS) handle.reset();
  return handle;
}

// The legacy handler shadows the machine-wide registration for this account.
// Only remove the exact command the legacy installer wrote.
void RemoveLegacyProtocol(const fs::path& desktop) {
  const std::wstring key = L"Software\\Classes\\kubedesk";
  const auto command = RegistryString(HKEY_CURRENT_USER, key + L"\\shell\\open\\command");
  if (!desktop.empty() &&
      CompareStringOrdinal(command.c_str(), -1,
          (L"\"" + desktop.wstring() + L"\" \"%1\"").c_str(),
          -1, TRUE) == CSTR_EQUAL) {
    RegDeleteTreeW(HKEY_CURRENT_USER, key.c_str());
  }
}

bool Run(const fs::path& path, const std::wstring& arguments,
         bool grant_foreground = false) {
  std::wstring command = L"\"" + path.wstring() + L"\" " + arguments;
  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  PROCESS_INFORMATION process{};
  const DWORD flags = grant_foreground ? CREATE_SUSPENDED : 0;
  if (!CreateProcessW(path.c_str(), command.data(), nullptr, nullptr, FALSE,
                      flags, nullptr, path.parent_path().c_str(), &startup,
                      &process)) return false;
  const Handle child(process.hProcess, &::CloseHandle);
  const Handle thread(process.hThread, &::CloseHandle);
  if (grant_foreground) {
    // Grant foreground access before the child starts creating its window.
    ::AllowSetForegroundWindow(process.dwProcessId ? process.dwProcessId : ASFW_ANY);
    if (::ResumeThread(thread.get()) == static_cast<DWORD>(-1)) {
      ::TerminateProcess(child.get(), EXIT_FAILURE);
      return false;
    }
  }
  return true;
}

std::string ReadStatus(const fs::path& path) {
  HANDLE opened = CreateFileW(path.c_str(), GENERIC_READ,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
      OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
  if (opened == INVALID_HANDLE_VALUE) return {};
  const Handle file(opened, &::CloseHandle);
  if (GetFileType(file.get()) != FILE_TYPE_DISK) return {};

  PSID owner = nullptr;
  PSECURITY_DESCRIPTOR descriptor = nullptr;
  const DWORD result = GetSecurityInfo(file.get(), SE_FILE_OBJECT,
      OWNER_SECURITY_INFORMATION, &owner, nullptr, nullptr, nullptr, &descriptor);
  const bool trusted = result == ERROR_SUCCESS && owner &&
      (IsWellKnownSid(owner, WinBuiltinAdministratorsSid) ||
       IsWellKnownSid(owner, WinLocalSystemSid));
  if (descriptor) LocalFree(descriptor);
  if (!trusted) return {};

  char status[4096];
  DWORD read = 0;
  if (!ReadFile(file.get(), status, sizeof(status), &read, nullptr)) return {};
  return std::string(status, read);
}

}  // namespace

WindowsInstall::WindowsInstall(flutter::BinaryMessenger* messenger)
    : channel_(messenger, "kubedesk/install",
               &flutter::StandardMethodCodec::GetInstance()) {
  channel_.SetMethodCallHandler(
      [this](const flutter::MethodCall<Value>& call,
             std::unique_ptr<flutter::MethodResult<Value>> result) {
        HandleCall(call, std::move(result));
      });
}

WindowsInstall::Launch WindowsInstall::Elevate(const fs::path& executable,
                                                const std::wstring& arguments) {
  const HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED |
                                                 COINIT_DISABLE_OLE1DDE);
  const auto directory = WindowsDirectory();
  SHELLEXECUTEINFOW info{};
  info.cbSize = sizeof(info);
  info.fMask = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC | SEE_MASK_FLAG_NO_UI;
  info.lpVerb = L"runas";
  info.lpFile = executable.c_str();
  info.lpParameters = arguments.c_str();
  info.lpDirectory = directory.c_str();
  info.nShow = SW_SHOWNORMAL;
  Launch result;
  if (ShellExecuteExW(&info) && info.hProcess) {
    result.process.reset(info.hProcess);
  } else {
    result.error = GetLastError();
    if (!result.error) result.error = ERROR_GEN_FAILURE;
  }
  if (SUCCEEDED(com)) CoUninitialize();
  return result;
}

WindowsInstall::Value WindowsInstall::Poll() {
  using namespace std::chrono_literals;
  if (launching_.valid() && launching_.wait_for(0s) == std::future_status::ready) {
    auto launched = launching_.get();
    launch_error_ = launched.error;
    process_ = std::move(launched.process);
    // Serialize granting and cancelling on the runner's channel thread.
    if (process_ && install_approval_ && !SetEvent(install_approval_.get())) {
      launch_error_ = GetLastError();
      install_approval_.reset();
    }
  }
  Map fields;
  if (launch_error_) {
    fields.emplace(Value("winError"), Value(static_cast<int64_t>(launch_error_)));
  }
  fields.emplace(Value("started"), Value(process_ != nullptr && launch_error_ == 0));
  if (process_ && WaitForSingleObject(process_.get(), 0) == WAIT_OBJECT_0) {
    DWORD code = 0;
    if (GetExitCodeProcess(process_.get(), &code)) {
      fields.emplace(Value("exitCode"), Value(static_cast<int64_t>(code)));
    } else {
      fields.emplace(Value("winError"), Value(static_cast<int64_t>(GetLastError())));
    }
  }
  if (!status_path_.empty()) {
    const auto status = ReadStatus(status_path_);
    if (!legacy_desktop_.empty() &&
        (status.find("ready\r\n") == 0 || status == "done\r\n")) {
      RemoveLegacyProtocol(legacy_desktop_);
      legacy_desktop_.clear();
    }
    fields.emplace(Value("status"), Value(status));
  }
  return Value(std::move(fields));
}

void WindowsInstall::HandleCall(
    const flutter::MethodCall<Value>& call,
    std::unique_ptr<flutter::MethodResult<Value>> result) {
  const auto& method = call.method_name();
  if (method == "poll") {
    result->Success(Poll());
    return;
  }
  if (method == "cancelInstall") {
    if (!install_approval_ || process_) {
      result->Success(Value(false));
      return;
    }
    // ShellExecuteEx owns the UAC prompt. With no grant, even a late
    // approval cannot enable this request to modify the system.
    install_approval_.reset();
    launching_ = std::future<Launch>();
    status_path_.clear();
    result->Success(Value(true));
    return;
  }
  const auto* args = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
  if (!args) {
    result->Error("invalid_argument", "Missing installation parameters");
    return;
  }
  const auto app_id = Wide(Argument<std::string>(*args, "applicationId"));
  const auto installed = ReadInstallation(app_id);
  const auto portable = PortableLauncher();
  if (method == "inspect") {
    result->Success(Value(Map{
        {Value("installed"), Value(installed.installed)},
        {Value("available"), Value(!portable.empty())},
    }));
    return;
  }
  if (method == "cleanCache") {
    RemoveLegacyProtocol(installed.desktop);
    if (!portable.empty()) Run(portable, L"/CLEAN-CACHE");
    result->Success();
    return;
  }
  if (method == "relaunch") {
    if (!installed.installed ||
        !Run(installed.desktop, L"--wait-for-instance", /*grant_foreground=*/true)) {
      result->Error("relaunch_failed", "Unable to launch the installed app");
    } else {
      result->Success();
    }
    return;
  }
  const bool uninstall = method == "uninstall";
  if (!uninstall && method != "install") {
    result->NotImplemented();
    return;
  }
  if (launching_.valid() ||
      (process_ && WaitForSingleObject(process_.get(), 0) == WAIT_TIMEOUT)) {
    result->Error("busy", "An installation operation is in progress");
    return;
  }
  const char* failure = uninstall ? "uninstall_failed" : "install_failed";
  const auto& executable = uninstall ? installed.uninstaller : portable;
  if (executable.empty()) {
    result->Error(uninstall ? "not_installed" : "launcher_missing",
        uninstall ? "The uninstaller could not be found"
                  : "Start the app from the Windows launcher to install it");
    return;
  }

  GUID guid;
  wchar_t token[39];
  const auto directory = WindowsDirectory();
  if (directory.empty() || FAILED(CoCreateGuid(&guid)) ||
      StringFromGUID2(guid, token, 39) != 39) {
    result->Error(failure, "Unable to create an installation request", Value("unknown"));
    return;
  }
  status_path_ = fs::path(directory) / L"Temp" / (app_id + L"-" + token + L".status");

  std::wstring arguments = uninstall ? L"/S" : L"/APP-INSTALL";
  arguments += L" /STATUS=";
  arguments += token;
  const bool exit_app = uninstall && SamePath(ExecutablePath(), installed.desktop);
  Handle app_exit(nullptr, &::CloseHandle);
  Handle install_approval(nullptr, &::CloseHandle);
  if (exit_app) {
    app_exit = SetupSignal(L"Local\\" + app_id + L".Exit." + token, false);
    if (!app_exit) {
      result->Error(failure, "Unable to arrange for the app to exit", Value("app_exit"));
      return;
    }
    arguments += L" /WAIT-APP";
  }
  if (!uninstall) {
    install_approval = SetupSignal(L"Local\\" + app_id + L".Install." + token, true);
    if (!install_approval) {
      result->Error(failure, "Unable to create the installation approval event", Value("unknown"));
      return;
    }
    if (Argument<bool>(*args, "desktopShortcut")) arguments += L" /DESKTOP";
    if (!Argument<bool>(*args, "service")) arguments += L" /NOSERVICE";
    const auto migration = Wide(Argument<std::string>(*args, "migration"));
    if (!migration.empty()) {
      if (migration.find(L'"') != std::wstring::npos || migration.back() == L'\\') {
        result->Error("invalid_argument", "Invalid portable data directory");
        return;
      }
      arguments += L" \"/MIGRATE=" + migration + L"\"";
    }
  }
  install_approval_ = std::move(install_approval);
  app_exit_ = std::move(app_exit);
  legacy_desktop_ = uninstall ? installed.desktop : fs::path();

  std::packaged_task<Launch()> work(
      [executable, arguments] { return Elevate(executable, arguments); });
  launching_ = work.get_future();
  process_.reset();
  launch_error_ = 0;
  std::thread(std::move(work)).detach();
  result->Success(Value(exit_app));
}
