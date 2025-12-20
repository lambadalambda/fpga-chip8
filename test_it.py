import cocotb
from cocotb.triggers import FallingEdge, RisingEdge
from cocotb.clock import Clock

async def reset_and_start(dut):
    cocotb.start_soon(Clock(dut.clk, 2, unit="ns").start())
    if hasattr(dut, "key_state"):
        dut.key_state.value = 0
    if hasattr(dut, "vblank"):
        dut.vblank.value = 0
    dut.reset.value = 1
    await tick(dut, 2)
    dut.reset.value = 0

async def tick(dut, n):
    for _ in range(n):
        await FallingEdge(dut.clk)

async def run_until_pc(dut, pc, max_ticks=500):
    for _ in range(max_ticks):
        if int(dut.u_cpu.PC.value) == pc:
            return
        await tick(dut, 1)
    raise TimeoutError(f"PC did not reach 0x{pc:03X} within {max_ticks} ticks")

def read_pixel(dut, x, y):
    # 64x32 display stored as 64-bit rows; bit 63 is x=0 (MSB), bit 0 is x=63 (LSB).
    row_val = int(dut.u_display.rows[y].value)
    return (row_val >> (63 - x)) & 1

def read_pixel_hires(dut, x, y):
    # 128x64 display stored as 128-bit rows; bit 127 is x=0 (MSB), bit 0 is x=127 (LSB).
    row_val = int(dut.u_display.hi_rows[y].value)
    return (row_val >> (127 - x)) & 1

def write_opcode(ram, addr, opcode):
    ram[addr].value = (opcode >> 8) & 0xFF
    ram[addr + 1].value = opcode & 0xFF

async def pulse_vblank(dut, n=1):
    if not hasattr(dut, "vblank"):
        raise OSError("vblank not implemented yet")
    for _ in range(n):
        dut.vblank.value = 1
        await tick(dut, 1)
        dut.vblank.value = 0

@cocotb.test()
async def test_reset(dut):
    await reset_and_start(dut)

    assert int(dut.u_cpu.PC.value) == 512

@cocotb.test()
async def test_fontset_loaded(dut):
    ram = dut.u_mem.ram

    # Standard CHIP-8 fontset (4x5 sprites for digits 0..F), located at 0x050.
    font_base = 0x050
    font = [
        0xF0, 0x90, 0x90, 0x90, 0xF0,  # 0
        0x20, 0x60, 0x20, 0x20, 0x70,  # 1
        0xF0, 0x10, 0xF0, 0x80, 0xF0,  # 2
        0xF0, 0x10, 0xF0, 0x10, 0xF0,  # 3
        0x90, 0x90, 0xF0, 0x10, 0x10,  # 4
        0xF0, 0x80, 0xF0, 0x10, 0xF0,  # 5
        0xF0, 0x80, 0xF0, 0x90, 0xF0,  # 6
        0xF0, 0x10, 0x20, 0x40, 0x40,  # 7
        0xF0, 0x90, 0xF0, 0x90, 0xF0,  # 8
        0xF0, 0x90, 0xF0, 0x10, 0xF0,  # 9
        0xF0, 0x90, 0xF0, 0x90, 0x90,  # A
        0xE0, 0x90, 0xE0, 0x90, 0xE0,  # B
        0xF0, 0x80, 0x80, 0x80, 0xF0,  # C
        0xE0, 0x90, 0x90, 0x90, 0xE0,  # D
        0xF0, 0x80, 0xF0, 0x80, 0xF0,  # E
        0xF0, 0x80, 0xF0, 0x80, 0x80,  # F
    ]

    await reset_and_start(dut)

    for i, b in enumerate(font):
        assert int(ram[font_base + i].value) == b


@cocotb.test()
async def test_big_fontset_loaded(dut):
    ram = dut.u_mem.ram

    # Super-CHIP big fontset (8x10 sprites for digits 0..F), located at 0x0A0.
    # In this project we generate it by scaling the classic 4x5 font by 2x.
    font_base = 0x0A0

    # Digit '0' scaled: 0xF0,0x90,0x90,0x90,0xF0 -> rows {0xFF,0xC3,...,0xFF} doubled vertically.
    expected_0 = [
        0xFF, 0xFF,
        0xC3, 0xC3,
        0xC3, 0xC3,
        0xC3, 0xC3,
        0xFF, 0xFF,
    ]

    await reset_and_start(dut)

    for i, b in enumerate(expected_0):
        assert int(ram[font_base + i].value) == b

@cocotb.test()
async def test_fx29_ld_f_sets_i_to_font_sprite(dut):
    ram = dut.u_mem.ram

    # Fx29: I = font_base + 5*(Vx & 0x0F)
    write_opcode(ram, 0x200, 0xF129)  # LD F, V1
    write_opcode(ram, 0x202, 0x6201)  # V2 = 1 (marker)

    await reset_and_start(dut)
    dut.u_cpu.V[1].value = 0x0A

    await run_until_pc(dut, 0x202)
    assert int(dut.u_cpu.I.value) == 0x050 + (5 * 0x0A)

    await run_until_pc(dut, 0x204)
    assert int(dut.u_cpu.V[2].value) == 0x01


@cocotb.test()
async def test_fx30_ld_hf_sets_i_to_big_font_sprite(dut):
    ram = dut.u_mem.ram

    # Fx30: I = big_font_base + 10*(Vx & 0x0F)
    write_opcode(ram, 0x200, 0xF130)  # LD HF, V1
    write_opcode(ram, 0x202, 0x6201)  # V2 = 1 (marker)

    await reset_and_start(dut)
    dut.u_cpu.V[1].value = 0x0A

    await run_until_pc(dut, 0x202)
    assert int(dut.u_cpu.I.value) == 0x0A0 + (10 * 0x0A)

    # Spot-check the first byte of the big 'A' sprite: should be 0xFF (scaled from 0xF0).
    assert int(ram[int(dut.u_cpu.I.value)].value) == 0xFF

    await run_until_pc(dut, 0x204)
    assert int(dut.u_cpu.V[2].value) == 0x01

