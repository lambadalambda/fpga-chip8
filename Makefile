SIM ?= verilator
TOPLEVEL_LANG ?= verilog

VERILOG_SOURCES += $(PWD)/src/*.v

COCOTB_TOPLEVEL = chip8_top

COCOTB_TEST_MODULES = test_it

include $(shell cocotb-config --makefiles)/Makefile.sim
