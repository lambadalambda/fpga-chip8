/* Minimal linker script for the future system-controller firmware.
 *
 * This is a placeholder memory map until we wire up the softcore.
 * We currently place ROM at 0x0000_0000 and RAM at 0x0001_0000.
 */

ENTRY(_start)

MEMORY
{
  ROM (rx)  : ORIGIN = 0x00000000, LENGTH = 64K
  RAM (rwx) : ORIGIN = 0x00010000, LENGTH = 64K
}

SECTIONS
{
  .text : {
    KEEP(*(.init))
    *(.text .text.*)
    *(.rodata .rodata.*)
  } > ROM

  .data : {
    *(.data .data.*)
  } > RAM AT > ROM

  .bss (NOLOAD) : {
    __bss_start = .;
    *(.bss .bss.*)
    *(COMMON)
    __bss_end = .;
  } > RAM

  . = ALIGN(16);
  _stack_top = ORIGIN(RAM) + LENGTH(RAM);
}