@cocotb.test()
async def test_fx15_and_fx07_delay_timer_roundtrip(dut):
    ram = dut.u_mem.ram

    # Set DT = 0x0A, then read it back into V1.
    write_opcode(ram, 0x200, 0x600A)  # V0 = 0x0A
    write_opcode(ram, 0x202, 0xF015)  # DT = V0
    write_opcode(ram, 0x204, 0xF107)  # V1 = DT

    await reset_and_start(dut)
    await run_until_pc(dut, 0x206)

    assert int(dut.u_cpu.V[1].value) == 0x0A

@cocotb.test()
async def test_delay_timer_decrements_on_vblank(dut):
    if not hasattr(dut, "vblank"):
        raise OSError("vblank not implemented yet")

    ram = dut.u_mem.ram

    write_opcode(ram, 0x200, 0x6003)  # V0 = 3
    write_opcode(ram, 0x202, 0xF015)  # DT = V0
    write_opcode(ram, 0x204, 0xF107)  # V1 = DT (loop samples DT)
    write_opcode(ram, 0x206, 0x1204)  # JP 0x204

    await reset_and_start(dut)
    await run_until_pc(dut, 0x206)
    assert int(dut.u_cpu.V[1].value) == 0x03

    # No vblank pulses -> DT should not change.
    await tick(dut, 20)
    assert int(dut.u_cpu.V[1].value) == 0x03

    # 3 vblank pulses -> DT counts down to 0.
    await pulse_vblank(dut, 1)
    await tick(dut, 20)
    assert int(dut.u_cpu.V[1].value) == 0x02

    await pulse_vblank(dut, 2)
    await tick(dut, 20)
    assert int(dut.u_cpu.V[1].value) == 0x00

@cocotb.test()
async def test_fx18_sets_sound_timer_and_decrements(dut):
    if not hasattr(dut, "vblank"):
        raise OSError("vblank not implemented yet")
    if not hasattr(dut.u_cpu, "ST"):
        raise OSError("sound timer not implemented yet")

    ram = dut.u_mem.ram

    write_opcode(ram, 0x200, 0x6002)  # V0 = 2
    write_opcode(ram, 0x202, 0xF018)  # ST = V0
    write_opcode(ram, 0x204, 0x1204)  # JP 0x204

    await reset_and_start(dut)
    await run_until_pc(dut, 0x204)
    assert int(dut.u_cpu.ST.value) == 0x02

    await tick(dut, 20)
    assert int(dut.u_cpu.ST.value) == 0x02

    await pulse_vblank(dut, 1)
    await tick(dut, 5)
    assert int(dut.u_cpu.ST.value) == 0x01

    await pulse_vblank(dut, 1)
    await tick(dut, 5)
    assert int(dut.u_cpu.ST.value) == 0x00

@cocotb.test()
async def test_6xnn(dut):
    dut.u_mem.ram[0x200].value = 0x60
    dut.u_mem.ram[0x201].value = 0x0A
    dut.u_mem.ram[0x202].value = 0x61
    dut.u_mem.ram[0x203].value = 0x0C

    await reset_and_start(dut) 

    await tick(dut, 10)

    v0 = int(dut.u_cpu.V[0].value)
    v1 = int(dut.u_cpu.V[1].value)

    assert v0 == 0x0A
    assert v1 == 0x0C

@cocotb.test()
async def test_clear_screen(dut):
    dut.u_mem.ram[0x200].value = 0x00
    dut.u_mem.ram[0x201].value = 0xE0

    dut.u_display.rows[0].value = 1
    dut.u_display.rows[1].value = 1
    dut.u_display.rows[31].value = 1

    await reset_and_start(dut) 

    await tick(dut, 5)

    assert dut.u_display.rows[0].value == 0
    assert dut.u_display.rows[1].value == 0
    assert dut.u_display.rows[31].value == 0

@cocotb.test()
async def test_annn(dut):
    dut.u_mem.ram[0x200].value = 0xA1
    dut.u_mem.ram[0x201].value = 0x23

    await reset_and_start(dut)

    await tick(dut, 5)

    assert dut.u_cpu.I.value == 0x123

@cocotb.test()
async def test_dxyn_draw_and_collision(dut):
    if not hasattr(dut.u_display, "rows"):
        raise OSError("display memory not implemented yet")
    if not hasattr(dut, "vblank"):
        raise OSError("vblank not implemented yet")

    ram = dut.u_mem.ram

    for i in range(32):
        dut.u_display.rows[i].value = 0

    # Two DXYN instructions (X=2, Y=3, N=3) back-to-back so we can detect collision on redraw.
    ram[0x200].value = 0xD2
    ram[0x201].value = 0x33
    ram[0x202].value = 0xD2
    ram[0x203].value = 0x33

    sprite_base = 0x300
    ram[sprite_base + 0].value = 0b11110000
    ram[sprite_base + 1].value = 0b01000000
    ram[sprite_base + 2].value = 0b11110000

    await reset_and_start(dut)

    dut.u_cpu.I.value = sprite_base
    dut.u_cpu.V[2].value = 5   # VX
    dut.u_cpu.V[3].value = 10  # VY

    # First draw: expect pixels set, no collision (VF = 0).
    await tick(dut, 50)
    assert int(dut.u_cpu.PC.value) == 0x200
    await pulse_vblank(dut)
    await run_until_pc(dut, 0x202)
    assert int(dut.u_cpu.V[15].value) == 0

    expected_on = {
        (5, 10), (6, 10), (7, 10), (8, 10),
        (6, 11),
        (5, 12), (6, 12), (7, 12), (8, 12),
    }
    for x in range(5, 10):
        for y in range(10, 13):
            assert read_pixel(dut, x, y) == int((x, y) in expected_on)

    # Second draw: same sprite/location, pixels XOR back off and VF is set to 1.
    await tick(dut, 50)
    assert int(dut.u_cpu.PC.value) == 0x202
    await pulse_vblank(dut)
    await run_until_pc(dut, 0x204)
    assert int(dut.u_cpu.V[15].value) == 1
    for coords in expected_on:
        assert read_pixel(dut, *coords) == 0

