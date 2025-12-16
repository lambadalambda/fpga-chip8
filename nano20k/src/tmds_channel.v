// TMDS (Transition-Minimized Differential Signaling) encoder.
//
// Based on Sameer Puri's open HDMI/DVI encoder implementation:
//   https://github.com/sameer
//
// Implements HDMI 1.4a Section 5.4 (TMDS encoding) for:
// - Control period (mode=0)
// - Video period (mode=1)
//
// Other modes are currently output as 0.

module tmds_channel #(
  parameter integer CN = 0  // TMDS channel number: 0, 1, or 2
) (
  input  wire       clk_pixel,
  input  wire [7:0] video_data,
  input  wire [3:0] data_island_data,
  input  wire [1:0] control_data,
  input  wire [2:0] mode,             // 0=control, 1=video, 2+=unused
  output reg  [9:0] tmds
);

  // Running disparity accumulator (signed).
  reg signed [4:0] acc;

  reg  [8:0] q_m;
  reg  [9:0] q_out;

  reg  [3:0]        N1D;
  reg signed [4:0]  N1q_m07;
  reg signed [4:0]  N0q_m07;
  reg signed [4:0]  acc_add;

  integer i;

  // Count ones in 8-bit input.
  always @* begin
    N1D = video_data[0] + video_data[1] + video_data[2] + video_data[3] +
          video_data[4] + video_data[5] + video_data[6] + video_data[7];

    case (q_m[0] + q_m[1] + q_m[2] + q_m[3] + q_m[4] + q_m[5] + q_m[6] + q_m[7])
      4'd0:  N1q_m07 = 5'sd0;
      4'd1:  N1q_m07 = 5'sd1;
      4'd2:  N1q_m07 = 5'sd2;
      4'd3:  N1q_m07 = 5'sd3;
      4'd4:  N1q_m07 = 5'sd4;
      4'd5:  N1q_m07 = 5'sd5;
      4'd6:  N1q_m07 = 5'sd6;
      4'd7:  N1q_m07 = 5'sd7;
      4'd8:  N1q_m07 = 5'sd8;
      default: N1q_m07 = 5'sd0;
    endcase
    N0q_m07 = 5'sd8 - N1q_m07;
  end

  // Figure 5-7 encoding decision and output code selection (combinational).
  always @* begin
    // Stage 1: generate q_m.
    if (N1D > 4'd4 || (N1D == 4'd4 && video_data[0] == 1'b0)) begin
      q_m[0] = video_data[0];
      for (i = 0; i < 7; i = i + 1) begin
        q_m[i + 1] = q_m[i] ~^ video_data[i + 1];
      end
      q_m[8] = 1'b0;
    end else begin
      q_m[0] = video_data[0];
      for (i = 0; i < 7; i = i + 1) begin
        q_m[i + 1] = q_m[i] ^ video_data[i + 1];
      end
      q_m[8] = 1'b1;
    end

    // Stage 2: generate q_out and acc delta.
    if (acc == 5'sd0 || (N1q_m07 == N0q_m07)) begin
      if (q_m[8]) begin
        acc_add = N1q_m07 - N0q_m07;
        q_out = {~q_m[8], q_m[8], q_m[7:0]};
      end else begin
        acc_add = N0q_m07 - N1q_m07;
        q_out = {~q_m[8], q_m[8], ~q_m[7:0]};
      end
    end else begin
      if ((acc > 5'sd0 && N1q_m07 > N0q_m07) || (acc < 5'sd0 && N1q_m07 < N0q_m07)) begin
        q_out = {1'b1, q_m[8], ~q_m[7:0]};
        acc_add = (N0q_m07 - N1q_m07) + (q_m[8] ? 5'sd2 : 5'sd0);
      end else begin
        q_out = {1'b0, q_m[8], q_m[7:0]};
        acc_add = (N1q_m07 - N0q_m07) - (~q_m[8] ? 5'sd2 : 5'sd0);
      end
    end
  end

  // Control coding (Section 5.4.2).
  reg [9:0] control_coding;
  always @* begin
    case (control_data)
      2'b00: control_coding = 10'b1101010100;
      2'b01: control_coding = 10'b0010101011;
      2'b10: control_coding = 10'b0101010100;
      2'b11: control_coding = 10'b1010101011;
    endcase
  end

  // Data island TERC4 coding (Section 5.4.3) - unused, kept for completeness.
  reg [9:0] terc4_coding;
  always @* begin
    case (data_island_data)
      4'h0: terc4_coding = 10'b1010011100;
      4'h1: terc4_coding = 10'b1001100011;
      4'h2: terc4_coding = 10'b1011100100;
      4'h3: terc4_coding = 10'b1011100010;
      4'h4: terc4_coding = 10'b0101110001;
      4'h5: terc4_coding = 10'b0100011110;
      4'h6: terc4_coding = 10'b0110001110;
      4'h7: terc4_coding = 10'b0100111100;
      4'h8: terc4_coding = 10'b1011001100;
      4'h9: terc4_coding = 10'b0100111001;
      4'hA: terc4_coding = 10'b0110011100;
      4'hB: terc4_coding = 10'b1011000110;
      4'hC: terc4_coding = 10'b1010001110;
      4'hD: terc4_coding = 10'b1001110001;
      4'hE: terc4_coding = 10'b0101100011;
      4'hF: terc4_coding = 10'b1011000011;
    endcase
  end

  // Accumulator updates during video only; reset during control/other modes.
  always @(posedge clk_pixel) begin
    if (mode != 3'd1) begin
      acc <= 5'sd0;
    end else begin
      acc <= acc + acc_add;
    end
  end

  // Apply selected mode to output symbol (registered).
  always @(posedge clk_pixel) begin
    case (mode)
      3'd0: tmds <= control_coding;
      3'd1: tmds <= q_out;
      3'd3: tmds <= terc4_coding;
      default: tmds <= 10'b0000000000;
    endcase
  end

endmodule
