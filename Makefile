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

# PicoRV32 firmware image (used when building the SDL sim with WITH_SOC enabled).
SOC_FW_BIN ?= firmware/build/chip8_menu.bin
SOC_FW_INIT ?= soc/picorv32_fw_init.vh
SOC_FW_DEPS := firmware/src/start.S firmware/src/main.c firmware/link.ld firmware/Makefile firmware/Dockerfile

$(SOC_FW_BIN): $(SOC_FW_DEPS)
	@$(MAKE) -C firmware || ( \
	  echo "Local RISC-V toolchain missing; trying Docker (or run: make firmware_docker)"; \
	  $(MAKE) -C firmware docker; \
	)

$(SOC_FW_INIT): $(SOC_FW_BIN) tools/gen_picorv32_fw_init.py
	python3 tools/gen_picorv32_fw_init.py $(SOC_FW_BIN) $(SOC_FW_INIT)

SDL_VERILOG_SOURCES := \
  $(VERILOG_SOURCES) \
  $(PWD)/soc/ui_tile_ram.v \
  $(PWD)/soc/picorv32_soc.v \
  $(PWD)/picorv32/picorv32.v

SDL_VERILATOR_FLAGS := -DWITH_SOC -I$(PWD)/soc

.PHONY: sim
sim: $(SDL_RUNNER)
	CHIP8_HELD_KEY=$(SDL_KEY) CHIP8_HELD_KEY_DELAY=$(SDL_KEY_DELAY) CHIP8_HELD_KEY_LEN=$(SDL_KEY_LEN) ./$(SDL_RUNNER) $(if $(ROM),$(ROM)) $(SDL_CYCLES) $(SDL_ARGS)

$(SDL_RUNNER): $(SDL_VERILOG_SOURCES) $(SOC_FW_INIT) sim/sdl_main.cpp
	@[ -n "$(SDL_CFLAGS)" ] || (echo "sdl2-config not found; install SDL2 (e.g. brew install sdl2)" && exit 1)
	verilator -cc --exe -Mdir sim_sdl_build --top-module chip8_top --prefix Vtop --public-flat-rw --timescale 1ns/1ps $(SDL_VERILATOR_FLAGS) -CFLAGS "$(SDL_CFLAGS) -DWITH_SOC" -LDFLAGS "$(SDL_LIBS)" -o sdl_runner $(SDL_VERILOG_SOURCES) sim/sdl_main.cpp
	$(MAKE) -C sim_sdl_build -f Vtop.mk

.PHONY: clean
clean:
	$(MAKE) -f $(COCOTB_MK) clean SIM_BUILD=$(SIM_BUILD) || true
	rm -rf sim_sdl_build sim_sdl_build.dSYM $(SDL_RUNNER) results.xml

.PHONY: firmware firmware_docker
firmware:
	$(MAKE) -C firmware

firmware_docker:
	$(MAKE) -C firmware docker

# Gowin Tang Nano 20K build -------------------------------------------------
GOWIN_SH ?= /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE/bin/gw_sh
NANO20K_BUILD_DIR ?= build/nano20k
NANO20K_ROM ?= roms/heart_monitor.ch8
NANO20K_TCL ?= nano20k/build.tcl
NANO20K_MEM := $(NANO20K_BUILD_DIR)/chip8_memory_rom.v
NANO20K_ROM_STAMP := $(NANO20K_BUILD_DIR)/rom_path.stamp
NANO20K_FS := $(NANO20K_BUILD_DIR)/chip8_nano20k.fs

.PHONY: nano20k
nano20k: $(NANO20K_FS)

.PHONY: FORCE
FORCE:

$(NANO20K_ROM_STAMP): FORCE
	@mkdir -p $(NANO20K_BUILD_DIR)
	@echo "$(NANO20K_ROM)" > $@.tmp
	@if [ -f $@ ] && cmp -s $@.tmp $@; then rm -f $@.tmp; else mv -f $@.tmp $@; fi

$(NANO20K_MEM): $(NANO20K_ROM_STAMP) $(NANO20K_ROM) tools/gen_chip8_memory.py
	@mkdir -p $(NANO20K_BUILD_DIR)
	python3 tools/gen_chip8_memory.py $(NANO20K_ROM) $(NANO20K_MEM)

