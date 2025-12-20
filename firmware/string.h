#ifndef FPGA_CHIP8_STRING_H_
#define FPGA_CHIP8_STRING_H_

// Minimal <string.h> subset for our freestanding firmware build.
//
// FatFs expects common libc routines like memcpy/memset/memcmp/strlen/strchr.
// We provide small implementations in `firmware/src/string.c` so we can keep the
// firmware `-nostdlib` (no full libc/newlib dependency).

typedef unsigned int size_t;

void* memcpy(void* dest, const void* src, size_t n);
void* memset(void* s, int c, size_t n);
int memcmp(const void* s1, const void* s2, size_t n);
size_t strlen(const char* s);
char* strchr(const char* s, int c);

#endif  // FPGA_CHIP8_STRING_H_
