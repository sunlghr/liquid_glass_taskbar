#ifndef INSTALLER_SFX_FORMAT_H_
#define INSTALLER_SFX_FORMAT_H_

#include <cstdint>

#pragma pack(push, 1)
struct SfxFooter {
  uint64_t payload_offset;
  uint64_t compressed_size;
  char magic[8];
};
#pragma pack(pop)

static constexpr char kSfxMagic[8] = {'L', 'G', 'B', 'S', 'F', 'X', '0', '1'};
static_assert(sizeof(SfxFooter) == 24, "SfxFooter must be 24 bytes");

#endif  // INSTALLER_SFX_FORMAT_H_
