module chip8_display(
  input clk,
  input clear,

  // Draw one sprite byte at (x, y). Byte bits are MSB=bit7 -> x, bit0 -> x+7.
  input draw_we,
  input [5:0] draw_x,
  input [4:0] draw_y,
  input [7:0] draw_byte,
  output reg draw_collision,

  output [63:0] row_read,

  // Read a single pixel for video output.
  input [5:0] read_x,
  input [4:0] read_y,
  output read_pixel
);

  reg [63:0] rows [0:31] /* verilator public_flat_rw */;

  assign row_read = rows[draw_y];
  wire [5:0] read_bit = 6'd63 - read_x;
  assign read_pixel = rows[read_y][read_bit];

  integer i;
  always @(posedge clk) begin
    if(clear) begin
      for(i = 0; i < 32; i = i + 1) begin
        rows[i] <= 64'd0;
      end
      draw_collision <= 0;
    end else if(draw_we) begin
      reg [63:0] new_row;
      reg [6:0] x_sum;
      reg [5:0] x_eff;
      reg [5:0] bit_pos;
      reg [63:0] mask;
      reg collision_next;
      integer b;

      collision_next = 0;
      new_row = rows[draw_y];
      for(b = 0; b < 8; b = b + 1) begin
        if(draw_byte[7 - b]) begin
          x_sum = {1'b0, draw_x} + b[6:0];
          x_eff = x_sum[5:0];
          bit_pos = 6'd63 - x_eff;
          mask = 64'h1 << bit_pos;
          if(new_row[bit_pos]) begin
            collision_next = 1'b1;
          end
          new_row = new_row ^ mask;
        end
      end
      rows[draw_y] <= new_row;
      draw_collision <= collision_next;
    end else begin
      draw_collision <= 0;
    end
  end

endmodule
