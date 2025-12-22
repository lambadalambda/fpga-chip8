# Dev log: Tang Nano 20K HDMI display bring-up

## Symptom

When running CHIP-8 ROMs on the Tang Nano 20K HDMI build (e.g. `roms/1-chip8-logo.ch8` and
`roms/heart_monitor.ch8`), HDMI output was stable and timed correctly (heartbeat “speed” looked right),
but the picture was *garbled*:

- The image looked like it was **split/duplicated** (the “right half” content appearing again).
- Some parts of the duplicated region had extra corruption/noise.
- Changing CHIP‑8 scaling (16× → 1×) and offsets changed *where* the image appeared, but did **not**
  remove the “doubling” artifact.

This strongly suggested the CPU was executing and drawing, but the **HDMI side was reading the
framebuffer incorrectly**.

## What we expected

CHIP‑8 stores the screen as 64×32 monochrome pixels.

In this project:

- `src/display.v` stores the framebuffer as `rows[0..31]`, each row being a 64‑bit word.
- The HDMI top (`nano20k/src/chip8_hdmi_top.v`) computes `(chip_x, chip_y)` from 720p `(active_x, active_y)`
  and asks the display module for the pixel at that location.

The core already gates `DXYN` (sprite drawing) to the `vblank` signal, so even without double-buffering,
we should not see “tearing” during active video: drawing starts at vsync and finishes well before the
active region.

## The likely root cause

The framebuffer read path originally used a **variable bit-select** of a 64‑bit vector:

- Conceptually: `read_pixel = rows[read_y][63 - read_x]`.

This is perfectly legal Verilog, and simulators (Verilator, etc.) handle it as expected.

However, on this target the Gowin synthesis/inference appears to mis-handle that construct for a
wide vector, effectively treating the bit index as *narrower* than it should be (e.g. dropping the MSB
and indexing modulo 32).

That exactly matches the observed artifact:

- If the index becomes `read_x[4:0]` instead of `read_x[5:0]`, then bits 0–31 repeat for bits 32–63,
  which looks like **a duplicated half-row**.

We also saw multiple “expression truncated” warnings during synthesis in earlier iterations, which
reinforced the suspicion that **width truncation** was happening somewhere in the read datapath.

## What we changed (the fix)

### 1) Make the framebuffer read synthesizable in a “boring” way

In `src/display.v`, the HDMI read path was rewritten to avoid a variable bit-select.

Instead, `read_pixel` is computed with a `case(read_x)` that selects a **constant** bit index of the row
for every possible `read_x` value (0–63). This forces synthesis to build the expected mux structure and
avoids the buggy/narrowed variable-index path.

This change fixed the garbling/doubling immediately on hardware.

### 2) Keep scaling deterministic

In `nano20k/src/chip8_hdmi_top.v`, the CHIP‑8 upscaling uses bit slices rather than shifts on potentially
truncated intermediates:

- 16× scale is implemented by taking `chip_x_off[9:4]` and `chip_y_off[8:4]`.

This keeps the mapping stable and avoids accidental narrowing.

## Notes / things we tried that *didn’t* fix it

- Switching from 16× scaling to 1× scaling (64×32 centered) changed the on-screen size/location but the
  duplication remained.
- Considering “off by one” due to synchronous `read_pixel`: while that can cause a *1‑pixel shift* if you
  don’t pipeline `DE/HS/VS` to match, it does **not** explain a stable “half-row repeats” artifact. The
  fixed version works without requiring a one-cycle address/data pipeline.
- Double-buffering could reduce tearing, but the issue here wasn’t tearing; it was a deterministic
  aliasing error in how pixels were being read.

## Files touched

- `src/display.v`: replace variable bit-select framebuffer read with a `case(read_x)` constant select.
- `nano20k/src/chip8_hdmi_top.v`: restore 16× scaling and keep coordinate math explicit.

## Verification

- `make test` (cocotb regression) still passes.
- Hardware check: `roms/1-chip8-logo.ch8` and `roms/heart_monitor.ch8` render correctly via HDMI on the
  Tang Nano 20K after the change.