@cocotb.test()
async def test_dxyn_waits_for_vblank(dut):
    if not hasattr(dut.u_display, "rows"):
        raise OSError("display memory not implemented yet")
    if not hasattr(dut, "vblank"):
        raise OSError("vblank not implemented yet")

    ram = dut.u_mem.ram
    for i in range(32):
        dut.u_display.rows[i].value = 0

    write_opcode(ram, 0x200, 0xD011)  # draw 1-byte sprite at (V0, V1)
    write_opcode(ram, 0x202, 0x6201)  # V2 = 1 (should not execute until after draw)

    sprite_base = 0x300
    ram[sprite_base].value = 0b10000000

    await reset_and_start(dut)
    dut.u_cpu.I.value = sprite_base
    dut.u_cpu.V[0].value = 0  # x
    dut.u_cpu.V[1].value = 0  # y
    dut.u_cpu.V[2].value = 0

    await tick(dut, 50)
    assert int(dut.u_cpu.PC.value) == 0x200
    assert int(dut.u_cpu.V[2].value) == 0
    assert read_pixel(dut, 0, 0) == 0

    await pulse_vblank(dut)
    await run_until_pc(dut, 0x204)
    assert read_pixel(dut, 0, 0) == 1
    assert int(dut.u_cpu.V[2].value) == 1

@cocotb.test()
async def test_3xnn_skip_if_equal(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x6111)  # V1 = 0x11
    write_opcode(ram, 0x202, 0x600A)  # V0 = 0x0A
    write_opcode(ram, 0x204, 0x300A)  # skip if V0 == 0x0A
    write_opcode(ram, 0x206, 0x61FF)  # V1 = 0xFF (should be skipped)
    write_opcode(ram, 0x208, 0x6201)  # V2 = 0x01

    await reset_and_start(dut)
    await run_until_pc(dut, 0x20A)

    assert int(dut.u_cpu.V[1].value) == 0x11
    assert int(dut.u_cpu.V[2].value) == 0x01

@cocotb.test()
async def test_3xnn_no_skip_if_not_equal(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x6111)  # V1 = 0x11
    write_opcode(ram, 0x202, 0x600A)  # V0 = 0x0A
    write_opcode(ram, 0x204, 0x300B)  # do not skip (V0 != 0x0B)
    write_opcode(ram, 0x206, 0x61FF)  # V1 = 0xFF
    write_opcode(ram, 0x208, 0x6201)  # V2 = 0x01

    await reset_and_start(dut)
    await run_until_pc(dut, 0x20A)

    assert int(dut.u_cpu.V[1].value) == 0xFF
    assert int(dut.u_cpu.V[2].value) == 0x01

@cocotb.test()
async def test_4xnn_skip_if_not_equal(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x6111)  # V1 = 0x11
    write_opcode(ram, 0x202, 0x600A)  # V0 = 0x0A
    write_opcode(ram, 0x204, 0x400B)  # skip if V0 != 0x0B
    write_opcode(ram, 0x206, 0x61FF)  # V1 = 0xFF (should be skipped)
    write_opcode(ram, 0x208, 0x6201)  # V2 = 0x01

    await reset_and_start(dut)
    await run_until_pc(dut, 0x20A)

    assert int(dut.u_cpu.V[1].value) == 0x11
    assert int(dut.u_cpu.V[2].value) == 0x01

@cocotb.test()
async def test_4xnn_no_skip_if_equal(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x6111)  # V1 = 0x11
    write_opcode(ram, 0x202, 0x600A)  # V0 = 0x0A
    write_opcode(ram, 0x204, 0x400A)  # do not skip (V0 == 0x0A)
    write_opcode(ram, 0x206, 0x61FF)  # V1 = 0xFF
    write_opcode(ram, 0x208, 0x6201)  # V2 = 0x01

    await reset_and_start(dut)
    await run_until_pc(dut, 0x20A)

    assert int(dut.u_cpu.V[1].value) == 0xFF
    assert int(dut.u_cpu.V[2].value) == 0x01

@cocotb.test()
async def test_5xy0_skip_if_equal(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x6111)  # V1 = 0x11
    write_opcode(ram, 0x202, 0x620A)  # V2 = 0x0A
    write_opcode(ram, 0x204, 0x630A)  # V3 = 0x0A
    write_opcode(ram, 0x206, 0x5230)  # skip if V2 == V3
    write_opcode(ram, 0x208, 0x61FF)  # V1 = 0xFF (should be skipped)
    write_opcode(ram, 0x20A, 0x6401)  # V4 = 0x01

    await reset_and_start(dut)
    await run_until_pc(dut, 0x20C)

    assert int(dut.u_cpu.V[1].value) == 0x11
    assert int(dut.u_cpu.V[4].value) == 0x01

@cocotb.test()
async def test_5xy0_no_skip_if_not_equal(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x6111)  # V1 = 0x11
    write_opcode(ram, 0x202, 0x620A)  # V2 = 0x0A
    write_opcode(ram, 0x204, 0x630B)  # V3 = 0x0B
    write_opcode(ram, 0x206, 0x5230)  # do not skip (V2 != V3)
    write_opcode(ram, 0x208, 0x61FF)  # V1 = 0xFF
    write_opcode(ram, 0x20A, 0x6401)  # V4 = 0x01

    await reset_and_start(dut)
    await run_until_pc(dut, 0x20C)

    assert int(dut.u_cpu.V[1].value) == 0xFF
    assert int(dut.u_cpu.V[4].value) == 0x01

@cocotb.test()
async def test_7xnn_add_immediate(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x6FAA)  # VF = 0xAA (should be unchanged)
    write_opcode(ram, 0x202, 0x6105)  # V1 = 0x05
    write_opcode(ram, 0x204, 0x7103)  # V1 += 0x03
    write_opcode(ram, 0x206, 0x6201)  # V2 = 0x01

    await reset_and_start(dut)
    await run_until_pc(dut, 0x208)

    assert int(dut.u_cpu.V[1].value) == 0x08
    assert int(dut.u_cpu.V[15].value) == 0xAA
    assert int(dut.u_cpu.V[2].value) == 0x01

