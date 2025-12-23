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

// Set to 1 for verbose SD bring-up logs over UART (very noisy).
#ifndef SD_UART_DEBUG
#define SD_UART_DEBUG 0
#endif

static uint8_t s_is_sdhc = 0;
static uint8_t s_dbg_cmd17_r1 = 0xFFu;
static uint8_t s_dbg_token = 0xFFu;
static uint32_t s_dbg_token_tries = 0u;

static uint8_t s_dbg_cmd0_r1 = 0xFFu;
static uint8_t s_dbg_cmd0_tries = 0xFFu;
static uint8_t s_dbg_cmd8_r1 = 0xFFu;
static uint8_t s_dbg_cmd8_r7[4] = {0};
static uint8_t s_dbg_acmd41_r1 = 0xFFu;
static uint8_t s_dbg_cmd58_r1 = 0xFFu;
static uint8_t s_dbg_ocr[4] = {0};

#if SD_UART_DEBUG
static const uint32_t kUartTx = 0x60000018u;  // write tx byte, read bit0 ready

static inline uint8_t uart_ready(void) {
  return (uint8_t)(mmio_read(kUartTx) & 1u);
}

static void uart_putc(char c) {
  while (!uart_ready()) {
    // wait
  }
  mmio_write(kUartTx, (uint32_t)(uint8_t)c);
}

static void uart_puts(const char* s) {
  for (uint32_t i = 0; s[i] != '\0'; ++i) uart_putc(s[i]);
}

static char hex_digit(uint8_t v) {
  return (v < 10u) ? (char)('0' + v) : (char)('A' + (v - 10u));
}

static void uart_hex8(uint8_t v) {
  uart_putc(hex_digit((uint8_t)(v >> 4)));
  uart_putc(hex_digit((uint8_t)(v & 0x0Fu)));
}

static void uart_hex32(uint32_t v) {
  uart_hex8((uint8_t)(v >> 24));
  uart_hex8((uint8_t)(v >> 16));
  uart_hex8((uint8_t)(v >> 8));
  uart_hex8((uint8_t)(v >> 0));
}
#endif

uint8_t sd_card_is_sdhc(void) {
  return s_is_sdhc;
}

uint8_t sd_card_dbg_last_cmd17_r1(void) {
  return s_dbg_cmd17_r1;
}

uint8_t sd_card_dbg_last_token(void) {
  return s_dbg_token;
}

uint32_t sd_card_dbg_last_token_tries(void) {
  return s_dbg_token_tries;
}

uint8_t sd_card_dbg_cmd0_r1(void) {
  return s_dbg_cmd0_r1;
}

uint8_t sd_card_dbg_cmd0_tries(void) {
  return s_dbg_cmd0_tries;
}

uint8_t sd_card_dbg_cmd8_r1(void) {
  return s_dbg_cmd8_r1;
}

void sd_card_dbg_cmd8_r7(uint8_t out_r7[4]) {
  for (uint32_t i = 0; i < 4; ++i) out_r7[i] = s_dbg_cmd8_r7[i];
}

uint8_t sd_card_dbg_acmd41_r1(void) {
  return s_dbg_acmd41_r1;
}

uint8_t sd_card_dbg_cmd58_r1(void) {
  return s_dbg_cmd58_r1;
}

void sd_card_dbg_ocr(uint8_t out_ocr[4]) {
  for (uint32_t i = 0; i < 4; ++i) out_ocr[i] = s_dbg_ocr[i];
}

static inline void spi_set_cs(uint8_t cs_n) {
  mmio_write(kSdSpiCtrl, (uint32_t)(cs_n & 1u));
}

void sd_card_dbg_set_cs(uint8_t cs_n) {
  spi_set_cs(cs_n);
}

