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
  input             sd_miso,
  output reg        sd_cs_n,
  output            sd_clk,
  output            sd_mosi,
  output            uart_tx,
  output            trap,
  output reg [31:0] mmio_reg,

  // CHIP-8 memory loader port (byte writes into CHIP-8 RAM).
  output reg        chip8_mem_we,
  output reg [11:0] chip8_mem_addr,
  output reg [ 7:0] chip8_mem_write,

  // UI tilemap readout (for the video renderer).
  // Address is (row * 80) + col for an 80x45 grid (0..3599).
  input      [11:0] ui_read_addr,
  output     [15:0] ui_read_data,

  // ------------------------------------------------------------
  // Bring-up/debug signals (sticky until reset).
  //
  // These are meant to help debug "black screen" bring-up failures where we
  // don't know whether the CPU is actually executing firmware and whether the
  // UI tilemap is being updated.
  output reg        dbg_mmio_write_seen,
  output reg        dbg_ui_write_seen,
  output reg        dbg_ifetch0_seen,
  output reg [31:0] dbg_ifetch0_data,
  output reg        dbg_ifetch1_seen,
  output reg [31:0] dbg_ifetch1_data,
  output reg        dbg_ifetch2_seen,
  output reg [31:0] dbg_ifetch2_data,
  output reg        dbg_ifetch3_seen,
  output reg [31:0] dbg_ifetch3_data
);

  // PicoRV32 memory bus.
  wire        mem_valid;
  wire        mem_instr;
  reg         mem_ready;
  wire [31:0] mem_addr;
  wire [31:0] mem_wdata;
  wire [ 3:0] mem_wstrb;
  wire [31:0] mem_rdata;
  reg  [31:0] mmio_rdata;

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
  wire mem_ram_region = (mem_addr < 4 * MEM_WORDS);
  localparam integer MEM_ADDR_WIDTH = $clog2(MEM_WORDS);
  wire [MEM_ADDR_WIDTH-1:0] mem_word_addr = mem_addr[MEM_ADDR_WIDTH+1:2];
  wire [3:0] mem_ram_wstrb =
      (mem_valid && !mem_ready && mem_ram_region) ? mem_wstrb : 4'b0000;
  wire [31:0] mem_ram_rdata;
  assign mem_rdata = mem_ram_region ? mem_ram_rdata : mmio_rdata;

  picorv32_mem #(
    .MEM_WORDS(MEM_WORDS)
  ) u_mem (
    .clk(clk),
    .resetn(resetn),
    .addr(mem_word_addr),
    .wdata(mem_wdata),
    .wstrb(mem_ram_wstrb),
    .rdata(mem_ram_rdata)
  );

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

  // UI reads are always expected to be in-range (0..UI_CELLS-1). We clamp the
  // *address* to 0 above so the RAM never sees an out-of-range value, and we
  // avoid a combinational output mux here to keep the HDMI pixel path fast.
  assign ui_read_data = ui_ram_read_data;

  // Simple 1-cycle-latency memory responder (like picorv32/testbench_ez.v).
  localparam [31:0] kMmioRegAddr = 32'h6000_0000;
  localparam [31:0] kUiClearAddr = 32'h6000_0004;
  localparam [31:0] kUiTileBase = 32'h6100_0000;
  localparam [31:0] kUiTileEnd = kUiTileBase + (UI_CELLS * 4);
  localparam [31:0] kChip8MemBase = 32'h6200_0000;
  localparam [31:0] kChip8MemEnd = kChip8MemBase + 32'd4096;
  wire [31:0] ui_tile_index_full = (mem_addr - kUiTileBase) >> 2;
  wire [11:0] ui_tile_index = ui_tile_index_full[11:0];
  wire ui_cpu_tile_write =
      mem_valid && !mem_ready &&
      (mem_addr >= kUiTileBase) && (mem_addr < kUiTileEnd) &&
      (mem_wstrb != 4'b0000);

  // Synchronous RAMs (DPB) return data one cycle after the address is presented.
  // To satisfy PicoRV32's "mem_rdata valid when mem_ready is high", we insert
  // a one-cycle wait state for RAM reads. Writes can be acknowledged immediately.
  reg mem_ram_pending;

  // MMIO reads also need one cycle of latency for the same reason: mmio_rdata is
  // registered in this always block, so if we assert mem_ready in the same cycle
  // we *compute* mmio_rdata, PicoRV32 will sample the previous value.
  reg mem_mmio_pending;
  reg [31:0] mem_mmio_addr;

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

  // ------------------------------------------------------------
  // SD card SPI peripheral (very small MMIO-driven SPI master).
  // SPI mode 0: clock idle low, sample MISO on rising edge.
  //
  // Note: We intentionally keep this byte-at-a-time shifter local to the SoC
  // rather than using a general-purpose SPI IP. It has a very simple contract
  // with firmware (write a byte, poll busy, read the RX byte), and it has
  // proven to be robust on the Nano 20K SD-card wiring.
  localparam [31:0] kSdSpiCtrlAddr = 32'h6000_0010;  // bit0: cs_n
  localparam [31:0] kSdSpiXferAddr = 32'h6000_0014;  // write: tx byte, read: rx byte (bit31 busy)
  localparam [31:0] kUartTxAddr    = 32'h6000_0018;  // write: tx byte, read: bit0 ready, bit1 pending

  localparam [15:0] kSdSpiHalfDiv = 16'd200;  // ~74.25MHz / (2*200) ≈ 185kHz
  reg sd_spi_busy;
  reg [7:0] sd_spi_rx;

  // Use the same SPI master module as the (working) `nestang` project. This
  // avoids generating SD_SCK and sampling SD_DAT0 on the exact same FPGA clock
  // edge, which can be too tight after place-and-route.
  //
  // SD cards in SPI mode use mode 0 (CPOL=0, CPHA=0).
  localparam integer kSdSpiMode = 0;
  // Keep SD SPI slow during initialization (spec: <= 400 kHz until the card
  // leaves idle). Firmware can be taught to switch faster later if needed.
  localparam integer kSdSpiHalfDivSlow = 200;

  reg        sd_spi_tx_dv;
  reg  [7:0] sd_spi_tx_byte;
  wire       sd_spi_tx_ready;
  wire [7:0] sd_spi_rx_byte;
  wire       sd_spi_clk_w;
  wire       sd_spi_mosi_w;

  // Transfer sequencer: pulse TX_DV when ready, then wait for TX_Ready to go
  // low (accepted) and high again (done).
  reg  [1:0] sd_spi_state;
  reg        sd_spi_tx_ready_d1;
  localparam [1:0] kSdSpiIdle = 2'd0;
  localparam [1:0] kSdSpiPulse = 2'd1;
  localparam [1:0] kSdSpiWaitLow = 2'd2;
  localparam [1:0] kSdSpiWaitHigh = 2'd3;

  SPI_Master #(
    .SPI_MODE(kSdSpiMode),
    .CLKS_PER_HALF_BIT(kSdSpiHalfDivSlow)
  ) u_sd_spi (
    .i_Rst_L(resetn),
    .i_Clk(clk),
    .i_TX_Byte(sd_spi_tx_byte),
    .i_TX_DV(sd_spi_tx_dv),
    .o_TX_Ready(sd_spi_tx_ready),
    .o_RX_DV(),
    .o_RX_Byte(sd_spi_rx_byte),
    .o_SPI_Clk(sd_spi_clk_w),
    .i_SPI_MISO(sd_miso),
    .o_SPI_MOSI(sd_spi_mosi_w)
  );

  assign sd_clk = sd_spi_clk_w;
  assign sd_mosi = sd_spi_mosi_w;

  // ------------------------------------------------------------
  // UART TX (debug prints from firmware on real hardware).
  //
  // This is intentionally minimal: firmware writes bytes to kUartTxAddr and
  // polls bit0 (ready) to avoid overruns.
  reg        uart_pending;
  reg  [7:0] uart_data;
  reg        uart_valid;
  wire       uart_ready;

  uart_tx #(
    // SoC runs on pix_clk (1280x720@60) which is 74.25 MHz.
    .CLK_HZ(74250000),
    .BAUD(115200)
  ) u_uart_tx (
    .clk(clk),
    .resetn(resetn),
    .data(uart_data),
    .valid(uart_valid),
    .ready(uart_ready),
    .tx(uart_tx)
  );

  always @(posedge clk) begin
    if (!resetn) begin
      mem_ready <= 1'b0;
      mem_ram_pending <= 1'b0;
      mem_mmio_pending <= 1'b0;
      mem_mmio_addr <= 32'h0000_0000;
      mmio_rdata <= 32'h0000_0000;
      mmio_reg <= 32'h0000_0000;
      chip8_mem_we <= 1'b0;
      chip8_mem_addr <= 12'd0;
      chip8_mem_write <= 8'h00;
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

      sd_cs_n <= 1'b1;
      sd_spi_busy <= 1'b0;
      sd_spi_rx <= 8'hFF;
      sd_spi_tx_dv <= 1'b0;
      sd_spi_tx_byte <= 8'hFF;
      sd_spi_state <= kSdSpiIdle;
      sd_spi_tx_ready_d1 <= 1'b0;

      uart_pending <= 1'b0;
      uart_data <= 8'h00;
      uart_valid <= 1'b0;

      dbg_mmio_write_seen <= 1'b0;
      dbg_ui_write_seen <= 1'b0;
      dbg_ifetch0_seen <= 1'b0;
      dbg_ifetch0_data <= 32'h0000_0000;
      dbg_ifetch1_seen <= 1'b0;
      dbg_ifetch1_data <= 32'h0000_0000;
      dbg_ifetch2_seen <= 1'b0;
      dbg_ifetch2_data <= 32'h0000_0000;
      dbg_ifetch3_seen <= 1'b0;
      dbg_ifetch3_data <= 32'h0000_0000;
    end else begin
      mem_ready <= 1'b0;
      // Keep the last MMIO read value until updated by the next read.
      ui_ram_write_en <= 1'b0;
      chip8_mem_we <= 1'b0;
      uart_valid <= 1'b0;
      sd_spi_tx_dv <= 1'b0;
      sd_spi_tx_ready_d1 <= sd_spi_tx_ready;

      btn_s1_sync <= {btn_s1_sync[0], buttons[0]};
      btn_s2_sync <= {btn_s2_sync[0], buttons[1]};
      button_events <= button_read ? 2'b00 : button_events_now;

      // SD SPI transfer sequencer (using SPI_Master).
      case (sd_spi_state)
        kSdSpiIdle: begin end
        kSdSpiPulse: begin
          if (sd_spi_tx_ready) begin
            sd_spi_tx_dv <= 1'b1;  // one-cycle pulse
            sd_spi_state <= kSdSpiWaitLow;
          end
        end
        kSdSpiWaitLow: begin
          if (!sd_spi_tx_ready) begin
            sd_spi_state <= kSdSpiWaitHigh;
          end
        end
        kSdSpiWaitHigh: begin
          if (sd_spi_tx_ready && !sd_spi_tx_ready_d1) begin
            sd_spi_rx <= sd_spi_rx_byte;
            sd_spi_busy <= 1'b0;
            sd_spi_state <= kSdSpiIdle;
          end
        end
        default: begin
          sd_spi_state <= kSdSpiIdle;
        end
      endcase

      // UART: send pending byte when transmitter is ready.
      if (uart_pending && uart_ready) begin
        uart_valid <= 1'b1;
        uart_pending <= 1'b0;
      end

      // Complete any pending RAM read (1-cycle latency).
      if (mem_ram_pending) begin
        mem_ready <= 1'b1;
        mem_ram_pending <= 1'b0;
      end else if (mem_mmio_pending) begin
        // Complete a pending MMIO read (1-cycle latency).
        mem_ready <= 1'b1;
        mem_mmio_pending <= 1'b0;
      end else if (mem_valid && !mem_ready) begin
        // RAM/ROM region.
        if (mem_ram_region) begin
          if (mem_wstrb != 4'b0000) begin
            // Writes can be acknowledged immediately.
            mem_ready <= 1'b1;
          end else begin
            // Reads: wait one cycle for the DPB output to update.
            mem_ram_pending <= 1'b1;
          end
        end
        // MMIO: debug register at 0x6000_0000.
        else if (mem_addr == kMmioRegAddr) begin
          if (mem_wstrb != 4'b0000) begin
            mem_ready <= 1'b1;
            dbg_mmio_write_seen <= 1'b1;
            mmio_rdata <= mmio_reg;
          end
          if (mem_wstrb[0]) mmio_reg[ 7: 0] <= mem_wdata[ 7: 0];
          if (mem_wstrb[1]) mmio_reg[15: 8] <= mem_wdata[15: 8];
          if (mem_wstrb[2]) mmio_reg[23:16] <= mem_wdata[23:16];
          if (mem_wstrb[3]) mmio_reg[31:24] <= mem_wdata[31:24];
          if (mem_wstrb == 4'b0000) begin
            mmio_rdata <= mmio_reg;
            mem_mmio_pending <= 1'b1;
            mem_mmio_addr <= mem_addr;
          end
        end
        // CHIP-8 memory loader window: 0x6200_0000 + byte offset.
        // Intended for firmware ROM loading while the CHIP-8 core is held in reset.
        else if ((mem_addr >= kChip8MemBase) && (mem_addr < kChip8MemEnd)) begin
          mem_ready <= 1'b1;
          if (mem_wstrb != 4'b0000) begin
            chip8_mem_we <= 1'b1;
            // PicoRV32's external bus is word-addressed. For sub-word stores it
            // keeps mem_addr[1:0]=0 and uses mem_wstrb to select the byte lane.
            // Reconstruct the intended byte address as:
            //   byte_addr = mem_addr + lane_offset
            // where lane_offset is 0..3 depending on which mem_wstrb bit is set.
            if (mem_wstrb[0]) begin
              chip8_mem_addr <= mem_addr[11:0] + 12'd0;
              chip8_mem_write <= mem_wdata[ 7: 0];
            end else if (mem_wstrb[1]) begin
              chip8_mem_addr <= mem_addr[11:0] + 12'd1;
              chip8_mem_write <= mem_wdata[15: 8];
            end else if (mem_wstrb[2]) begin
              chip8_mem_addr <= mem_addr[11:0] + 12'd2;
              chip8_mem_write <= mem_wdata[23:16];
            end else begin
              chip8_mem_addr <= mem_addr[11:0] + 12'd3;
              chip8_mem_write <= mem_wdata[31:24];
            end
          end
        end
        // Buttons: read latched edge events (auto-clears on read).
        else if (mem_addr == kButtonsAddr) begin
          if (mem_wstrb == 4'b0000) begin
            mmio_rdata <= {22'd0, button_level, 6'd0, button_events_now};
            mem_mmio_pending <= 1'b1;
            mem_mmio_addr <= mem_addr;
          end else begin
            mem_ready <= 1'b1;
          end
        end
        // SD SPI control (chip select).
        else if (mem_addr == kSdSpiCtrlAddr) begin
          if (mem_wstrb != 4'b0000) begin
            mem_ready <= 1'b1;
            mmio_rdata <= {29'd0, sd_spi_busy, sd_miso, sd_cs_n};
            sd_cs_n <= mem_wdata[0];
          end else begin
            mmio_rdata <= {29'd0, sd_spi_busy, sd_miso, sd_cs_n};
            mem_mmio_pending <= 1'b1;
            mem_mmio_addr <= mem_addr;
          end
        end
        // SD SPI transfer (byte).
        else if (mem_addr == kSdSpiXferAddr) begin
          if (!sd_spi_busy && (mem_wstrb != 4'b0000)) begin
            mem_ready <= 1'b1;
            mmio_rdata <= {sd_spi_busy, 23'd0, sd_spi_rx};
            sd_spi_busy <= 1'b1;
            sd_spi_tx_byte <= mem_wdata[7:0];
            sd_spi_state <= kSdSpiPulse;
          end else if (mem_wstrb == 4'b0000) begin
            mmio_rdata <= {sd_spi_busy, 23'd0, sd_spi_rx};
            mem_mmio_pending <= 1'b1;
            mem_mmio_addr <= mem_addr;
          end else begin
            mem_ready <= 1'b1;
            mmio_rdata <= {sd_spi_busy, 23'd0, sd_spi_rx};
          end
        end
        // UART TX.
        else if (mem_addr == kUartTxAddr) begin
          if (mem_wstrb != 4'b0000) begin
            mem_ready <= 1'b1;
            mmio_rdata <= {30'd0, uart_pending, uart_ready};
            uart_data <= mem_wdata[7:0];
            uart_pending <= 1'b1;
          end else begin
            mmio_rdata <= {30'd0, uart_pending, uart_ready};
            mem_mmio_pending <= 1'b1;
            mem_mmio_addr <= mem_addr;
          end
        end
        // UI control: clear tilemap (write) / read busy status.
        else if (mem_addr == kUiClearAddr) begin
          if (mem_wstrb != 4'b0000) begin
            mem_ready <= 1'b1;
            mmio_rdata <= {31'd0, ui_clear_active};
            ui_clear_active <= 1'b1;
            ui_clear_idx <= 12'd0;
          end else begin
            mmio_rdata <= {31'd0, ui_clear_active};
            mem_mmio_pending <= 1'b1;
            mem_mmio_addr <= mem_addr;
          end
        end
        // UI tilemap: 0x6100_0000 + idx*4, low 16 bits hold {attr,ch}.
        else if ((mem_addr >= kUiTileBase) && (mem_addr < kUiTileEnd)) begin
          mem_ready <= 1'b1;
          // Software writes a full 32-bit word (store word), so we can treat this
          // as a single 16-bit write.
          if (mem_wstrb != 4'b0000) begin
            dbg_ui_write_seen <= 1'b1;
            ui_ram_write_en <= 1'b1;
            ui_ram_write_addr <= ui_tile_index;
            ui_ram_write_data <= mem_wdata[15:0];
          end
        end
        // Everything else: read as 0, ack immediately.
        else begin
          if (mem_wstrb == 4'b0000) begin
            mmio_rdata <= 32'h0000_0000;
            mem_mmio_pending <= 1'b1;
            mem_mmio_addr <= mem_addr;
          end else begin
            mem_ready <= 1'b1;
          end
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

      // Instruction-fetch debug capture.
      //
      // Capture the first few instruction words fetched from addresses 0..3
      // (word addressed) at the moment the transfer completes (mem_valid &&
      // mem_ready), matching PicoRV32's timing requirements.
      if (mem_valid && mem_ready && mem_instr && mem_ram_region) begin
        case (mem_word_addr)
          {MEM_ADDR_WIDTH{1'b0}}: begin
            if (!dbg_ifetch0_seen) begin
              dbg_ifetch0_seen <= 1'b1;
              dbg_ifetch0_data <= mem_rdata;
            end
          end
          {{(MEM_ADDR_WIDTH-1){1'b0}}, 1'b1}: begin
            if (!dbg_ifetch1_seen) begin
              dbg_ifetch1_seen <= 1'b1;
              dbg_ifetch1_data <= mem_rdata;
            end
          end
          {{(MEM_ADDR_WIDTH-2){1'b0}}, 2'b10}: begin
            if (!dbg_ifetch2_seen) begin
              dbg_ifetch2_seen <= 1'b1;
              dbg_ifetch2_data <= mem_rdata;
            end
          end
          {{(MEM_ADDR_WIDTH-2){1'b0}}, 2'b11}: begin
            if (!dbg_ifetch3_seen) begin
              dbg_ifetch3_seen <= 1'b1;
              dbg_ifetch3_data <= mem_rdata;
            end
          end
          default: begin end
        endcase
      end
    end
  end

endmodule
