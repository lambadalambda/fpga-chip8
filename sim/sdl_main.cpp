// Simple SDL viewer for the Chip-8 core using a Verilator build of chip8_top.
// Run via: SDL=1 make sim [SDL_CYCLES=2000 ROM=roms/<file>]
// Default runs 2000 cycles, shows the display, then prompts to continue.

#include <SDL.h>
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <string>
#include <vector>

#include "Vtop.h"
#include "Vtop___024root.h"
#include "verilated.h"

static constexpr int kWidth = 64;
static constexpr int kHeight = 32;
static constexpr uint32_t kOnColor = 0xFFFFFFFF;   // ARGB white
static constexpr uint32_t kOffColor = 0x000000FF;  // ARGB black

struct SimOpts {
  std::string rom_path;
  uint64_t cycles = 2000;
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

static SimOpts parse_args(int argc, char** argv) {
  SimOpts opts;
  if (argc >= 2) {
    std::string first(argv[1]);
    if (is_number(first)) {
      opts.cycles = std::strtoull(first.c_str(), nullptr, 10);
    } else {
      opts.rom_path = first;
    }
  }
  if (argc >= 3) {
    opts.cycles = std::strtoull(argv[2], nullptr, 10);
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

static void render(Vtop* top, SDL_Renderer* renderer, SDL_Texture* tex) {
  auto* r = top->rootp;
  uint32_t pixels[kWidth * kHeight];
  for (int y = 0; y < kHeight; ++y) {
    uint64_t row = r->chip8_top__DOT__u_display__DOT__rows[y];
    for (int x = 0; x < kWidth; ++x) {
      bool on = (row >> (63 - x)) & 1ULL;
      pixels[y * kWidth + x] = on ? kOnColor : kOffColor;
    }
  }

  SDL_UpdateTexture(tex, nullptr, pixels, kWidth * sizeof(uint32_t));
  SDL_RenderClear(renderer);
  SDL_RenderCopy(renderer, tex, nullptr, nullptr);
  SDL_RenderPresent(renderer);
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

int main(int argc, char** argv) {
  Verilated::traceEverOn(false);

  SimOpts opts = parse_args(argc, argv);

  if (SDL_Init(SDL_INIT_VIDEO) != 0) {
    std::cerr << "SDL_Init failed: " << SDL_GetError() << "\n";
    return 1;
  }

  SDL_Window* win =
      SDL_CreateWindow("Chip-8 SDL sim", SDL_WINDOWPOS_CENTERED,
                       SDL_WINDOWPOS_CENTERED, 640, 320, SDL_WINDOW_RESIZABLE);
  if (!win) {
    std::cerr << "SDL_CreateWindow failed: " << SDL_GetError() << "\n";
    return 1;
  }

  SDL_Renderer* renderer =
      SDL_CreateRenderer(win, -1, SDL_RENDERER_ACCELERATED | SDL_RENDERER_PRESENTVSYNC);
  if (!renderer) {
    std::cerr << "SDL_CreateRenderer failed: " << SDL_GetError() << "\n";
    return 1;
  }
  SDL_RenderSetLogicalSize(renderer, kWidth, kHeight);

  SDL_Texture* tex = SDL_CreateTexture(renderer, SDL_PIXELFORMAT_ARGB8888,
                                       SDL_TEXTUREACCESS_STREAMING, kWidth, kHeight);
  if (!tex) {
    std::cerr << "SDL_CreateTexture failed: " << SDL_GetError() << "\n";
    return 1;
  }

  Vtop top;
  top.clk = 0;
  top.reset = 1;
  top.key_state = 0;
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

  if (held_key_mask) {
    int key = -1;
    for (int i = 0; i < 16; ++i) {
      if (held_key_mask & (1u << i)) key = i;
    }
    std::cout << "Auto key: 0x" << std::hex << key << std::dec;
    if (held_key_delay) std::cout << " (starts after " << held_key_delay << " cycles)";
    if (held_key_len) {
      std::cout << " (duration " << held_key_len << " cycles)";
    } else {
      std::cout << " (held)";
    }
    std::cout << "\n";
  }

  while (!quit) {
    for (uint64_t i = 0; i < batch && !quit; ++i) {
      quit = poll_events(&key_state);
      if (quit) break;

      uint16_t held = 0;
      if (held_key_mask && cycle >= held_key_delay) {
        if (held_key_len == 0 || cycle < held_key_delay + held_key_len) {
          held = held_key_mask;
        }
      }
      uint16_t effective_keys = static_cast<uint16_t>(key_state | held);
      top.key_state = effective_keys;
      tick(&top);
      ++cycle;

      if (top.key_wait && effective_keys == 0) {
        render(&top, renderer, tex);
        int k = prompt_key(static_cast<uint8_t>(top.key_wait_reg));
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

    render(&top, renderer, tex);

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

  SDL_DestroyTexture(tex);
  SDL_DestroyRenderer(renderer);
  SDL_DestroyWindow(win);
  SDL_Quit();
  return 0;
}
