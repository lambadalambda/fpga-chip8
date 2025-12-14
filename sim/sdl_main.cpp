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
  if (path.empty()) return true;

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

static bool poll_quit() {
  SDL_Event e;
  while (SDL_PollEvent(&e)) {
    if (e.type == SDL_QUIT) return true;
    if (e.type == SDL_KEYDOWN && e.key.keysym.sym == SDLK_ESCAPE) return true;
  }
  return false;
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
  load_rom(&top, opts.rom_path);

  // Reset for a few cycles.
  for (int i = 0; i < 4; ++i) tick(&top);
  top.reset = 0;

  bool quit = false;
  uint64_t batch = opts.cycles;

  while (!quit) {
    for (uint64_t i = 0; i < batch && !quit; ++i) {
      tick(&top);
      quit = poll_quit();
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
