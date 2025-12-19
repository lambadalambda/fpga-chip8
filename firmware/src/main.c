#include <stdint.h>

static inline void mmio_write(uint32_t addr, uint32_t value) {
  *(volatile uint32_t*)addr = value;
}

// Placeholder UART address for bring-up (to be implemented in hardware later).
static const uint32_t kUartTx = 0x60000000u;
static const uint32_t kOverlayPixel = 0x60000004u;
static const uint32_t kOverlayClear = 0x60000008u;

static inline void overlay_clear(void) { mmio_write(kOverlayClear, 1); }

static inline void overlay_set_pixel(uint8_t x, uint8_t y, uint8_t on) {
  // Pack {val,y,x} into one word:
  //   bits[5:0]   x (0..63)
  //   bits[10:6]  y (0..31)
  //   bit [11]    value (1=on, 0=off)
  uint32_t v = ((uint32_t)(x & 0x3F)) | ((uint32_t)(y & 0x1F) << 6) |
               ((uint32_t)(on ? 1u : 0u) << 11);
  mmio_write(kOverlayPixel, v);
}

static void overlay_draw_border(void) {
  overlay_clear();

  for (uint8_t x = 0; x < 64; ++x) {
    overlay_set_pixel(x, 0, 1);
    overlay_set_pixel(x, 31, 1);
  }
  for (uint8_t y = 0; y < 32; ++y) {
    overlay_set_pixel(0, y, 1);
    overlay_set_pixel(63, y, 1);
  }
}

int main(void) {
  // Tiny “alive” loop: repeatedly write a character to a future UART TX register.
  // (Harmless if UART isn't implemented yet.)
  overlay_draw_border();
  mmio_write(kUartTx, (uint32_t)'H');

  while (1) {
    for (volatile uint32_t i = 0; i < 50000; ++i) {
      // delay
    }
  }
}
