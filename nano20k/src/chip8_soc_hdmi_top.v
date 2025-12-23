module chip8_soc_hdmi_top #(
  parameter integer DEBUG_OVERLAY = 0
) (
  input             I_clk,         // 27MHz
  input             I_rst,
  input             I_key,
  input             I_sd_dat0,      // SD DAT0 (MISO in SPI mode)
  output            O_sd_dat1,      // SD DAT1 (drive high in SPI mode)
  output            O_sd_dat2,      // SD DAT2 (drive high in SPI mode)
  output      [4:0] O_led,
  output            running,
  output            O_tmds_clk_p,
  output            O_tmds_clk_n,
  output      [2:0] O_tmds_data_p,  // {r,g,b}
  output      [2:0] O_tmds_data_n,
  output            O_sd_clk,       // SD CLK (SPI SCK)
  output            O_sd_cmd,       // SD CMD (SPI MOSI)
  output            O_sd_cs_n,      // SD DAT3 (SPI CS, active low)
  output            O_uart_tx       // UART TX (debug)
);

  // In SPI mode, SD DAT1/DAT2 are unused, but they must be high (pulled up)
  // for reliable operation on some cards/boards.
  assign O_sd_dat1 = 1'b1;
  assign O_sd_dat2 = 1'b1;

  // SD DAT3 is used as CS (active low) in SPI mode.

  // ------------------------------------------------------------
  // HDMI clocking (from hdmi_example, kept as-is)
  wire serial_clk;
  wire pll_lock;
  // No external reset button needed for now; use PLL lock as the global reset.
  // (The CPU/SoC each have their own reset stretch counters below.)
  wire hdmi4_rst_n = pll_lock;

  wire pix_clk;

  TMDS_rPLL u_tmds_rpll (
    .clkin(I_clk),
    .clkout(serial_clk),
    .lock(pll_lock)
  );

  CLKDIV u_clkdiv (
    .RESETN(hdmi4_rst_n),
    .HCLKIN(serial_clk), // clk x5
    .CLKOUT(pix_clk),    // clk x1
    .CALIB(1'b1)
  );
  defparam u_clkdiv.DIV_MODE = "5";
  defparam u_clkdiv.GSREN = "false";

  // ------------------------------------------------------------
  // Video timing (re-use testpattern module for stable 720p timings)
  wire        tp_vs_in;
  wire        tp_hs_in;
  wire        tp_de_in;
  wire [7:0]  tp_data_r;
  wire [7:0]  tp_data_g;
  wire [7:0]  tp_data_b;

  testpattern testpattern_inst (
    .I_pxl_clk  (pix_clk),
    .I_rst_n    (hdmi4_rst_n),
    .I_mode     (3'd0),
    .I_single_r (8'd0),
    .I_single_g (8'd0),
    .I_single_b (8'd0),

    // 1280x720@60 (same parameters as hdmi_example)
    .I_h_total  (12'd1650),
    .I_h_sync   (12'd40),
    .I_h_bporch (12'd220),
    .I_h_res    (12'd1280),
    .I_v_total  (12'd750),
    .I_v_sync   (12'd5),
    .I_v_bporch (12'd20),
    .I_v_res    (12'd720),
    .I_hs_pol   (1'b1),
    .I_vs_pol   (1'b1),

    .O_de       (tp_de_in),
    .O_hs       (tp_hs_in),
    .O_vs       (tp_vs_in),
    .O_data_r   (tp_data_r),
    .O_data_g   (tp_data_g),
    .O_data_b   (tp_data_b)
  );

  // Track active pixel coordinates based on the *output* DE/VS signals (already delayed inside
  // testpattern), so the CHIP-8 pixel data lines up with the sync signals.
  reg de_d1;
  reg vs_d1;
  wire de_pos = ~de_d1 & tp_de_in;
  wire de_neg = de_d1 & ~tp_de_in;
  wire vs_pos = ~vs_d1 & tp_vs_in;

  reg [11:0] active_x;
  reg [11:0] active_y;

  always @(posedge pix_clk or negedge hdmi4_rst_n) begin
    if (!hdmi4_rst_n) begin
      de_d1 <= 1'b0;
      vs_d1 <= 1'b0;
      active_x <= 12'd0;
      active_y <= 12'd0;
    end else begin
      de_d1 <= tp_de_in;
      vs_d1 <= tp_vs_in;

      if (vs_pos) begin
        active_y <= 12'd0;
      end else if (de_neg) begin
        active_y <= active_y + 12'd1;
      end

      if (de_pos) begin
        active_x <= 12'd0;
      end else if (tp_de_in) begin
        active_x <= active_x + 12'd1;
      end
    end
  end

  // ------------------------------------------------------------
  // CHIP-8 core
  wire [15:0] key_state = 16'h0000;
  wire vblank = vs_pos;  // 1-cycle pulse at ~60Hz

  // ------------------------------------------------------------
  // PicoRV32 SoC (future: SD card + ROM loader + menus)
  wire soc_trap;
  wire [31:0] soc_mmio_reg;
  wire [15:0] soc_ui_read_data;
  wire [11:0] soc_ui_read_addr;
  wire soc_chip8_mem_we;
  wire [11:0] soc_chip8_mem_addr;
  wire [7:0] soc_chip8_mem_write;
  wire soc_dbg_mmio_write_seen;
  wire soc_dbg_ui_write_seen;
  wire soc_dbg_ifetch0_seen;
  wire [31:0] soc_dbg_ifetch0_data;
  wire soc_dbg_ifetch1_seen;
  wire [31:0] soc_dbg_ifetch1_data;
  wire soc_dbg_ifetch2_seen;
  wire [31:0] soc_dbg_ifetch2_data;
  wire soc_dbg_ifetch3_seen;
  wire [31:0] soc_dbg_ifetch3_data;

  // CHIP-8 framebuffer coordinates (used both for CHIP-8 pixels and the SoC overlay).
  wire [6:0] chip_x;
  wire [5:0] chip_y;

  // Aspect mode (square pixels vs 4:3-stretched pixels).
  // Controlled by SoC firmware via soc_mmio_reg[0] and applied on vblank so it
  // doesn't change mid-frame.
  reg aspect_4_3;
  reg aspect_toggle_pending;

  // NOTE: The CHIP-8 CPU reset is synchronous. Our pixel clock only starts once the PLL
  // locks and the clock divider is released, so a raw reset based on `hdmi4_rst_n` would
  // deassert before the CPU ever sees a clock edge. Hold reset high for a few pix_clk
  // cycles after `hdmi4_rst_n` is released so the CPU always comes up in a known state.
  reg [7:0] cpu_reset_cnt;
  reg cpu_reset;
  reg soc_run_d1;
  reg soc_chip8_reset_req_d1;
  wire soc_chip8_reset_pos = soc_mmio_reg[1] & ~soc_chip8_reset_req_d1;
  wire soc_run = soc_mmio_reg[2];
  wire soc_run_pos = soc_run & ~soc_run_d1;
  always @(posedge pix_clk or negedge hdmi4_rst_n) begin
    if (!hdmi4_rst_n) begin
      cpu_reset_cnt <= 8'd64;
      cpu_reset <= 1'b1;
      soc_run_d1 <= 1'b0;
      soc_chip8_reset_req_d1 <= 1'b0;
    end else begin
      soc_run_d1 <= soc_run;
      soc_chip8_reset_req_d1 <= soc_mmio_reg[1];

      // Hold the CHIP-8 core in reset until firmware has loaded a ROM and
      // explicitly requests it to run (soc_mmio_reg[2]).
      if (!soc_run) begin
        cpu_reset_cnt <= 8'd64;
        cpu_reset <= 1'b1;
      end else if (soc_run_pos || soc_chip8_reset_pos) begin
        cpu_reset_cnt <= 8'd64;
        cpu_reset <= 1'b1;
      end else if (cpu_reset_cnt != 0) begin
        cpu_reset_cnt <= cpu_reset_cnt - 8'd1;
        cpu_reset <= 1'b1;
      end else begin
        cpu_reset <= 1'b0;
      end
    end
  end

  // ------------------------------------------------------------
  // Keep the reset low for a few cycles for the same reason as the CHIP-8 CPU.
  // SD cards can take a noticeable amount of time after power-up before they
  // respond correctly to the SPI init sequence. Hold the SoC in reset longer
  // so firmware doesn't start poking the SD interface too early.
  reg [23:0] soc_reset_cnt;
  reg soc_resetn;
  always @(posedge pix_clk or negedge hdmi4_rst_n) begin
    if (!hdmi4_rst_n) begin
      // ~100ms at 74.25 MHz.
      soc_reset_cnt <= 24'd7425000;
      soc_resetn <= 1'b0;
    end else if (soc_reset_cnt != 0) begin
      soc_reset_cnt <= soc_reset_cnt - 24'd1;
      soc_resetn <= 1'b0;
    end else begin
      soc_resetn <= 1'b1;
    end
  end

  picorv32_soc u_soc (
    .clk(pix_clk),
    .resetn(soc_resetn),
    .buttons({I_rst, I_key}),
    .sd_miso(I_sd_dat0),
    .sd_cs_n(O_sd_cs_n),
    .sd_clk(O_sd_clk),
    .sd_mosi(O_sd_cmd),
    .uart_tx(O_uart_tx),
    .trap(soc_trap),
    .mmio_reg(soc_mmio_reg),
    .chip8_mem_we(soc_chip8_mem_we),
    .chip8_mem_addr(soc_chip8_mem_addr),
    .chip8_mem_write(soc_chip8_mem_write),
    .ui_read_addr(soc_ui_read_addr),
    .ui_read_data(soc_ui_read_data),
    .dbg_mmio_write_seen(soc_dbg_mmio_write_seen),
    .dbg_ui_write_seen(soc_dbg_ui_write_seen),
    .dbg_ifetch0_seen(soc_dbg_ifetch0_seen),
    .dbg_ifetch0_data(soc_dbg_ifetch0_data),
    .dbg_ifetch1_seen(soc_dbg_ifetch1_seen),
    .dbg_ifetch1_data(soc_dbg_ifetch1_data),
    .dbg_ifetch2_seen(soc_dbg_ifetch2_seen),
    .dbg_ifetch2_data(soc_dbg_ifetch2_data),
    .dbg_ifetch3_seen(soc_dbg_ifetch3_seen),
    .dbg_ifetch3_data(soc_dbg_ifetch3_data)
  );

  always @(posedge pix_clk or negedge hdmi4_rst_n) begin
    if (!hdmi4_rst_n) begin
      aspect_4_3 <= 1'b0;
      aspect_toggle_pending <= 1'b0;
    end else begin
      if (soc_mmio_reg[0] != aspect_4_3) begin
        aspect_toggle_pending <= 1'b1;
      end
      if (vblank && aspect_toggle_pending) begin
        aspect_4_3 <= soc_mmio_reg[0];
        aspect_toggle_pending <= 1'b0;
      end
    end
  end

  wire [11:0] mem_addr;
  wire [7:0] mem_read;
  wire mem_we;
  wire [7:0] mem_write;

  wire disp_clear;
  wire disp_scroll_we;
  wire [1:0] disp_scroll_dir;
  wire [3:0] disp_scroll_n;
  wire disp_draw_we;
  wire [6:0] disp_draw_x;
  wire [5:0] disp_draw_y;
  wire [7:0] disp_draw_byte;
  wire disp_draw_collision;
  wire disp_busy;
  wire disp_hires;

  wire key_wait;
  wire [3:0] key_wait_reg;

  cpu u_cpu (
    .clk(pix_clk),
    .reset(cpu_reset),
    .key_state(key_state),
    .vblank(vblank),
    .mem_addr(mem_addr),
    .mem_read(mem_read),
    .mem_we(mem_we),
    .mem_write(mem_write),
    .disp_clear(disp_clear),
    .disp_scroll_we(disp_scroll_we),
    .disp_scroll_dir(disp_scroll_dir),
    .disp_scroll_n(disp_scroll_n),
    .disp_draw_we(disp_draw_we),
    .disp_draw_x(disp_draw_x),
    .disp_draw_y(disp_draw_y),
    .disp_draw_byte(disp_draw_byte),
    .disp_draw_collision(disp_draw_collision),
    .disp_busy(disp_busy),
    .disp_hires(disp_hires),
    .key_wait(key_wait),
    .key_wait_reg(key_wait_reg)
  );

  // While the CHIP-8 core is held in reset (soc_run=0), the PicoRV32 firmware
  // can write bytes into CHIP-8 RAM via the SoC loader port.
  wire chip8_loading = ~soc_run;
  wire [11:0] mem_addr_mux = chip8_loading ? soc_chip8_mem_addr : mem_addr;
  wire mem_we_mux = chip8_loading ? soc_chip8_mem_we : mem_we;
  wire [7:0] mem_write_mux = chip8_loading ? soc_chip8_mem_write : mem_write;

  chip8_memory #(
    .USE_DPB(1)
  ) u_mem (
    .clk(pix_clk),
    .addr(mem_addr_mux),
    .dout(mem_read),
    .we(mem_we_mux),
    .din(mem_write_mux)
  );

  // ------------------------------------------------------------
  // Display / pixel mapping
  // Two display modes:
  // - Square pixels: 16x16 scaling in lores, 8x8 scaling in hires (both use 1024x512).
  // - 4:3 mode: non-square pixels (lores: 14x21 = 896x672, hires: 6x9 = 768x576).
  localparam [11:0] kSqXStart = 12'd128;
  localparam [11:0] kSqXEnd   = 12'd1152;  // 128 + 1024
  localparam [11:0] kSqYStart = 12'd104;
  localparam [11:0] kSqYEnd   = 12'd616;   // 104 + 512

  localparam [11:0] k43XStart = 12'd192;
  localparam [11:0] k43XEnd   = 12'd1088;  // 192 + 896
  localparam [11:0] k43YStart = 12'd24;
  localparam [11:0] k43YEnd   = 12'd696;   // 24 + 672
  localparam [7:0]  k43XScale = 8'd14;
  localparam [7:0]  k43YScale = 8'd21;

  localparam [11:0] k43HiXStart = 12'd256;
  localparam [11:0] k43HiXEnd   = 12'd1024; // 256 + 768
  localparam [11:0] k43HiYStart = 12'd72;
  localparam [11:0] k43HiYEnd   = 12'd648;  // 72 + 576
  localparam [7:0]  k43HiXScale = 8'd6;
  localparam [7:0]  k43HiYScale = 8'd9;

  wire in_chip_sq =
      (active_x >= kSqXStart) && (active_x < kSqXEnd) &&
      (active_y >= kSqYStart) && (active_y < kSqYEnd);

  wire in_chip_43_lo =
      (active_x >= k43XStart) && (active_x < k43XEnd) &&
      (active_y >= k43YStart) && (active_y < k43YEnd);

  wire in_chip_43_hi =
      (active_x >= k43HiXStart) && (active_x < k43HiXEnd) &&
      (active_y >= k43HiYStart) && (active_y < k43HiYEnd);

  wire in_chip_43 = disp_hires ? in_chip_43_hi : in_chip_43_lo;

  wire in_chip_region = aspect_4_3 ? in_chip_43 : in_chip_sq;

  // NOTE: Use explicit bit slices instead of shifts so synthesis can't accidentally
  // narrow intermediates and cause wrap/duplication artifacts.
  wire [11:0] chip_x_off_sq = active_x - kSqXStart;  // 0..1023 when in_chip_sq
  wire [11:0] chip_y_off_sq = active_y - kSqYStart;  // 0..511 when in_chip_sq
  wire [6:0] chip_x_sq = disp_hires ? chip_x_off_sq[9:3] : {1'b0, chip_x_off_sq[9:4]};
  wire [5:0] chip_y_sq = disp_hires ? chip_y_off_sq[8:3] : {1'b0, chip_y_off_sq[8:4]};

  // 4:3 mapping: avoid `/` operators (dividers are huge in FPGA logic) by
  // tracking chip_x/chip_y with small counters.
  wire [11:0] chip_x_start_43 = disp_hires ? k43HiXStart : k43XStart;
  wire [11:0] chip_x_end_43   = disp_hires ? k43HiXEnd   : k43XEnd;
  wire [11:0] chip_y_start_43 = disp_hires ? k43HiYStart : k43YStart;
  wire [11:0] chip_y_end_43   = disp_hires ? k43HiYEnd   : k43YEnd;
  wire [4:0] chip_x_scale_43 = disp_hires ? 5'd6  : 5'd14;
  wire [4:0] chip_y_scale_43 = disp_hires ? 5'd9  : 5'd21;

  reg [6:0] chip_x_43;
  reg [5:0] chip_y_43;
  reg [4:0] chip_x_43_sub;
  reg [4:0] chip_y_43_sub;

  always @(posedge pix_clk or negedge hdmi4_rst_n) begin
    if (!hdmi4_rst_n) begin
      chip_x_43 <= 7'd0;
      chip_y_43 <= 6'd0;
      chip_x_43_sub <= 5'd0;
      chip_y_43_sub <= 5'd0;
    end else begin
      // Vertical: advance once per active line (on de falling edge).
      if (vs_pos) begin
        chip_y_43 <= 6'd0;
        chip_y_43_sub <= 5'd0;
      end else if (de_neg) begin
        if (active_y == (chip_y_start_43 - 12'd1)) begin
          chip_y_43 <= 6'd0;
          chip_y_43_sub <= 5'd0;
        end else if ((active_y >= (chip_y_start_43 - 12'd1)) && (active_y < (chip_y_end_43 - 12'd1))) begin
          if (chip_y_43_sub == (chip_y_scale_43 - 5'd1)) begin
            chip_y_43_sub <= 5'd0;
            chip_y_43 <= chip_y_43 + 6'd1;
          end else begin
            chip_y_43_sub <= chip_y_43_sub + 5'd1;
          end
        end else begin
          chip_y_43 <= 6'd0;
          chip_y_43_sub <= 5'd0;
        end
      end

      // Horizontal: advance once per active pixel (while de is high).
      if (de_pos) begin
        chip_x_43 <= 7'd0;
        chip_x_43_sub <= 5'd0;
      end else if (tp_de_in) begin
        if (active_x == (chip_x_start_43 - 12'd1)) begin
          chip_x_43 <= 7'd0;
          chip_x_43_sub <= 5'd0;
        end else if ((active_x >= (chip_x_start_43 - 12'd1)) && (active_x < (chip_x_end_43 - 12'd1))) begin
          if (chip_x_43_sub == (chip_x_scale_43 - 5'd1)) begin
            chip_x_43_sub <= 5'd0;
            chip_x_43 <= chip_x_43 + 7'd1;
          end else begin
            chip_x_43_sub <= chip_x_43_sub + 5'd1;
          end
        end else begin
          chip_x_43 <= 7'd0;
          chip_x_43_sub <= 5'd0;
        end
      end
    end
  end

  assign chip_x = in_chip_region ? (aspect_4_3 ? chip_x_43 : chip_x_sq) : 7'd0;
  assign chip_y = in_chip_region ? (aspect_4_3 ? chip_y_43 : chip_y_sq) : 6'd0;

  // Pipeline CHIP-8 read coordinates by one cycle. This shortens the critical
  // path through the display RAM read on the 74.25MHz pixel clock.
  reg [6:0] chip_x_d1;
  reg [5:0] chip_y_d1;
  reg in_chip_region_d1;

  wire disp_pixel_on;

  chip8_display u_display (
    .clk(pix_clk),
    .clear(disp_clear),
    .hires(disp_hires),
    .scroll_we(disp_scroll_we),
    .scroll_dir(disp_scroll_dir),
    .scroll_n(disp_scroll_n),
    .draw_we(disp_draw_we),
    .draw_x(disp_draw_x),
    .draw_y(disp_draw_y),
    .draw_byte(disp_draw_byte),
    .draw_collision(disp_draw_collision),
    .busy(disp_busy),
    .read_x(chip_x_d1),
    .read_y(chip_y_d1),
    .read_pixel(disp_pixel_on)
  );

  // Debug: latch whether the CPU has ever cleared or drawn (helps distinguish "TMDS works but CPU isn't drawing").
  reg saw_clear;
  reg saw_draw;
  always @(posedge pix_clk or negedge hdmi4_rst_n) begin
    if (!hdmi4_rst_n) begin
      saw_clear <= 1'b0;
      saw_draw <= 1'b0;
    end else begin
      if (disp_clear) begin
        saw_clear <= 1'b1;
      end
      if (disp_draw_we) begin
        saw_draw <= 1'b1;
      end
    end
  end

  // Debug: capture a few ROM bytes as observed on the CPU memory bus.
  // mem_read is synchronous, so it corresponds to the previous cycle's mem_addr.
  reg [11:0] mem_addr_d1;
  reg [7:0] rom_200;
  reg [7:0] rom_201;
  reg [7:0] rom_20e;
  reg [7:0] rom_20f;
  reg have_200;
  reg have_201;
  reg have_20e;
  reg have_20f;

  always @(posedge pix_clk or negedge hdmi4_rst_n) begin
    if (!hdmi4_rst_n) begin
      mem_addr_d1 <= 12'd0;
      rom_200 <= 8'd0;
      rom_201 <= 8'd0;
      rom_20e <= 8'd0;
      rom_20f <= 8'd0;
      have_200 <= 1'b0;
      have_201 <= 1'b0;
      have_20e <= 1'b0;
      have_20f <= 1'b0;
    end else begin
      mem_addr_d1 <= mem_addr;
      if (mem_addr_d1 == 12'h200) begin
        rom_200 <= mem_read;
        have_200 <= 1'b1;
      end
      if (mem_addr_d1 == 12'h201) begin
        rom_201 <= mem_read;
        have_201 <= 1'b1;
      end
      if (mem_addr_d1 == 12'h20E) begin
        rom_20e <= mem_read;
        have_20e <= 1'b1;
      end
      if (mem_addr_d1 == 12'h20F) begin
        rom_20f <= mem_read;
        have_20f <= 1'b1;
      end
    end
  end

  // Debug: draw a green border around the full 1280x720 active region. This is useful for
  // bring-up to confirm that the TMDS path is actually carrying non-black pixels.
  localparam [11:0] kScreenW = 12'd1280;
  localparam [11:0] kScreenH = 12'd720;
  localparam [11:0] kBorder  = 12'd4;

  wire border_on = DEBUG_OVERLAY && tp_de_in && (
    (active_x < kBorder) ||
    (active_x >= (kScreenW - kBorder)) ||
    (active_y < kBorder) ||
    (active_y >= (kScreenH - kBorder))
  );

  // Debug: draw a red border around the CHIP-8 region so we can validate the coordinate mapping.
  localparam [11:0] kChipBorder = 12'd2;
  wire chip_border_on_sq = DEBUG_OVERLAY && tp_de_in && (
    ((active_x >= kSqXStart) && (active_x < kSqXEnd) &&
      ((active_y >= kSqYStart) && (active_y < (kSqYStart + kChipBorder)) ||
       (active_y >= (kSqYEnd - kChipBorder)) && (active_y < kSqYEnd))) ||
    ((active_y >= kSqYStart) && (active_y < kSqYEnd) &&
      ((active_x >= kSqXStart) && (active_x < (kSqXStart + kChipBorder)) ||
       (active_x >= (kSqXEnd - kChipBorder)) && (active_x < kSqXEnd)))
  );

  wire chip_border_on_43 = DEBUG_OVERLAY && tp_de_in && (
    ((active_x >= k43XStart) && (active_x < k43XEnd) &&
      ((active_y >= k43YStart) && (active_y < (k43YStart + kChipBorder)) ||
       (active_y >= (k43YEnd - kChipBorder)) && (active_y < k43YEnd))) ||
    ((active_y >= k43YStart) && (active_y < k43YEnd) &&
      ((active_x >= k43XStart) && (active_x < (k43XStart + kChipBorder)) ||
       (active_x >= (k43XEnd - kChipBorder)) && (active_x < k43XEnd)))
  );

  wire chip_border_on = aspect_4_3 ? chip_border_on_43 : chip_border_on_sq;

  // Debug status squares (top-left of active region, inside the green border):
  // All debug squares are drawn as an outline when inactive and filled when active.
  localparam [11:0] kDbgSqSize = 12'd16;
  localparam [11:0] kDbgSqGap  = 12'd2;
  localparam [11:0] kDbgSqY0   = 12'd8;
  localparam [11:0] kDbgSqX0   = 12'd8;

  localparam [11:0] kDbgClearX = kDbgSqX0;
  localparam [11:0] kDbgDrawX  = kDbgClearX + kDbgSqSize + kDbgSqGap;
  localparam [11:0] kDbgRom0X  = kDbgDrawX  + kDbgSqSize + kDbgSqGap;
  localparam [11:0] kDbgRom1X  = kDbgRom0X  + kDbgSqSize + kDbgSqGap;
  localparam [11:0] kDbgRomEX  = kDbgRom1X  + kDbgSqSize + kDbgSqGap;
  localparam [11:0] kDbgRomFX  = kDbgRomEX  + kDbgSqSize + kDbgSqGap;
  localparam [11:0] kDbgSocIFX    = kDbgRomFX + kDbgSqSize + kDbgSqGap;
  localparam [11:0] kDbgSocMmioX  = kDbgSocIFX + kDbgSqSize + kDbgSqGap;
  localparam [11:0] kDbgSocUiX    = kDbgSocMmioX + kDbgSqSize + kDbgSqGap;
  localparam [11:0] kDbgSocTrapX  = kDbgSocUiX + kDbgSqSize + kDbgSqGap;

  // Debug: show the first few SoC instruction words (addresses 0..3) as hex so
  // we can spot firmware RAM init/addressing issues on real hardware.
  //
  // One line per word (2x scaled 8x8 font -> 16x16 chars):
  //   I0:XXXXXXXX
  //   I1:XXXXXXXX
  //   I2:XXXXXXXX
  //   I3:XXXXXXXX
  localparam integer kDbgTextLen = 11;  // 3 prefix + 8 hex digits
  localparam [11:0] kDbgTextX = kDbgSqX0;
  localparam [11:0] kDbgTextY = kDbgSqY0 + kDbgSqSize + 12'd4;
  localparam [11:0] kDbgTextW = kDbgTextLen * 16;
  localparam [11:0] kDbgTextH = 12'd64;

  function [7:0] hex_ascii;
    input [3:0] nib;
    begin
      if (nib < 4'd10) begin
        hex_ascii = 8'h30 + nib;  // '0'..'9'
      end else begin
        hex_ascii = 8'h41 + (nib - 4'd10);  // 'A'..'F'
      end
    end
  endfunction

  function dbg_font_bit_from_row;
    input [7:0] row_bits;
    input [2:0] x;
    begin
      case (x)
        3'd0: dbg_font_bit_from_row = row_bits[7];
        3'd1: dbg_font_bit_from_row = row_bits[6];
        3'd2: dbg_font_bit_from_row = row_bits[5];
        3'd3: dbg_font_bit_from_row = row_bits[4];
        3'd4: dbg_font_bit_from_row = row_bits[3];
        3'd5: dbg_font_bit_from_row = row_bits[2];
        3'd6: dbg_font_bit_from_row = row_bits[1];
        3'd7: dbg_font_bit_from_row = row_bits[0];
        default: dbg_font_bit_from_row = 1'b0;
      endcase
    end
  endfunction

  function in_sq;
    input [11:0] x;
    input [11:0] y;
    input [11:0] sx;
    input [11:0] sy;
    begin
      in_sq = (x >= sx) && (x < (sx + kDbgSqSize)) && (y >= sy) && (y < (sy + kDbgSqSize));
    end
  endfunction

  function sq_outline;
    input [11:0] x;
    input [11:0] y;
    input [11:0] sx;
    input [11:0] sy;
    begin
      sq_outline = in_sq(x, y, sx, sy) && (
        (x == sx) || (x == (sx + kDbgSqSize - 12'd1)) ||
        (y == sy) || (y == (sy + kDbgSqSize - 12'd1))
      );
    end
  endfunction

  wire dbg_clear_in = DEBUG_OVERLAY && tp_de_in && in_sq(active_x, active_y, kDbgClearX, kDbgSqY0);
  wire dbg_draw_in  = DEBUG_OVERLAY && tp_de_in && in_sq(active_x, active_y, kDbgDrawX,  kDbgSqY0);

  // Debug ROM squares:
  // - filled yellow = byte observed and matches expected
  // - filled red    = byte observed but does not match
  // - outline only  = byte not observed yet
  wire dbg_rom0_in = DEBUG_OVERLAY && tp_de_in && in_sq(active_x, active_y, kDbgRom0X, kDbgSqY0);
  wire dbg_rom1_in = DEBUG_OVERLAY && tp_de_in && in_sq(active_x, active_y, kDbgRom1X, kDbgSqY0);
  wire dbg_romE_in = DEBUG_OVERLAY && tp_de_in && in_sq(active_x, active_y, kDbgRomEX, kDbgSqY0);
  wire dbg_romF_in = DEBUG_OVERLAY && tp_de_in && in_sq(active_x, active_y, kDbgRomFX, kDbgSqY0);

  // SoC bring-up squares:
  // - IF  = first instruction word fetch (green if expected, red if unexpected)
  // - MM  = any MMIO write seen
  // - UI  = any UI tilemap write seen
  // - TR  = SoC trap asserted
  wire dbg_soc_if_in   = DEBUG_OVERLAY && tp_de_in && in_sq(active_x, active_y, kDbgSocIFX,   kDbgSqY0);
  wire dbg_soc_mmio_in = DEBUG_OVERLAY && tp_de_in && in_sq(active_x, active_y, kDbgSocMmioX, kDbgSqY0);
  wire dbg_soc_ui_in   = DEBUG_OVERLAY && tp_de_in && in_sq(active_x, active_y, kDbgSocUiX,   kDbgSqY0);
  wire dbg_soc_trap_in = DEBUG_OVERLAY && tp_de_in && in_sq(active_x, active_y, kDbgSocTrapX, kDbgSqY0);

  // Debug text (2x scaled 8x8 font -> 16x16 chars).
  wire dbg_text_area_in =
      DEBUG_OVERLAY &&
      tp_de_in &&
      (active_x >= kDbgTextX) && (active_x < (kDbgTextX + kDbgTextW)) &&
      (active_y >= kDbgTextY) && (active_y < (kDbgTextY + kDbgTextH));

  wire [11:0] dbg_text_x = active_x - kDbgTextX;
  wire [11:0] dbg_text_y = active_y - kDbgTextY;
  wire [3:0] dbg_text_char_idx = dbg_text_x[7:4];
  wire [2:0] dbg_text_font_x = dbg_text_x[3:1];
  wire [2:0] dbg_text_font_y = dbg_text_y[3:1];
  wire [1:0] dbg_text_line = dbg_text_y[5:4];

  reg dbg_text_line_seen;
  reg [31:0] dbg_text_line_word;
  always @* begin
    dbg_text_line_seen = 1'b0;
    dbg_text_line_word = 32'h0000_0000;
    case (dbg_text_line)
      2'd0: begin
        dbg_text_line_seen = soc_dbg_ifetch0_seen;
        dbg_text_line_word = soc_dbg_ifetch0_data;
      end
      2'd1: begin
        dbg_text_line_seen = soc_dbg_ifetch1_seen;
        dbg_text_line_word = soc_dbg_ifetch1_data;
      end
      2'd2: begin
        dbg_text_line_seen = soc_dbg_ifetch2_seen;
        dbg_text_line_word = soc_dbg_ifetch2_data;
      end
      2'd3: begin
        dbg_text_line_seen = soc_dbg_ifetch3_seen;
        dbg_text_line_word = soc_dbg_ifetch3_data;
      end
      default: begin end
    endcase
  end

  reg [7:0] dbg_text_char_code;
  always @* begin
    dbg_text_char_code = 8'h20;  // ' '
    case (dbg_text_char_idx)
      4'd0: dbg_text_char_code = 8'h49;  // 'I'
      4'd1: dbg_text_char_code = 8'h30 + dbg_text_line;  // '0'..'3'
      4'd2: dbg_text_char_code = 8'h3A;  // ':'
      4'd3: dbg_text_char_code = dbg_text_line_seen ? hex_ascii(dbg_text_line_word[31:28]) : 8'h2D;
      4'd4: dbg_text_char_code = dbg_text_line_seen ? hex_ascii(dbg_text_line_word[27:24]) : 8'h2D;
      4'd5: dbg_text_char_code = dbg_text_line_seen ? hex_ascii(dbg_text_line_word[23:20]) : 8'h2D;
      4'd6: dbg_text_char_code = dbg_text_line_seen ? hex_ascii(dbg_text_line_word[19:16]) : 8'h2D;
      4'd7: dbg_text_char_code = dbg_text_line_seen ? hex_ascii(dbg_text_line_word[15:12]) : 8'h2D;
      4'd8: dbg_text_char_code = dbg_text_line_seen ? hex_ascii(dbg_text_line_word[11: 8]) : 8'h2D;
      4'd9: dbg_text_char_code = dbg_text_line_seen ? hex_ascii(dbg_text_line_word[ 7: 4]) : 8'h2D;
      4'd10: dbg_text_char_code = dbg_text_line_seen ? hex_ascii(dbg_text_line_word[ 3: 0]) : 8'h2D;
      default: dbg_text_char_code = 8'h20;
    endcase
  end

  wire [7:0] dbg_text_row_bits;
  ui_font8x8 u_dbg_font (
    .char_code(dbg_text_char_code),
    .row(dbg_text_font_y),
    .pixels(dbg_text_row_bits)
  );
  wire dbg_text_pixel = dbg_text_area_in && dbg_font_bit_from_row(dbg_text_row_bits, dbg_text_font_x);

  wire soc_ifetch0_ok = (soc_dbg_ifetch0_data == 32'h0001_0117);

  // Expected bytes for heart_monitor.ch8
  wire rom0_ok = (rom_200 == 8'h00);
  wire rom1_ok = (rom_201 == 8'hE0);
  wire romE_ok = (rom_20e == 8'hD1);
  wire romF_ok = (rom_20f == 8'h0D);

  wire dbg_any =
      dbg_text_pixel ||
      dbg_clear_in || dbg_draw_in ||
      dbg_rom0_in || dbg_rom1_in || dbg_romE_in || dbg_romF_in ||
      dbg_soc_if_in || dbg_soc_mmio_in || dbg_soc_ui_in || dbg_soc_trap_in;

  wire dbg_outline = DEBUG_OVERLAY && (
      (sq_outline(active_x, active_y, kDbgClearX, kDbgSqY0) ||
       sq_outline(active_x, active_y, kDbgDrawX,  kDbgSqY0) ||
       sq_outline(active_x, active_y, kDbgRom0X,  kDbgSqY0) ||
       sq_outline(active_x, active_y, kDbgRom1X,  kDbgSqY0) ||
       sq_outline(active_x, active_y, kDbgRomEX,  kDbgSqY0) ||
       sq_outline(active_x, active_y, kDbgRomFX,  kDbgSqY0) ||
       sq_outline(active_x, active_y, kDbgSocIFX,   kDbgSqY0) ||
       sq_outline(active_x, active_y, kDbgSocMmioX, kDbgSqY0) ||
       sq_outline(active_x, active_y, kDbgSocUiX,   kDbgSqY0) ||
       sq_outline(active_x, active_y, kDbgSocTrapX, kDbgSqY0)));

  wire dbg_fill_clear = dbg_clear_in && saw_clear;
  wire dbg_fill_draw  = dbg_draw_in  && saw_draw;
  wire dbg_fill_rom0  = dbg_rom0_in && have_200;
  wire dbg_fill_rom1  = dbg_rom1_in && have_201;
  wire dbg_fill_romE  = dbg_romE_in && have_20e;
  wire dbg_fill_romF  = dbg_romF_in && have_20f;
  wire dbg_fill_soc_ifetch = dbg_soc_if_in && soc_dbg_ifetch0_seen;
  wire dbg_fill_soc_mmio   = dbg_soc_mmio_in && soc_dbg_mmio_write_seen;
  wire dbg_fill_soc_ui     = dbg_soc_ui_in && soc_dbg_ui_write_seen;
  wire dbg_fill_soc_trap   = dbg_soc_trap_in && soc_trap;

  // Debug square colors.
  // Outline is dim gray; fills are bright.
  wire [7:0] dbg_r =
      dbg_text_pixel ? 8'hFF :
      dbg_fill_clear ? 8'h00 :
      dbg_fill_draw  ? 8'hFF :
      dbg_fill_soc_ifetch ? (soc_ifetch0_ok ? 8'h00 : 8'hFF) :
      dbg_fill_soc_mmio   ? 8'h00 :
      dbg_fill_soc_ui     ? 8'hFF :
      dbg_fill_soc_trap   ? 8'hFF :
      (dbg_fill_rom0 && !rom0_ok) ? 8'hFF :
      (dbg_fill_rom1 && !rom1_ok) ? 8'hFF :
      (dbg_fill_romE && !romE_ok) ? 8'hFF :
      (dbg_fill_romF && !romF_ok) ? 8'hFF :
      (dbg_fill_rom0 && rom0_ok) ? 8'hFF :
      (dbg_fill_rom1 && rom1_ok) ? 8'hFF :
      (dbg_fill_romE && romE_ok) ? 8'hFF :
      (dbg_fill_romF && romF_ok) ? 8'hFF :
      dbg_outline ? 8'h40 : 8'h00;

  wire [7:0] dbg_g =
      dbg_text_pixel ? 8'hFF :
      dbg_fill_clear ? 8'hFF :
      dbg_fill_draw  ? 8'h00 :
      dbg_fill_soc_ifetch ? (soc_ifetch0_ok ? 8'hFF : 8'h00) :
      dbg_fill_soc_mmio   ? 8'h80 :
      dbg_fill_soc_ui     ? 8'hFF :
      dbg_fill_soc_trap   ? 8'h00 :
      (dbg_fill_rom0 && !rom0_ok) ? 8'h00 :
      (dbg_fill_rom1 && !rom1_ok) ? 8'h00 :
      (dbg_fill_romE && !romE_ok) ? 8'h00 :
      (dbg_fill_romF && !romF_ok) ? 8'h00 :
      (dbg_fill_rom0 && rom0_ok) ? 8'hFF :
      (dbg_fill_rom1 && rom1_ok) ? 8'hFF :
      (dbg_fill_romE && romE_ok) ? 8'hFF :
      (dbg_fill_romF && romF_ok) ? 8'hFF :
      dbg_outline ? 8'h40 : 8'h00;

  wire [7:0] dbg_b =
      dbg_text_pixel ? 8'hFF :
      dbg_fill_clear ? 8'hFF :
      dbg_fill_draw  ? 8'hFF :
      dbg_fill_soc_mmio ? 8'hFF :
      dbg_fill_soc_ui   ? 8'hFF :
      (dbg_fill_soc_ifetch || dbg_fill_soc_trap) ? 8'h00 :
      (dbg_fill_rom0 || dbg_fill_rom1 || dbg_fill_romE || dbg_fill_romF) ? 8'h00 :
      dbg_outline ? 8'h40 : 8'h00;

  // ------------------------------------------------------------
  // UI tilemap overlay + 1-cycle pipeline
  // The SoC provides tile data with a 1-cycle latency (to infer RAM), so we
  // pipeline the "what pixel are we drawing" signals by one cycle too.

  // Compute tile index for a full-screen 80x45 grid (16x16 pixels per tile).
  // Address = (row * 80) + col = (row*64) + (row*16) + col.
  wire [6:0] ui_col = active_x[10:4];  // 0..79
  wire [5:0] ui_row = active_y[9:4];   // 0..44
  wire [11:0] ui_row_x64 = {ui_row, 6'd0};
  wire [11:0] ui_row_x16 = {2'd0, ui_row, 4'd0};
  wire [11:0] ui_col_ext = {5'd0, ui_col};
  wire [11:0] ui_addr = ui_row_x64 + ui_row_x16 + ui_col_ext;

  assign soc_ui_read_addr = tp_de_in ? ui_addr : 12'd0;
  // Show the UI when:
  // - the CHIP-8 core isn't running yet (boot/menu state), or
  // - firmware explicitly enables it (bit5), so it can be recalled during gameplay.
  wire ui_enable = (~soc_run) | soc_mmio_reg[5];

  // Per-pixel font coordinates within the 16x16 tile (8x8 font scaled 2x).
  reg [2:0] ui_font_x_d1;
  reg [2:0] ui_font_y_d1;

  // Delay sync + debug overlays by one cycle to match soc_ui_read_data.
  reg vid_de_d1;
  reg vid_hs_d1;
  reg vid_vs_d1;
  reg ui_enable_d1;
  reg border_on_d1;
  reg chip_border_on_d1;
  reg dbg_any_d1;
  reg [7:0] dbg_r_d1;
  reg [7:0] dbg_g_d1;
  reg [7:0] dbg_b_d1;

  always @(posedge pix_clk or negedge hdmi4_rst_n) begin
    if (!hdmi4_rst_n) begin
      ui_font_x_d1 <= 3'd0;
      ui_font_y_d1 <= 3'd0;
      vid_de_d1 <= 1'b0;
      vid_hs_d1 <= 1'b0;
      vid_vs_d1 <= 1'b0;
      ui_enable_d1 <= 1'b0;
      border_on_d1 <= 1'b0;
      chip_border_on_d1 <= 1'b0;
      dbg_any_d1 <= 1'b0;
      dbg_r_d1 <= 8'h00;
      dbg_g_d1 <= 8'h00;
      dbg_b_d1 <= 8'h00;
      chip_x_d1 <= 7'd0;
      chip_y_d1 <= 6'd0;
      in_chip_region_d1 <= 1'b0;
    end else begin
      ui_font_x_d1 <= active_x[3:1];
      ui_font_y_d1 <= active_y[3:1];
      vid_de_d1 <= tp_de_in;
      vid_hs_d1 <= tp_hs_in;
      vid_vs_d1 <= tp_vs_in;
      ui_enable_d1 <= ui_enable;
      border_on_d1 <= border_on;
      chip_border_on_d1 <= chip_border_on;
      dbg_any_d1 <= dbg_any;
      dbg_r_d1 <= dbg_r;
      dbg_g_d1 <= dbg_g;
      dbg_b_d1 <= dbg_b;
      chip_x_d1 <= chip_x;
      chip_y_d1 <= chip_y;
      in_chip_region_d1 <= in_chip_region;
    end
  end

  wire [7:0] ui_ch = soc_ui_read_data[7:0];
  wire ui_invert = soc_ui_read_data[8];

  wire [7:0] ui_font_bits;
  ui_font8x8 u_ui_font (
    .char_code(ui_ch),
    .row(ui_font_y_d1),
    .pixels(ui_font_bits)
  );

  function font_bit_from_row;
    input [7:0] row_bits;
    input [2:0] x;
    begin
      case (x)
        3'd0: font_bit_from_row = row_bits[7];
        3'd1: font_bit_from_row = row_bits[6];
        3'd2: font_bit_from_row = row_bits[5];
        3'd3: font_bit_from_row = row_bits[4];
        3'd4: font_bit_from_row = row_bits[3];
        3'd5: font_bit_from_row = row_bits[2];
        3'd6: font_bit_from_row = row_bits[1];
        3'd7: font_bit_from_row = row_bits[0];
        default: font_bit_from_row = 1'b0;
      endcase
    end
  endfunction

  wire ui_glyph_bit = font_bit_from_row(ui_font_bits, ui_font_x_d1);
  wire ui_pixel_active = ui_enable_d1 && vid_de_d1 && (ui_invert ? 1'b1 : ui_glyph_bit);

  // CHIP-8 pixel pipeline:
  // - (chip_x, chip_y, in_chip_region, tp_de_in) are captured into *_d1 above.
  // - u_display reads using (chip_x_d1, chip_y_d1).
  // So `disp_pixel_on` is aligned with the other *_d1 signals.
  wire chip_on_d1 = vid_de_d1 && in_chip_region_d1 && disp_pixel_on;

  // UI colors:
  // - Normal text: light blue (stands out against CHIP-8 white pixels).
  // - Inverted cells (cursor): dark blue background + white text.
  wire [7:0] ui_r = ui_invert ? (ui_glyph_bit ? 8'hFF : 8'h10) : 8'h80;
  wire [7:0] ui_g = ui_invert ? (ui_glyph_bit ? 8'hFF : 8'h20) : 8'hD0;
  wire [7:0] ui_b = ui_invert ? (ui_glyph_bit ? 8'hFF : 8'h60) : 8'hFF;

  // Priority (top-most first):
  // - Debug squares (bring-up)
  // - Full-screen border (bring-up)
  // - CHIP-8 region border (coordinate mapping)
  // - UI overlay (menu)
  // - CHIP-8 pixels
  wire [7:0] vid_r =
      dbg_any_d1        ? dbg_r_d1 :
      border_on_d1      ? 8'h00 :
      chip_border_on_d1 ? 8'hFF :
      ui_pixel_active   ? ui_r :
      chip_on_d1        ? 8'hFF : 8'h00;
  wire [7:0] vid_g =
      dbg_any_d1        ? dbg_g_d1 :
      border_on_d1      ? 8'hFF :
      chip_border_on_d1 ? 8'h00 :
      ui_pixel_active   ? ui_g :
      chip_on_d1        ? 8'hFF : 8'h00;
  wire [7:0] vid_b =
      dbg_any_d1        ? dbg_b_d1 :
      border_on_d1      ? 8'h00 :
      chip_border_on_d1 ? 8'h00 :
      ui_pixel_active   ? ui_b :
      chip_on_d1        ? 8'hFF : 8'h00;
  wire vid_de = vid_de_d1;
  wire vid_hs = vid_hs_d1;
  wire vid_vs = vid_vs_d1;

  // Final output register stage. This shortens the critical path into the DVI
  // transmitter's internal input registers, improving timing closure.
  reg [7:0] vid_r_q;
  reg [7:0] vid_g_q;
  reg [7:0] vid_b_q;
  reg vid_de_q;
  reg vid_hs_q;
  reg vid_vs_q;

  always @(posedge pix_clk or negedge hdmi4_rst_n) begin
    if (!hdmi4_rst_n) begin
      vid_r_q <= 8'h00;
      vid_g_q <= 8'h00;
      vid_b_q <= 8'h00;
      vid_de_q <= 1'b0;
      vid_hs_q <= 1'b0;
      vid_vs_q <= 1'b0;
    end else begin
      vid_r_q <= vid_r;
      vid_g_q <= vid_g;
      vid_b_q <= vid_b;
      vid_de_q <= vid_de;
      vid_hs_q <= vid_hs;
      vid_vs_q <= vid_vs;
    end
  end

  // ------------------------------------------------------------
  // HDMI output
  dvi_tx_open u_dvi (
    .pix_clk(pix_clk),
    .pix_clk_x5(serial_clk),
    .reset(~hdmi4_rst_n),
    .hs(vid_hs_q),
    .vs(vid_vs_q),
    .de(vid_de_q),
    .r(vid_r_q),
    .g(vid_g_q),
    .b(vid_b_q),
    .tmds_clk_p(O_tmds_clk_p),
    .tmds_clk_n(O_tmds_clk_n),
    .tmds_data_p(O_tmds_data_p),
    .tmds_data_n(O_tmds_data_n)
  );

  // ------------------------------------------------------------
  // LED / running indicator (optional)
  wire [4:0] led_key;
  key_led_ctrl key_led_ctrl_inst (
    .I_rst_n(hdmi4_rst_n),
    .I_clk(pix_clk),
    .I_key(I_key),
    .O_led(led_key)
  );

  // OR in the SoC debug register so we can see that the RISC-V side is alive.
  // (Our minimal SoC firmware writes 'H' (0x48), which lights one LED.)
  assign O_led = led_key | soc_mmio_reg[4:0] | {4'b0000, soc_trap};

  reg [31:0] run_cnt;
  always @(posedge I_clk or negedge hdmi4_rst_n) begin
    if(!hdmi4_rst_n)
      run_cnt <= 32'd0;
    else if(run_cnt >= 32'd27_000_000)
      run_cnt <= 32'd0;
    else
      run_cnt <= run_cnt + 1'b1;
  end

  assign running = (run_cnt < 32'd14_000_000) ? 1'b1 : 1'b0;

endmodule