$(NANO20K_FS): $(NANO20K_MEM) nano20k/build.tcl nano20k/src/chip8_hdmi_top.v \
	src/cpu.v src/display.v hdmi_example/src/hdmi.cst hdmi_example/src/nano_20k_video.sdc \
	nano20k/src/tmds_channel.v nano20k/src/dvi_tx_open.v hdmi_example/src/gowin_rpll/TMDS_rPLL.v \
	hdmi_example/src/testpattern.v hdmi_example/src/key_led_ctrl.v
	@[ -x "$(GOWIN_SH)" ] || (echo "gw_sh not found at $(GOWIN_SH)"; exit 1)
	@mkdir -p $(NANO20K_BUILD_DIR)
	@cd $(NANO20K_BUILD_DIR) && "$(GOWIN_SH)" "../../$(NANO20K_TCL)" && cp -f impl/pnr/chip8_nano20k.fs chip8_nano20k.fs

# Gowin Tang Nano 20K build (PicoRV32 SoC variant) ---------------------------
NANO20K_SOC_BUILD_DIR ?= build/nano20k_soc
NANO20K_SOC_TCL ?= nano20k/build_soc.tcl
NANO20K_SOC_MEM := $(NANO20K_SOC_BUILD_DIR)/chip8_memory_rom.v
NANO20K_SOC_ROM_STAMP := $(NANO20K_SOC_BUILD_DIR)/rom_path.stamp
NANO20K_SOC_FS := $(NANO20K_SOC_BUILD_DIR)/chip8_nano20k_soc.fs

.PHONY: nano20k_soc
nano20k_soc: $(NANO20K_SOC_FS)

$(NANO20K_SOC_ROM_STAMP): FORCE
	@mkdir -p $(NANO20K_SOC_BUILD_DIR)
	@echo "$(NANO20K_ROM)" > $@.tmp
	@if [ -f $@ ] && cmp -s $@.tmp $@; then rm -f $@.tmp; else mv -f $@.tmp $@; fi

$(NANO20K_SOC_MEM): $(NANO20K_SOC_ROM_STAMP) $(NANO20K_ROM) tools/gen_chip8_memory.py
	@mkdir -p $(NANO20K_SOC_BUILD_DIR)
	python3 tools/gen_chip8_memory.py $(NANO20K_ROM) $(NANO20K_SOC_MEM)

$(NANO20K_SOC_FS): $(NANO20K_SOC_MEM) nano20k/build_soc.tcl nano20k/src/chip8_soc_hdmi_top.v \
	src/cpu.v src/display.v soc/picorv32_soc.v soc/ui_tile_ram.v soc/ui_font8x8.v picorv32/picorv32.v $(SOC_FW_INIT) \
	hdmi_example/src/hdmi.cst hdmi_example/src/nano_20k_video.sdc \
	nano20k/src/tmds_channel.v nano20k/src/dvi_tx_open.v hdmi_example/src/gowin_rpll/TMDS_rPLL.v \
	hdmi_example/src/testpattern.v hdmi_example/src/key_led_ctrl.v
	@[ -x "$(GOWIN_SH)" ] || (echo "gw_sh not found at $(GOWIN_SH)"; exit 1)
	@mkdir -p $(NANO20K_SOC_BUILD_DIR)
	@cd $(NANO20K_SOC_BUILD_DIR) && "$(GOWIN_SH)" "../../$(NANO20K_SOC_TCL)" && cp -f impl/pnr/chip8_nano20k_soc.fs chip8_nano20k_soc.fs

# Open-source (Apicula/Yosys/nextpnr-himbaechel) Tang Nano 20K build ------------
.PHONY: nano20k_apicula
nano20k_apicula:
	$(MAKE) -f nano20k/Makefile.apicula ROM=$(NANO20K_ROM)

.PHONY: nano20k_soc_apicula
nano20k_soc_apicula: $(SOC_FW_INIT)
	$(MAKE) -f nano20k/Makefile.apicula ROM=$(NANO20K_ROM) TOP=chip8_soc_hdmi_top BUILD_DIR=$(PWD)/build/nano20k_soc_apicula
