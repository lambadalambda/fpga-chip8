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
  input         clk,
  input         resetn,
  output        trap,
  output reg [31:0] mmio_reg,

  // Overlay framebuffer readout (used by video logic).
  input      [5:0] overlay_read_x,
  input      [4:0] overlay_read_y,
  output            overlay_read_pixel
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

  // Small overlay framebuffer (64x32 1bpp), for drawing a menu/UI.
  // We keep it separate from the CHIP-8 framebuffer so the SoC can draw without
  // interfering with the emulator state.
  reg [63:0] overlay_rows [0:31];

  integer i;
  initial begin
    for (i = 0; i < MEM_WORDS; i = i + 1) begin
      memory[i] = 32'h0000_0000;
    end
    for (i = 0; i < 32; i = i + 1) begin
      overlay_rows[i] = 64'h0000_0000_0000_0000;
    end

    // Firmware image (generated from firmware/build/chip8_menu.bin).
    // This file is created by `tools/gen_picorv32_fw_init.py` and ignored by git.
    `include "picorv32_fw_init.vh"
  end

  // Read a single overlay pixel (combinational).
  assign overlay_read_pixel = overlay_rows[overlay_read_y][63 - overlay_read_x];

  // Simple 1-cycle-latency memory responder (like picorv32/testbench_ez.v).
  localparam [31:0] kMmioRegAddr = 32'h6000_0000;
  localparam [31:0] kOverlayPixelAddr = 32'h6000_0004;
  localparam [31:0] kOverlayClearAddr = 32'h6000_0008;

  always @(posedge clk) begin
    if (!resetn) begin
      mem_ready <= 1'b0;
      mem_rdata <= 32'h0000_0000;
      mmio_reg <= 32'h0000_0000;
    end else begin
      mem_ready <= 1'b0;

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
        // Overlay pixel write: pack {val,y,x} into one word.
        //   bits[5:0]   x (0..63)
        //   bits[10:6]  y (0..31)
        //   bit [11]    value (1=on, 0=off)
        else if (mem_addr == kOverlayPixelAddr) begin
          mem_ready <= 1'b1;
          mem_rdata <= 32'h0000_0000;
          if (mem_wstrb != 4'b0000) begin
            overlay_rows[mem_wdata[10:6]][63 - mem_wdata[5:0]] <= mem_wdata[11];
          end
        end
        // Overlay clear (write any non-zero strobe).
        else if (mem_addr == kOverlayClearAddr) begin
          mem_ready <= 1'b1;
          mem_rdata <= 32'h0000_0000;
          if (mem_wstrb != 4'b0000) begin
            for (i = 0; i < 32; i = i + 1) begin
              overlay_rows[i] <= 64'h0000_0000_0000_0000;
            end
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
