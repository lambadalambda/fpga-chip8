// Tiny 8x8 bitmap font for a simple text UI.
//
// - `pixels[7]` is the left-most pixel in the row.
// - Unknown characters render as '?'.
//
// This is intentionally minimal (uppercase ASCII + digits + a few symbols) and can
// be extended as needed.
module ui_font8x8 (
  input      [7:0] char_code,
  input      [2:0] row,
  output reg [7:0] pixels
);
  reg [63:0] glyph;

  always @* begin
    glyph = 64'h0000_0000_0000_0000;
    case (char_code)
      8'h00: glyph = 64'h0000_0000_0000_0000;  // NUL -> blank
      8'h20: glyph = 64'h0000_0000_0000_0000;  // ' '
      8'h2A: glyph = 64'h0024_187E_1824_0000;  // '*'
      8'h2B: glyph = 64'h0018_187E_1818_0000;  // '+'
      8'h2D: glyph = 64'h0000_0000_7E00_0000;  // '-'
      8'h2E: glyph = 64'h0000_0000_0000_1818;  // '.'
      8'h2F: glyph = 64'h060C_1830_60C0_8000;  // '/'
      8'h3A: glyph = 64'h0018_1800_0018_1800;  // ':'
      8'h3C: glyph = 64'h000C_1830_3018_0C00;  // '<'
      8'h3E: glyph = 64'h0030_180C_0C18_3000;  // '>'
      8'h5B: glyph = 64'h1E18_1818_1818_1E00;  // '['
      8'h5D: glyph = 64'h7818_1818_1818_7800;  // ']'
      8'h5F: glyph = 64'h0000_0000_0000_7E00;  // '_'

      // Digits '0'..'9'
      8'h30: glyph = 64'h3C66_6E76_6666_3C00;  // '0'
      8'h31: glyph = 64'h1838_1818_1818_7E00;  // '1'
      8'h32: glyph = 64'h3C66_060C_1830_7E00;  // '2'
      8'h33: glyph = 64'h3C66_061C_0666_3C00;  // '3'
      8'h34: glyph = 64'h0C1C_2C4C_7E0C_0C00;  // '4'
      8'h35: glyph = 64'h7E60_7C06_0666_3C00;  // '5'
      8'h36: glyph = 64'h1C30_607C_6666_3C00;  // '6'
      8'h37: glyph = 64'h7E66_060C_1818_1800;  // '7'
      8'h38: glyph = 64'h3C66_663C_6666_3C00;  // '8'
      8'h39: glyph = 64'h3C66_663E_060C_3800;  // '9'

      // Uppercase 'A'..'Z'
      8'h41: glyph = 64'h183C_6666_7E66_6600;  // 'A'
      8'h42: glyph = 64'h7C66_667C_6666_7C00;  // 'B'
      8'h43: glyph = 64'h3C66_6060_6066_3C00;  // 'C'
      8'h44: glyph = 64'h786C_6666_666C_7800;  // 'D'
      8'h45: glyph = 64'h7E60_607C_6060_7E00;  // 'E'
      8'h46: glyph = 64'h7E60_607C_6060_6000;  // 'F'
      8'h47: glyph = 64'h3C66_606E_6666_3C00;  // 'G'
      8'h48: glyph = 64'h6666_667E_6666_6600;  // 'H'
      8'h49: glyph = 64'h7E18_1818_1818_7E00;  // 'I'
      8'h4A: glyph = 64'h0E06_0606_0666_3C00;  // 'J'
      8'h4B: glyph = 64'h666C_7870_786C_6600;  // 'K'
      8'h4C: glyph = 64'h6060_6060_6060_7E00;  // 'L'
      8'h4D: glyph = 64'h6377_7F6B_6363_6300;  // 'M'
      8'h4E: glyph = 64'h6676_7E7E_6E66_6600;  // 'N'
      8'h4F: glyph = 64'h3C66_6666_6666_3C00;  // 'O'
      8'h50: glyph = 64'h7C66_667C_6060_6000;  // 'P'
      8'h51: glyph = 64'h3C66_6666_6E3C_0E00;  // 'Q'
      8'h52: glyph = 64'h7C66_667C_786C_6600;  // 'R'
      8'h53: glyph = 64'h3C66_603C_0666_3C00;  // 'S'
      8'h54: glyph = 64'h7E18_1818_1818_1800;  // 'T'
      8'h55: glyph = 64'h6666_6666_6666_3C00;  // 'U'
      8'h56: glyph = 64'h6666_6666_663C_1800;  // 'V'
      8'h57: glyph = 64'h6363_636B_7F77_6300;  // 'W'
      8'h58: glyph = 64'h6666_3C18_3C66_6600;  // 'X'
      8'h59: glyph = 64'h6666_663C_1818_1800;  // 'Y'
      8'h5A: glyph = 64'h7E06_0C18_3060_7E00;  // 'Z'

      default: glyph = 64'h3C66_060C_1800_1800;  // '?'
    endcase

    case (row)
      3'd0: pixels = glyph[63:56];
      3'd1: pixels = glyph[55:48];
      3'd2: pixels = glyph[47:40];
      3'd3: pixels = glyph[39:32];
      3'd4: pixels = glyph[31:24];
      3'd5: pixels = glyph[23:16];
      3'd6: pixels = glyph[15:8];
      3'd7: pixels = glyph[7:0];
      default: pixels = 8'h00;
    endcase
  end
endmodule
