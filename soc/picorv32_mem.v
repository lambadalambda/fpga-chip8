// PicoRV32 on-chip memory with:
// - A simple `reg [31:0] memory[]` model for simulation (Verilator).
// - A synthesis-friendly inferred RAM for FPGA builds.
//
// Memory map:
// - Word addressed: addr is a 32-bit word index (byte address >> 2).
// - MEM_WORDS defaults to 16384 words = 64 KiB.
//
// Initialization:
// - Both sim + synthesis: `include "picorv32_fw_init_words.vh"` inside an
//   `initial` block.
//
// Why inferred RAM for synthesis (instead of explicit DPB instantiation)?
// - The project previously worked with an inferred RAM in `picorv32_soc.v`.
// - Keeping the RAM inference lets the vendor tool map it efficiently (and
//   correctly) to the device's block RAM, including byte write strobes.
module picorv32_mem #(
  parameter integer MEM_WORDS = 16384,
  parameter integer ADDR_WIDTH = $clog2(MEM_WORDS)
) (
  input                   clk,
  input                   resetn,
  input      [ADDR_WIDTH-1:0] addr,   // word address (0..MEM_WORDS-1)
  input      [31:0]       wdata,
  input      [ 3:0]       wstrb,
  output reg [31:0]       rdata
);

  // The actual memory array.
  //
  // In simulation we expose it for Verilator peeking, and we explicitly clear
  // it to a deterministic value. In synthesis, we avoid big "clear loops"
  // (some tools have iteration limits) and rely on firmware startup to clear
  // `.bss`, etc.
`ifdef VERILATOR
  reg [31:0] memory [0:MEM_WORDS-1] /* verilator public_flat_rw */;
`else
  (* ram_style = "block" *) reg [31:0] memory [0:MEM_WORDS-1];
`endif

  integer i;
  initial begin
`ifdef VERILATOR
    for (i = 0; i < MEM_WORDS; i = i + 1) begin
      memory[i] = 32'h0000_0000;
    end
`endif
    // Firmware image (generated from firmware/build/chip8_menu.bin).
    // This file is created by `tools/gen_picorv32_fw_init.py` and ignored by git.
    `include "picorv32_fw_init_words.vh"
  end

  always @(posedge clk) begin
    if (!resetn) begin
      rdata <= 32'h0000_0000;
    end else begin
      rdata <= memory[addr];
      if (wstrb[0]) memory[addr][ 7: 0] <= wdata[ 7: 0];
      if (wstrb[1]) memory[addr][15: 8] <= wdata[15: 8];
      if (wstrb[2]) memory[addr][23:16] <= wdata[23:16];
      if (wstrb[3]) memory[addr][31:24] <= wdata[31:24];
    end
  end

endmodule
