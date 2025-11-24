SIM ?= verilator
TOPLEVEL_LANG ?= verilog

VERILOG_SOURCES += $(PWD)/src/cpu.v

COCOTB_TOPLEVEL = cpu

COCOTB_TEST_MODULES = test_it

include $(shell cocotb-config --makefiles)/Makefile.sim
