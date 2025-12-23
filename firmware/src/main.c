#include <stdint.h>

#include "sd_card.h"
#include "ff.h"
#include "diskio.h"
#include "string.h"

#ifndef SD_UART_DEBUG
#define SD_UART_DEBUG 0
#endif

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

static const uint32_t kRomStartRow = 6u;
static const uint32_t kRomVisibleRows = 12u;
static const uint32_t kAspectRow = kRomStartRow + kRomVisibleRows + 1u;
static const uint32_t kResetRow = kAspectRow + 1u;
static const uint32_t kHideRow = kResetRow + 1u;
static const uint32_t kSdRow = kHideRow + 2u;
static const uint32_t kFatRow = kSdRow + 1u;
static const uint32_t kStatusRow = kFatRow + 2u;

enum { kMaxRoms = 64, kMaxRomName = 48 };

static char g_rom_names[kMaxRoms][kMaxRomName];
static uint32_t g_rom_count;
static uint32_t g_rom_scroll;
static const char* g_rom_dir;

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

static void draw_hide_row(uint32_t row, uint8_t cursor) {
  uint8_t attr = cursor ? 1u : 0u;
  ui_fill_row(row, attr);
  ui_write_str(2, row, "HIDE MENU", attr);
}

static void draw_sd_row(uint32_t row, uint8_t sd_ok) {
  ui_fill_row(row, 0);
  ui_write_str(2, row, "SD:", 0);
  ui_write_str(6, row, sd_ok ? "OK" : "FAIL", 0);
}

#if SD_UART_DEBUG
static const uint32_t kUartTx = 0x60000018u;  // UART TX: write byte, read bit0 ready

static char hex_digit(uint8_t v) {
  return (v < 10u) ? (char)('0' + v) : (char)('A' + (v - 10u));
}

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

static void uart_hex8(uint8_t v) {
  uart_putc(hex_digit((uint8_t)(v >> 4)));
  uart_putc(hex_digit((uint8_t)(v & 0x0Fu)));
}
#endif

static void draw_fat_row(uint32_t row, uint8_t fat_ok) {
  ui_fill_row(row, 0);
  ui_write_str(2, row, "FAT:", 0);
  if (fat_ok) {
    ui_write_str(7, row, "MOUNTED", 0);
  } else {
    ui_write_str(7, row, "NOT MOUNTED", 0);
  }
}

static void draw_status_row(uint32_t row, const char* msg) {
  ui_fill_row(row, 0);
  ui_write_str(2, row, msg, 0);
}

static uint8_t ascii_lower(uint8_t c) {
  if (c >= (uint8_t)'A' && c <= (uint8_t)'Z') return (uint8_t)(c + 32u);
  return c;
}

static uint8_t ascii_upper(uint8_t c) {
  if (c >= (uint8_t)'a' && c <= (uint8_t)'z') return (uint8_t)(c - 32u);
  return c;
}

static uint8_t is_ch8_file(const char* name) {
  uint32_t len = (uint32_t)strlen(name);
  if (len < 4u) return 0;
  uint8_t c0 = ascii_lower((uint8_t)name[len - 4u]);
  uint8_t c1 = ascii_lower((uint8_t)name[len - 3u]);
  uint8_t c2 = ascii_lower((uint8_t)name[len - 2u]);
  uint8_t c3 = ascii_lower((uint8_t)name[len - 1u]);
  return (c0 == (uint8_t)'.') && (c1 == (uint8_t)'c') && (c2 == (uint8_t)'h') && (c3 == (uint8_t)'8');
}

static void copy_trunc(char* dst, uint32_t dst_size, const char* src) {
  if (dst_size == 0u) return;
  uint32_t i = 0;
  while (src[i] != '\0' && (i + 1u) < dst_size) {
    dst[i] = (char)ascii_upper((uint8_t)src[i]);
    ++i;
  }
  dst[i] = '\0';
}

