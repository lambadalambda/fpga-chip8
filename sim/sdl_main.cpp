// Simple SDL viewer for the Chip-8 core using a Verilator build of chip8_top.
// Run via: make sim [SDL_CYCLES=2000 ROM=roms/<file>]
// Default runs 2000 cycles and prompts to continue.

#include <SDL.h>
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <chrono>
#include <cstring>
#include <fstream>
#include <iostream>
#include <string>
#include <thread>
#include <vector>

#include "Vtop.h"
#include "Vtop___024root.h"
#include "verilated.h"

static constexpr int kChip8W = 64;
static constexpr int kChip8H = 32;

// Match the Nano20K HDMI build's 720p active area (1280x720) and square-pixel
// CHIP-8 mapping (16x16 scaling, centered).
static constexpr int kScreenW = 1280;
static constexpr int kScreenH = 720;
static constexpr int kChipScale = 16;
static constexpr int kChipXStart = 128;
static constexpr int kChipYStart = 104;
static constexpr uint32_t kOnColor = 0xFFFFFFFF;   // ARGB white
static constexpr uint32_t kOffColor = 0xFF000000;  // ARGB black

struct SimOpts {
  std::string rom_path;
  uint64_t cycles = 2000;
  uint64_t frame_cycles = 2000;
  bool screenshot = false;
  std::string screenshot_path = "sim_sdl_build/screen.bmp";
};

static int chip8_key_from_sdl(SDL_Keycode key) {
  // Common CHIP-8 keypad layout mapping:
  // 1 2 3 C        -> 1 2 3 4
  // 4 5 6 D        -> Q W E R
  // 7 8 9 E        -> A S D F
  // A 0 B F        -> Z X C V
  switch (key) {
    case SDLK_1: return 0x1;
    case SDLK_2: return 0x2;
    case SDLK_3: return 0x3;
    case SDLK_4: return 0xC;
    case SDLK_q: return 0x4;
    case SDLK_w: return 0x5;
    case SDLK_e: return 0x6;
    case SDLK_r: return 0xD;
    case SDLK_a: return 0x7;
    case SDLK_s: return 0x8;
    case SDLK_d: return 0x9;
    case SDLK_f: return 0xE;
    case SDLK_z: return 0xA;
    case SDLK_x: return 0x0;
    case SDLK_c: return 0xB;
    case SDLK_v: return 0xF;
    default: return -1;
  }
}

static bool is_number(const std::string& s) {
  if (s.empty()) return false;
  for (char c : s) {
    if (c < '0' || c > '9') return false;
  }
  return true;
}

static bool has_prefix(const std::string& s, const std::string& prefix) {
  return s.size() >= prefix.size() && s.compare(0, prefix.size(), prefix) == 0;
}

static SimOpts parse_args(int argc, char** argv) {
  SimOpts opts;
  std::vector<std::string> positional;
  for (int i = 1; i < argc; ++i) {
    std::string arg(argv[i]);
    if (arg == "--screenshot") {
      opts.screenshot = true;
      continue;
    }
    if (has_prefix(arg, "--screenshot=")) {
      opts.screenshot = true;
      opts.screenshot_path = arg.substr(std::string("--screenshot=").size());
      continue;
    }
    if (has_prefix(arg, "--frame-cycles=")) {
      opts.frame_cycles = std::strtoull(
          arg.substr(std::string("--frame-cycles=").size()).c_str(), nullptr, 10);
      continue;
    }
    positional.push_back(arg);
  }

  if (positional.size() >= 1) {
    if (is_number(positional[0])) {
      opts.cycles = std::strtoull(positional[0].c_str(), nullptr, 10);
    } else {
      opts.rom_path = positional[0];
    }
  }
  if (positional.size() >= 2) {
    opts.cycles = std::strtoull(positional[1].c_str(), nullptr, 10);
  }
  return opts;
}

