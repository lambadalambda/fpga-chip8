import cocotb
from cocotb.triggers import FallingEdge, RisingEdge
from cocotb.clock import Clock

async def reset_and_start(dut):
    cocotb.start_soon(Clock(dut.clk, 2, unit="ns").start())
    dut.reset.value = 1
    await tick(dut, 2)
    dut.reset.value = 0

async def tick(dut, n):
    for _ in range(n):
       await FallingEdge(dut.clk)

@cocotb.test()
async def test_reset(dut):
    await reset_and_start(dut)

    assert int(dut.u_cpu.PC.value) == 512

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

    dut.u_cpu.screen.value = 1

    await reset_and_start(dut) 

    await tick(dut, 5)

    assert dut.u_cpu.screen.value == 0

@cocotb.test()
async def test_annn(dut):
    dut.u_mem.ram[0x200].value = 0xA1
    dut.u_mem.ram[0x201].value = 0x23

    await reset_and_start(dut)

    await tick(dut, 5)

    assert dut.u_cpu.I.value == 0x123