static uint8_t spi_xfer(uint8_t tx) {
  mmio_write(kSdSpiXfer, tx);
  uint32_t r = mmio_read(kSdSpiXfer);
  while (r & 0x80000000u) {
    r = mmio_read(kSdSpiXfer);
  }
  // One extra read after busy deasserts.
  //
  // The SPI byte result is latched in the FPGA on a clock edge. Depending on
  // bus timing, the MMIO read that observes "busy=0" can still return the prior
  // byte. A second read ensures we observe the updated RX byte.
  r = mmio_read(kSdSpiXfer);
  return (uint8_t)(r & 0xFFu);
}

uint8_t sd_card_dbg_spi_xfer(uint8_t tx) {
  return spi_xfer(tx);
}

static void sd_select(void) {
  spi_set_cs(0);
  (void)spi_xfer(0xFF);
}

static void sd_deselect(void) {
  spi_set_cs(1);
  (void)spi_xfer(0xFF);
}

static uint8_t looks_like_fat_vbr(const uint8_t* s) {
  // Signature.
  if (s[510] != 0x55u || s[511] != 0xAAu) return 0;

  // BPB_BytsPerSec must be 512 for our build (FF_MIN_SS/FF_MAX_SS == 512).
  uint16_t bps = (uint16_t)s[11] | ((uint16_t)s[12] << 8);
  if (bps != 512u) return 0;

  // BPB_SecPerClus is a power of two and non-zero.
  uint8_t spc = s[13];
  if (spc == 0u) return 0;
  if ((spc & (uint8_t)(spc - 1u)) != 0u) return 0;

  // BPB_NumFATs should be 1 or 2 for typical FAT volumes.
  uint8_t nfats = s[16];
  if (nfats == 0u || nfats > 2u) return 0;

  return 1;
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

static int sd_card_read_block_raw(uint32_t cmd17_arg, uint8_t* buf) {
  sd_select();
  uint8_t r1 = sd_send_cmd(17, cmd17_arg, 0x01);
  s_dbg_cmd17_r1 = r1;
#if SD_UART_DEBUG
  uart_puts("SDDBG: CMD17 arg=0x");
  uart_hex32(cmd17_arg);
  uart_puts(" r1=0x");
  uart_hex8(r1);
  uart_puts("\n");
#endif
  if (r1 != 0x00) {
    sd_deselect();
    return 0;
  }

  // Wait for start token (0xFE).
  uint8_t token = 0xFF;
  uint32_t tries = 0;
#if SD_UART_DEBUG
  uint8_t token_hist[8] = {0};
#endif
  for (uint32_t i = 0; i < 200000; ++i) {
    token = spi_xfer(0xFF);
    tries = i + 1u;
#if SD_UART_DEBUG
    if (i < 8) token_hist[i] = token;
#endif
    if (token == 0xFE) break;
  }
  s_dbg_token = token;
  s_dbg_token_tries = tries;
#if SD_UART_DEBUG
  uart_puts("SDDBG: token_hist:");
  for (uint32_t i = 0; i < 8; ++i) {
    uart_putc(' ');
    uart_hex8(token_hist[i]);
  }
  uart_puts(" token=0x");
  uart_hex8(token);
  uart_puts(" tries=0x");
  uart_hex32(tries);
  uart_puts("\n");
#endif
  if (token != 0xFE) {
    sd_deselect();
    return 0;
  }

#if SD_UART_DEBUG
  uint8_t head[16];
#endif
  for (uint32_t i = 0; i < 512; ++i) {
    buf[i] = spi_xfer(0xFF);
#if SD_UART_DEBUG
    if (i < 16) head[i] = buf[i];
#endif
  }

  // Discard CRC.
  (void)spi_xfer(0xFF);
  (void)spi_xfer(0xFF);

  sd_deselect();
#if SD_UART_DEBUG
  uart_puts("SDDBG: data_head:");
  for (uint32_t i = 0; i < 16; ++i) {
    uart_putc(' ');
    uart_hex8(head[i]);
  }
  uart_puts(" sig=");
  uart_hex8(buf[510]);
  uart_putc(' ');
  uart_hex8(buf[511]);
  uart_puts("\n");
#endif
  return 1;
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
    s_dbg_cmd0_tries = (uint8_t)(tries + 1u);
  }
  s_dbg_cmd0_r1 = r1;
  if (r1 != 0x01) return 0;

  // CMD8: voltage check / SDv2 detection.
  uint8_t cmd8_ok = 0;
  uint8_t cmd8_r7[4] = {0};
  sd_select();
  r1 = sd_send_cmd(8, 0x000001AAu, 0x87);
  s_dbg_cmd8_r1 = r1;
  if (r1 == 0x01) {
    for (uint32_t i = 0; i < 4; ++i) cmd8_r7[i] = spi_xfer(0xFF);
    cmd8_ok = (cmd8_r7[3] == 0xAA);
  }
  for (uint32_t i = 0; i < 4; ++i) s_dbg_cmd8_r7[i] = cmd8_r7[i];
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
    s_dbg_acmd41_r1 = r1;
    if (r1 != 0x00) return 0;

    // CMD58: read OCR to detect SDHC/SDXC (CCS bit).
    uint8_t ocr[4] = {0};
    sd_select();
    r1 = sd_send_cmd(58, 0, 0x01);
    s_dbg_cmd58_r1 = r1;
    if (r1 == 0x00) {
      for (uint32_t i = 0; i < 4; ++i) ocr[i] = spi_xfer(0xFF);
      s_is_sdhc = (ocr[0] & 0x40u) ? 1u : 0u;
    }
    for (uint32_t i = 0; i < 4; ++i) s_dbg_ocr[i] = ocr[i];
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
    s_dbg_acmd41_r1 = r1;
    if (r1 != 0x00) return 0;

    s_is_sdhc = 0;

    // SDSC: force 512-byte blocks (CMD16).
    sd_select();
    r1 = sd_send_cmd(16, 512, 0x01);
    sd_deselect();
    if (r1 != 0x00) return 0;
  }

  // Heuristic: if the card is partitioned, use the partition start LBA to
  // disambiguate block-vs-byte addressing (SDHC/SDXC vs SDSC). Sector 0 is the
  // same address in both modes, so we need a non-zero LBA.
  uint8_t sec0[512];
  if (sd_card_read_block_raw(0, sec0)) {
    uint32_t part_lba = 0;
    for (uint32_t p = 0; p < 4u; ++p) {
      uint32_t off = 446u + (p * 16u);
      uint8_t type = sec0[off + 4u];
      uint32_t lba = (uint32_t)sec0[off + 8u] |
                     ((uint32_t)sec0[off + 9u] << 8) |
                     ((uint32_t)sec0[off + 10u] << 16) |
                     ((uint32_t)sec0[off + 11u] << 24);
      if (type != 0u && lba != 0u) {
        part_lba = lba;
        break;
      }
    }

    if (part_lba != 0u) {
      uint8_t vbr_block[512];
      uint8_t vbr_byte[512];
      uint8_t ok_block = (uint8_t)sd_card_read_block_raw(part_lba, vbr_block);
      uint8_t ok_byte = (uint8_t)sd_card_read_block_raw(part_lba * 512u, vbr_byte);
      uint8_t vbr_is_block = ok_block && looks_like_fat_vbr(vbr_block);
      uint8_t vbr_is_byte = ok_byte && looks_like_fat_vbr(vbr_byte);
      if (vbr_is_block && !vbr_is_byte) {
        s_is_sdhc = 1u;
      } else if (vbr_is_byte && !vbr_is_block) {
        s_is_sdhc = 0u;
      }
      // If neither/both look plausible, fall back to the OCR CCS bit.
    }
  }

  return 1;
}

int sd_card_read_block(uint32_t lba, uint8_t* buf) {
  uint32_t arg = s_is_sdhc ? lba : (lba * 512u);
  return sd_card_read_block_raw(arg, buf);
}
