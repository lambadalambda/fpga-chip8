#ifndef FPGA_CHIP8_SD_CARD_H_
#define FPGA_CHIP8_SD_CARD_H_

#include <stdint.h>

// Minimal microSD (SPI mode) driver.
//
// Notes:
// - Assumes the FPGA exposes an 8-bit SPI transfer register via MMIO.
// - Only implements what we need for ROM loading: init + single-block reads.
// - No writes.

// Returns 1 on success, 0 on failure.
int sd_card_init(void);

// Reads one 512-byte sector at `lba` into `buf` (must be 512 bytes).
// Returns 1 on success, 0 on failure.
int sd_card_read_block(uint32_t lba, uint8_t* buf);

#endif  // FPGA_CHIP8_SD_CARD_H_