static bool load_rom(Vtop* top, const std::string& path) {
  auto* r = top->rootp;
  if (path.empty()) {
    std::cout << "No ROM specified (pass a path arg or run: make sim ROM=roms/<file>.ch8)\n";
    return true;
  }

  std::ifstream f(path, std::ios::binary);
  if (!f) {
    std::perror(("Unable to open ROM " + path).c_str());
    return false;
  }
  std::vector<uint8_t> bytes((std::istreambuf_iterator<char>(f)), {});

  // Chip-8 programs are loaded at 0x200.
  for (size_t i = 0; i < bytes.size(); ++i) {
    if (0x200 + i >= 4096) break;
    r->chip8_top__DOT__u_mem__DOT__ram[0x200 + i] = bytes[i];
  }
  std::cout << "Loaded ROM '" << path << "' (" << bytes.size() << " bytes)\n";
  return true;
}

static void tick(Vtop* top) {
  top->clk = 0;
  top->eval();
  top->clk = 1;
  top->eval();
}

static uint8_t ui_font_row(uint8_t ch, uint8_t row) {
  uint64_t glyph = 0;
  switch (ch) {
    case 0x00: glyph = 0x0000000000000000ULL; break;  // NUL -> blank
    case 0x20: glyph = 0x0000000000000000ULL; break;  // ' '
    case 0x2A: glyph = 0x0024187E18240000ULL; break;  // '*'
    case 0x2B: glyph = 0x0018187E18180000ULL; break;  // '+'
    case 0x2D: glyph = 0x000000007E000000ULL; break;  // '-'
    case 0x2E: glyph = 0x0000000000001818ULL; break;  // '.'
    case 0x2F: glyph = 0x060C183060C08000ULL; break;  // '/'
    case 0x3A: glyph = 0x0018180000181800ULL; break;  // ':'
    case 0x3C: glyph = 0x000C183030180C00ULL; break;  // '<'
    case 0x3E: glyph = 0x0030180C0C183000ULL; break;  // '>'
    case 0x5B: glyph = 0x1E18181818181E00ULL; break;  // '['
    case 0x5D: glyph = 0x7818181818187800ULL; break;  // ']'
    case 0x5F: glyph = 0x0000000000007E00ULL; break;  // '_'

    case 0x30: glyph = 0x3C666E7666663C00ULL; break;  // '0'
    case 0x31: glyph = 0x1838181818187E00ULL; break;  // '1'
    case 0x32: glyph = 0x3C66060C18307E00ULL; break;  // '2'
    case 0x33: glyph = 0x3C66061C06663C00ULL; break;  // '3'
    case 0x34: glyph = 0x0C1C2C4C7E0C0C00ULL; break;  // '4'
    case 0x35: glyph = 0x7E607C0606663C00ULL; break;  // '5'
    case 0x36: glyph = 0x1C30607C66663C00ULL; break;  // '6'
    case 0x37: glyph = 0x7E66060C18181800ULL; break;  // '7'
    case 0x38: glyph = 0x3C66663C66663C00ULL; break;  // '8'
    case 0x39: glyph = 0x3C66663E060C3800ULL; break;  // '9'

    case 0x41: glyph = 0x183C66667E666600ULL; break;  // 'A'
    case 0x42: glyph = 0x7C66667C66667C00ULL; break;  // 'B'
    case 0x43: glyph = 0x3C66606060663C00ULL; break;  // 'C'
    case 0x44: glyph = 0x786C6666666C7800ULL; break;  // 'D'
    case 0x45: glyph = 0x7E60607C60607E00ULL; break;  // 'E'
    case 0x46: glyph = 0x7E60607C60606000ULL; break;  // 'F'
    case 0x47: glyph = 0x3C66606E66663C00ULL; break;  // 'G'
    case 0x48: glyph = 0x6666667E66666600ULL; break;  // 'H'
    case 0x49: glyph = 0x7E18181818187E00ULL; break;  // 'I'
    case 0x4A: glyph = 0x0E06060606663C00ULL; break;  // 'J'
    case 0x4B: glyph = 0x666C7870786C6600ULL; break;  // 'K'
    case 0x4C: glyph = 0x6060606060607E00ULL; break;  // 'L'
    case 0x4D: glyph = 0x63777F6B63636300ULL; break;  // 'M'
    case 0x4E: glyph = 0x66767E7E6E666600ULL; break;  // 'N'
    case 0x4F: glyph = 0x3C66666666663C00ULL; break;  // 'O'
    case 0x50: glyph = 0x7C66667C60606000ULL; break;  // 'P'
    case 0x51: glyph = 0x3C6666666E3C0E00ULL; break;  // 'Q'
    case 0x52: glyph = 0x7C66667C786C6600ULL; break;  // 'R'
    case 0x53: glyph = 0x3C66603C06663C00ULL; break;  // 'S'
    case 0x54: glyph = 0x7E18181818181800ULL; break;  // 'T'
    case 0x55: glyph = 0x6666666666663C00ULL; break;  // 'U'
    case 0x56: glyph = 0x66666666663C1800ULL; break;  // 'V'
    case 0x57: glyph = 0x6363636B7F776300ULL; break;  // 'W'
    case 0x58: glyph = 0x66663C183C666600ULL; break;  // 'X'
    case 0x59: glyph = 0x6666663C18181800ULL; break;  // 'Y'
    case 0x5A: glyph = 0x7E060C1830607E00ULL; break;  // 'Z'

    default: glyph = 0x3C66060C18001800ULL; break;  // '?'
  }

  switch (row & 7) {
    case 0: return static_cast<uint8_t>((glyph >> 56) & 0xFF);
    case 1: return static_cast<uint8_t>((glyph >> 48) & 0xFF);
    case 2: return static_cast<uint8_t>((glyph >> 40) & 0xFF);
    case 3: return static_cast<uint8_t>((glyph >> 32) & 0xFF);
    case 4: return static_cast<uint8_t>((glyph >> 24) & 0xFF);
    case 5: return static_cast<uint8_t>((glyph >> 16) & 0xFF);
    case 6: return static_cast<uint8_t>((glyph >> 8) & 0xFF);
    default: return static_cast<uint8_t>(glyph & 0xFF);
  }
}

