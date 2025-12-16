// Open DVI/HDMI (TMDS) transmitter for Gowin.
//
// Uses an open TMDS encoder (tmds_channel) plus Gowin OSER10 + (T/EL)VDS buffers.
// This avoids the encrypted Gowin DVI_TX IP while keeping the same physical outputs.

module dvi_tx_open (
  input             pix_clk,        // pixel clock (e.g. 74.25MHz for 720p)
  input             pix_clk_x5,      // 5x pixel clock (serializer clock)
  input             reset,          // active-high reset
  input             hs,
  input             vs,
  input             de,
  input      [7:0]  r,
  input      [7:0]  g,
  input      [7:0]  b,
  output            tmds_clk_p,
  output            tmds_clk_n,
  output     [2:0]  tmds_data_p,
  output     [2:0]  tmds_data_n
);

  // Register inputs so encoding/serialization is stable for the whole pixel.
  reg [2:0]  mode_reg;
  reg [23:0] video_reg;
  reg [5:0]  ctrl_reg;

  always @(posedge pix_clk) begin
    if (reset) begin
      mode_reg  <= 3'd0;
      video_reg <= 24'd0;
      ctrl_reg  <= 6'd0;
    end else begin
      mode_reg  <= de ? 3'd1 : 3'd0;
      video_reg <= {r, g, b};          // {R,G,B}; channel 0 consumes B
      ctrl_reg  <= {4'b0000, vs, hs};  // only channel 0 uses {vs,hs}
    end
  end

  wire [9:0] tmds_sym [0:2];

  genvar i;
  generate
    for (i = 0; i < 3; i = i + 1) begin : gen_tmds
      tmds_channel #(.CN(i)) u_tmds (
        .clk_pixel(pix_clk),
        .video_data(video_reg[i*8 +: 8]),
        .data_island_data(4'd0),
        .control_data(ctrl_reg[i*2 +: 2]),
        .mode(mode_reg),
        .tmds(tmds_sym[i])
      );
    end
  endgenerate

  // Serialize 10-bit TMDS symbols to 1-bit lanes.
  wire [2:0] tmds_lane;

  OSER10 u_oser0 (
    .Q(tmds_lane[0]),
    .D0(tmds_sym[0][0]),
    .D1(tmds_sym[0][1]),
    .D2(tmds_sym[0][2]),
    .D3(tmds_sym[0][3]),
    .D4(tmds_sym[0][4]),
    .D5(tmds_sym[0][5]),
    .D6(tmds_sym[0][6]),
    .D7(tmds_sym[0][7]),
    .D8(tmds_sym[0][8]),
    .D9(tmds_sym[0][9]),
    .PCLK(pix_clk),
    .FCLK(pix_clk_x5),
    .RESET(reset)
  );

  OSER10 u_oser1 (
    .Q(tmds_lane[1]),
    .D0(tmds_sym[1][0]),
    .D1(tmds_sym[1][1]),
    .D2(tmds_sym[1][2]),
    .D3(tmds_sym[1][3]),
    .D4(tmds_sym[1][4]),
    .D5(tmds_sym[1][5]),
    .D6(tmds_sym[1][6]),
    .D7(tmds_sym[1][7]),
    .D8(tmds_sym[1][8]),
    .D9(tmds_sym[1][9]),
    .PCLK(pix_clk),
    .FCLK(pix_clk_x5),
    .RESET(reset)
  );

  OSER10 u_oser2 (
    .Q(tmds_lane[2]),
    .D0(tmds_sym[2][0]),
    .D1(tmds_sym[2][1]),
    .D2(tmds_sym[2][2]),
    .D3(tmds_sym[2][3]),
    .D4(tmds_sym[2][4]),
    .D5(tmds_sym[2][5]),
    .D6(tmds_sym[2][6]),
    .D7(tmds_sym[2][7]),
    .D8(tmds_sym[2][8]),
    .D9(tmds_sym[2][9]),
    .PCLK(pix_clk),
    .FCLK(pix_clk_x5),
    .RESET(reset)
  );

  // Differential output buffers. Use TLVDS on Tang Nano 20K HDMI pins.
  TLVDS_OBUF tmds_bufds [3:0] (
    .I({pix_clk, tmds_lane}),
    .O({tmds_clk_p, tmds_data_p}),
    .OB({tmds_clk_n, tmds_data_n})
  );

endmodule