@cocotb.test()
async def test_7xnn_add_wraparound(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x6FAA)  # VF = 0xAA (should be unchanged)
    write_opcode(ram, 0x202, 0x61FE)  # V1 = 0xFE
    write_opcode(ram, 0x204, 0x7105)  # V1 += 0x05 (wraps to 0x03)
    write_opcode(ram, 0x206, 0x6201)  # V2 = 0x01

    await reset_and_start(dut)
    await run_until_pc(dut, 0x208)

    assert int(dut.u_cpu.V[1].value) == 0x03
    assert int(dut.u_cpu.V[15].value) == 0xAA
    assert int(dut.u_cpu.V[2].value) == 0x01

@cocotb.test()
async def test_9xy0_skip_if_not_equal(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x6111)  # V1 = 0x11
    write_opcode(ram, 0x202, 0x620A)  # V2 = 0x0A
    write_opcode(ram, 0x204, 0x630B)  # V3 = 0x0B
    write_opcode(ram, 0x206, 0x9230)  # skip if V2 != V3
    write_opcode(ram, 0x208, 0x61FF)  # V1 = 0xFF (should be skipped)
    write_opcode(ram, 0x20A, 0x6401)  # V4 = 0x01

    await reset_and_start(dut)
    await run_until_pc(dut, 0x20C)

    assert int(dut.u_cpu.V[1].value) == 0x11
    assert int(dut.u_cpu.V[4].value) == 0x01

@cocotb.test()
async def test_9xy0_no_skip_if_equal(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x6111)  # V1 = 0x11
    write_opcode(ram, 0x202, 0x620A)  # V2 = 0x0A
    write_opcode(ram, 0x204, 0x630A)  # V3 = 0x0A
    write_opcode(ram, 0x206, 0x9230)  # do not skip (V2 == V3)
    write_opcode(ram, 0x208, 0x61FF)  # V1 = 0xFF
    write_opcode(ram, 0x20A, 0x6401)  # V4 = 0x01

    await reset_and_start(dut)
    await run_until_pc(dut, 0x20C)

    assert int(dut.u_cpu.V[1].value) == 0xFF
    assert int(dut.u_cpu.V[4].value) == 0x01

@cocotb.test()
async def test_1nnn_jump(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x6101)  # V1 = 0x01
    write_opcode(ram, 0x202, 0x1208)  # jump to 0x208
    write_opcode(ram, 0x204, 0x61FF)  # V1 = 0xFF (should be skipped)
    write_opcode(ram, 0x208, 0x6201)  # V2 = 0x01

    await reset_and_start(dut)
    await run_until_pc(dut, 0x20A)

    assert int(dut.u_cpu.V[1].value) == 0x01
    assert int(dut.u_cpu.V[2].value) == 0x01

@cocotb.test()
async def test_bnnn_jump_v0_plus_addr(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x6004)  # V0 = 4
    write_opcode(ram, 0x202, 0xB206)  # JP V0 + 0x206 -> 0x20A
    write_opcode(ram, 0x204, 0x6201)  # V2 = 1 (should be skipped)
    write_opcode(ram, 0x20A, 0x6302)  # V3 = 2 (should execute)

    await reset_and_start(dut)
    await run_until_pc(dut, 0x20C)

    assert int(dut.u_cpu.V[2].value) == 0x00
    assert int(dut.u_cpu.V[3].value) == 0x02

@cocotb.test()
async def test_cxnn_random_is_deterministic_and_masked(dut):
    ram = dut.u_mem.ram

    write_opcode(ram, 0x200, 0xC0FF)  # V0 = rand & 0xFF
    write_opcode(ram, 0x202, 0xC10F)  # V1 = rand & 0x0F
    write_opcode(ram, 0x204, 0xC2F0)  # V2 = rand & 0xF0

    def lfsr_step(v):
        # Must match the Verilog RNG step in src/cpu.v.
        new_bit = ((v >> 7) ^ (v >> 5) ^ (v >> 4) ^ (v >> 3)) & 1
        return ((v << 1) & 0xFF) | new_bit

    seed = 0xA5
    r1 = lfsr_step(seed)
    r2 = lfsr_step(r1)
    r3 = lfsr_step(r2)

    await reset_and_start(dut)
    await run_until_pc(dut, 0x206)

    assert int(dut.u_cpu.V[0].value) == r1
    assert int(dut.u_cpu.V[1].value) == (r2 & 0x0F)
    assert int(dut.u_cpu.V[2].value) == (r3 & 0xF0)

@cocotb.test()
async def test_2nnn_call_pushes_return_address(dut):
    if not hasattr(dut.u_cpu, "stack") or not hasattr(dut.u_cpu, "SP"):
        raise OSError("stack not implemented yet")

    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x2210)  # call 0x210
    write_opcode(ram, 0x202, 0x61FF)  # V1 = 0xFF (should not execute without return)

    write_opcode(ram, 0x210, 0x6101)  # V1 = 0x01
    write_opcode(ram, 0x212, 0x6202)  # V2 = 0x02

    await reset_and_start(dut)
    await run_until_pc(dut, 0x214)

    assert int(dut.u_cpu.V[1].value) == 0x01
    assert int(dut.u_cpu.V[2].value) == 0x02
    assert int(dut.u_cpu.SP.value) == 1
    assert int(dut.u_cpu.stack[0].value) == 0x202

@cocotb.test()
async def test_fx55_store_v0_to_vx(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0xF255)  # [I]..[I+2] = V0..V2

    base = 0x300
    for i in range(3):
        ram[base + i].value = 0

    await reset_and_start(dut)
    dut.u_cpu.I.value = base
    dut.u_cpu.V[0].value = 0x12
    dut.u_cpu.V[1].value = 0x34
    dut.u_cpu.V[2].value = 0x56
    dut.u_cpu.V[15].value = 0xAA

    await run_until_pc(dut, 0x202)

    assert int(ram[base + 0].value) == 0x12
    assert int(ram[base + 1].value) == 0x34
    assert int(ram[base + 2].value) == 0x56
    assert int(dut.u_cpu.I.value) == base + 3
    assert int(dut.u_cpu.V[15].value) == 0xAA

