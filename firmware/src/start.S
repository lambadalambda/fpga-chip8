  .section .init
  .globl _start

_start:
  // Set up a stack (symbol provided by link.ld).
  la sp, _stack_top

  // Clear .bss.
  la a0, __bss_start
  la a1, __bss_end
1:
  bgeu a0, a1, 2f
  sw zero, 0(a0)
  addi a0, a0, 4
  j 1b
2:
  call main

  // main should not return; if it does, spin.
3:
  j 3b

