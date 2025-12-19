#include <stdint.h>

static inline void mmio_write(uint32_t addr, uint32_t value) {
  *(volatile uint32_t*)addr = value;
}

// Placeholder UART address for bring-up (to be implemented in hardware later).
static const uint32_t kUartTx = 0x60000000u;

int main(void) {
  // Tiny “alive” loop: repeatedly write a character to a future UART TX register.
  // (Harmless if UART isn't implemented yet.)
  while (1) {
    mmio_write(kUartTx, (uint32_t)'H');
    for (volatile uint32_t i = 0; i < 50000; ++i) {
      // delay
    }
  }
}