@cocotb.test()
async def test_fx65_load_v0_to_vx(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0xF265)  # V0..V2 = [I]..[I+2]

    base = 0x300
    ram[base + 0].value = 0x12
    ram[base + 1].value = 0x34
    ram[base + 2].value = 0x56

    await reset_and_start(dut)
    dut.u_cpu.I.value = base
    dut.u_cpu.V[0].value = 0xFF
    dut.u_cpu.V[1].value = 0xFF
    dut.u_cpu.V[2].value = 0xFF
    dut.u_cpu.V[3].value = 0x77
    dut.u_cpu.V[15].value = 0xAA

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[0].value) == 0x12
    assert int(dut.u_cpu.V[1].value) == 0x34
    assert int(dut.u_cpu.V[2].value) == 0x56
    assert int(dut.u_cpu.V[3].value) == 0x77
    assert int(dut.u_cpu.I.value) == base + 3
    assert int(dut.u_cpu.V[15].value) == 0xAA


@cocotb.test()
async def test_fx33_store_bcd_123(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0xF133)  # BCD(V1) -> [I], [I+1], [I+2]

    base = 0x300
    ram[base + 0].value = 0xFF
    ram[base + 1].value = 0xFF
    ram[base + 2].value = 0xFF
    ram[base + 3].value = 0x77

    await reset_and_start(dut)
    dut.u_cpu.I.value = base
    dut.u_cpu.V[1].value = 123
    dut.u_cpu.V[15].value = 0xAA

    await run_until_pc(dut, 0x202)

    assert int(ram[base + 0].value) == 1
    assert int(ram[base + 1].value) == 2
    assert int(ram[base + 2].value) == 3
    assert int(ram[base + 3].value) == 0x77
    assert int(dut.u_cpu.I.value) == base
    assert int(dut.u_cpu.V[15].value) == 0xAA


@cocotb.test()
async def test_fx33_store_bcd_255(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0xF033)  # BCD(V0) -> [I], [I+1], [I+2]

    base = 0x300
    ram[base + 0].value = 0xFF
    ram[base + 1].value = 0xFF
    ram[base + 2].value = 0xFF
    ram[base + 3].value = 0x77

    await reset_and_start(dut)
    dut.u_cpu.I.value = base
    dut.u_cpu.V[0].value = 255
    dut.u_cpu.V[15].value = 0xAA

    await run_until_pc(dut, 0x202)

    assert int(ram[base + 0].value) == 2
    assert int(ram[base + 1].value) == 5
    assert int(ram[base + 2].value) == 5
    assert int(ram[base + 3].value) == 0x77
    assert int(dut.u_cpu.I.value) == base
    assert int(dut.u_cpu.V[15].value) == 0xAA


@cocotb.test()
async def test_fx1e_add_i_vx(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0xF11E)  # I += V1

    await reset_and_start(dut)
    dut.u_cpu.I.value = 0x300
    dut.u_cpu.V[1].value = 0x10
    dut.u_cpu.V[15].value = 0xAA

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.I.value) == 0x310
    assert int(dut.u_cpu.V[1].value) == 0x10
    assert int(dut.u_cpu.V[15].value) == 0xAA


@cocotb.test()
async def test_fx1e_add_i_vx_wraps(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0xF01E)  # I += V0

    await reset_and_start(dut)
    dut.u_cpu.I.value = 0xFFF
    dut.u_cpu.V[0].value = 2
    dut.u_cpu.V[15].value = 0xAA

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.I.value) == 0x001
    assert int(dut.u_cpu.V[0].value) == 2
    assert int(dut.u_cpu.V[15].value) == 0xAA


@cocotb.test()
async def test_ex9e_skp_skips_when_pressed(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0xE19E)  # SKP V1
    write_opcode(ram, 0x202, 0x6001)  # V0 = 1
    write_opcode(ram, 0x204, 0x1208)  # jump to 0x208

    await reset_and_start(dut)
    dut.u_cpu.V[0].value = 0
    dut.u_cpu.V[1].value = 0x0A
    dut.key_state.value = 1 << 0x0A

    await run_until_pc(dut, 0x208)

    assert int(dut.u_cpu.V[0].value) == 0


@cocotb.test()
async def test_ex9e_skp_no_skip_when_not_pressed(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0xE19E)  # SKP V1
    write_opcode(ram, 0x202, 0x6001)  # V0 = 1
    write_opcode(ram, 0x204, 0x1208)  # jump to 0x208

    await reset_and_start(dut)
    dut.u_cpu.V[0].value = 0
    dut.u_cpu.V[1].value = 0x0A
    dut.key_state.value = 0

    await run_until_pc(dut, 0x208)

    assert int(dut.u_cpu.V[0].value) == 1


@cocotb.test()
async def test_exa1_sknp_skips_when_not_pressed(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0xE1A1)  # SKNP V1
    write_opcode(ram, 0x202, 0x6001)  # V0 = 1
    write_opcode(ram, 0x204, 0x1208)  # jump to 0x208

    await reset_and_start(dut)
    dut.u_cpu.V[0].value = 0
    dut.u_cpu.V[1].value = 0x0A
    dut.key_state.value = 0

    await run_until_pc(dut, 0x208)

    assert int(dut.u_cpu.V[0].value) == 0


@cocotb.test()
async def test_exa1_sknp_no_skip_when_pressed(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0xE1A1)  # SKNP V1
    write_opcode(ram, 0x202, 0x6001)  # V0 = 1
    write_opcode(ram, 0x204, 0x1208)  # jump to 0x208

    await reset_and_start(dut)
    dut.u_cpu.V[0].value = 0
    dut.u_cpu.V[1].value = 0x0A
    dut.key_state.value = 1 << 0x0A

    await run_until_pc(dut, 0x208)

    assert int(dut.u_cpu.V[0].value) == 1


@cocotb.test()
async def test_fx0a_wait_stores_key_in_vx(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0xF10A)  # V1 = key
    write_opcode(ram, 0x202, 0x6001)  # V0 = 1 (should not execute while waiting)

    await reset_and_start(dut)
    dut.u_cpu.V[0].value = 0
    dut.u_cpu.V[1].value = 0xFF
    dut.u_cpu.V[15].value = 0xAA
    dut.key_state.value = 0

    await tick(dut, 20)
    assert int(dut.u_cpu.PC.value) == 0x200
    assert int(dut.u_cpu.V[1].value) == 0xFF

    dut.key_state.value = 1 << 0x0B
    await tick(dut, 1)
    dut.key_state.value = 0

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[1].value) == 0x0B
    assert int(dut.u_cpu.V[15].value) == 0xAA


