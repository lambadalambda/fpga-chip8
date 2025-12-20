#include <stdint.h>

#include "sd_card.h"
#include "ff.h"

static inline void mmio_write(uint32_t addr, uint32_t value) {
  *(volatile uint32_t*)addr = value;
}

static inline uint32_t mmio_read(uint32_t addr) {
  return *(volatile uint32_t*)addr;
}

// SoC MMIO map (see soc/picorv32_soc.v).
static const uint32_t kMmioReg = 0x60000000u;     // debug register (printed by the sim)
static const uint32_t kUiClear = 0x60000004u;     // write: start clear, read bit0: busy
static const uint32_t kButtons = 0x60000008u;     // read: button events (auto-clears)
static const uint32_t kUiTileBase = 0x61000000u;  // tile RAM: 0x6100_0000 + idx*4

static const uint32_t kChip8MemBase = 0x62000000u;  // CHIP-8 RAM loader window (byte address)

static uint32_t g_mmio_ctrl;
static FATFS g_fs;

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

static void ui_fill_row(uint32_t row, uint8_t attr) {
  for (uint32_t col = 0; col < kUiCols; ++col) {
    ui_put_cell(col, row, (uint8_t)' ', attr);
  }
}

static void delay_cycles(uint32_t cycles) {
  for (volatile uint32_t i = 0; i < cycles; ++i) {
    // delay
  }
}

static inline uint32_t read_button_events(void) {
  // buttons[0] = S1 (select), buttons[1] = S2 (next)
  // The SoC clears latched events when this register is read.
  return mmio_read(kButtons) & 0x3u;
}

static void draw_rom_row(uint32_t row, const char* name, uint8_t cursor, uint8_t selected) {
  uint8_t attr = cursor ? 1u : 0u;
  ui_fill_row(row, attr);
  ui_put_cell(1, row, selected ? (uint8_t)'*' : (uint8_t)' ', attr);
  ui_put_cell(2, row, cursor ? (uint8_t)'>' : (uint8_t)' ', attr);
  ui_write_str(4, row, name, attr);
}

static void draw_aspect_row(uint32_t row, uint8_t cursor, uint8_t aspect_4_3) {
  uint8_t attr = cursor ? 1u : 0u;
  ui_fill_row(row, attr);
  ui_write_str(2, row, "ASPECT:", attr);
  ui_write_str(10, row, aspect_4_3 ? "4:3" : "SQUARE", attr);
}

static void draw_reset_row(uint32_t row, uint8_t cursor) {
  uint8_t attr = cursor ? 1u : 0u;
  ui_fill_row(row, attr);
  ui_write_str(2, row, "RESET CHIP-8", attr);
}

static void draw_sd_row(uint32_t row, uint8_t sd_ok) {
  ui_fill_row(row, 0);
  ui_write_str(2, row, "SD:", 0);
  ui_write_str(6, row, sd_ok ? "OK" : "FAIL", 0);
}

static void draw_fat_row(uint32_t row, uint8_t fat_ok) {
  ui_fill_row(row, 0);
  ui_write_str(2, row, "FAT:", 0);
  ui_write_str(7, row, fat_ok ? "MOUNTED" : "NOT MOUNTED", 0);
}

static void draw_status_row(uint32_t row, const char* msg) {
  ui_fill_row(row, 0);
  ui_write_str(2, row, msg, 0);
}

static void draw_menu(uint32_t cursor, uint32_t selected_rom, uint8_t aspect_4_3, uint8_t sd_ok, uint8_t fat_ok) {
  static const char* kRom0 = "HEART_MONITOR.CH8";
  static const char* kRom1 = "1-CHIP8-LOGO.CH8";
  static const char* kRom2 = "5-QUIRKS.CH8";

  ui_write_str(2, 2, "FPGA CHIP-8", 0);
  ui_write_str(2, 4, "ROM SELECT", 0);

  draw_rom_row(6, kRom0, cursor == 0, selected_rom == 0);
  draw_rom_row(7, kRom1, cursor == 1, selected_rom == 1);
  draw_rom_row(8, kRom2, cursor == 2, selected_rom == 2);

  draw_aspect_row(10, cursor == 3, aspect_4_3);
  draw_reset_row(11, cursor == 4);
  draw_sd_row(13, sd_ok);
  draw_fat_row(14, fat_ok);

  ui_fill_row(42, 0);
  ui_write_str(2, 42, "S1: SELECT   S2: NEXT", 0);
}

