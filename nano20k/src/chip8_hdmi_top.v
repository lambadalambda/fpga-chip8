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
    .reset(~hdmi4_rst_n),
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

  wire [7:0] vid_r = (tp_de_in && in_chip_region && disp_pixel_on) ? 8'hFF : 8'h00;
  wire [7:0] vid_g = (tp_de_in && in_chip_region && disp_pixel_on) ? 8'hFF : 8'h00;
  wire [7:0] vid_b = (tp_de_in && in_chip_region && disp_pixel_on) ? 8'hFF : 8'h00;
  wire vid_de = tp_de_in;
  wire vid_hs = tp_hs_in;
  wire vid_vs = tp_vs_in;

  // ------------------------------------------------------------
  // HDMI output
  DVI_TX_Top DVI_TX_Top_inst (
    .I_rst_n(hdmi4_rst_n),
    .I_serial_clk(serial_clk),
    .I_rgb_clk(pix_clk),
    .I_rgb_vs(vid_vs),
    .I_rgb_hs(vid_hs),
    .I_rgb_de(vid_de),
    .I_rgb_r(vid_r),
    .I_rgb_g(vid_g),
    .I_rgb_b(vid_b),
    .O_tmds_clk_p(O_tmds_clk_p),
    .O_tmds_clk_n(O_tmds_clk_n),
    .O_tmds_data_p(O_tmds_data_p),
    .O_tmds_data_n(O_tmds_data_n)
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