@cocotb.test()
async def test_fx0a_wait_stores_key_in_vf(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0xFF0A)  # VF = key

    await reset_and_start(dut)
    dut.u_cpu.V[15].value = 0xAA
    dut.key_state.value = 0

    await tick(dut, 20)
    assert int(dut.u_cpu.PC.value) == 0x200
    assert int(dut.u_cpu.V[15].value) == 0xAA

    dut.key_state.value = 1 << 0x04
    await tick(dut, 1)
    dut.key_state.value = 0

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[15].value) == 0x04


@cocotb.test()
async def test_00ee_return(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x2210)  # call 0x210
    write_opcode(ram, 0x202, 0x6102)  # V1 = 0x02 (after return)
    write_opcode(ram, 0x204, 0x6203)  # V2 = 0x03

    write_opcode(ram, 0x210, 0x6101)  # V1 = 0x01 (in subroutine)
    write_opcode(ram, 0x212, 0x00EE)  # return

    await reset_and_start(dut)
    await run_until_pc(dut, 0x206)

    assert int(dut.u_cpu.V[1].value) == 0x02
    assert int(dut.u_cpu.V[2].value) == 0x03
    assert int(dut.u_cpu.SP.value) == 0

@cocotb.test()
async def test_8xy0_ld_vx_vy(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x8120)  # V1 = V2

    await reset_and_start(dut)
    dut.u_cpu.V[1].value = 0x12
    dut.u_cpu.V[2].value = 0x34
    dut.u_cpu.V[15].value = 0xAA

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[1].value) == 0x34
    assert int(dut.u_cpu.V[2].value) == 0x34
    assert int(dut.u_cpu.V[15].value) == 0xAA

@cocotb.test()
async def test_8xy1_or_vx_vy(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x8121)  # V1 |= V2

    await reset_and_start(dut)
    dut.u_cpu.V[1].value = 0x0A
    dut.u_cpu.V[2].value = 0x0C
    dut.u_cpu.V[15].value = 0xAA

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[1].value) == 0x0E
    assert int(dut.u_cpu.V[2].value) == 0x0C
    assert int(dut.u_cpu.V[15].value) == 0xAA

@cocotb.test()
async def test_8xy2_and_vx_vy(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x8122)  # V1 &= V2

    await reset_and_start(dut)
    dut.u_cpu.V[1].value = 0x0A
    dut.u_cpu.V[2].value = 0x0C
    dut.u_cpu.V[15].value = 0xAA

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[1].value) == 0x08
    assert int(dut.u_cpu.V[2].value) == 0x0C
    assert int(dut.u_cpu.V[15].value) == 0xAA

@cocotb.test()
async def test_8xy3_xor_vx_vy(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x8123)  # V1 ^= V2

    await reset_and_start(dut)
    dut.u_cpu.V[1].value = 0x0A
    dut.u_cpu.V[2].value = 0x0C
    dut.u_cpu.V[15].value = 0xAA

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[1].value) == 0x06
    assert int(dut.u_cpu.V[2].value) == 0x0C
    assert int(dut.u_cpu.V[15].value) == 0xAA

@cocotb.test()
async def test_8xy4_add_no_carry(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x8124)  # V1 += V2, VF = carry

    await reset_and_start(dut)
    dut.u_cpu.V[1].value = 10
    dut.u_cpu.V[2].value = 20
    dut.u_cpu.V[15].value = 0xAA

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[1].value) == 30
    assert int(dut.u_cpu.V[2].value) == 20
    assert int(dut.u_cpu.V[15].value) == 0

@cocotb.test()
async def test_8xy4_add_with_carry(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x8124)  # V1 += V2, VF = carry

    await reset_and_start(dut)
    dut.u_cpu.V[1].value = 0xC8  # 200
    dut.u_cpu.V[2].value = 0x64  # 100
    dut.u_cpu.V[15].value = 0

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[1].value) == 0x2C
    assert int(dut.u_cpu.V[2].value) == 0x64
    assert int(dut.u_cpu.V[15].value) == 1

@cocotb.test()
async def test_8xy5_sub_no_borrow(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x8125)  # V1 -= V2, VF = !borrow

    await reset_and_start(dut)
    dut.u_cpu.V[1].value = 5
    dut.u_cpu.V[2].value = 3
    dut.u_cpu.V[15].value = 0

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[1].value) == 2
    assert int(dut.u_cpu.V[2].value) == 3
    assert int(dut.u_cpu.V[15].value) == 1

@cocotb.test()
async def test_8xy5_sub_with_borrow(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x8125)  # V1 -= V2, VF = !borrow

    await reset_and_start(dut)
    dut.u_cpu.V[1].value = 3
    dut.u_cpu.V[2].value = 5
    dut.u_cpu.V[15].value = 1

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[1].value) == 254
    assert int(dut.u_cpu.V[2].value) == 5
    assert int(dut.u_cpu.V[15].value) == 0

@cocotb.test()
async def test_8xy7_subn_no_borrow(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x8127)  # V1 = V2 - V1, VF = !borrow

    await reset_and_start(dut)
    dut.u_cpu.V[1].value = 3
    dut.u_cpu.V[2].value = 5
    dut.u_cpu.V[15].value = 0

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[1].value) == 2
    assert int(dut.u_cpu.V[2].value) == 5
    assert int(dut.u_cpu.V[15].value) == 1

@cocotb.test()
async def test_8xy7_subn_with_borrow(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x8127)  # V1 = V2 - V1, VF = !borrow

    await reset_and_start(dut)
    dut.u_cpu.V[1].value = 5
    dut.u_cpu.V[2].value = 3
    dut.u_cpu.V[15].value = 1

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[1].value) == 254
    assert int(dut.u_cpu.V[2].value) == 3
    assert int(dut.u_cpu.V[15].value) == 0