static void fill_pixels(Vtop* top, std::vector<uint32_t>* pixels) {
  auto* r = top->rootp;
  pixels->assign(kScreenW * kScreenH, kOffColor);
  uint32_t* base = pixels->data();

  // Render CHIP-8 framebuffer into the centered 1024x512 region.
  const bool hires = r->chip8_top__DOT__disp_hires;
  const int chip_w = hires ? 128 : kChip8W;
  const int chip_h = hires ? 64 : kChip8H;
  const int scale = hires ? (kChipScale / 2) : kChipScale;

  for (int y = 0; y < chip_h; ++y) {
    for (int x = 0; x < chip_w; ++x) {
      bool on = false;
      if (!hires) {
        const uint64_t row = r->chip8_top__DOT__u_display__DOT__rows[y];
        on = (row >> (63 - x)) & 1ULL;
      } else {
        const int bit = 127 - x;
        const int word = bit >> 5;
        const int bit_in_word = bit & 31;
        on = (r->chip8_top__DOT__u_display__DOT__hi_rows[y][word] >> bit_in_word) & 1U;
      }

      if (!on) continue;
      const int sx = kChipXStart + x * scale;
      const int sy = kChipYStart + y * scale;
      for (int dy = 0; dy < scale; ++dy) {
        uint32_t* out = base + (sy + dy) * kScreenW + sx;
        for (int dx = 0; dx < scale; ++dx) {
          out[dx] = kOnColor;
        }
      }
    }
  }

#ifdef WITH_SOC
  // Render a full-screen 80x45 character tilemap (16x16 pixels per tile).
  static constexpr int kUiCols = 80;
  static constexpr int kUiRows = 45;
  static constexpr int kTileW = 16;
  static constexpr int kTileH = 16;

  static constexpr uint32_t kUiFgColor = 0xFF80D0FF;   // ARGB light blue (matches FPGA)
  static constexpr uint32_t kUiHlBg = 0xFF102060;      // ARGB dark blue background
  static constexpr uint32_t kUiHlFg = 0xFFFFFFFF;      // ARGB white text

  const uint32_t mmio = r->chip8_top__DOT__u_soc__DOT__mmio_reg;
  const bool soc_run = ((mmio >> 2) & 1U) != 0;
  const bool ui_enable = !soc_run || (((mmio >> 5) & 1U) != 0);

  if (ui_enable) {
    for (int row = 0; row < kUiRows; ++row) {
      for (int col = 0; col < kUiCols; ++col) {
        uint16_t cell =
            r->chip8_top__DOT__u_soc__DOT__u_ui_ram__DOT__ui_cells[row * kUiCols + col];
        uint8_t ch = static_cast<uint8_t>(cell & 0xFF);
        uint8_t attr = static_cast<uint8_t>((cell >> 8) & 0xFF);
        bool invert = (attr & 0x01) != 0;

        if (!invert && (ch == 0x00 || ch == 0x20)) {
          continue;  // blank cell
        }

        const int x0 = col * kTileW;
        const int y0 = row * kTileH;

        if (invert) {
          // Fill background dark, then draw glyph in white.
          for (int py = 0; py < kTileH; ++py) {
            uint32_t* out = base + (y0 + py) * kScreenW + x0;
            for (int px = 0; px < kTileW; ++px) out[px] = kUiHlBg;
          }
        }

        for (int fy = 0; fy < 8; ++fy) {
          uint8_t bits = ui_font_row(ch, static_cast<uint8_t>(fy));
          for (int fx = 0; fx < 8; ++fx) {
            bool bit = (bits >> (7 - fx)) & 1;
            if (!bit) continue;
            const int px0 = x0 + fx * 2;
            const int py0 = y0 + fy * 2;
            uint32_t color = invert ? kUiHlFg : kUiFgColor;
            base[(py0 + 0) * kScreenW + (px0 + 0)] = color;
            base[(py0 + 0) * kScreenW + (px0 + 1)] = color;
            base[(py0 + 1) * kScreenW + (px0 + 0)] = color;
            base[(py0 + 1) * kScreenW + (px0 + 1)] = color;
          }
        }
      }
    }
  }
#endif
}

