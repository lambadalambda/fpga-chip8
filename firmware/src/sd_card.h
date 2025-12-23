#ifndef FPGA_CHIP8_SD_CARD_H_
#define FPGA_CHIP8_SD_CARD_H_

#include <stdint.h>

// Minimal microSD (SPI mode) driver.
//
// Notes:
// - Assumes the FPGA exposes an 8-bit SPI transfer register via MMIO.
// - Only implements what we need for ROM loading: init + single-block reads.
// - No writes.

// Optional bring-up logging (UART). Keep disabled by default.
#ifndef SD_UART_DEBUG
#define SD_UART_DEBUG 0
#endif

// Returns 1 on success, 0 on failure.
int sd_card_init(void);

// Reads one 512-byte sector at `lba` into `buf` (must be 512 bytes).
// Returns 1 on success, 0 on failure.
int sd_card_read_block(uint32_t lba, uint8_t* buf);

// Returns 1 if the card was detected as SDHC/SDXC (block addressed), else 0.
uint8_t sd_card_is_sdhc(void);

#if SD_UART_DEBUG
// Bring-up debug: last CMD17 status/token observations.
uint8_t sd_card_dbg_last_cmd17_r1(void);
uint8_t sd_card_dbg_last_token(void);
uint32_t sd_card_dbg_last_token_tries(void);

// SD init debug (captured during sd_card_init()).
uint8_t sd_card_dbg_cmd0_r1(void);
uint8_t sd_card_dbg_cmd0_tries(void);
uint8_t sd_card_dbg_cmd8_r1(void);
void sd_card_dbg_cmd8_r7(uint8_t out_r7[4]);
uint8_t sd_card_dbg_acmd41_r1(void);
uint8_t sd_card_dbg_cmd58_r1(void);
void sd_card_dbg_ocr(uint8_t out_ocr[4]);

void sd_card_dbg_set_cs(uint8_t cs_n);
uint8_t sd_card_dbg_spi_xfer(uint8_t tx);
#endif

#endif  // FPGA_CHIP8_SD_CARD_H_