@cocotb.test()
async def test_8xy6_shr_vx_vy_lsb_1(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x8126)  # V1 = V2 >> 1, VF = LSB of V2

    await reset_and_start(dut)
    dut.u_cpu.V[1].value = 0xAA
    dut.u_cpu.V[2].value = 0x03
    dut.u_cpu.V[15].value = 0

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[1].value) == 0x01
    assert int(dut.u_cpu.V[2].value) == 0x03
    assert int(dut.u_cpu.V[15].value) == 1


@cocotb.test()
async def test_8xy6_shr_vx_vy_lsb_0(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x8126)  # V1 = V2 >> 1, VF = LSB of V2

    await reset_and_start(dut)
    dut.u_cpu.V[1].value = 0xAA
    dut.u_cpu.V[2].value = 0x02
    dut.u_cpu.V[15].value = 0xFF

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[1].value) == 0x01
    assert int(dut.u_cpu.V[2].value) == 0x02
    assert int(dut.u_cpu.V[15].value) == 0


@cocotb.test()
async def test_8xye_shl_vx_vy_msb_1(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x812E)  # V1 = V2 << 1, VF = MSB of V2

    await reset_and_start(dut)
    dut.u_cpu.V[1].value = 0xAA
    dut.u_cpu.V[2].value = 0x81
    dut.u_cpu.V[15].value = 0

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[1].value) == 0x02
    assert int(dut.u_cpu.V[2].value) == 0x81
    assert int(dut.u_cpu.V[15].value) == 1


@cocotb.test()
async def test_8xye_shl_vx_vy_msb_0(dut):
    ram = dut.u_mem.ram
    write_opcode(ram, 0x200, 0x812E)  # V1 = V2 << 1, VF = MSB of V2

    await reset_and_start(dut)
    dut.u_cpu.V[1].value = 0xAA
    dut.u_cpu.V[2].value = 0x7F
    dut.u_cpu.V[15].value = 0xFF

    await run_until_pc(dut, 0x202)

    assert int(dut.u_cpu.V[1].value) == 0xFE
    assert int(dut.u_cpu.V[2].value) == 0x7F
    assert int(dut.u_cpu.V[15].value) == 0


@cocotb.test()
async def test_00fd_exit_halts_execution(dut):
    ram = dut.u_mem.ram

    # 00FD: EXIT (SCHIP) - stop execution.
    write_opcode(ram, 0x200, 0x00FD)
    write_opcode(ram, 0x202, 0x6101)  # V1 = 1 (should not execute)

    await reset_and_start(dut)

    # Give the CPU time to fetch/execute 00FD.
    await run_until_pc(dut, 0x202)

    pc_after_exit = int(dut.u_cpu.PC.value)
    await tick(dut, 50)

    assert int(dut.u_cpu.PC.value) == pc_after_exit
    assert int(dut.u_cpu.V[1].value) == 0


@cocotb.test()
async def test_00cn_scroll_down_n(dut):
    if not hasattr(dut.u_display, "rows"):
        raise OSError("display memory not implemented yet")

    ram = dut.u_mem.ram

    # 00Cn: SCD nibble (SCHIP) - scroll down by N rows.
    write_opcode(ram, 0x200, 0x00C2)  # scroll down 2
    write_opcode(ram, 0x202, 0x6201)  # V2 = 1 (marker)

    await reset_and_start(dut)

    # Wait for the post-reset display clear pulse to complete.
    await tick(dut, 1)

    # Seed a simple pattern into the framebuffer before the opcode runs.
    dut.u_display.rows[0].value = 1 << 63  # pixel at x=0
    dut.u_display.rows[1].value = 1 << 62  # pixel at x=1

    await run_until_pc(dut, 0x202)
    # The display is synchronous; scroll applies on the next clock edge.
    await tick(dut, 1)

    assert int(dut.u_display.rows[0].value) == 0
    assert int(dut.u_display.rows[1].value) == 0
    assert int(dut.u_display.rows[2].value) == (1 << 63)
    assert int(dut.u_display.rows[3].value) == (1 << 62)


@cocotb.test()
async def test_00fb_scroll_right_4(dut):
    if not hasattr(dut.u_display, "rows"):
        raise OSError("display memory not implemented yet")

    ram = dut.u_mem.ram

    # 00FB: SCR (SCHIP) - scroll right by 4 pixels.
    write_opcode(ram, 0x200, 0x00FB)
    write_opcode(ram, 0x202, 0x6201)  # marker

    await reset_and_start(dut)
    await tick(dut, 1)
    dut.u_display.rows[0].value = 1 << 63  # pixel at x=0

    await run_until_pc(dut, 0x202)
    await tick(dut, 1)

    # Pixel should move from x=0 -> x=4 (bit 63 -> bit 59).
    assert int(dut.u_display.rows[0].value) == (1 << 59)


@cocotb.test()
async def test_00fc_scroll_left_4(dut):
    if not hasattr(dut.u_display, "rows"):
        raise OSError("display memory not implemented yet")

    ram = dut.u_mem.ram

    # 00FC: SCL (SCHIP) - scroll left by 4 pixels.
    write_opcode(ram, 0x200, 0x00FC)
    write_opcode(ram, 0x202, 0x6201)  # marker

    await reset_and_start(dut)
    await tick(dut, 1)
    dut.u_display.rows[0].value = 1 << 59  # pixel at x=4

    await run_until_pc(dut, 0x202)
    await tick(dut, 1)

    # Pixel should move from x=4 -> x=0 (bit 59 -> bit 63).
    assert int(dut.u_display.rows[0].value) == (1 << 63)

