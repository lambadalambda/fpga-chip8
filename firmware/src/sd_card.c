#include "sd_card.h"

#include <stdint.h>

static inline void mmio_write(uint32_t addr, uint32_t value) {
  *(volatile uint32_t*)addr = value;
}

static inline uint32_t mmio_read(uint32_t addr) {
  return *(volatile uint32_t*)addr;
}

// SoC MMIO map (see soc/picorv32_soc.v).
static const uint32_t kSdSpiCtrl = 0x60000010u;  // bit0: cs_n, read bit2: busy
static const uint32_t kSdSpiXfer = 0x60000014u;  // write tx byte, read bit31:busy + rx byte

static uint8_t s_is_sdhc = 0;

static inline void spi_set_cs(uint8_t cs_n) {
  mmio_write(kSdSpiCtrl, (uint32_t)(cs_n & 1u));
}

static uint8_t spi_xfer(uint8_t tx) {
  mmio_write(kSdSpiXfer, tx);
  uint32_t r = mmio_read(kSdSpiXfer);
  while (r & 0x80000000u) {
    r = mmio_read(kSdSpiXfer);
  }
  return (uint8_t)(r & 0xFFu);
}

static void sd_select(void) {
  spi_set_cs(0);
  (void)spi_xfer(0xFF);
}

static void sd_deselect(void) {
  spi_set_cs(1);
  (void)spi_xfer(0xFF);
}

static uint8_t sd_send_cmd(uint8_t cmd, uint32_t arg, uint8_t crc) {
  // Command packet: [0x40|cmd][arg:32][crc].
  (void)spi_xfer(0xFF);
  (void)spi_xfer((uint8_t)(0x40u | cmd));
  (void)spi_xfer((uint8_t)(arg >> 24));
  (void)spi_xfer((uint8_t)(arg >> 16));
  (void)spi_xfer((uint8_t)(arg >> 8));
  (void)spi_xfer((uint8_t)(arg >> 0));
  (void)spi_xfer(crc);

  // Read response (R1). Response is a byte where bit7==0.
  for (uint32_t i = 0; i < 16; ++i) {
    uint8_t r1 = spi_xfer(0xFF);
    if ((r1 & 0x80u) == 0) return r1;
  }
  return 0xFF;
}

int sd_card_init(void) {
  s_is_sdhc = 0;

  // >= 74 clock cycles with CS high to switch the card into SPI mode.
  spi_set_cs(1);
  for (uint32_t i = 0; i < 10; ++i) {
    (void)spi_xfer(0xFF);
  }

  // CMD0: reset into idle state.
  uint8_t r1 = 0xFF;
  for (uint32_t tries = 0; tries < 20; ++tries) {
    sd_select();
    r1 = sd_send_cmd(0, 0, 0x95);
    sd_deselect();
    if (r1 == 0x01) break;
  }
  if (r1 != 0x01) return 0;

  // CMD8: voltage check / SDv2 detection.
  uint8_t cmd8_ok = 0;
  uint8_t cmd8_r7[4] = {0};
  sd_select();
  r1 = sd_send_cmd(8, 0x000001AAu, 0x87);
  if (r1 == 0x01) {
    for (uint32_t i = 0; i < 4; ++i) cmd8_r7[i] = spi_xfer(0xFF);
    cmd8_ok = (cmd8_r7[3] == 0xAA);
  }
  sd_deselect();

  if (cmd8_ok) {
    // SDv2: ACMD41 with HCS until ready.
    for (uint32_t tries = 0; tries < 2000; ++tries) {
      sd_select();
      r1 = sd_send_cmd(55, 0, 0x01);
      if (r1 > 0x01) {
        sd_deselect();
        continue;
      }
      r1 = sd_send_cmd(41, 0x40000000u, 0x01);
      sd_deselect();
      if (r1 == 0x00) break;
    }
    if (r1 != 0x00) return 0;

    // CMD58: read OCR to detect SDHC/SDXC (CCS bit).
    uint8_t ocr[4] = {0};
    sd_select();
    r1 = sd_send_cmd(58, 0, 0x01);
    if (r1 == 0x00) {
      for (uint32_t i = 0; i < 4; ++i) ocr[i] = spi_xfer(0xFF);
      s_is_sdhc = (ocr[0] & 0x40u) ? 1u : 0u;
    }
    sd_deselect();
    if (r1 != 0x00) return 0;
  } else {
    // SDv1: ACMD41 (no HCS) until ready.
    for (uint32_t tries = 0; tries < 2000; ++tries) {
      sd_select();
      r1 = sd_send_cmd(55, 0, 0x01);
      if (r1 > 0x01) {
        sd_deselect();
        continue;
      }
      r1 = sd_send_cmd(41, 0, 0x01);
      sd_deselect();
      if (r1 == 0x00) break;
    }
    if (r1 != 0x00) return 0;

    s_is_sdhc = 0;

    // SDSC: force 512-byte blocks (CMD16).
    sd_select();
    r1 = sd_send_cmd(16, 512, 0x01);
    sd_deselect();
    if (r1 != 0x00) return 0;
  }

  return 1;
}

int sd_card_read_block(uint32_t lba, uint8_t* buf) {
  uint32_t addr = s_is_sdhc ? lba : (lba * 512u);

  sd_select();
  uint8_t r1 = sd_send_cmd(17, addr, 0x01);
  if (r1 != 0x00) {
    sd_deselect();
    return 0;
  }

  // Wait for start token (0xFE).
  uint8_t token = 0xFF;
  for (uint32_t i = 0; i < 200000; ++i) {
    token = spi_xfer(0xFF);
    if (token == 0xFE) break;
  }
  if (token != 0xFE) {
    sd_deselect();
    return 0;
  }

  for (uint32_t i = 0; i < 512; ++i) {
    buf[i] = spi_xfer(0xFF);
  }

  // Discard CRC.
  (void)spi_xfer(0xFF);
  (void)spi_xfer(0xFF);

  sd_deselect();
  return 1;
}
