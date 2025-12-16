module chip8_hdmi_top (
  input             I_clk,         // 27MHz
  input             I_rst,
  input             I_key,
  output      [4:0] O_led,
  output            running,
  output            O_tmds_clk_p,
  output            O_tmds_clk_n,
  output      [2:0] O_tmds_data_p,  // {r,g,b}
  output      [2:0] O_tmds_data_n
);

  wire I_rst_n = ~I_rst;

  // ------------------------------------------------------------
  // HDMI clocking (from hdmi_example, kept as-is)
  wire serial_clk;
  wire pll_lock;
  wire hdmi4_rst_n = I_rst_n & pll_lock;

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

  // NOTE: The CHIP-8 CPU reset is synchronous. Our pixel clock only starts once the PLL
  // locks and the clock divider is released, so a raw reset based on `hdmi4_rst_n` would
  // deassert before the CPU ever sees a clock edge. Hold reset high for a few pix_clk
  // cycles after `hdmi4_rst_n` is released so the CPU always comes up in a known state.
  reg [7:0] cpu_reset_cnt;
  reg cpu_reset;
  always @(posedge pix_clk or negedge hdmi4_rst_n) begin
    if (!hdmi4_rst_n) begin
      cpu_reset_cnt <= 8'd64;
      cpu_reset <= 1'b1;
    end else if (cpu_reset_cnt != 0) begin
      cpu_reset_cnt <= cpu_reset_cnt - 8'd1;
      cpu_reset <= 1'b1;
    end else begin
      cpu_reset <= 1'b0;
    end
  end

  wire [11:0] mem_addr;
  wire [7:0] mem_read;
  wire mem_we;
  wire [7:0] mem_write;

  wire disp_clear;
  wire disp_draw_we;
  wire [5:0] disp_draw_x;
  wire [4:0] disp_draw_y;
  wire [7:0] disp_draw_byte;
  wire disp_draw_collision;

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
    .disp_draw_we(disp_draw_we),
    .disp_draw_x(disp_draw_x),
    .disp_draw_y(disp_draw_y),
    .disp_draw_byte(disp_draw_byte),
    .disp_draw_collision(disp_draw_collision),
    .key_wait(key_wait),
    .key_wait_reg(key_wait_reg)
  );

  chip8_memory u_mem (
    .clk(pix_clk),
    .addr(mem_addr),
    .dout(mem_read),
    .we(mem_we),
    .din(mem_write)
  );

  // ------------------------------------------------------------
  // Display / pixel mapping
  // Scale 64x32 CHIP-8 up by 16x: 1024x512, centered in 1280x720.
  localparam [11:0] kXStart = 12'd128;
  localparam [11:0] kXEnd   = 12'd1152;  // 128 + 1024
  localparam [11:0] kYStart = 12'd104;
  localparam [11:0] kYEnd   = 12'd616;   // 104 + 512

  wire in_chip_region =
      (active_x >= kXStart) && (active_x < kXEnd) &&
      (active_y >= kYStart) && (active_y < kYEnd);

  // NOTE: Use explicit bit slices instead of shifts so synthesis can't accidentally
  // narrow intermediates and cause wrap/duplication artifacts.
  wire [11:0] chip_x_off = active_x - kXStart;  // 0..1023 when in_chip_region
  wire [11:0] chip_y_off = active_y - kYStart;  // 0..511 when in_chip_region
  wire [5:0] chip_x = in_chip_region ? chip_x_off[9:4] : 6'd0;
  wire [4:0] chip_y = in_chip_region ? chip_y_off[8:4] : 5'd0;

  wire disp_pixel_on;

  chip8_display u_display (
    .clk(pix_clk),
    .clear(disp_clear),
    .draw_we(disp_draw_we),
    .draw_x(disp_draw_x),
    .draw_y(disp_draw_y),
    .draw_byte(disp_draw_byte),
    .draw_collision(disp_draw_collision),
    .read_x(chip_x),
    .read_y(chip_y),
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

  wire border_on = tp_de_in && (
    (active_x < kBorder) ||
    (active_x >= (kScreenW - kBorder)) ||
    (active_y < kBorder) ||
    (active_y >= (kScreenH - kBorder))
  );

  // Debug: draw a red border around the CHIP-8 region so we can validate the coordinate mapping.
  localparam [11:0] kChipBorder = 12'd2;
  wire chip_border_on = tp_de_in && (
    ((active_x >= kXStart) && (active_x < kXEnd) &&
      ((active_y >= kYStart) && (active_y < (kYStart + kChipBorder)) ||
       (active_y >= (kYEnd - kChipBorder)) && (active_y < kYEnd))) ||
    ((active_y >= kYStart) && (active_y < kYEnd) &&
      ((active_x >= kXStart) && (active_x < (kXStart + kChipBorder)) ||
       (active_x >= (kXEnd - kChipBorder)) && (active_x < kXEnd)))
  );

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

  wire dbg_clear_in = tp_de_in && in_sq(active_x, active_y, kDbgClearX, kDbgSqY0);
  wire dbg_draw_in  = tp_de_in && in_sq(active_x, active_y, kDbgDrawX,  kDbgSqY0);

  // Debug ROM squares:
  // - filled yellow = byte observed and matches expected
  // - filled red    = byte observed but does not match
  // - outline only  = byte not observed yet
  wire dbg_rom0_in = tp_de_in && in_sq(active_x, active_y, kDbgRom0X, kDbgSqY0);
  wire dbg_rom1_in = tp_de_in && in_sq(active_x, active_y, kDbgRom1X, kDbgSqY0);
  wire dbg_romE_in = tp_de_in && in_sq(active_x, active_y, kDbgRomEX, kDbgSqY0);
  wire dbg_romF_in = tp_de_in && in_sq(active_x, active_y, kDbgRomFX, kDbgSqY0);

  // Expected bytes for heart_monitor.ch8
  wire rom0_ok = (rom_200 == 8'h00);
  wire rom1_ok = (rom_201 == 8'hE0);
  wire romE_ok = (rom_20e == 8'hD1);
  wire romF_ok = (rom_20f == 8'h0D);

  wire chip_on = tp_de_in && in_chip_region && disp_pixel_on;

  wire dbg_any =
      dbg_clear_in || dbg_draw_in ||
      dbg_rom0_in || dbg_rom1_in || dbg_romE_in || dbg_romF_in;

  wire dbg_outline =
      (sq_outline(active_x, active_y, kDbgClearX, kDbgSqY0) ||
       sq_outline(active_x, active_y, kDbgDrawX,  kDbgSqY0) ||
       sq_outline(active_x, active_y, kDbgRom0X,  kDbgSqY0) ||
       sq_outline(active_x, active_y, kDbgRom1X,  kDbgSqY0) ||
       sq_outline(active_x, active_y, kDbgRomEX,  kDbgSqY0) ||
       sq_outline(active_x, active_y, kDbgRomFX,  kDbgSqY0));

  wire dbg_fill_clear = dbg_clear_in && saw_clear;
  wire dbg_fill_draw  = dbg_draw_in  && saw_draw;
  wire dbg_fill_rom0  = dbg_rom0_in && have_200;
  wire dbg_fill_rom1  = dbg_rom1_in && have_201;
  wire dbg_fill_romE  = dbg_romE_in && have_20e;
  wire dbg_fill_romF  = dbg_romF_in && have_20f;

  // Debug square colors.
  // Outline is dim gray; fills are bright.
  wire [7:0] dbg_r =
      dbg_fill_clear ? 8'h00 :
      dbg_fill_draw  ? 8'hFF :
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
      dbg_fill_clear ? 8'hFF :
      dbg_fill_draw  ? 8'h00 :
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
      dbg_fill_clear ? 8'hFF :
      dbg_fill_draw  ? 8'hFF :
      (dbg_fill_rom0 || dbg_fill_rom1 || dbg_fill_romE || dbg_fill_romF) ? 8'h00 :
      dbg_outline ? 8'h40 : 8'h00;

  // Priority: screen border > chip border > debug squares > chip pixels.
  wire [7:0] vid_r =
      border_on     ? 8'h00 :
      chip_border_on ? 8'hFF :
      dbg_any ? dbg_r :
      chip_on        ? 8'hFF : 8'h00;
  wire [7:0] vid_g =
      border_on     ? 8'hFF :
      chip_border_on ? 8'h00 :
      dbg_any ? dbg_g :
      chip_on        ? 8'hFF : 8'h00;
  wire [7:0] vid_b =
      border_on     ? 8'h00 :
      chip_border_on ? 8'h00 :
      dbg_any ? dbg_b :
      chip_on        ? 8'hFF : 8'h00;
  wire vid_de = tp_de_in;
  wire vid_hs = tp_hs_in;
  wire vid_vs = tp_vs_in;

  // ------------------------------------------------------------
  // HDMI output
  dvi_tx_open u_dvi (
    .pix_clk(pix_clk),
    .pix_clk_x5(serial_clk),
    .reset(~hdmi4_rst_n),
    .hs(vid_hs),
    .vs(vid_vs),
    .de(vid_de),
    .r(vid_r),
    .g(vid_g),
    .b(vid_b),
    .tmds_clk_p(O_tmds_clk_p),
    .tmds_clk_n(O_tmds_clk_n),
    .tmds_data_p(O_tmds_data_p),
    .tmds_data_n(O_tmds_data_n)
  );

  // ------------------------------------------------------------
  // LED / running indicator (optional)
  key_led_ctrl key_led_ctrl_inst (
    .I_rst_n(hdmi4_rst_n),
    .I_clk(pix_clk),
    .I_key(I_key),
    .O_led(O_led)
  );

  reg [31:0] run_cnt;
  always @(posedge I_clk or negedge I_rst_n) begin
    if(!I_rst_n)
      run_cnt <= 32'd0;
    else if(run_cnt >= 32'd27_000_000)
      run_cnt <= 32'd0;
    else
      run_cnt <= run_cnt + 1'b1;
  end

  assign running = (run_cnt < 32'd14_000_000) ? 1'b1 : 1'b0;

endmodule