static void render(Vtop* top, SDL_Renderer* renderer, SDL_Texture* tex) {
  static std::vector<uint32_t> pixels;
  fill_pixels(top, &pixels);

  SDL_UpdateTexture(tex, nullptr, pixels.data(), kScreenW * sizeof(uint32_t));
  SDL_RenderClear(renderer);
  SDL_RenderCopy(renderer, tex, nullptr, nullptr);
  SDL_RenderPresent(renderer);
}

static void dump_bmp(Vtop* top, const std::string& path) {
  std::vector<uint32_t> pixels;
  fill_pixels(top, &pixels);

  std::ofstream out(path, std::ios::binary);
  if (!out) {
    std::perror(("Unable to write screenshot " + path).c_str());
    return;
  }

  const uint32_t data_size = kScreenW * kScreenH * 4;
  const uint32_t file_size = 14 + 40 + data_size;

  auto write_u16 = [&](uint16_t v) {
    out.put(static_cast<char>(v & 0xFF));
    out.put(static_cast<char>((v >> 8) & 0xFF));
  };
  auto write_u32 = [&](uint32_t v) {
    out.put(static_cast<char>(v & 0xFF));
    out.put(static_cast<char>((v >> 8) & 0xFF));
    out.put(static_cast<char>((v >> 16) & 0xFF));
    out.put(static_cast<char>((v >> 24) & 0xFF));
  };
  auto write_i32 = [&](int32_t v) { write_u32(static_cast<uint32_t>(v)); };

  // BITMAPFILEHEADER (14 bytes)
  out.put('B');
  out.put('M');
  write_u32(file_size);
  write_u16(0);
  write_u16(0);
  write_u32(14 + 40);

  // BITMAPINFOHEADER (40 bytes)
  write_u32(40);
  write_i32(kScreenW);
  write_i32(kScreenH);
  write_u16(1);
  write_u16(32);
  write_u32(0);
  write_u32(data_size);
  write_i32(2835);
  write_i32(2835);
  write_u32(0);
  write_u32(0);

  // Pixels are stored bottom-up for BMP.
  for (int y = kScreenH - 1; y >= 0; --y) {
    for (int x = 0; x < kScreenW; ++x) {
      uint32_t argb = pixels[y * kScreenW + x];
      uint8_t a = static_cast<uint8_t>((argb >> 24) & 0xFF);
      uint8_t r = static_cast<uint8_t>((argb >> 16) & 0xFF);
      uint8_t g = static_cast<uint8_t>((argb >> 8) & 0xFF);
      uint8_t b = static_cast<uint8_t>(argb & 0xFF);
      out.put(static_cast<char>(b));
      out.put(static_cast<char>(g));
      out.put(static_cast<char>(r));
      out.put(static_cast<char>(a));
    }
  }

  if (!out) {
    std::cerr << "Failed writing screenshot: " << path << "\n";
    return;
  }
  std::cout << "Wrote screenshot: " << path << "\n";
}