static uint8_t scan_roms(void) {
  static const char* kDirs[] = {"0:/roms", "0:/ROMS", "0:/"};

  g_rom_count = 0;
  g_rom_scroll = 0;
  g_rom_dir = 0;
  for (uint32_t i = 0; i < kMaxRoms; ++i) {
    g_rom_names[i][0] = '\0';
  }

  DIR dir;
  FILINFO info;

  for (uint32_t d = 0; d < (sizeof kDirs / sizeof kDirs[0]); ++d) {
    FRESULT fr = f_opendir(&dir, kDirs[d]);
    if (fr != FR_OK) continue;

    g_rom_dir = kDirs[d];
    while (g_rom_count < kMaxRoms) {
      fr = f_readdir(&dir, &info);
      if (fr != FR_OK) break;
      if (info.fname[0] == '\0') break;  // end
      if (info.fattrib & AM_DIR) continue;
      if (!is_ch8_file(info.fname)) continue;

      copy_trunc(g_rom_names[g_rom_count], kMaxRomName, info.fname);
      ++g_rom_count;
    }

    (void)f_closedir(&dir);
    return 1;
  }

  return 0;
}

static uint32_t menu_items(uint32_t rom_count) {
  return (rom_count > 0u) ? (rom_count + 3u) : 3u;  // {roms...} + aspect + reset + hide
}

static uint32_t aspect_index(uint32_t rom_count) {
  return (rom_count > 0u) ? rom_count : 0u;
}

static uint32_t reset_index(uint32_t rom_count) {
  return (rom_count > 0u) ? (rom_count + 1u) : 1u;
}

static uint32_t hide_index(uint32_t rom_count) {
  return (rom_count > 0u) ? (rom_count + 2u) : 2u;
}

static void update_rom_scroll(uint32_t cursor) {
  if (g_rom_count == 0u) return;
  if (cursor >= g_rom_count) return;

  if (cursor < g_rom_scroll) {
    g_rom_scroll = cursor;
  } else if (cursor >= (g_rom_scroll + kRomVisibleRows)) {
    g_rom_scroll = cursor - (kRomVisibleRows - 1u);
  }
}

static void draw_menu(uint32_t cursor, uint32_t selected_rom, uint8_t aspect_4_3,
                      uint8_t sd_ok, uint8_t fat_ok) {
  ui_write_str(2, 2, "FPGA CHIP-8", 0);
  ui_write_str(2, 4, "ROM SELECT", 0);

  if (fat_ok && g_rom_count == 0u) {
    for (uint32_t i = 0; i < kRomVisibleRows; ++i) ui_fill_row(kRomStartRow + i, 0);
    ui_write_str(4, kRomStartRow, "NO CH8 FILES FOUND", 0);
  } else {
    for (uint32_t i = 0; i < kRomVisibleRows; ++i) {
      uint32_t idx = g_rom_scroll + i;
      uint32_t row = kRomStartRow + i;
      if (idx < g_rom_count) {
        draw_rom_row(row, g_rom_names[idx], cursor == idx, selected_rom == idx);
      } else {
        ui_fill_row(row, 0);
      }
    }
  }

  uint32_t a_idx = aspect_index(g_rom_count);
  uint32_t r_idx = reset_index(g_rom_count);
  uint32_t h_idx = hide_index(g_rom_count);

  draw_aspect_row(kAspectRow, cursor == a_idx, aspect_4_3);
  draw_reset_row(kResetRow, cursor == r_idx);
  draw_hide_row(kHideRow, cursor == h_idx);
  draw_sd_row(kSdRow, sd_ok);
  draw_fat_row(kFatRow, fat_ok);

  ui_fill_row(42, 0);
  ui_write_str(2, 42, "S1: SELECT   S2: NEXT", 0);
}

