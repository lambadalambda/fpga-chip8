#include <stdint.h>

#include "sd_card.h"

#include "ff.h"
#include "diskio.h"

static DSTATUS s_status = STA_NOINIT;

DSTATUS disk_status(BYTE pdrv) {
  if (pdrv != 0) return STA_NOINIT;
  return s_status;
}

DSTATUS disk_initialize(BYTE pdrv) {
  if (pdrv != 0) return STA_NOINIT;
  // FatFs may call disk_initialize() multiple times (e.g. during f_mount()).
  // Our SD init sequence is a bit stateful, so avoid re-initializing if the
  // disk is already marked ready.
  if (s_status == 0) return 0;
  if (sd_card_init()) {
    s_status = 0;
  } else {
    s_status = STA_NOINIT;
  }
  return s_status;
}

DRESULT disk_read(BYTE pdrv, BYTE* buff, LBA_t sector, UINT count) {
  if (pdrv != 0) return RES_PARERR;
  if (s_status & STA_NOINIT) return RES_NOTRDY;

  for (UINT i = 0; i < count; ++i) {
    uint32_t lba = (uint32_t)(sector + (LBA_t)i);
    if (!sd_card_read_block(lba, &buff[i * 512u])) return RES_ERROR;
  }

  return RES_OK;
}

DRESULT disk_write(BYTE pdrv, const BYTE* buff, LBA_t sector, UINT count) {
  (void)buff;
  (void)sector;
  (void)count;
  if (pdrv != 0) return RES_PARERR;
  return RES_WRPRT;
}

DRESULT disk_ioctl(BYTE pdrv, BYTE cmd, void* buff) {
  if (pdrv != 0) return RES_PARERR;
  if (s_status & STA_NOINIT) return RES_NOTRDY;

  switch (cmd) {
    case CTRL_SYNC:
      return RES_OK;
    case GET_SECTOR_SIZE:
      *(WORD*)buff = 512;
      return RES_OK;
    case GET_BLOCK_SIZE:
      *(DWORD*)buff = 1;
      return RES_OK;
    default:
      return RES_PARERR;
  }
}

DWORD get_fattime(void) {
  // No RTC. This is fine for read-only operation.
  return 0;
}
