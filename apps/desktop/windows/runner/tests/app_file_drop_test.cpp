#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include <windows.h>
#include <shlobj_core.h>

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
  const bool empty = Check(nonfiles.Count() == 0 && nonfiles.Paths().empty(),
                           "Expected non-file data to be rejected");
  const bool bounded = Check(oversized.Count() == 4097 && oversized.Paths().empty(),
                             "Expected the item limit to reject the whole selection");
  return valid && empty && bounded ? EXIT_SUCCESS : EXIT_FAILURE;
}
