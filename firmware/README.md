# Firmware (System Controller)

This directory will hold the future “system controller” firmware (menu, SD card + FAT browsing, input handling, ROM loading).

For now, it contains a tiny bare-metal RISC-V program plus build plumbing so we can iterate without requiring everyone to install a cross-toolchain locally.

## Build (Docker)

This uses a Debian-based image with `riscv64-unknown-elf-gcc` (which can target RV32 as well).

```sh
make docker
```

Outputs:
- `firmware/build/chip8_menu.elf`
- `firmware/build/chip8_menu.bin`

## Build (local toolchain)

If you *do* have a toolchain installed:

```sh
make
```

Toolchain expected on PATH:
- `riscv64-unknown-elf-gcc`
- `riscv64-unknown-elf-objcopy`