static bool poll_events(uint16_t* key_state) {
  SDL_Event e;
  while (SDL_PollEvent(&e)) {
    if (e.type == SDL_QUIT) return true;
    if (e.type == SDL_KEYDOWN && e.key.keysym.sym == SDLK_ESCAPE) return true;
    if (e.type == SDL_KEYDOWN || e.type == SDL_KEYUP) {
      int k = chip8_key_from_sdl(e.key.keysym.sym);
      if (k >= 0) {
        if (e.type == SDL_KEYDOWN) {
          *key_state |= static_cast<uint16_t>(1u << k);
        } else {
          *key_state &= static_cast<uint16_t>(~(1u << k));
        }
      }
    }
  }
  return false;
}

static int parse_hex_key(const std::string& line) {
  size_t start = line.find_first_not_of(" \t\r\n");
  if (start == std::string::npos) return -1;
  size_t end = line.find_last_not_of(" \t\r\n");
  std::string s = line.substr(start, end - start + 1);
  if (s.rfind("0x", 0) == 0 || s.rfind("0X", 0) == 0) s = s.substr(2);
  if (s.size() != 1) return -1;
  char c = s[0];
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return 10 + (c - 'a');
  if (c >= 'A' && c <= 'F') return 10 + (c - 'A');
  return -1;
}

static uint16_t held_key_mask_from_env() {
  const char* env = std::getenv("CHIP8_HELD_KEY");
  if (!env || env[0] == '\0') return 0;
  int k = parse_hex_key(env);
  if (k < 0) {
    std::cerr << "Invalid CHIP8_HELD_KEY='" << env << "' (expected single hex digit 0-F)\n";
    return 0;
  }
  return static_cast<uint16_t>(1u << k);
}

static uint64_t held_key_delay_from_env() {
  const char* env = std::getenv("CHIP8_HELD_KEY_DELAY");
  if (!env || env[0] == '\0') return 0;
  char* end = nullptr;
  uint64_t v = std::strtoull(env, &end, 10);
  if (end == env || *end != '\0') {
    std::cerr << "Invalid CHIP8_HELD_KEY_DELAY='" << env << "' (expected decimal integer)\n";
    return 0;
  }
  return v;
}

static uint64_t held_key_len_from_env() {
  const char* env = std::getenv("CHIP8_HELD_KEY_LEN");
  if (!env || env[0] == '\0') return 0;
  char* end = nullptr;
  uint64_t v = std::strtoull(env, &end, 10);
  if (end == env || *end != '\0') {
    std::cerr << "Invalid CHIP8_HELD_KEY_LEN='" << env << "' (expected decimal integer)\n";
    return 0;
  }
  return v;
}

static int prompt_key(uint8_t reg) {
  while (true) {
    std::cout << "Fx0A waiting (store into V" << std::hex << static_cast<int>(reg)
              << std::dec << "). Enter key [0-F] (or 'q' to quit): ";
    std::string line;
    if (!std::getline(std::cin, line)) return -1;
    if (line == "q" || line == "Q" || line == "quit") return -1;
    int k = parse_hex_key(line);
    if (k >= 0) return k;
    std::cout << "Invalid key. Expected a single hex digit 0-F.\n";
  }
}

