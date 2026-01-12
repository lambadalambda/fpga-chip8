# fpga-chip8

A learning-focused CHIP-8 / Super-CHIP core written in Verilog, with cocotb regression tests and a Tang Nano 20K HDMI target.

The core is intentionally “FPGA-friendly”: memory is synchronous, display operations are multi-cycle (to avoid huge unrolled loops), and the CPU is a small explicit FSM that waits on RAM/display latency.

## Repository layout

- `src/`: the CHIP-8 core
  - `chip8_top.v`: simple top-level (CPU + RAM + display) used by cocotb/Verilator
  - `cpu.v`: CHIP-8/SCHIP interpreter CPU (FSM + registers + timers)
  - `memory.v`: 4KB synchronous RAM, with fontsets preloaded at reset (`0x050` and `0x0A0`)
  - `display.v`: 64×32 + 128×64 framebuffer with multi-cycle clear/scroll/draw
- `test_it.py`: cocotb tests (opcode-focused regressions)
- `roms/`: sample CHIP-8 ROMs (loaded at `0x200`)
- `sim/`: Verilator C++ runners (including an SDL viewer)
- `nano20k/`: Tang Nano 20K HDMI top-levels + build scripts/constraints
- `soc/`, `picorv32/`, `firmware/`: optional PicoRV32 SoC variant (menu/UI, SD card, etc.)
- `docs/`: notes and reference material (see `docs/hardware/README.md`)

Generated/disposable outputs include `sim_build_cocotb/`, `sim_sdl_build/`, `obj_dir/`, and `results.xml`.

## Basic architecture

At a high level:

```
                key_state[15:0]    vblank (60Hz pulse)
                       |                 |
                       v                 v
  +---------------------------------------------------+
  |                       cpu.v                       |
  |  - V0..VF, I, PC, SP, stack                       |
  |  - DT/ST timers (tick on vblank)                  |
  |  - fetch/decode/execute FSM w/ explicit wait      |
  +------------------+-------------------+------------+
                     |                   |
             mem_*   |                   | disp_*
                     v                   v
            +----------------+   +---------------------+
            |   memory.v     |   |     display.v       |
            | 4KB sync RAM   |   | lores 64x32         |
            | + fontsets     |   | hires 128x64 (SCHIP)|
            +----------------+   | busy + collision    |
                                 +---------------------+
```

Key implementation details:

- **Synchronous RAM** (`src/memory.v`): reads are registered (`dout <= ram[addr]` on the clock edge). The CPU therefore does fetch/data reads as “address → wait → latch/use”.
- **Multi-cycle display ops** (`src/display.v`): clear/scroll update one row per clock while `busy=1`, and drawing a sprite byte is also spread over multiple cycles to keep per-cycle logic small.
- **`vblank` as the 60Hz timebase** (`src/cpu.v`): in FPGA builds this comes from the video generator; in tests you can pulse it to advance timers.

### Memory map (common conventions)

- Total memory: **4096 bytes** (`0x000..0xFFF`)
- Fonts:
  - Small 4×5 font at **`0x050`** (used by `Fx29`)
  - Super-CHIP “big” 8×10 font at **`0x0A0`** (used by `Fx30`)
- Programs load/execute starting at **`0x200`** (CPU resets `PC=0x200`)

## Getting it running: cocotb tests (recommended)

Prereqs:

- Python 3
- `cocotb` (provides `cocotb-config`)
- A simulator: Verilator (default) or Icarus (`SIM=icarus`)

Typical setup:

```sh
python3 -m venv .venv
source .venv/bin/activate
pip install cocotb
```

Run the regression:

```sh
make              # same as: SIM=verilator make
SIM=icarus make   # alternate simulator
```

Notes:
- The top-level under test is `src/chip8_top.v` (`COCOTB_TOPLEVEL=chip8_top`).
- Tests preload opcodes directly into RAM at `0x200` and then tick the clock (see helpers in `test_it.py`).
- `make clean` removes simulator build products (`sim_build_cocotb/`, `results.xml`, etc.).

## Development workflow (one opcode at a time)

A simple loop that keeps changes small and easy to verify:

1. Implement/adjust an opcode in `src/cpu.v` (decode happens in the `case (op)` block).
2. Add a focused cocotb test in `test_it.py` (use `write_opcode(...)` + `reset_and_start(...)`).
3. Run `make` and iterate until the new test is stable.

## Interactive sim (Verilator + SDL) (optional)

There is an interactive viewer that renders the framebuffer in an SDL window and can load a ROM.

Prereqs:
- Verilator
- SDL2 development files (`sdl2-config` should exist)
- For the default `make sim` flow: a RISC-V toolchain **or** Docker (to build the SoC firmware image)

Build and run:

```sh
make sim ROM=roms/1-chip8-logo.ch8 SDL_CYCLES=200000
```

CHIP-8 keypad mapping (common layout):

```
1 2 3 4   ->  1 2 3 C
Q W E R   ->  4 5 6 D
A S D F   ->  7 8 9 E
Z X C V   ->  A 0 B F
```

## Tang Nano 20K HDMI builds (optional)

These targets build a `.fs` bitstream for the Sipeed Tang Nano 20K.

Gowin IDE flow (uses `gw_sh`):

```sh
make nano20k NANO20K_ROM=roms/heart_monitor.ch8
```

Outputs:
- `build/nano20k/chip8_nano20k.fs`

SoC variant:

```sh
make nano20k_soc
```

Outputs:
- `build/nano20k_soc/chip8_nano20k_soc.fs`

Open-source toolchain (Apicula/Yosys/nextpnr-himbaechel) flow:

```sh
make nano20k_apicula NANO20K_ROM=roms/heart_monitor.ch8
```

See also:
- Hardware notes: `docs/hardware/README.md`
- Bring-up/debugging notes: `devlog.md`
