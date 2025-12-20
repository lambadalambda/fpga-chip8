#include <stdint.h>

static inline void mmio_write(uint32_t addr, uint32_t value) {
  *(volatile uint32_t*)addr = value;
}

static inline uint32_t mmio_read(uint32_t addr) {
  return *(volatile uint32_t*)addr;
}

// SoC MMIO map (see soc/picorv32_soc.v).
static const uint32_t kMmioReg = 0x60000000u;     // debug register (printed by the sim)
static const uint32_t kUiClear = 0x60000004u;     // write: start clear, read bit0: busy
static const uint32_t kUiTileBase = 0x61000000u;  // tile RAM: 0x6100_0000 + idx*4

static const uint32_t kUiCols = 80u;

static inline void ui_clear(void) {
  mmio_write(kUiClear, 1u);
  while (mmio_read(kUiClear) & 1u) {
    // wait
  }
}

static inline void ui_put_cell(uint32_t col, uint32_t row, uint8_t ch, uint8_t attr) {
  uint32_t idx = row * kUiCols + col;
  uint32_t addr = kUiTileBase + (idx * 4u);
  uint32_t v = ((uint32_t)attr << 8) | (uint32_t)ch;
  mmio_write(addr, v);
}

static void ui_write_str(uint32_t col, uint32_t row, const char* s, uint8_t attr) {
  for (uint32_t i = 0; s[i] != '\0'; ++i) {
    uint32_t x = col + i;
    if (x >= kUiCols) break;
    ui_put_cell(x, row, (uint8_t)s[i], attr);
  }
}

int main(void) {
  // Draw a simple text UI (full-screen tilemap rendered by the FPGA).
  ui_clear();

  ui_write_str(2, 2, "FPGA CHIP-8", 0);
  ui_write_str(2, 4, "ROM SELECT", 1);  // highlighted

  ui_write_str(2, 6, "> HEART_MONITOR.CH8", 0);
  ui_write_str(2, 7, "  1-CHIP8-LOGO.CH8", 0);
  ui_write_str(2, 8, "  5-QUIRKS.CH8", 0);

  ui_write_str(2, 42, "S1: NEXT   S2: SELECT", 0);

  // Tiny “alive” signal for the simulator's log.
  mmio_write(kMmioReg, (uint32_t)'H');

  while (1) {
    for (volatile uint32_t i = 0; i < 50000; ++i) {
      // delay
    }
  }
}
