#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include <windows.h>
#include <shlobj_core.h>
#include <flutter/method_result_functions.h>

// Compile the runner's private HDROP decoder into the standalone test.
#include "../app_file_drop.cpp"

namespace {

class FileData final : public IDataObject {
 public:
  explicit FileData(const std::vector<std::wstring>& paths) {
    for (const auto& path : paths) {
      files_.append(path);
      files_.push_back(L'\0');
    }
    files_.push_back(L'\0');
  }

  HRESULT STDMETHODCALLTYPE GetData(FORMATETC* format, STGMEDIUM* medium) override {
    if (files_.size() == 1 || format->cfFormat != CF_HDROP ||
        !(format->tymed & TYMED_HGLOBAL)) {
      return DV_E_FORMATETC;
    }
    const size_t bytes = files_.size() * sizeof(wchar_t);
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, sizeof(DROPFILES) + bytes);
    if (!memory) return E_OUTOFMEMORY;
    auto* drop = static_cast<DROPFILES*>(GlobalLock(memory));
    if (!drop) {
      GlobalFree(memory);
      return E_OUTOFMEMORY;
    }
    drop->pFiles = sizeof(DROPFILES);
    drop->fWide = TRUE;
    std::memcpy(drop + 1, files_.data(), bytes);
    GlobalUnlock(memory);
    *medium = {};
    medium->tymed = TYMED_HGLOBAL;
    medium->hGlobal = memory;
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID, void**) override { return E_NOINTERFACE; }
  ULONG STDMETHODCALLTYPE AddRef() override { return 1; }
  ULONG STDMETHODCALLTYPE Release() override { return 1; }
  HRESULT STDMETHODCALLTYPE GetDataHere(FORMATETC*, STGMEDIUM*) override { return E_NOTIMPL; }
  HRESULT STDMETHODCALLTYPE QueryGetData(FORMATETC*) override { return E_NOTIMPL; }
  HRESULT STDMETHODCALLTYPE GetCanonicalFormatEtc(FORMATETC*, FORMATETC*) override {
    return E_NOTIMPL;
  }
  HRESULT STDMETHODCALLTYPE SetData(FORMATETC*, STGMEDIUM*, BOOL) override { return E_NOTIMPL; }
  HRESULT STDMETHODCALLTYPE EnumFormatEtc(DWORD, IEnumFORMATETC**) override { return E_NOTIMPL; }
  HRESULT STDMETHODCALLTYPE DAdvise(FORMATETC*, DWORD, IAdviseSink*, DWORD*) override {
    return E_NOTIMPL;
  }
  HRESULT STDMETHODCALLTYPE DUnadvise(DWORD) override { return E_NOTIMPL; }
  HRESULT STDMETHODCALLTYPE EnumDAdvise(IEnumSTATDATA**) override { return E_NOTIMPL; }

 private:
  std::wstring files_;
};

bool Check(bool passed, const char* message) {
  if (!passed) std::fprintf(stderr, "%s\n", message);
  return passed;
}

class DropMessenger final : public flutter::BinaryMessenger {
 public:
  void Send(const std::string&, const uint8_t*, size_t,
            flutter::BinaryReply) const override {}

  void SetMessageHandler(const std::string&,
                         flutter::BinaryMessageHandler handler) override {
    handler_ = std::move(handler);
  }

  Map Configure(bool registered, bool accept) const {
    const auto& codec = flutter::StandardMethodCodec::GetInstance();
    const auto request = codec.EncodeMethodCall(flutter::MethodCall<Value>(
        "configure", std::make_unique<Value>(Map{{Value("viewId"), Value(7)},
                                                {Value("registered"), Value(registered)},
                                                {Value("accept"), Value(accept)}})));
    Map reply;
    flutter::MethodResultFunctions<Value> result(
        [&reply](const Value* value) {
          if (value) {
            if (const auto* map = std::get_if<Map>(value)) reply = *map;
          }
        },
        nullptr, nullptr);
    handler_(request->data(), request->size(), [&](const uint8_t* data, size_t size) {
      codec.DecodeAndProcessResponseEnvelope(data, size, &result);
    });
    return reply;
  }

 private:
  flutter::BinaryMessageHandler handler_;
};

bool CheckRegistration() {
  const HWND frame = CreateWindowExW(0, L"STATIC", L"", WS_OVERLAPPEDWINDOW,
                                    0, 0, 120, 120, nullptr, nullptr, nullptr, nullptr);
  if (!Check(frame != nullptr, "Expected a native frame")) return false;
  const HWND view = CreateWindowExW(0, L"STATIC", L"", WS_CHILD,
                                   0, 0, 100, 100, frame, nullptr, nullptr, nullptr);
  if (!Check(view != nullptr, "Expected a native child")) {
    DestroyWindow(frame);
    return false;
  }

  DropMessenger messenger;
  AppFileDrops targets(&messenger, [=](int64_t) { return AppFileDrops::Window{frame, view}; });
  const Map registered = messenger.Configure(true, false);
  const bool both = Check(Number(registered, "frame_hresult") == S_OK &&
                          Number(registered, "view_hresult") == S_OK,
                          "Expected OLE registration on both handles");
  const Map updated = messenger.Configure(true, true);
  const bool reused = Check(Number(updated, "hresult") == S_FALSE,
                            "Expected acceptance to update without re-registering");
  messenger.Configure(false, false);
  const bool removed = Check(RevokeDragDrop(view) == DRAGDROP_E_NOTREGISTERED &&
                             RevokeDragDrop(frame) == DRAGDROP_E_NOTREGISTERED,
                             "Expected both handles to be revoked");
  DestroyWindow(view);

  const Map failed = messenger.Configure(true, true);
  const bool rolled_back = Check(Number(failed, "view_hresult") == DRAGDROP_E_INVALIDHWND &&
                                 RevokeDragDrop(frame) == DRAGDROP_E_NOTREGISTERED,
                                 "Expected a failed child registration to revoke the frame");
  DestroyWindow(frame);
  return both && reused && removed && rolled_back;
}

}  // namespace

int main() {
  FileData selection({L"C:\\example\\\u6587\u6863.txt", L"C:\\example\\folder"});
  DropFiles drop(&selection);
  const flutter::EncodableList expected = {
      Value("C:\\example\\\xe6\x96\x87\xe6\xa1\xa3.txt"), Value("C:\\example\\folder"),
  };
  FileData missing(std::vector<std::wstring>{});
  DropFiles nonfiles(&missing);
  FileData excessive(std::vector<std::wstring>(4097, L"C:\\example\\item.txt"));
  DropFiles oversized(&excessive);
  const bool valid = Check(drop.Count() == 2 && drop.Paths() == expected,
                           "Expected Unicode file and directory paths in order");
  const bool empty = Check(nonfiles.Count() == 0 && nonfiles.Paths().empty() &&
                           nonfiles.result() == DV_E_FORMATETC,
                           "Expected non-file data to be rejected");
  const bool bounded = Check(oversized.Count() == 4097 && oversized.Paths().empty(),
                             "Expected the item limit to reject the whole selection");
  const bool registered = CheckRegistration();
  return valid && empty && bounded && registered ? EXIT_SUCCESS : EXIT_FAILURE;
}
