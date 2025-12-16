# Repository Guidelines

## Learning-Focused Scope
- This repo is for the human author's learning; agents should act as coaches—offer explanations, options, and small examples rather than doing large features unprompted.
- Keep changes modest and traceable so the author can explore: one opcode or behavior per commit with a note on what was learned.

## Project Structure & Module Organization
- `src/` holds the Verilog design: `chip8_top.v` ties `cpu.v` to the synchronous `memory.v`; the CPU fetches from address `0x200` by default.
- `test_it.py` contains cocotb regressions; reuse `reset_and_start` and add opcode-focused tests as `test_*`.
- `roms/` stores example Chip-8 programs (entry at `0x200`) for manual runs.
- Simulation outputs (`sim_build/`, `obj_dir/`, `results.xml`) are disposable.
- `Makefile` wires cocotb into Verilator/Icarus; avoid editing generated files under `sim_build/`.

## Build, Test, and Development Commands
- Prereqs: Python with `cocotb` installed and either Verilator (default) or Icarus; set `SIM` to switch simulators.
- `make` or `SIM=verilator make` runs all cocotb tests on `chip8_top` and writes JUnit output to `results.xml`.
- `SIM=icarus make` is available if Verilator is missing or slow.
- `make clean` (from cocotb Makefiles) removes `sim_build/`, `obj_dir/`, and prior results.

## Coding Style & Naming Conventions
- Verilog uses two-space indentation, one module per file, and synchronous processes (`always @(posedge clk)`) with non-blocking assignments.
- Ports and wires use lower_snake_case (`mem_addr`, `mem_read`); CPU architectural registers stay short and uppercase (`PC`, `I`, `V[x]`).
- Add opcodes inside the `case(op)` block in `cpu.v`; keep side effects localized with `PC`/`mem_addr` updates.
- Python tests follow PEP 8; keep helpers small and assertions explicit.

## Testing Guidelines
- Add cocotb tests as `@cocotb.test()` coroutines named `test_*`; extend `COCOTB_TEST_MODULES` if you add new files.
- Preload instructions into `u_mem.ram[0x200 + offset]`, call `reset_and_start`, then tick with `FallingEdge` to advance cycles.
- Check register/memory values and program-counter movement; aim for one focused test per opcode or behavior.
- Run `make SIM=verilator` before sending; attach failures or waveforms if debugging timing.

## Commit & Pull Request Guidelines
- History uses short, capitalized summaries (`Skeleton`, `First opcode`); keep titles under ~72 chars and present tense, with optional detail in the body.
- In PRs, describe the opcode/feature touched, affected modules, ROMs used, and verification steps (commands run, tests added).
- Link issues and add screenshots or waveforms for tricky changes; note new dependencies or build flags.

## Dev Logs
- For non-trivial debugging/bring-up work (especially simulator ↔ FPGA differences), add a section to `devlog.md` describing: symptom, expected behavior, likely root cause, what changed, and how it was verified.
