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
  parameter integer MEM_WORDS = 4096  // 4096 words = 16 KiB
) (
  input         clk,
  input         resetn,
  output        trap,
  output reg [31:0] mmio_reg
);

  // PicoRV32 memory bus.
  wire        mem_valid;
  wire        mem_instr;
  reg         mem_ready;
  wire [31:0] mem_addr;
  wire [31:0] mem_wdata;
  wire [ 3:0] mem_wstrb;
  reg  [31:0] mem_rdata;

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
    .mem_rdata(mem_rdata)
  );

  // On-chip memory (word addressed via mem_addr >> 2).
  reg [31:0] memory [0:MEM_WORDS-1];

  integer i;
  initial begin
    for (i = 0; i < MEM_WORDS; i = i + 1) begin
      memory[i] = 32'h0000_0000;
    end

    // Small ROM program:
    //   x1 = 0x60000000
    //   x2 = 'H'
    //   *(uint32_t*)x1 = x2
    //   loop: store 'H' forever
    //
    // Encodings:
    //   lui  x1,0x60000      0x600000B7
    //   addi x2,x0,0x48      0x04800113
    //   sw   x2,0(x1)        0x0020A023
    //   jal  x0,-4           0xFFDFF06F
    memory[0] = 32'h6000_00B7;
    memory[1] = 32'h0480_0113;
    memory[2] = 32'h0020_A023;
    memory[3] = 32'hFFDF_F06F;
  end

  // Simple 1-cycle-latency memory responder (like picorv32/testbench_ez.v).
  localparam [31:0] kMmioRegAddr = 32'h6000_0000;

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
        // Everything else: read as 0, ack immediately.
        else begin
          mem_ready <= 1'b1;
          mem_rdata <= 32'h0000_0000;
        end
      end
    end
  end

endmodule