@cocotb.test()
async def test_00ff_hires_sets_mode_and_clears(dut):
    if not hasattr(dut.u_display, "hi_rows"):
        raise OSError("hires display memory not implemented yet")
    if not hasattr(dut.u_cpu, "disp_hires"):
        raise OSError("hires mode signal not implemented yet")

    ram = dut.u_mem.ram

    # 00FF: HIRES (SCHIP) - switch to hires mode (128x64) and clear the screen.
    write_opcode(ram, 0x200, 0x00FF)
    write_opcode(ram, 0x202, 0x6201)  # marker

    await reset_and_start(dut)
    await tick(dut, 1)  # let the reset clear pulse complete

    # Seed both framebuffers so we can tell if clear actually happens.
    dut.u_display.rows[0].value = 1 << 63
    dut.u_display.hi_rows[0].value = (1 << 127) | (1 << 0)

    await run_until_pc(dut, 0x202)
    await tick(dut, 1)  # display is synchronous; clear applies next cycle

    assert int(dut.u_cpu.disp_hires.value) == 1
    assert int(dut.u_display.rows[0].value) == 0
    assert int(dut.u_display.hi_rows[0].value) == 0

    await run_until_pc(dut, 0x204)
    assert int(dut.u_cpu.V[2].value) == 1


@cocotb.test()
async def test_00fe_lores_sets_mode_and_clears(dut):
    if not hasattr(dut.u_display, "hi_rows"):
        raise OSError("hires display memory not implemented yet")
    if not hasattr(dut.u_cpu, "disp_hires"):
        raise OSError("hires mode signal not implemented yet")

    ram = dut.u_mem.ram

    # 00FE: LORES (SCHIP) - switch to lores mode (64x32) and clear the screen.
    write_opcode(ram, 0x200, 0x00FF)  # enter hires first
    write_opcode(ram, 0x202, 0x00FE)  # back to lores
    write_opcode(ram, 0x204, 0x6201)  # marker

    await reset_and_start(dut)
    await tick(dut, 1)

    # First, enter hires mode.
    await run_until_pc(dut, 0x202)
    await tick(dut, 1)
    assert int(dut.u_cpu.disp_hires.value) == 1

    # Seed buffers again so we can see the LORES clear.
    dut.u_display.rows[0].value = 1 << 63
    dut.u_display.hi_rows[0].value = (1 << 127) | (1 << 0)

    await run_until_pc(dut, 0x204)
    await tick(dut, 1)

    assert int(dut.u_cpu.disp_hires.value) == 0
    assert int(dut.u_display.rows[0].value) == 0
    assert int(dut.u_display.hi_rows[0].value) == 0

    await run_until_pc(dut, 0x206)
    assert int(dut.u_cpu.V[2].value) == 1


@cocotb.test()
async def test_dxy0_draws_16x16_in_hires_and_collides(dut):
    if not hasattr(dut.u_display, "hi_rows"):
        raise OSError("hires display memory not implemented yet")
    if not hasattr(dut.u_cpu, "disp_hires"):
        raise OSError("hires mode signal not implemented yet")
    if not hasattr(dut, "vblank"):
        raise OSError("vblank not implemented yet")

    ram = dut.u_mem.ram

    # Super-CHIP: Dxy0 draws a 16x16 sprite in hires mode (00FF).
    write_opcode(ram, 0x200, 0x00FF)  # hires
    write_opcode(ram, 0x202, 0xA300)  # I = 0x300
    write_opcode(ram, 0x204, 0x6000)  # V0 = 0 (x)
    write_opcode(ram, 0x206, 0x6100)  # V1 = 0 (y)
    write_opcode(ram, 0x208, 0xD010)  # draw 16x16 at (V0, V1)
    write_opcode(ram, 0x20A, 0xD010)  # draw again (collision)
    write_opcode(ram, 0x20C, 0x6201)  # marker

    # Sprite: 16 rows, 2 bytes per row. Set leftmost and rightmost pixels.
    sprite_base = 0x300
    for row in range(16):
        ram[sprite_base + (row * 2) + 0].value = 0x80
        ram[sprite_base + (row * 2) + 1].value = 0x01

    await reset_and_start(dut)
    await tick(dut, 1)  # let reset clear complete

    # Wait until the first draw opcode is "live" and stalling on vblank.
    await run_until_pc(dut, 0x208)
    await tick(dut, 50)
    assert int(dut.u_cpu.PC.value) == 0x208
    assert int(dut.u_cpu.disp_hires.value) == 1

    # First draw: pixels set, VF = 0.
    await pulse_vblank(dut)
    await run_until_pc(dut, 0x20A, max_ticks=4000)
    assert int(dut.u_cpu.V[15].value) == 0

    for y in range(16):
        assert read_pixel_hires(dut, 0, y) == 1
        assert read_pixel_hires(dut, 15, y) == 1
    assert read_pixel_hires(dut, 1, 0) == 0

    # Second draw: XOR back off, VF = 1.
    await tick(dut, 50)
    assert int(dut.u_cpu.PC.value) == 0x20A
    await pulse_vblank(dut)
    await run_until_pc(dut, 0x20C, max_ticks=4000)
    assert int(dut.u_cpu.V[15].value) == 1
    assert read_pixel_hires(dut, 0, 0) == 0
    assert read_pixel_hires(dut, 15, 0) == 0

    await run_until_pc(dut, 0x20E)
    assert int(dut.u_cpu.V[2].value) == 1


@cocotb.test()
async def test_fx75_and_fx85_flags_roundtrip(dut):
    ram = dut.u_mem.ram

    # Fx75: saveflags Vx  (SCHIP) - save V0..Vx to flags
    # Fx85: loadflags Vx  (SCHIP) - load V0..Vx from flags
    write_opcode(ram, 0x200, 0xF275)  # save V0..V2
    write_opcode(ram, 0x202, 0x6000)  # V0 = 0 (clobber)
    write_opcode(ram, 0x204, 0x6100)  # V1 = 0 (clobber)
    write_opcode(ram, 0x206, 0x6200)  # V2 = 0 (clobber)
    write_opcode(ram, 0x208, 0xF285)  # load V0..V2
    write_opcode(ram, 0x20A, 0x6301)  # marker

    await reset_and_start(dut)
    dut.u_cpu.V[0].value = 0x12
    dut.u_cpu.V[1].value = 0x34
    dut.u_cpu.V[2].value = 0x56

    await run_until_pc(dut, 0x20C)

    assert int(dut.u_cpu.V[0].value) == 0x12
    assert int(dut.u_cpu.V[1].value) == 0x34
    assert int(dut.u_cpu.V[2].value) == 0x56
    assert int(dut.u_cpu.V[3].value) == 0x01
