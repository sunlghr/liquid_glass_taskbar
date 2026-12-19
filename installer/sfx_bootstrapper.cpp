#include <windows.h>
#include <compressapi.h>

#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

#include "sfx_format.h"

namespace {

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return {};
  int len = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) return {};
  std::wstring out(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      out.data(), len);
  return out;
}

void ShowError(const wchar_t* msg) {
  MessageBoxW(nullptr, msg, L"Liquid Glass Bar \u5b89\u88c5\u7a0b\u5e8f",
              MB_OK | MB_ICONERROR);
}

bool IsSafeRelativePath(const std::string& rel) {
  if (rel.empty()) return false;
  if (rel[0] == '/' || rel[0] == '\\') return false;
  if (rel.find(':') != std::string::npos) return false;
  if (rel.find("..") != std::string::npos) return false;
  return true;
}

bool ExtractArchiveBuffer(const std::vector<uint8_t>& raw,
                          const std::filesystem::path& out_dir) {
  namespace fs = std::filesystem;
  size_t pos = 0;
  auto read_u32 = [&](uint32_t& out) -> bool {
    if (pos + sizeof(uint32_t) > raw.size()) return false;
    std::memcpy(&out, raw.data() + pos, sizeof(uint32_t));
    pos += sizeof(uint32_t);
    return true;
  };
  auto read_u64 = [&](uint64_t& out) -> bool {
    if (pos + sizeof(uint64_t) > raw.size()) return false;
    std::memcpy(&out, raw.data() + pos, sizeof(uint64_t));
    pos += sizeof(uint64_t);
    return true;
  };

  uint32_t file_count = 0;
  if (!read_u32(file_count) || file_count == 0 || file_count > 10000) {
    return false;
  }

  std::error_code ec;
  fs::create_directories(out_dir, ec);
  if (ec) return false;

  for (uint32_t i = 0; i < file_count; ++i) {
    uint32_t path_len = 0;
    if (!read_u32(path_len) || path_len == 0 || path_len > 4096 ||
        pos + path_len > raw.size()) {
      return false;
    }
    std::string rel_utf8(reinterpret_cast<const char*>(raw.data() + pos),
                         path_len);
    pos += path_len;
    if (!IsSafeRelativePath(rel_utf8)) {
      return false;
    }

    uint64_t data_len = 0;
    if (!read_u64(data_len) || pos + data_len > raw.size()) {
      return false;
    }

    fs::path dst = out_dir / fs::path(Utf8ToWide(rel_utf8));
    fs::create_directories(dst.parent_path(), ec);
    ec.clear();

    std::ofstream f(dst, std::ios::binary | std::ios::trunc);
    if (!f) return false;
    if (data_len > 0) {
      f.write(reinterpret_cast<const char*>(raw.data() + pos),
              static_cast<std::streamsize>(data_len));
      if (!f) return false;
    }
    pos += static_cast<size_t>(data_len);
  }
  return true;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE,
                      _In_opt_ HINSTANCE,
                      _In_ wchar_t*,
                      _In_ int) {
  namespace fs = std::filesystem;

  wchar_t self_path_buf[MAX_PATH * 2] = {};
  DWORD self_len =
      GetModuleFileNameW(nullptr, self_path_buf, ARRAYSIZE(self_path_buf));
  if (self_len == 0 || self_len >= ARRAYSIZE(self_path_buf)) {
    ShowError(L"\u65e0\u6cd5\u8bfb\u53d6\u5b89\u88c5\u5305\u8def\u5f84\u3002");
    return 1;
  }
  const std::wstring self_path(self_path_buf, self_len);

  std::ifstream exe_file(self_path, std::ios::binary | std::ios::ate);
  if (!exe_file) {
    ShowError(L"\u65e0\u6cd5\u6253\u5f00\u5b89\u88c5\u5305\u6587\u4ef6\u3002");
    return 1;
  }

  const std::streamoff total_size = exe_file.tellg();
  if (total_size <= static_cast<std::streamoff>(sizeof(SfxFooter))) {
    ShowError(L"\u5b89\u88c5\u5305\u6570\u636e\u4e0d\u5b8c\u6574\u3002");
    return 1;
  }

  SfxFooter footer{};
  exe_file.seekg(total_size - static_cast<std::streamoff>(sizeof(SfxFooter)),
                 std::ios::beg);
  exe_file.read(reinterpret_cast<char*>(&footer), sizeof(footer));
  if (!exe_file ||
      std::memcmp(footer.magic, kSfxMagic, sizeof(kSfxMagic)) != 0 ||
      footer.compressed_size == 0 ||
      footer.payload_offset + footer.compressed_size + sizeof(SfxFooter) !=
          static_cast<uint64_t>(total_size)) {
    ShowError(
        L"\u5b89\u88c5\u5305\u6821\u9a8c\u5931\u8d25\uff0c\u6587\u4ef6\u53ef\u80fd\u5df2\u635f\u574f\u3002");
    return 1;
  }

  std::vector<uint8_t> compressed(static_cast<size_t>(footer.compressed_size));
  exe_file.seekg(static_cast<std::streamoff>(footer.payload_offset),
                 std::ios::beg);
  exe_file.read(reinterpret_cast<char*>(compressed.data()),
                static_cast<std::streamsize>(compressed.size()));
  exe_file.close();

  DECOMPRESSOR_HANDLE decompressor = nullptr;
  if (!CreateDecompressor(COMPRESS_ALGORITHM_LZMS, nullptr, &decompressor)) {
    ShowError(
        L"\u7cfb\u7edf\u4e0d\u652f\u6301 LZMS \u89e3\u538b\u5f15\u64ce\uff08\u9700 Windows 10/11 x64\uff09\u3002");
    return 1;
  }

  SIZE_T uncompressed_size = 0;
  BOOL query_ok = Decompress(decompressor, compressed.data(), compressed.size(),
                             nullptr, 0, &uncompressed_size);
  if ((!query_ok && GetLastError() != ERROR_INSUFFICIENT_BUFFER) ||
      uncompressed_size == 0) {
    CloseDecompressor(decompressor);
    ShowError(L"\u89e3\u6790\u5b89\u88c5\u6570\u636e\u5305\u5931\u8d25\u3002");
    return 1;
  }

  std::vector<uint8_t> raw(uncompressed_size);
  SIZE_T actual_size = 0;
  if (!Decompress(decompressor, compressed.data(), compressed.size(),
                  raw.data(), raw.size(), &actual_size)) {
    CloseDecompressor(decompressor);
    ShowError(L"\u89e3\u538b\u5b89\u88c5\u6570\u636e\u5305\u5931\u8d25\u3002");
    return 1;
  }
  CloseDecompressor(decompressor);
  raw.resize(actual_size);
  compressed.clear();
  compressed.shrink_to_fit();

  wchar_t temp_root[MAX_PATH * 2] = {};
  if (GetTempPathW(ARRAYSIZE(temp_root), temp_root) == 0) {
    ShowError(L"\u65e0\u6cd5\u83b7\u53d6\u7cfb\u7edf\u4e34\u65f6\u76ee\u5f55\u3002");
    return 1;
  }

  const fs::path staging_dir =
      fs::path(temp_root) /
      (L"LiquidGlassBarSetup_" + std::to_wstring(GetCurrentProcessId()));
  if (!ExtractArchiveBuffer(raw, staging_dir)) {
    std::error_code ec;
    fs::remove_all(staging_dir, ec);
    ShowError(
        L"\u89e3\u538b\u4e34\u65f6\u5b89\u88c5\u6587\u4ef6\u5931\u8d25\uff0c\u8bf7\u68c0\u67e5\u78c1\u76d8\u7a7a\u95f4\u3002");
    return 1;
  }
  raw.clear();
  raw.shrink_to_fit();

  const fs::path installer_exe = staging_dir / L"liquid_glass_taskbar.exe";
  std::wstring cmd = L"\"" + installer_exe.wstring() +
                     L"\" --installer --payload-dir \"" +
                     staging_dir.wstring() + L"\" --setup-exe \"" + self_path +
                     L"\"";

  STARTUPINFOW si{};
  si.cb = sizeof(si);
  PROCESS_INFORMATION pi{};
  std::vector<wchar_t> mutable_cmd(cmd.begin(), cmd.end());
  mutable_cmd.push_back(L'\0');

  if (!CreateProcessW(installer_exe.c_str(), mutable_cmd.data(), nullptr,
                      nullptr, FALSE, 0, nullptr, staging_dir.c_str(), &si,
                      &pi)) {
    std::error_code ec;
    fs::remove_all(staging_dir, ec);
    ShowError(L"\u542f\u52a8\u5b89\u88c5\u754c\u9762\u5931\u8d25\u3002");
    return 1;
  }

  CloseHandle(pi.hThread);
  WaitForSingleObject(pi.hProcess, INFINITE);
  DWORD exit_code = 0;
  GetExitCodeProcess(pi.hProcess, &exit_code);
  CloseHandle(pi.hProcess);

  // Clean up temporary staging folder.
  std::error_code ec;
  for (int attempt = 0; attempt < 5; ++attempt) {
    fs::remove_all(staging_dir, ec);
    if (!fs::exists(staging_dir, ec)) break;
    Sleep(200);
  }

  return static_cast<int>(exit_code);
}
