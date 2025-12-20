module chip8_display(
  input clk,
  input clear,
  input hires,

  // Scroll operations (Super-CHIP).
  // scroll_dir: 0=down, 1=left, 2=right.
  input scroll_we,
  input [1:0] scroll_dir,
  input [3:0] scroll_n,

  // Draw one sprite byte at (x, y). Byte bits are MSB=bit7 -> x, bit0 -> x+7.
  input draw_we,
  input [6:0] draw_x,
  input [5:0] draw_y,
  input [7:0] draw_byte,
  output reg draw_collision,

  // Read a single pixel for video output.
  input [6:0] read_x,
  input [5:0] read_y,
  output read_pixel
);

  reg [63:0] rows [0:31] /* verilator public_flat_rw */;
  reg [127:0] hi_rows [0:63] /* verilator public_flat_rw */;

  integer i;
  integer r;
  integer shift;
  always @(posedge clk) begin
    if(clear) begin
      for(i = 0; i < 32; i = i + 1) begin
        rows[i] <= 64'd0;
      end
      for(i = 0; i < 64; i = i + 1) begin
        hi_rows[i] <= 128'd0;
      end
      draw_collision <= 0;
    end else if(scroll_we) begin
      draw_collision <= 0;
      shift = {28'd0, scroll_n};
      if (shift > 0) begin
        if (hires) begin
          if (scroll_dir == 2'd0) begin
            // Scroll down by N rows: move content downward, clear new rows at top.
            for (r = 63; r >= 0; r = r - 1) begin
              if (r >= shift) hi_rows[r] <= hi_rows[r - shift];
              else hi_rows[r] <= 128'd0;
            end
          end else if (scroll_dir == 2'd1) begin
            // Scroll left by N pixels.
            for (r = 0; r < 64; r = r + 1) begin
              hi_rows[r] <= hi_rows[r] << shift;
            end
          end else if (scroll_dir == 2'd2) begin
            // Scroll right by N pixels.
            for (r = 0; r < 64; r = r + 1) begin
              hi_rows[r] <= hi_rows[r] >> shift;
            end
          end
        end else begin
          if (scroll_dir == 2'd0) begin
            // Scroll down by N rows: move content downward, clear new rows at top.
            for (r = 31; r >= 0; r = r - 1) begin
              if (r >= shift) rows[r] <= rows[r - shift];
              else rows[r] <= 64'd0;
            end
          end else if (scroll_dir == 2'd1) begin
            // Scroll left by N pixels.
            for (r = 0; r < 32; r = r + 1) begin
              rows[r] <= rows[r] << shift;
            end
          end else if (scroll_dir == 2'd2) begin
            // Scroll right by N pixels.
            for (r = 0; r < 32; r = r + 1) begin
              rows[r] <= rows[r] >> shift;
            end
          end
        end
      end
    end else if(draw_we) begin
      reg collision_next;
      integer b;

      collision_next = 0;

      if (hires) begin
        reg [127:0] new_row;
        reg [7:0] x_sum;
        reg [6:0] x_eff;
        reg [6:0] bit_pos;
        reg [127:0] mask;

        new_row = hi_rows[draw_y];
        for(b = 0; b < 8; b = b + 1) begin
          if(draw_byte[7 - b]) begin
            x_sum = {1'b0, draw_x} + b[7:0];
            x_eff = x_sum[6:0];
            bit_pos = 7'd127 - x_eff;
            mask = 128'h1 << bit_pos;
            if(new_row[bit_pos]) begin
              collision_next = 1'b1;
            end
            new_row = new_row ^ mask;
          end
        end
        hi_rows[draw_y] <= new_row;
      end else begin
        reg [63:0] new_row;
        reg [6:0] x_sum;
        reg [5:0] x_eff;
        reg [5:0] bit_pos;
        reg [63:0] mask;

        new_row = rows[draw_y[4:0]];
        for(b = 0; b < 8; b = b + 1) begin
          if(draw_byte[7 - b]) begin
            x_sum = {1'b0, draw_x[5:0]} + b[6:0];
            x_eff = x_sum[5:0];
            bit_pos = 6'd63 - x_eff;
            mask = 64'h1 << bit_pos;
            if(new_row[bit_pos]) begin
              collision_next = 1'b1;
            end
            new_row = new_row ^ mask;
          end
        end
        rows[draw_y[4:0]] <= new_row;
      end
      draw_collision <= collision_next;
    end else begin
      draw_collision <= 0;
    end
  end

  // Read path: use constant bit selects (via case) to avoid variable-index
  // bit-select synthesis quirks.
  function pixel_from_row;
    input [63:0] row;
    input [5:0] x;
    begin
      case(x)
        6'd0:  pixel_from_row = row[63];
        6'd1:  pixel_from_row = row[62];
        6'd2:  pixel_from_row = row[61];
        6'd3:  pixel_from_row = row[60];
        6'd4:  pixel_from_row = row[59];
        6'd5:  pixel_from_row = row[58];
        6'd6:  pixel_from_row = row[57];
        6'd7:  pixel_from_row = row[56];
        6'd8:  pixel_from_row = row[55];
        6'd9:  pixel_from_row = row[54];
        6'd10: pixel_from_row = row[53];
        6'd11: pixel_from_row = row[52];
        6'd12: pixel_from_row = row[51];
        6'd13: pixel_from_row = row[50];
        6'd14: pixel_from_row = row[49];
        6'd15: pixel_from_row = row[48];
        6'd16: pixel_from_row = row[47];
        6'd17: pixel_from_row = row[46];
        6'd18: pixel_from_row = row[45];
        6'd19: pixel_from_row = row[44];
        6'd20: pixel_from_row = row[43];
        6'd21: pixel_from_row = row[42];
        6'd22: pixel_from_row = row[41];
        6'd23: pixel_from_row = row[40];
        6'd24: pixel_from_row = row[39];
        6'd25: pixel_from_row = row[38];
        6'd26: pixel_from_row = row[37];
        6'd27: pixel_from_row = row[36];
        6'd28: pixel_from_row = row[35];
        6'd29: pixel_from_row = row[34];
        6'd30: pixel_from_row = row[33];
        6'd31: pixel_from_row = row[32];
        6'd32: pixel_from_row = row[31];
        6'd33: pixel_from_row = row[30];
        6'd34: pixel_from_row = row[29];
        6'd35: pixel_from_row = row[28];
        6'd36: pixel_from_row = row[27];
        6'd37: pixel_from_row = row[26];
        6'd38: pixel_from_row = row[25];
        6'd39: pixel_from_row = row[24];
        6'd40: pixel_from_row = row[23];
        6'd41: pixel_from_row = row[22];
        6'd42: pixel_from_row = row[21];
        6'd43: pixel_from_row = row[20];
        6'd44: pixel_from_row = row[19];
        6'd45: pixel_from_row = row[18];
        6'd46: pixel_from_row = row[17];
        6'd47: pixel_from_row = row[16];
        6'd48: pixel_from_row = row[15];
        6'd49: pixel_from_row = row[14];
        6'd50: pixel_from_row = row[13];
        6'd51: pixel_from_row = row[12];
        6'd52: pixel_from_row = row[11];
        6'd53: pixel_from_row = row[10];
        6'd54: pixel_from_row = row[9];
        6'd55: pixel_from_row = row[8];
        6'd56: pixel_from_row = row[7];
        6'd57: pixel_from_row = row[6];
        6'd58: pixel_from_row = row[5];
        6'd59: pixel_from_row = row[4];
        6'd60: pixel_from_row = row[3];
        6'd61: pixel_from_row = row[2];
        6'd62: pixel_from_row = row[1];
        6'd63: pixel_from_row = row[0];
        default: pixel_from_row = 1'b0;
      endcase
    end
  endfunction

  function pixel_from_hi_row;
    input [127:0] row;
    input [6:0] x;
    begin
      if (!x[6]) pixel_from_hi_row = pixel_from_row(row[127:64], x[5:0]);
      else pixel_from_hi_row = pixel_from_row(row[63:0], x[5:0]);
    end
  endfunction

  assign read_pixel =
    hires ? pixel_from_hi_row(hi_rows[read_y], read_x)
          : pixel_from_row(rows[read_y[4:0]], read_x[5:0]);

endmodule
