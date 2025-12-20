// Minimal PicoRV32 "SoC" wrapper.
//
// For now this is intentionally tiny: one block of on-chip RAM (also used as ROM
// via an `initial` preload) plus a single MMIO register at 0x6000_0000.
//
// This is meant as a stepping stone toward:
// - SD card (SPI) + FAT filesystem browsing in firmware
// - Loading a chosen CHIP-8 ROM into the CHIP-8 core's memory
//
// Keeping it standalone also means we can integrate it into the Nano20K build
// without affecting the cocotb/Verilator simulation flow.
module picorv32_soc #(
  parameter integer MEM_WORDS = 32768  // 32768 words = 128 KiB
) (
  input             clk,
  input             resetn,
  output            trap,
  output reg [31:0] mmio_reg,

  // UI tilemap readout (for the video renderer).
  // Address is (row * 80) + col for an 80x45 grid (0..3599).
  input      [11:0] ui_read_addr,
  output reg [15:0] ui_read_data
);

  // PicoRV32 memory bus.
  wire        mem_valid;
  wire        mem_instr;
  reg         mem_ready;
  wire [31:0] mem_addr;
  wire [31:0] mem_wdata;
  wire [ 3:0] mem_wstrb;
  reg  [31:0] mem_rdata;

  // Unused PicoRV32 interfaces (wired off to keep Verilator happy).
  wire        mem_la_read;
  wire        mem_la_write;
  wire [31:0] mem_la_addr;
  wire [31:0] mem_la_wdata;
  wire [ 3:0] mem_la_wstrb;

  wire        pcpi_valid;
  wire [31:0] pcpi_insn;
  wire [31:0] pcpi_rs1;
  wire [31:0] pcpi_rs2;

  wire [31:0] eoi;
  wire        trace_valid;
  wire [35:0] trace_data;

  picorv32 #(
    .PROGADDR_RESET(32'h0000_0000),
    .STACKADDR(4 * MEM_WORDS),
    .ENABLE_MUL(1),
    .ENABLE_DIV(1)
  ) u_cpu (
    .clk(clk),
    .resetn(resetn),
    .trap(trap),
    .mem_valid(mem_valid),
    .mem_instr(mem_instr),
    .mem_ready(mem_ready),
    .mem_addr(mem_addr),
    .mem_wdata(mem_wdata),
    .mem_wstrb(mem_wstrb),
    .mem_rdata(mem_rdata),

    .mem_la_read(mem_la_read),
    .mem_la_write(mem_la_write),
    .mem_la_addr(mem_la_addr),
    .mem_la_wdata(mem_la_wdata),
    .mem_la_wstrb(mem_la_wstrb),

    .pcpi_valid(pcpi_valid),
    .pcpi_insn(pcpi_insn),
    .pcpi_rs1(pcpi_rs1),
    .pcpi_rs2(pcpi_rs2),
    .pcpi_wr(1'b0),
    .pcpi_rd(32'h0000_0000),
    .pcpi_wait(1'b0),
    .pcpi_ready(1'b0),

    .irq(32'h0000_0000),
    .eoi(eoi),

    .trace_valid(trace_valid),
    .trace_data(trace_data)
  );

  // On-chip memory (word addressed via mem_addr >> 2).
  reg [31:0] memory [0:MEM_WORDS-1];

  // UI tilemap: 80x45 cells, each cell stores {attr[7:0], ch[7:0]}.
  // attr bit0 = invert (swap foreground/background).
  localparam integer UI_COLS = 80;
  localparam integer UI_ROWS = 45;
  localparam integer UI_CELLS = UI_COLS * UI_ROWS;  // 3600
  // Use a power-of-two backing store so synthesis can map this to block RAM.
  localparam integer UI_DEPTH = 4096;
  localparam [11:0] UI_LAST = UI_CELLS[11:0] - 12'd1;
  localparam [15:0] UI_BLANK = {8'h00, 8'h20};  // attr=0, ch=' '
  (* ram_style = "block" *)
  reg [15:0] ui_cells [0:UI_DEPTH-1] /* verilator public_flat_rw */;
  reg ui_clear_active;
  reg [11:0] ui_clear_idx;

  integer i;
  initial begin
`ifdef VERILATOR
    // Deterministic startup values in simulation.
    for (i = 0; i < MEM_WORDS; i = i + 1) begin
      memory[i] = 32'h0000_0000;
    end
    for (i = 0; i < UI_DEPTH; i = i + 1) begin
      ui_cells[i] = UI_BLANK;
    end
`endif

    // Firmware image (generated from firmware/build/chip8_menu.bin).
    // This file is created by `tools/gen_picorv32_fw_init.py` and ignored by git.
    `include "picorv32_fw_init.vh"
  end

  // Video-side tilemap read port: one-cycle latency so this can infer RAM.
  always @(posedge clk) begin
    if (!resetn) begin
      ui_read_data <= UI_BLANK;
    end else if (ui_read_addr < UI_CELLS[11:0]) begin
      ui_read_data <= ui_cells[ui_read_addr];
    end else begin
      ui_read_data <= UI_BLANK;
    end
  end

  // Simple 1-cycle-latency memory responder (like picorv32/testbench_ez.v).
  localparam [31:0] kMmioRegAddr = 32'h6000_0000;
  localparam [31:0] kUiClearAddr = 32'h6000_0004;
  localparam [31:0] kUiTileBase = 32'h6100_0000;
  wire [31:0] ui_tile_index_full = (mem_addr - kUiTileBase) >> 2;
  wire [11:0] ui_tile_index = ui_tile_index_full[11:0];

  always @(posedge clk) begin
    if (!resetn) begin
      mem_ready <= 1'b0;
      mem_rdata <= 32'h0000_0000;
      mmio_reg <= 32'h0000_0000;
      // Start by clearing the UI tilemap after reset so the display comes up
      // blank quickly, even before firmware draws anything.
      ui_clear_active <= 1'b1;
      ui_clear_idx <= 12'd0;
    end else begin
      mem_ready <= 1'b0;

      // Background clear engine (one cell per cycle).
      if (ui_clear_active) begin
        ui_cells[ui_clear_idx] <= UI_BLANK;
        if (ui_clear_idx == UI_LAST) begin
          ui_clear_active <= 1'b0;
        end else begin
          ui_clear_idx <= ui_clear_idx + 12'd1;
        end
      end

      if (mem_valid && !mem_ready) begin
        // RAM/ROM region.
        if (mem_addr < 4 * MEM_WORDS) begin
          mem_ready <= 1'b1;
          mem_rdata <= memory[mem_addr >> 2];
          if (mem_wstrb[0]) memory[mem_addr >> 2][ 7: 0] <= mem_wdata[ 7: 0];
          if (mem_wstrb[1]) memory[mem_addr >> 2][15: 8] <= mem_wdata[15: 8];
          if (mem_wstrb[2]) memory[mem_addr >> 2][23:16] <= mem_wdata[23:16];
          if (mem_wstrb[3]) memory[mem_addr >> 2][31:24] <= mem_wdata[31:24];
        end
        // MMIO: single debug register at 0x6000_0000.
        else if (mem_addr == kMmioRegAddr) begin
          mem_ready <= 1'b1;
          mem_rdata <= mmio_reg;
          if (mem_wstrb[0]) mmio_reg[ 7: 0] <= mem_wdata[ 7: 0];
          if (mem_wstrb[1]) mmio_reg[15: 8] <= mem_wdata[15: 8];
          if (mem_wstrb[2]) mmio_reg[23:16] <= mem_wdata[23:16];
          if (mem_wstrb[3]) mmio_reg[31:24] <= mem_wdata[31:24];
        end
        // UI control: clear tilemap (write) / read busy status.
        else if (mem_addr == kUiClearAddr) begin
          mem_ready <= 1'b1;
          mem_rdata <= {31'd0, ui_clear_active};
          if (mem_wstrb != 4'b0000) begin
            ui_clear_active <= 1'b1;
            ui_clear_idx <= 12'd0;
          end
        end
        // UI tilemap: 0x6100_0000 + idx*4, low 16 bits hold {attr,ch}.
        else if ((mem_addr >= kUiTileBase) && (mem_addr < (kUiTileBase + (UI_CELLS * 4)))) begin
          mem_ready <= 1'b1;
          mem_rdata <= 32'h0000_0000;
          // Software writes a full 32-bit word (store word), so we can treat this
          // as a single 16-bit write. Also: ignore writes while a clear is in
          // progress to keep this as a single-write-port RAM for BRAM inference.
          if (!ui_clear_active && (mem_wstrb != 4'b0000)) begin
            ui_cells[ui_tile_index] <= mem_wdata[15:0];
          end
        end
        // Everything else: read as 0, ack immediately.
        else begin
          mem_ready <= 1'b1;
          mem_rdata <= 32'h0000_0000;
        end
      end
    end
  end

endmodule