---

## Open-source (Apicula) bitstream build for Tang Nano 20K

## Symptom

I wanted to build a `.fs` bitstream for the Tang Nano 20K using the open toolchain:

- `yosys` + `synth_gowin`
- `nextpnr-himbaechel-gowin` (via `yowasp-nextpnr-himbaechel-gowin`)
- `gowin_pack` (Apicula)

Initial attempts failed during place-and-route, even though Yosys synthesis succeeded.

## What we expected

Running `make nano20k_apicula` should:

1. Generate a ROM-initialized `chip8_memory` Verilog module for the chosen CHIP‑8 ROM.
2. Synthesize `chip8_hdmi_top` to a Gowin JSON netlist.
3. Place-and-route with pin constraints for the Nano 20K.
4. Pack to `build/nano20k_apicula/chip8_nano20k.fs`.

## The likely root causes

There were a few separate issues:

1. **Encrypted DVI IP**
   - `hdmi_example/src/dvi_tx/dvi_tx.v` is protected with `` `pragma protect `` (encrypted).
   - Yosys can’t parse this format, so the open toolchain cannot use it.

2. **SDC incompatibilities**
   - The `nano_20k_video.sdc` file is written for Gowin’s tools and contains `//` comments and
     `create_clock -waveform ...`.
   - The generic SDC parser in nextpnr does not accept those constructs.

3. **Pin constraints didn’t cover TMDS _n pins**
   - The Gowin `.cst` in `hdmi_example/src/hdmi.cst` assigns LVDS pairs with `IO_LOC "sig_p" p,n;`.
   - nextpnr treats `O_tmds_*_n` as separate top-level ports and requires them to be constrained
     explicitly, so the `_n` outputs were reported as unconstrained.

## What we changed

### 1) Use an unencrypted DVI netlist for the Apicula flow

For the very first open-toolchain attempt, the build used:

- `hdmi_example/src/dvi_tx/dvi_tx.vo` (post-PnR simulation model, but plain Verilog)

This avoids the encrypted `dvi_tx.v` while keeping the same top-level `DVI_TX_Top` interface.

**Update:** this was later replaced by a fully open TMDS transmitter (`dvi_tx_open` + `tmds_channel`)
because the `.vo` path produced a valid 720p mode but still wasn’t a great foundation for real video.
See the next section.

### 2) Add a nextpnr-friendly constraints file

Added `nano20k/hdmi_nextpnr.cst` with explicit pin assignments for:

- `O_tmds_clk_p` and `O_tmds_clk_n`
- `O_tmds_data_p[2:0]` and `O_tmds_data_n[2:0]`

plus `I_clk/I_rst/I_key`, `running`, and the LEDs.

### 3) Skip SDC by default in the Apicula flow

The Apicula makefile does not pass an SDC file unless `SDC=...` is provided, because the Gowin-provided
SDC isn’t compatible with nextpnr’s parser.

## Verification

- `make nano20k_apicula` produces `build/nano20k_apicula/chip8_nano20k.fs` without errors.

---

## Replace encrypted DVI_TX IP with an open TMDS transmitter

## Symptom

With the open Apicula flow, the board would produce a **valid 720p signal** (the monitor locked),
but the screen stayed **solid black**.

This is different from “no signal”: it means the TMDS clock and sync/control periods are at least
good enough for the display to recognize the mode.

## The trap: “unencrypted” doesn’t mean “synthesizable”

The Gowin HDMI example uses the vendor `DVI_TX_Top` IP. In this repo, that IP exists as:

