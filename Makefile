.DEFAULT_GOAL := test

SIM ?= verilator
TOPLEVEL_LANG ?= verilog
SIM_BUILD ?= sim_build_cocotb
COCOTB_MK := $(shell cocotb-config --makefiles)/Makefile.sim

VERILOG_SOURCES += $(PWD)/src/*.v

COCOTB_TOPLEVEL = chip8_top
COCOTB_TEST_MODULES = test_it

.PHONY: test results.xml
test: results.xml

results.xml:
	$(MAKE) -B -f $(COCOTB_MK) results.xml \
		SIM=$(SIM) TOPLEVEL_LANG=$(TOPLEVEL_LANG) \
		VERILOG_SOURCES="$(VERILOG_SOURCES)" \
		COCOTB_TOPLEVEL=$(COCOTB_TOPLEVEL) \
		COCOTB_TEST_MODULES=$(COCOTB_TEST_MODULES) \
		SIM_BUILD=$(SIM_BUILD)

# SDL interactive sim -----------------------------------------------------
SDL_CYCLES ?= 2000
SDL_KEY ?=
SDL_KEY_DELAY ?= 0
SDL_KEY_LEN ?= 1
SDL_ARGS ?=
SDL_RUNNER := sim_sdl_build/sdl_runner
SDL_CFLAGS := $(shell sdl2-config --cflags 2>/dev/null)
SDL_LIBS   := $(shell sdl2-config --libs 2>/dev/null)

.PHONY: sim
sim: $(SDL_RUNNER)
	CHIP8_HELD_KEY=$(SDL_KEY) CHIP8_HELD_KEY_DELAY=$(SDL_KEY_DELAY) CHIP8_HELD_KEY_LEN=$(SDL_KEY_LEN) ./$(SDL_RUNNER) $(if $(ROM),$(ROM)) $(SDL_CYCLES) $(SDL_ARGS)

$(SDL_RUNNER): $(VERILOG_SOURCES) sim/sdl_main.cpp
	@[ -n "$(SDL_CFLAGS)" ] || (echo "sdl2-config not found; install SDL2 (e.g. brew install sdl2)" && exit 1)
	verilator -cc --exe -Mdir sim_sdl_build --top-module chip8_top --prefix Vtop --public-flat-rw --timescale 1ns/1ps -CFLAGS "$(SDL_CFLAGS)" -LDFLAGS "$(SDL_LIBS)" -o sdl_runner $(VERILOG_SOURCES) sim/sdl_main.cpp
	$(MAKE) -C sim_sdl_build -f Vtop.mk

.PHONY: clean
clean:
	$(MAKE) -f $(COCOTB_MK) clean SIM_BUILD=$(SIM_BUILD) || true
	rm -rf sim_sdl_build sim_sdl_build.dSYM $(SDL_RUNNER) results.xml