static bool env_truthy(const char* name) {
  const char* env = std::getenv(name);
  if (!env || env[0] == '\0') return false;
  return std::strcmp(env, "0") != 0 && std::strcmp(env, "false") != 0 &&
         std::strcmp(env, "FALSE") != 0;
}

int main(int argc, char** argv) {
  Verilated::traceEverOn(false);

  SimOpts opts = parse_args(argc, argv);
  if (opts.frame_cycles == 0) opts.frame_cycles = 1;

  bool use_sdl = !env_truthy("CHIP8_HEADLESS");
  bool sdl_init = false;

  SDL_Window* win = nullptr;
  SDL_Renderer* renderer = nullptr;
  SDL_Texture* tex = nullptr;

  if (use_sdl) {
    if (SDL_Init(SDL_INIT_VIDEO) != 0) {
      std::cerr << "SDL_Init failed: " << SDL_GetError() << "\n";
      use_sdl = false;
    } else {
      sdl_init = true;
    }
  }

  if (use_sdl) {
    win = SDL_CreateWindow("Chip-8 SDL sim", SDL_WINDOWPOS_CENTERED,
                           SDL_WINDOWPOS_CENTERED, 1280, 720, SDL_WINDOW_RESIZABLE);
    if (!win) {
      std::cerr << "SDL_CreateWindow failed: " << SDL_GetError() << "\n";
      use_sdl = false;
    }
  }

  if (use_sdl) {
    renderer = SDL_CreateRenderer(win, -1, SDL_RENDERER_ACCELERATED | SDL_RENDERER_PRESENTVSYNC);
    if (!renderer) {
      renderer = SDL_CreateRenderer(win, -1, SDL_RENDERER_SOFTWARE);
    }
    if (!renderer) {
      std::cerr << "SDL_CreateRenderer failed: " << SDL_GetError() << "\n";
      use_sdl = false;
    } else {
      SDL_RenderSetLogicalSize(renderer, kScreenW, kScreenH);
      tex = SDL_CreateTexture(renderer, SDL_PIXELFORMAT_ARGB8888,
                              SDL_TEXTUREACCESS_STREAMING, kScreenW, kScreenH);
      if (!tex) {
        std::cerr << "SDL_CreateTexture failed: " << SDL_GetError() << "\n";
        use_sdl = false;
      }
    }
  }

  if (!use_sdl) {
    std::cout << "Running headless (no SDL window)\n";
  }

  Vtop top;
  top.clk = 0;
  top.reset = 1;
  top.key_state = 0;
  top.vblank = 0;
  // Let Verilator run all Verilog `initial` blocks (our RAM/font initialization
  // happens here) before we poke the ROM bytes into the internal RAM array.
  top.eval();
  load_rom(&top, opts.rom_path);

  // Reset for a few cycles.
  for (int i = 0; i < 4; ++i) tick(&top);
  top.reset = 0;

  bool quit = false;
  uint64_t batch = opts.cycles;
  uint16_t key_state = 0;
  uint16_t held_key_mask = held_key_mask_from_env();
  uint64_t held_key_delay = held_key_delay_from_env();
  uint64_t held_key_len = held_key_len_from_env();
  uint64_t cycle = 0;
  int held_key = -1;
  if (held_key_mask) {
    for (int i = 0; i < 16; ++i) {
      if (held_key_mask & (1u << i)) held_key = i;
    }
  }

  bool held_pulse_active = false;
  uint64_t held_pulse_remaining = 0;

  if (held_key_mask) {
    std::cout << "Auto key: 0x" << std::hex << held_key << std::dec;
    if (held_key_delay) std::cout << " (after " << held_key_delay << " cycles)";
    if (held_key_len) {
      std::cout << " (tap on SKP, " << held_key_len << " cycles)";
    } else {
      std::cout << " (held)";
    }
    std::cout << "\n";
  }

  while (!quit) {
    uint64_t cycles_to_vblank = 0;
    using clock = std::chrono::steady_clock;
    const auto vblank_period = std::chrono::duration_cast<clock::duration>(
        std::chrono::duration<double>(1.0 / 60.0));
    auto next_vblank = clock::now();

    for (uint64_t i = 0; i < batch && !quit; ++i) {
      if (use_sdl) {
        quit = poll_events(&key_state);
        if (quit) break;
      }

      bool do_vblank = (cycles_to_vblank == 0);
      if (do_vblank && use_sdl) {
        auto now = clock::now();
        if (now < next_vblank) std::this_thread::sleep_until(next_vblank);
        next_vblank += vblank_period;
        render(&top, renderer, tex);  // draw right before vblank
      }

      uint16_t held = 0;
      if (held_key_mask && cycle >= held_key_delay) {
        if (held_key_len == 0) {
          held = held_key_mask;
        } else if (held_pulse_active) {
          held = held_key_mask;
          if (held_pulse_remaining > 0) --held_pulse_remaining;
          if (held_pulse_remaining == 0) held_pulse_active = false;
        } else {
          // Tap mode: press the key for held_key_len cycles, starting the first time the core
          // checks for it via Ex9E (SKP). This avoids deadlocking on key-release routines.
          auto* r = top.rootp;
          uint8_t state = r->chip8_top__DOT__u_cpu__DOT__state;
          uint16_t instr = r->chip8_top__DOT__u_cpu__DOT__instr;
          if (state == 2 && (instr & 0xF0FF) == 0xE09E) {
            uint8_t x = static_cast<uint8_t>((instr >> 8) & 0x0F);
            uint8_t vx = r->chip8_top__DOT__u_cpu__DOT__V[x];
            if ((vx & 0x0F) == held_key) {
              held_pulse_active = true;
              held_pulse_remaining = held_key_len;
              held = held_key_mask;
              if (held_pulse_remaining > 0) --held_pulse_remaining;
              if (held_pulse_remaining == 0) held_pulse_active = false;
            }
          }
        }
      }
      uint16_t effective_keys = static_cast<uint16_t>(key_state | held);
      top.key_state = effective_keys;
      top.vblank = do_vblank ? 1 : 0;
      tick(&top);
      top.vblank = 0;
      ++cycle;
      cycles_to_vblank = do_vblank ? (opts.frame_cycles - 1) : (cycles_to_vblank - 1);

      if (top.key_wait && effective_keys == 0) {
        if (use_sdl) render(&top, renderer, tex);
        int k = held_key_mask ? held_key : prompt_key(static_cast<uint8_t>(top.key_wait_reg));
        if (k < 0) {
          quit = true;
          break;
        }
        top.key_state = static_cast<uint16_t>(held | (1u << k));
        tick(&top);
        ++cycle;
        top.key_state = effective_keys;
      }
    }

    if (use_sdl) render(&top, renderer, tex);
    if (opts.screenshot) dump_bmp(&top, opts.screenshot_path);

    {
      auto* r = top.rootp;
      uint32_t pc = r->chip8_top__DOT__u_cpu__DOT__PC;
      uint16_t instr = r->chip8_top__DOT__u_cpu__DOT__instr;
      std::cout << "PC=0x" << std::hex << pc << " instr=0x" << instr << std::dec << "\n";
    }

#ifdef WITH_SOC
    {
      auto* r = top.rootp;
      uint32_t mmio = r->chip8_top__DOT__soc_mmio_reg;
      std::cout << "SoC mmio_reg=0x" << std::hex << mmio << std::dec;
      if (mmio >= 32 && mmio < 127) {
        std::cout << " ('" << static_cast<char>(mmio) << "')";
      }
      std::cout << "\n";
    }
#endif

    if (quit) break;

    std::cout << "Ran " << batch << " cycles. Continue? [Enter=yes / n=no / number=cycles] ";
    std::string line;
    if (!std::getline(std::cin, line)) break;
    if (line.empty() || line == "y" || line == "Y") {
      // repeat same batch size
    } else if (line == "n" || line == "N" || line == "q") {
      break;
    } else {
      batch = std::strtoull(line.c_str(), nullptr, 10);
      if (batch == 0) break;
    }
  }

  if (tex) SDL_DestroyTexture(tex);
  if (renderer) SDL_DestroyRenderer(renderer);
  if (win) SDL_DestroyWindow(win);
  if (sdl_init) SDL_Quit();
  return 0;
}
