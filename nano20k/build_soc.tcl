set script_dir [file dirname [file normalize [info script]]]
set root_dir [file normalize [file join $script_dir ".."]]

set_device GW2AR-LV18QN88C8/I7 -device_version C

# HDMI IP / helpers (from hdmi_example; kept as-is)
add_file -type verilog [file join $root_dir hdmi_example/src/gowin_rpll/TMDS_rPLL.v]
add_file -type verilog [file join $root_dir hdmi_example/src/key_led_ctrl.v]
add_file -type verilog [file join $root_dir hdmi_example/src/testpattern.v]
add_file -type cst [file join $root_dir nano20k/src/chip8_soc_hdmi.cst]
add_file -type sdc [file join $root_dir hdmi_example/src/nano_20k_video.sdc]

# Open TMDS (DVI/HDMI) transmitter (no encrypted IP)
add_file -type verilog [file join $root_dir nano20k/src/tmds_channel.v]
add_file -type verilog [file join $root_dir nano20k/src/dvi_tx_open.v]

# Chip-8 core
add_file -type verilog [file join $root_dir src/cpu.v]
add_file -type verilog [file join $root_dir src/display.v]
add_file -type verilog [file join $root_dir src/memory.v]

# PicoRV32 softcore + minimal SoC wrapper
add_file -type verilog [file join $root_dir picorv32/picorv32.v]
add_file -type verilog [file join $root_dir soc/picorv32_mem.v]
add_file -type verilog [file join $root_dir soc/picorv32_soc.v]
add_file -type verilog [file join $root_dir soc/spi_master.v]
add_file -type verilog [file join $root_dir soc/uart_tx.v]
add_file -type verilog [file join $root_dir soc/ui_tile_ram.v]
add_file -type verilog [file join $root_dir soc/ui_font8x8.v]

# Top
add_file -type verilog [file join $root_dir nano20k/src/chip8_soc_hdmi_top.v]

set_option -synthesis_tool gowinsynthesis
set_option -top_module chip8_soc_hdmi_top
set_option -verilog_std sysv2017
set_option -output_base_name chip8_nano20k_soc

run all