- `hdmi_example/src/dvi_tx/dvi_tx.v` — encrypted with `` `pragma protect `` (Yosys cannot parse it).
- `hdmi_example/src/dvi_tx/dvi_tx.vo` — a **post-PnR simulation model** (plain Verilog).

For the first Apicula attempt, we fed Yosys the `.vo` file so the design would build.

That “works” in the sense that it compiles, but it is not a great foundation:

- A `.vo` is a *structural simulation netlist*, not the original RTL.
- It can contain vendor-specific modeling assumptions and a structure that synthesis tools don’t
  necessarily optimize/retime the way the original implementation expects.
- So you can end up with “partial success” (sync works) but broken video data.

## Fix: use an open TMDS encoder + serializer

Instead of trying to reuse the vendor DVI IP, we switched to the same style the Apicula DVI example
uses:

- `nano20k/src/tmds_channel.v`: open TMDS encoder (control + video periods)
- `nano20k/src/dvi_tx_open.v`: three encoders (B/G/R), three `OSER10` serializers, and a `TLVDS_OBUF`

---

## SoC UI tilemap RAM: fix Gowin FF overflow by using BRAM primitives

## Symptom

When building the SoC HDMI top (`chip8_soc_hdmi_top`) with Gowin (`make nano20k_soc`), synthesis failed
with an FF/DFF resource overflow. The error looked like:

- The UI tilemap (`ui_cells`) being inferred as **flip-flops** (DFF) instead of block RAM.
- Total DFF usage exceeding the device limit (Tang Nano 20K has ~15k DFF available).

The SoC UI tilemap was intended to be:

- 80×45 = 3600 cells
- each cell is 16 bits: `{attr[7:0], ch[7:0]}`

Even though 3600×16 = 57,600 bits is not huge, an FF-based implementation costs one DFF per bit, which
would be ~57k DFF by itself — far beyond the FPGA’s FF budget.

## What we expected

The tilemap should live in **block RAM** (BSRAM) so the UI can exist “for free” in terms of DFF usage:

- The video side needs a **read port**.
- Firmware needs a **write port** (MMIO tile writes).
- A tiny “clear engine” also writes one cell per cycle after reset.

This is a classic “dual port RAM” problem: 1 write port + 1 read port.

## Why RAM inference didn’t work here

The first version stored the tilemap as a plain Verilog array:

- `reg [15:0] ui_cells [0:4095]`

and tried to hint inference with attributes like `(* ram_style = "block" *)`.

Even though this works in many toolchains, **GowinSynthesis still inferred the array as DFFs** for this
design. The end result was a hard DFF limit error.

## The fix

### 1) Split out the tilemap into a dedicated RAM module

We created `soc/ui_tile_ram.v` and moved all tilemap storage into it.

This has two implementations:

- **Verilator (`ifdef VERILATOR`)**: a normal `reg [15:0] ui_cells [0:4095]` so the SDL sim can still
  “peek” tile contents for debugging.
- **Synthesis (else)**: explicit instantiation of Gowin **DPB** block RAM primitives.

### 2) Force BSRAM usage by instantiating DPB (4× banks of 1024×16)

The DPB primitive conveniently supports 16‑bit wide dual-port RAM. We implement the full 4096‑deep
tilemap as four banks:

- bank select: `addr[11:10]`
- index within bank: `addr[9:0]`

Port usage:

- Port A: write (selected bank only)
- Port B: read (always enabled)

The module provides a **one-cycle synchronous** read (`read_data` registers one cycle after `read_addr`)
so it matches the existing “one-cycle latency” HDMI overlay pipeline.

### 3) SoC wiring changes

`soc/picorv32_soc.v` now:

- drives the RAM module via a small write interface (`ui_ram_write_*`)
- arbitrates between:
  - CPU MMIO tile writes (priority)
  - the background clear engine (one cell per cycle)

### 4) Align firmware link map with the SoC memory

The SoC’s `memory[]` is now **64 KiB** (`MEM_WORDS = 16384`), which fits comfortably in Gowin BSRAM.

The firmware linker script was updated so everything links into that one RAM region:

- ROM/RAM split removed for now
- avoids needing a `.data` copy routine at startup

## Verification

- `make test` still passes.
- `make nano20k_soc` completes and produces `build/nano20k_soc/chip8_nano20k_soc.fs`.

  array for the clock + 3 data lanes.

The Nano 20K top now instantiates `dvi_tx_open` directly, fed by:

- the existing 720p timing (`testpattern` → `tp_*`),
- our CHIP‑8-generated RGB (`vid_r/g/b`),
- and the existing PLL clocks (`pix_clk` and `serial_clk`).

This eliminates both the encrypted IP and the `.vo` workaround.

## Verification

- `make nano20k_apicula` produces an `.fs` bitstream.

---

## CHIP-8 core didn’t start on hardware (synchronous reset + PLL clock start)

## Symptom

After the Apicula bitstream started producing a stable 720p signal, I added debug overlays to the HDMI
output so we could tell what was happening:

- Green border around the screen: “TMDS pipeline is alive, pixels are making it to the monitor.”
- Red border around the CHIP‑8 region: “active_x/active_y mapping is sane.”
- Small status squares: “did we ever clear/draw, and did the CPU ever fetch specific ROM bytes?”

On hardware, the borders showed up reliably, but CHIP‑8 content stayed blank. The status squares were
very telling:

- Only the `0x200` ROM byte square ever filled.
- The `0x201` square never filled.
- The “saw clear” / “saw draw” squares never filled.

So: the HDMI path worked, but the **CPU looked stuck** (or not running at all).

This also explains why earlier attempts looked like “just a black screen”: our video generator draws
black unless the CPU actually renders something, so “valid HDMI mode but black pixels” is ambiguous
without a known-good overlay or test pattern.

## What we expected

All our ROMs start at `0x200` and the first instruction is usually `00E0` (clear):

- Fetch should read `mem[0x200]` then `mem[0x201]`.
- The CPU should assert `disp_clear` very early.
- Later, `DXYN` should assert `disp_draw_we` as sprites are drawn.

So, even if the ROM is wrong, we should at least see both `0x200` and `0x201` observed on the memory
bus, and we should see “saw clear”.

## The root cause

The key detail: **the CPU reset is synchronous**.

In `src/cpu.v`, reset is only sampled in the `always @(posedge clk)` block. That means “reset was high
at some time” doesn’t matter unless it was high **on an actual clock edge**.

On the Nano 20K HDMI design:

- `pix_clk` comes from a PLL + clock divider.
- `hdmi4_rst_n = I_rst_n & pll_lock`.
- Before `pll_lock` is true, the divider is held in reset and `pix_clk` isn’t running yet.

So with the original wiring:

- We drove `.reset(~hdmi4_rst_n)` into the CPU.
- `hdmi4_rst_n` deasserted as soon as the PLL locked.
- But at that point, the CPU may have **missed seeing reset asserted on a clock edge**, because
  `pix_clk` was not yet producing usable edges while reset was high.

Result: the CPU can power up in a random state (PC/state machine/ram_wait/etc.), and in our case it
looked like it never progressed through the normal fetch/decode path (hence “only 0x200 observed” and
never clearing/drawing).

This is a classic FPGA bring-up mismatch:

- In simulation, the clock starts at time 0 and reset is applied deterministically → it always boots.
- On hardware, clocks can start late (PLL lock), while logic still has indeterminate power-up state →
  a *synchronous* reset must be held until after the clock is running.

## What we changed (the fix)

In `nano20k/src/chip8_hdmi_top.v` I added a tiny reset-stretcher:

- An 8-bit counter loaded when `hdmi4_rst_n` is released.
- While the counter is non-zero, `cpu_reset` stays high.
- After ~64 `pix_clk` cycles, `cpu_reset` deasserts and the CPU begins executing.

This guarantees the CPU sees reset asserted on real `pix_clk` edges and always starts from the known
state (`PC=0x200`, `state=S_FETCH_HI`, `ram_wait=1`, etc.).

## Related build-system fix: ROM selection wasn’t reliably rebuilding

While debugging, we also tripped over a Makefile “gotcha”:

- Changing `ROM=...` / `NANO20K_ROM=...` doesn’t necessarily update the generated
  `chip8_memory_rom.v`, because `make` only tracks timestamps and the generator command itself
  didn’t encode the ROM path in the target filename.

That can make the on-screen ROM sniffer look “wrong” (because you think you built one ROM but you’re
actually still running another).

Fix:

- Added a `rom_path.stamp` file (containing the selected ROM path).
- Made `chip8_memory_rom.v` depend on that stamp in both the Gowin build (`make nano20k`) and the
  Apicula build (`make nano20k_apicula`).

Now switching ROMs forces regeneration deterministically.

## Verification

- Hardware: heartbeat ROM renders correctly; all 6 debug squares light up (clear/draw + observed ROM
  bytes), confirming the CPU is executing and the bus is active.
- Regression: `make test` still passes.

## 2025-12-19: PicoRV32 submodule + Nano20K SoC build scaffold

## Goal / context

To eventually support:

- browsing ROMs from the on-board microSD (FAT)
- selecting a ROM with buttons and showing a menu over HDMI
- loading the selected ROM into the CHIP-8 core’s memory

…we’ll need a “helper CPU” that can run firmware. The plan is to use **PicoRV32** as an internal
softcore (no external MCU), starting in **SPI mode** on the SD pins.

This entry is about the first “scaffolding” step: get PicoRV32 into the repo, buildable for Nano20K,
without affecting the existing cocotb flow.

## What changed

- Added a `picorv32/` git submodule.
- Added `soc/picorv32_soc.v`: a minimal wrapper that instantiates PicoRV32 and provides:
  - on-chip RAM (also used as ROM via an `initial` preload)
  - one MMIO register at `0x6000_0000` (`mmio_reg`)
- Added a new Nano20K top module `nano20k/src/chip8_soc_hdmi_top.v` that:
  - is basically the existing `chip8_hdmi_top`, plus the SoC instance
  - ORs `mmio_reg[4:0]` into the LEDs so we can see the RISC‑V side “doing something”
- Added build targets:
  - `make nano20k_soc` (Gowin `gw_sh` TCL build via `nano20k/build_soc.tcl`)
  - `make nano20k_soc_apicula` (open flow via `nano20k/Makefile.apicula` with `TOP=chip8_soc_hdmi_top`)

## Likely gotchas / why this is structured this way

- The SoC files are **not** added to the cocotb `VERILOG_SOURCES` list. That keeps simulation/testing
  focused on the CHIP‑8 core until we deliberately start testing the SoC side.
- The SoC has a separate reset stretcher (same reasoning as the CHIP‑8 CPU reset stretcher: the pixel
  clock comes up after PLL lock).

## Verification

- `make test` passes (no changes to the CHIP‑8 RTL under `src/`).
- Apicula build: synthesis starts and runs, but full route can be very slow with the extra SoC logic.
- Gowin build: `gw_sh` crashed in this environment with a macOS Pasteboard-related error; this looks
  like an execution-environment issue rather than a Tcl/project issue.

## UI Tilemap: FF Inference vs Block RAM (Gowin)

## Symptom

While building `make nano20k_soc`, GowinSynthesis failed with something like:

- `ERROR (IF0008): The number(65536) of DFF used to infer "ui_cells" exceeds the resource limit(15750)`

In other words: the UI tilemap RAM (`ui_cells`) was being implemented as **flip-flops** instead of
block RAM, and it was far too large for the device’s FF budget.

## Expected behavior

The UI tilemap is only ~3600 cells × 16 bits ≈ 57.6 kbits, so it should fit comfortably in the
Nano20K’s block RAMs. It should **not** consume tens of thousands of DFFs.

## Likely root cause

Synthesis will only infer block RAM when it recognizes a RAM-friendly access pattern.

Our first UI tilemap implementation accidentally nudged the tool toward a “register array” inference:

- The array depth (3600) effectively rounds up to the next power of two (4096), hence the 4096×16 =
  65536-bit DFF count in the error.
- The SoC also supported CPU reads and per-byte updates (two separate byte-lane writes), which can
  prevent “simple dual-port RAM” inference in some synthesis tools.

## Fix

Changes were made in `soc/picorv32_soc.v`:

- Use a **power-of-two backing store** for the tilemap (`UI_DEPTH = 4096`).
- Add an explicit BRAM hint: `(* ram_style = "block" *)` on `ui_cells`.
- Make tile writes a **single 16-bit write** (`ui_cells[idx] <= mem_wdata[15:0]`) instead of two
  byte-lane writes.
- Stop exposing CPU readback of `ui_cells` via MMIO (tile reads now return 0), so the tilemap looks
  like a clean “video read port + CPU write port” RAM to the synthesizer.
- Keep a strict single-writer behavior (ignore tile writes while the clear engine is active) so the
  write port stays simple.

## Verification

- `make test` still passes.
- `make sim` / Verilator build still works (simulation still sees `ui_cells` for SDL rendering).
- `make nano20k_soc` should no longer fail with `IF0008` and should infer the tilemap using block RAM
  instead of DFFs.

## Display: Why the FPGA “ran out of LUTs” (and why it wasn’t firmware)

## Symptom

Building the Tang Nano 20K SoC bitstream with Gowin (`make nano20k_soc`) started failing in
GowinSynthesis with:

- `ERROR (RP0006) : The number(28x,xxx LUTs ...) exceeds the resource limit(20736)`

This looked at first like “we embedded too much firmware into the FPGA” (a reasonable suspicion),
because the firmware image *is* included into the design as a RAM init file.

## What I expected

The design should be well under ~20k LUTs. CHIP‑8 itself is small, PicoRV32 is moderate, and the
big storage blocks (CHIP‑8 RAM, SoC RAM, UI tilemap) should map to block RAM.

## What was actually happening

The culprit was the **CHIP‑8 display RTL**, not the firmware image.

I made a tiny “display-only” synthesis harness that instantiates just `chip8_display` and exposes
its inputs as top-level ports so synthesis can’t optimize anything away. That harness *by itself*
hit the same LUT explosion.

## Likely root cause

In the original `src/display.v`, screen clear and Super‑CHIP scroll were written in a very
software-like style:

- `for` loops iterating over **all rows** (32 or 64) inside a single clocked `always @(posedge clk)`
- variable shifts (scroll by N) and “move rows down by N” written as whole-frame operations

In synthesis, those loops are *not* “run over time” — they are **unrolled into parallel hardware**
that must complete in one clock tick.

The worst offender was Super‑CHIP scrolling (especially scroll-down by N): it effectively needs to
select among many source rows per destination row, and that can become a huge mux network if you try
to do it for the whole framebuffer in one cycle.

## Fix

The fix was to make the display operations FPGA‑friendly:

- `chip8_display` now performs **clear + scroll as multi-cycle operations**:
  - it updates **one row per cycle**
  - it exposes a `busy` signal while the operation is in progress
- The CPU now treats `CLS` and the scroll opcodes as multi-cycle:
  - it stalls instruction fetch until it sees `disp_busy` asserted and then deasserted
  - this “seen busy at least once” detail matters because `disp_clear`/`disp_scroll_we` are
    registered outputs, so the display asserts `busy` one cycle later
- Cocotb tests were updated to:
  - wait for the post-reset clear to finish in `reset_and_start`
  - avoid “tick N cycles” tests that ran before the reset clear finished (switched to `run_until_pc`)

## Verification

- `make test` passes (Verilator + cocotb).
- `make nano20k_soc` succeeds again and generates a bitstream.
- The display-only synthesis harness dropped from ~280k LUTs to ~2.6k LUTs.

---

## Timing closure: why “it works in sim” but the FPGA shows only a border

## Symptom

At one point the Tang Nano 20K HDMI build would only show a basic border / “some signal”, but:

- the menu overlay wouldn’t appear, and/or
- CHIP‑8 ROMs wouldn’t run (stuck at the “pick platform” screen, no progress), and
- LEDs would still blink / react (so *something* was alive).

In simulation everything looked fine.

This kind of symptom is extremely common when moving from simulation to real FPGA hardware:

- **Simulation** assumes wires settle instantly and ignores real routing delays.
- **Hardware** has real delays, and if a path is too slow, flip‑flops can sample the *wrong* value.
  That can produce behavior that looks like “random corruption” or “it’s stuck”.

## What we expected

The `nano20k_soc` build runs a 720p60 HDMI/DVI output:

- pixel clock (`tmds_clk` in timing reports) ≈ 74.25 MHz → period ≈ 13.468 ns
- the CHIP‑8 core, display module, and PicoRV32 SoC were all running on that same clock

That means **every register→logic→register path** in those modules must fit inside ~13.5 ns.

## How we diagnosed it

The key is the *timing report*, not the RTL.

After building (`make nano20k_soc`), Gowin writes a report here:

- `build/nano20k_soc/impl/pnr/chip8_nano20k_soc_tr_content.html`

The two numbers to look for:

- **TNS** (Total Negative Slack): total amount of “lateness” across all failing endpoints.
- **WNS** (Worst Negative Slack): the single worst slack value (how far over the limit the worst path is).

If either is negative on the 74.25 MHz clock, you should treat the hardware behavior as *undefined*.

## The likely root cause

The design had accumulated several long combinational paths in the 74.25 MHz domain:

1. **HDMI pixel datapath too wide/too deep**
   - `(active_x, active_y)` → UI address math → UI tile RAM → font ROM → RGB mux → DVI input regs
   - `(active_x, active_y)` → CHIP‑8 coordinate mapping → framebuffer read → RGB mux → DVI input regs

2. **Display operations updating wide registers**
   - even after making clear/scroll multi‑cycle, the framebuffer is still wide (64‑bit / 128‑bit rows)
   - “read/modify/write” of a wide row in one cycle can be timing‑tight at 74.25 MHz

3. **A subtle “fast path” back into the pixel domain**
   - `soc/picorv32_soc.v` had an output clamp mux on `ui_read_data` based on the *current* `ui_read_addr`
   - even though the tile RAM itself is synchronous, that extra mux reintroduced a same‑cycle dependency
     from pixel counters → `ui_read_addr` → `ui_read_data` → RGB

Any one of these can push WNS negative and break hardware while still looking perfect in simulation.

## What we changed (fixes)

### 1) Pipeline the CHIP‑8 read coordinates and the HDMI pixel outputs

In `nano20k/src/chip8_soc_hdmi_top.v` (and `nano20k/src/chip8_hdmi_top.v`):

- capture `(chip_x, chip_y, in_chip_region)` into `*_d1` registers
- feed the display read port from those pipelined coordinates
- add a final output register stage (`vid_*_q`) before the DVI transmitter

This breaks a very long “pixel math → framebuffer read → RGB mux → DVI regs” path.

### 2) Make sprite drawing FPGA‑friendly (small per‑cycle logic)

In `src/display.v`:

- `DXYN` draw is a multi‑cycle operation:
  - **one sprite bit per clock** (8 clocks per byte), plus a final commit cycle
- avoid expensive per‑cycle arithmetic and variable shifts:
  - precompute a one‑hot mask at draw start
  - rotate that mask right each cycle to implement X wrapping
- treat `draw_collision` as a held “result register” instead of a 1‑cycle pulse
  - makes CPU sampling robust and avoids “missed pulse” timing edges

### 3) Remove the combinational UI output clamp mux

In `soc/picorv32_soc.v`:

- `ui_read_addr` is already clamped on the *address* side into the tile RAM
- the output clamp was removed so `ui_read_data` only depends on the registered RAM output

This eliminates a big “pixel counters → compare/mux → UI data” fast path.

### 4) Make SCHIP flags (Fx75/Fx85) multi‑cycle to reduce fanout

In `src/cpu.v`:

- Fx75/Fx85 now copy one register per cycle
- this removes a synthesis‑unrolled loop that tried to update multiple `V[]` registers in one clock

This change is primarily for timing/robustness; CHIP‑8 doesn’t specify cycle counts for opcodes.

## Results

After these changes:

- `make test` still passes (cocotb regression)
- `make nano20k_soc` builds successfully
- timing analysis reports **TNS = 0** (no violations)
- WNS is now small but **positive** (tight at 74.25 MHz, but not failing)

If we ever need more margin (e.g., different boards/temperatures), the next architectural step would be:

- run the CHIP‑8 core on a slower system clock, and
- store the framebuffer in true block RAM with a clean read pipeline for HDMI

That’s a bigger refactor, but it’s the “textbook” way to avoid tight timing when you have a video pixel clock.

## 2025-12-22 — Nano20K SoC: “valid HDMI, but black screen”

### Symptom

On hardware (`make nano20k_soc`), the monitor locks to a valid 1280x720@60 signal, but the displayed image is completely black (no menu overlay, no CHIP-8 output).

### Likely cause

This wasn’t a TMDS/clocking issue (the sink locks to a stable mode). Instead, the pixel generation path could legitimately output *all zeros* (black) when:

- the UI tilemap is blank (all cells are `' '` with no invert attribute), and
- the CHIP-8 core is held in reset / not drawing.

Compounding the confusion: we already had “bring-up” visuals (green full-screen border, red CHIP-8 border, debug squares) computed inside `nano20k/src/chip8_soc_hdmi_top.v`, but they were **never actually mixed into the final RGB mux** — so a failure of either UI or CHIP-8 looked identical to “HDMI is broken”.

### What changed

1) **Add sticky SoC bring-up debug flags**

In `soc/picorv32_soc.v`:

- `dbg_ifetch0_seen` / `dbg_ifetch0_data`: latches the first instruction fetch from address 0 (helps confirm firmware INIT RAM is correct on FPGA).
- `dbg_mmio_write_seen`: goes high once firmware writes the control/MMIO register.
- `dbg_ui_write_seen`: goes high once firmware writes any UI tilemap cell.

These are intentionally “sticky until reset” so we can see them even if the firmware runs quickly.

2) **Make the hardware top always show something**

In `nano20k/src/chip8_soc_hdmi_top.v`, the final pixel priority mux now includes:

- debug squares (including new SoC squares: IF / MM / UI / TRAP),
- full-screen green border,
- CHIP-8 region red border,
- then UI overlay and CHIP-8 pixels.

So “black screen” can now mean “we’re truly drawing black”, not “we forgot to wire debug pixels”.

### How to interpret it on hardware

Top-left bring-up squares (inside the green border):

- **IF**: filled green if the first fetched instruction word matches the expected firmware image, filled red if it doesn’t.
- **MM**: filled blue once firmware writes `mmio_reg`.
- **UI**: filled white once firmware writes any UI tile.
- **TR**: filled red if the SoC has trapped.

If **IF/MM/UI are all outlines**, the SoC likely isn’t executing at all (reset/clock/INIT issue).
If **IF is green but UI is still an outline**, firmware is probably stuck before it starts drawing UI (e.g., blocked waiting on a peripheral/loop).

### Verification

- `make test` still passes (cocotb regression)
- `make nano20k_soc` builds successfully (Gowin synthesis + PNR)

## 2025-12-22: Fix PicoRV32 SoC BRAM read timing (menu boot)

### What changed

1) **Honor synchronous BRAM read latency**

Gowin DPB outputs are registered, so data shows up **one cycle after** the
address is presented. The PicoRV32 expects `mem_rdata` to be valid *when
`mem_ready` is asserted*, so we added a one‑cycle wait state for RAM reads:

- `soc/picorv32_soc.v`: new `mem_ram_pending` state; reads are acknowledged on
  the next cycle, writes still acknowledge immediately.

This fixed the bad IFetch values and allowed the firmware to reach the UI/menu.

2) **Expose the first few IFetch words on screen**

To debug the RAM init mapping, the HDMI overlay now shows:

```
I0:XXXXXXXX
I1:XXXXXXXX
I2:XXXXXXXX
I3:XXXXXXXX
```

This made it obvious the core was seeing stale words (shifted by one) and
confirmed the fix once the values matched the disassembly.

### Why it worked before

Earlier, the PicoRV32 memory was either a simple `reg [31:0]` array or inferred
LUT RAM, which behaves **combinationally** for reads. In that case the data is
valid in the same cycle, so acknowledging immediately was fine.

Once we switched firmware storage to DPB (true block RAM), reads became
synchronous and we had to insert the wait state.

### Verification

- Hardware: `I0..I3` now show `00010117 00010113 00004517 0D850513`, and the
  menu appears.
- `make nano20k_soc` builds successfully (Gowin synthesis + PNR)
