#include <windows.h>
#include <compressapi.h>

#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <string>
#include <vector>

#include "sfx_format.h"

namespace {

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) return {};
  int len = WideCharToMultiByte(CP_UTF8, 0, wide.data(),
                                static_cast<int>(wide.size()), nullptr, 0,
                                nullptr, nullptr);
  if (len <= 0) return {};
  std::string out(static_cast<size_t>(len), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                      out.data(), len, nullptr, nullptr);
  return out;
}

bool EndsWithNoCase(const std::wstring& s, const std::wstring& suffix) {
  if (suffix.size() > s.size()) return false;
  const size_t off = s.size() - suffix.size();
  for (size_t i = 0; i < suffix.size(); ++i) {
    if (towlower(s[off + i]) != towlower(suffix[i])) return false;
  }
  return true;
}

bool ShouldSkip(const std::filesystem::path& p) {
  const std::wstring name = p.filename().wstring();
  return EndsWithNoCase(name, L".pdb") || EndsWithNoCase(name, L".exp") ||
         EndsWithNoCase(name, L".lib");
}

}  // namespace

int wmain(int argc, wchar_t* argv[]) {
  namespace fs = std::filesystem;
  if (argc != 4) {
    std::wcerr
        << L"Usage: pack_installer <bootstrapper.exe> <release_dir> <out.exe>\n";
    return 1;
  }

  const fs::path boot_path = argv[1];
  const fs::path release_dir = argv[2];
  const fs::path out_path = argv[3];

  std::ifstream boot_in(boot_path, std::ios::binary | std::ios::ate);
  if (!boot_in) {
    std::wcerr << L"Failed to open bootstrapper: " << boot_path.wstring()
               << L"\n";
    return 1;
  }
  const size_t boot_size = static_cast<size_t>(boot_in.tellg());
  std::vector<uint8_t> boot_bytes(boot_size);
  boot_in.seekg(0, std::ios::beg);
  boot_in.read(reinterpret_cast<char*>(boot_bytes.data()),
               static_cast<std::streamsize>(boot_size));
  boot_in.close();

  struct Entry {
    fs::path abs_path;
    std::string rel_utf8;
    uint64_t size = 0;
  };
  std::vector<Entry> entries;
  std::error_code ec;
  for (const auto& it : fs::recursive_directory_iterator(release_dir, ec)) {
    if (!it.is_regular_file(ec)) continue;
    fs::path rel = fs::relative(it.path(), release_dir, ec);
    if (ec || ShouldSkip(rel)) continue;
    std::wstring rel_w = rel.wstring();
    for (auto& ch : rel_w) {
      if (ch == L'\\') ch = L'/';
    }
    entries.push_back(Entry{it.path(), WideToUtf8(rel_w), it.file_size(ec)});
  }

  if (entries.empty()) {
    std::wcerr << L"No runtime files found in " << release_dir.wstring()
               << L"\n";
    return 1;
  }

  std::vector<uint8_t> raw;
  auto append_bytes = [&](const void* ptr, size_t n) {
    const auto* b = static_cast<const uint8_t*>(ptr);
    raw.insert(raw.end(), b, b + n);
  };

  uint32_t count = static_cast<uint32_t>(entries.size());
  append_bytes(&count, sizeof(count));

  for (const auto& e : entries) {
    uint32_t path_len = static_cast<uint32_t>(e.rel_utf8.size());
    append_bytes(&path_len, sizeof(path_len));
    append_bytes(e.rel_utf8.data(), path_len);
    append_bytes(&e.size, sizeof(e.size));

    if (e.size > 0) {
      std::ifstream fin(e.abs_path, std::ios::binary);
      if (!fin) {
        std::wcerr << L"Failed to read file: " << e.abs_path.wstring() << L"\n";
        return 1;
      }
      const size_t offset = raw.size();
      raw.resize(offset + static_cast<size_t>(e.size));
      fin.read(reinterpret_cast<char*>(raw.data() + offset),
               static_cast<std::streamsize>(e.size));
      if (!fin) {
        std::wcerr << L"Short read on file: " << e.abs_path.wstring() << L"\n";
        return 1;
      }
    }
  }

  COMPRESSOR_HANDLE compressor = nullptr;
  if (!CreateCompressor(COMPRESS_ALGORITHM_LZMS, nullptr, &compressor)) {
    std::wcerr << L"CreateCompressor(LZMS) failed: " << GetLastError() << L"\n";
    return 1;
  }

  SIZE_T comp_bound = 0;
  BOOL q_ok = Compress(compressor, raw.data(), raw.size(), nullptr, 0,
                       &comp_bound);
  if ((!q_ok && GetLastError() != ERROR_INSUFFICIENT_BUFFER) ||
      comp_bound == 0) {
    CloseCompressor(compressor);
    std::wcerr << L"Compress size query failed: " << GetLastError() << L"\n";
    return 1;
  }

  std::vector<uint8_t> compressed(comp_bound);
  SIZE_T comp_size = 0;
  if (!Compress(compressor, raw.data(), raw.size(), compressed.data(),
                compressed.size(), &comp_size)) {
    CloseCompressor(compressor);
    std::wcerr << L"Compress failed: " << GetLastError() << L"\n";
    return 1;
  }
  CloseCompressor(compressor);
  compressed.resize(comp_size);

  fs::create_directories(out_path.parent_path(), ec);
  std::ofstream out(out_path, std::ios::binary | std::ios::trunc);
  if (!out) {
    std::wcerr << L"Failed to open output: " << out_path.wstring() << L"\n";
    return 1;
  }

  out.write(reinterpret_cast<const char*>(boot_bytes.data()),
            static_cast<std::streamsize>(boot_bytes.size()));
  out.write(reinterpret_cast<const char*>(compressed.data()),
            static_cast<std::streamsize>(compressed.size()));

  SfxFooter footer{};
  footer.payload_offset = static_cast<uint64_t>(boot_bytes.size());
  footer.compressed_size = static_cast<uint64_t>(compressed.size());
  std::memcpy(footer.magic, kSfxMagic, sizeof(kSfxMagic));
  out.write(reinterpret_cast<const char*>(&footer), sizeof(footer));
  out.close();

  const double raw_mb = static_cast<double>(raw.size()) / (1024.0 * 1024.0);
  const double comp_mb =
      static_cast<double>(compressed.size()) / (1024.0 * 1024.0);
  const double final_mb =
      static_cast<double>(boot_bytes.size() + compressed.size() +
                          sizeof(SfxFooter)) /
      (1024.0 * 1024.0);

  std::cout << "Packed " << entries.size() << " files | Raw: " << std::fixed
            << std::setprecision(2) << raw_mb << " MB -> LZMS: " << comp_mb
            << " MB | Setup EXE: " << final_mb << " MB\n";
  return 0;
}
