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
  parameter integer MEM_WORDS = 16384  // 16384 words = 64 KiB
) (
  input             clk,
  input             resetn,
  input      [ 1:0] buttons,
  output            trap,
  output reg [31:0] mmio_reg,

  // UI tilemap readout (for the video renderer).
  // Address is (row * 80) + col for an 80x45 grid (0..3599).
  input      [11:0] ui_read_addr,
  output     [15:0] ui_read_data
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
  localparam [15:0] UI_BLANK = {8'h00, 8'h20};  // attr=0, ch=' '
  reg ui_clear_active;
  reg [11:0] ui_clear_idx;

  reg ui_ram_write_en;
  reg [11:0] ui_ram_write_addr;
  reg [15:0] ui_ram_write_data;
  wire [15:0] ui_ram_read_data;

  integer i;
  initial begin
`ifdef VERILATOR
    // Deterministic startup values in simulation.
    for (i = 0; i < MEM_WORDS; i = i + 1) begin
      memory[i] = 32'h0000_0000;
    end
`endif

    // Firmware image (generated from firmware/build/chip8_menu.bin).
    // This file is created by `tools/gen_picorv32_fw_init.py` and ignored by git.
    `include "picorv32_fw_init.vh"
  end

  // UI tilemap storage (BRAM-backed in synthesis; array model in Verilator).
  ui_tile_ram u_ui_ram (
    .clk(clk),
    .resetn(resetn),
    .write_en(ui_ram_write_en),
    .write_addr(ui_ram_write_addr),
    .write_data(ui_ram_write_data),
    .read_addr((ui_read_addr < UI_CELLS[11:0]) ? ui_read_addr : 12'd0),
    .read_data(ui_ram_read_data)
  );

  // Clamp out-of-range reads to blank (shouldn't happen with the 80x45 grid).
  assign ui_read_data = (ui_read_addr < UI_CELLS[11:0]) ? ui_ram_read_data : UI_BLANK;

  // Simple 1-cycle-latency memory responder (like picorv32/testbench_ez.v).
  localparam [31:0] kMmioRegAddr = 32'h6000_0000;
  localparam [31:0] kUiClearAddr = 32'h6000_0004;
  localparam [31:0] kUiTileBase = 32'h6100_0000;
  localparam [31:0] kUiTileEnd = kUiTileBase + (UI_CELLS * 4);
  wire [31:0] ui_tile_index_full = (mem_addr - kUiTileBase) >> 2;
  wire [11:0] ui_tile_index = ui_tile_index_full[11:0];
  wire ui_cpu_tile_write =
      mem_valid && !mem_ready &&
      (mem_addr >= kUiTileBase) && (mem_addr < kUiTileEnd) &&
      (mem_wstrb != 4'b0000);

  // ------------------------------------------------------------
  // Button input handling
  // buttons[0] = S1 (select), buttons[1] = S2 (next)
  // We latch rising edges into button_events so firmware polling can't miss them.
  localparam [31:0] kButtonsAddr = 32'h6000_0008;
  reg [1:0] btn_s1_sync;
  reg [1:0] btn_s2_sync;
  wire btn_s1_pos = btn_s1_sync[0] & ~btn_s1_sync[1];
  wire btn_s2_pos = btn_s2_sync[0] & ~btn_s2_sync[1];
  wire [1:0] button_level = {btn_s2_sync[0], btn_s1_sync[0]};
  wire [1:0] button_pos = {btn_s2_pos, btn_s1_pos};
  reg [1:0] button_events;
  wire [1:0] button_events_now = button_events | button_pos;
  wire button_read =
      mem_valid && !mem_ready &&
      (mem_addr == kButtonsAddr) &&
      (mem_wstrb == 4'b0000);

  always @(posedge clk) begin
    if (!resetn) begin
      mem_ready <= 1'b0;
      mem_rdata <= 32'h0000_0000;
      mmio_reg <= 32'h0000_0000;
      // Start by clearing the UI tilemap after reset so the display comes up
      // blank quickly, even before firmware draws anything.
      ui_clear_active <= 1'b1;
      ui_clear_idx <= 12'd0;
      ui_ram_write_en <= 1'b0;
      ui_ram_write_addr <= 12'd0;
      ui_ram_write_data <= UI_BLANK;
      btn_s1_sync <= 2'b00;
      btn_s2_sync <= 2'b00;
      button_events <= 2'b00;
    end else begin
      mem_ready <= 1'b0;
      ui_ram_write_en <= 1'b0;

      btn_s1_sync <= {btn_s1_sync[0], buttons[0]};
      btn_s2_sync <= {btn_s2_sync[0], buttons[1]};
      button_events <= button_read ? 2'b00 : button_events_now;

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
        // Buttons: read latched edge events (auto-clears on read).
        else if (mem_addr == kButtonsAddr) begin
          mem_ready <= 1'b1;
          mem_rdata <= {22'd0, button_level, 6'd0, button_events_now};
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
        else if ((mem_addr >= kUiTileBase) && (mem_addr < kUiTileEnd)) begin
          mem_ready <= 1'b1;
          mem_rdata <= 32'h0000_0000;
          // Software writes a full 32-bit word (store word), so we can treat this
          // as a single 16-bit write.
          if (mem_wstrb != 4'b0000) begin
            ui_ram_write_en <= 1'b1;
            ui_ram_write_addr <= ui_tile_index;
            ui_ram_write_data <= mem_wdata[15:0];
          end
        end
        // Everything else: read as 0, ack immediately.
        else begin
          mem_ready <= 1'b1;
          mem_rdata <= 32'h0000_0000;
        end
      end

      // Background clear engine (one cell per cycle). Give CPU writes priority
      // so early firmware UI draws don't get dropped during the reset-clear.
      if (ui_clear_active && !ui_cpu_tile_write) begin
        ui_ram_write_en <= 1'b1;
        ui_ram_write_addr <= ui_clear_idx;
        ui_ram_write_data <= UI_BLANK;
        if (ui_clear_idx == (UI_CELLS[11:0] - 12'd1)) begin
          ui_clear_active <= 1'b0;
        end else begin
          ui_clear_idx <= ui_clear_idx + 12'd1;
        end
      end
    end
  end

endmodule