static void chip8_set_control_bits(uint8_t aspect_4_3, uint8_t selected_rom, uint8_t run, uint8_t ui_enable) {
  // mmio_reg is also used to drive LEDs on the Nano20K top:
  // - bit0: aspect (4:3)
  // - bit1: CHIP-8 reset request (pulse, edge-detected in hardware)
  // - bit2: CHIP-8 run enable (hold high once ROM is loaded)
  // - bits[4:3]: selected ROM index (debug/visibility)
  // - bit5: UI overlay enable (1 = show menu, 0 = hide)
  g_mmio_ctrl = ((uint32_t)aspect_4_3 & 1u) |
                (((uint32_t)selected_rom & 3u) << 3) |
                (((uint32_t)run & 1u) << 2) |
                (((uint32_t)ui_enable & 1u) << 5);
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

// CHIP-8 fontset locations (matches src/memory.v conventions).
static const uint16_t kChip8FontBase = 0x050u;     // 4x5 sprites, 5 bytes per digit
static const uint16_t kChip8BigFontBase = 0x0A0u;  // Super-CHIP 8x10 sprites, 10 bytes per digit

static const uint8_t kFontSmall[16u * 5u] = {
  // 0
  0xF0, 0x90, 0x90, 0x90, 0xF0,
  // 1
  0x20, 0x60, 0x20, 0x20, 0x70,
  // 2
  0xF0, 0x10, 0xF0, 0x80, 0xF0,
  // 3
  0xF0, 0x10, 0xF0, 0x10, 0xF0,
  // 4
  0x90, 0x90, 0xF0, 0x10, 0x10,
  // 5
  0xF0, 0x80, 0xF0, 0x10, 0xF0,
  // 6
  0xF0, 0x80, 0xF0, 0x90, 0xF0,
  // 7
  0xF0, 0x10, 0x20, 0x40, 0x40,
  // 8
  0xF0, 0x90, 0xF0, 0x90, 0xF0,
  // 9
  0xF0, 0x90, 0xF0, 0x10, 0xF0,
  // A
  0xF0, 0x90, 0xF0, 0x90, 0x90,
  // B
  0xE0, 0x90, 0xE0, 0x90, 0xE0,
  // C
  0xF0, 0x80, 0x80, 0x80, 0xF0,
  // D
  0xE0, 0x90, 0x90, 0x90, 0xE0,
  // E
  0xF0, 0x80, 0xF0, 0x80, 0xF0,
  // F
  0xF0, 0x80, 0xF0, 0x80, 0x80,
};

static uint8_t expand_4_to_8(uint8_t nib) {
  // Expand 4 bits into 8 bits by duplicating each pixel horizontally.
  // nib[3] becomes the left-most two pixels, nib[0] the right-most two.
  uint8_t out = 0;
  out |= (nib & 0x8u) ? 0xC0u : 0x00u;
  out |= (nib & 0x4u) ? 0x30u : 0x00u;
  out |= (nib & 0x2u) ? 0x0Cu : 0x00u;
  out |= (nib & 0x1u) ? 0x03u : 0x00u;
  return out;
}

static void chip8_load_fontset(void) {
  // Classic CHIP-8 font sprites (0..F), 5 bytes per digit, placed at 0x050.
  for (uint32_t i = 0; i < (uint32_t)(sizeof kFontSmall); ++i) {
    chip8_mem_write8((uint16_t)(kChip8FontBase + (uint16_t)i), kFontSmall[i]);
  }

  // Super-CHIP "big" sprites: scale the 4x5 font 2x to build 8x10 glyphs.
  for (uint32_t d = 0; d < 16u; ++d) {
    for (uint32_t r = 0; r < 5u; ++r) {
      uint8_t small_row = kFontSmall[d * 5u + r];
      uint8_t wide_row = expand_4_to_8((uint8_t)(small_row >> 4));
      uint16_t base = (uint16_t)(kChip8BigFontBase + (d * 10u) + (r * 2u));
      chip8_mem_write8((uint16_t)(base + 0u), wide_row);
      chip8_mem_write8((uint16_t)(base + 1u), wide_row);
    }
  }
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

static void build_rom_path(char* out, uint32_t out_size, const char* dir, const char* name) {
  if (out_size == 0u) return;
  uint32_t n = 0;

  for (uint32_t i = 0; dir[i] != '\0' && (n + 1u) < out_size; ++i) {
    out[n++] = dir[i];
  }

  if (n > 0u && out[n - 1u] != '/' && (n + 1u) < out_size) {
    out[n++] = '/';
  }

  for (uint32_t i = 0; name[i] != '\0' && (n + 1u) < out_size; ++i) {
    out[n++] = name[i];
  }

  out[n] = '\0';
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
  uint8_t menu_visible = 1;

#if SD_UART_DEBUG
  uart_puts("\n--- FPGA CHIP-8 BOOT ---\n");
#endif

  // Keep CHIP-8 held in reset until we've loaded a ROM (future: from SD).
  chip8_set_control_bits(aspect_4_3, selected_rom, chip8_run, menu_visible);

  draw_status_row(kStatusRow, "SD: INIT...");
  sd_ok = ((uint8_t)disk_initialize(0) == 0u);

  if (sd_ok) {
    FRESULT fr = f_mount(&g_fs, "0:", 1);
    fat_ok = (fr == FR_OK);

    if (fat_ok) {
      draw_status_row(kStatusRow, "SCANNING ROMS...");
      (void)scan_roms();
    }
  }

  draw_menu(cursor, selected_rom, aspect_4_3, sd_ok, fat_ok);
  ui_fill_row(kStatusRow, 0);

  while (1) {
    uint32_t events = read_button_events();
    if (!menu_visible) {
      // While the menu is hidden, any button press brings it back.
      if (events) {
        menu_visible = 1;
        chip8_set_control_bits(aspect_4_3, selected_rom, chip8_run, menu_visible);
        draw_menu(cursor, selected_rom, aspect_4_3, sd_ok, fat_ok);
        delay_cycles(200000);
      }
      delay_cycles(20000);
      continue;
    }

    if (events & 0x2u) {  // S2: NEXT
      cursor = (cursor + 1u) % menu_items(g_rom_count);
      update_rom_scroll(cursor);
      draw_menu(cursor, selected_rom, aspect_4_3, sd_ok, fat_ok);
      delay_cycles(200000);
    }

    if (events & 0x1u) {  // S1: SELECT
      uint32_t a_idx = aspect_index(g_rom_count);
      uint32_t r_idx = reset_index(g_rom_count);
      uint32_t h_idx = hide_index(g_rom_count);

      if (g_rom_count > 0u && cursor < g_rom_count) {
        selected_rom = cursor;
        chip8_run = 0;
        chip8_set_control_bits(aspect_4_3, selected_rom, chip8_run, menu_visible);

        if (!fat_ok) {
          draw_status_row(kStatusRow, "ERROR: FAT NOT MOUNTED");
        } else {
          char path[80];
          build_rom_path(path, sizeof path, g_rom_dir ? g_rom_dir : "0:/roms", g_rom_names[selected_rom]);

          draw_status_row(kStatusRow, "LOADING ROM...");
          uint32_t loaded = 0;
          chip8_load_fontset();
          uint8_t ok = chip8_load_rom(path, &loaded);
          draw_status_row(kStatusRow, ok ? "ROM LOADED" : "ERROR: LOAD FAILED");

          if (ok) {
            // Start the CHIP-8 core. The FPGA also asserts a short reset when
            // soc_run rises (soc_mmio_reg[2]).
            chip8_run = 1;
            menu_visible = 0;
          }
        }
      } else if (cursor == a_idx) {
        aspect_4_3 ^= 1u;
      } else if (cursor == r_idx) {
        chip8_pulse_reset();
      } else if (cursor == h_idx) {
        if (chip8_run) {
          menu_visible = 0;
        } else {
          draw_status_row(kStatusRow, "NO ROM RUNNING");
        }
      }

      chip8_set_control_bits(aspect_4_3, selected_rom, chip8_run, menu_visible);

      if (menu_visible) {
        draw_menu(cursor, selected_rom, aspect_4_3, sd_ok, fat_ok);
      }
      delay_cycles(200000);
    }

    delay_cycles(20000);
  }
}
