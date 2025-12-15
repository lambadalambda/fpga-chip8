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