static void chip8_set_control_bits(uint8_t aspect_4_3, uint8_t selected_rom, uint8_t run) {
  // mmio_reg is also used to drive LEDs on the Nano20K top:
  // - bit0: aspect (4:3)
  // - bit1: CHIP-8 reset request (pulse, edge-detected in hardware)
  // - bit2: CHIP-8 run enable (hold high once ROM is loaded)
  // - bits[4:3]: selected ROM index (debug/visibility)
  g_mmio_ctrl = ((uint32_t)aspect_4_3 & 1u) | (((uint32_t)selected_rom & 3u) << 3) | (((uint32_t)run & 1u) << 2);
  mmio_write(kMmioReg, g_mmio_ctrl);
}

static void chip8_pulse_reset(void) {
  g_mmio_ctrl |= (1u << 1);
  mmio_write(kMmioReg, g_mmio_ctrl);
  delay_cycles(10000);
  g_mmio_ctrl &= ~(1u << 1);
  mmio_write(kMmioReg, g_mmio_ctrl);
}

static inline void chip8_mem_write8(uint16_t addr, uint8_t value) {
  *(volatile uint8_t*)(kChip8MemBase + (uint32_t)addr) = value;
}

static uint8_t chip8_load_rom(const char* path, uint32_t* out_size) {
  FIL f;
  FRESULT fr = f_open(&f, path, FA_READ);
  if (fr != FR_OK) return 0;

  uint8_t buf[256];
  UINT br = 0;
  uint32_t dst = 0x200u;
  uint32_t total = 0;

  while (1) {
    fr = f_read(&f, buf, sizeof buf, &br);
    if (fr != FR_OK) {
      (void)f_close(&f);
      return 0;
    }
    if (br == 0) break;

    for (UINT i = 0; i < br; ++i) {
      if (dst >= 4096u) {
        (void)f_close(&f);
        return 0;
      }
      chip8_mem_write8((uint16_t)dst, buf[i]);
      ++dst;
      ++total;
    }
  }

  (void)f_close(&f);
  if (out_size) *out_size = total;
  return 1;
}

int main(void) {
  // Draw a simple text UI (full-screen tilemap rendered by the FPGA).
  ui_clear();

  uint32_t cursor = 0;
  uint32_t selected_rom = 0;
  uint8_t aspect_4_3 = 0;
  uint8_t sd_ok = 0;
  uint8_t fat_ok = 0;
  uint8_t chip8_run = 0;

  // Keep CHIP-8 held in reset until we've loaded a ROM (future: from SD).
  chip8_set_control_bits(aspect_4_3, selected_rom, chip8_run);

  ui_write_str(2, 13, "SD: INIT...", 0);
  sd_ok = (uint8_t)sd_card_init();

  if (sd_ok) {
    fat_ok = (f_mount(&g_fs, "0:", 1) == FR_OK);
  }

  draw_menu(cursor, selected_rom, aspect_4_3, sd_ok, fat_ok);

  while (1) {
    uint32_t events = read_button_events();
    if (events & 0x2u) {  // S2: NEXT
      cursor = (cursor + 1u) % 5u;
      draw_menu(cursor, selected_rom, aspect_4_3, sd_ok, fat_ok);
      delay_cycles(200000);
    }

    if (events & 0x1u) {  // S1: SELECT
      if (cursor <= 2u) {
        selected_rom = cursor;
        chip8_run = 0;
        chip8_set_control_bits(aspect_4_3, selected_rom, chip8_run);

        if (!fat_ok) {
          draw_status_row(16, "ERROR: FAT NOT MOUNTED");
        } else {
          static const char* kPaths[3] = {
              "0:/roms/heart_monitor.ch8",
              "0:/roms/1-chip8-logo.ch8",
              "0:/roms/5-quirks.ch8",
          };

          draw_status_row(16, "LOADING ROM...");
          uint32_t loaded = 0;
          uint8_t ok = chip8_load_rom(kPaths[selected_rom], &loaded);
          draw_status_row(16, ok ? "ROM LOADED" : "ERROR: LOAD FAILED");

          if (ok) {
            // Start the CHIP-8 core. The FPGA also asserts a short reset when
            // soc_run rises (soc_mmio_reg[2]).
            chip8_run = 1;
          }
        }
      } else if (cursor == 3u) {
        aspect_4_3 ^= 1u;
      } else {
        chip8_pulse_reset();
      }

      chip8_set_control_bits(aspect_4_3, selected_rom, chip8_run);

      draw_menu(cursor, selected_rom, aspect_4_3, sd_ok, fat_ok);
      delay_cycles(200000);
    }

    delay_cycles(20000);
  }
}
