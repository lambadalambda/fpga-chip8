import cocotb
from cocotb.triggers import FallingEdge 
from cocotb.clock import Clock

@cocotb.test()
async def my_first_test(dut):

    cocotb.start_soon(Clock(dut.clk, 2, unit="ns").start())

    for i in range (10):
        await FallingEdge(dut.clk)
        cocotb.log.info("v0 is %d after %d", int(dut.v0.value), i + 1)

    cocotb.log.info("v0 is %d", dut.v0.value)
    assert dut.v0.value == 10
