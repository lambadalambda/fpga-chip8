module chip8_memory #(
  // When set, use Gowin DPB primitives so synthesis maps this RAM into block
  // RAM (instead of LUTs). Simulation (cocotb) keeps using the simple reg array.
  parameter integer USE_DPB = 0
) (
  input clk,
  input [11:0] addr,
  output reg [7:0] dout,
  input we,
  input [7:0] din 
);

  // NOTE: This RAM is declared at module scope so cocotb tests can preload ROMs
  // via `dut.u_mem.ram[...]` regardless of how we implement the storage.
  //
  // When USE_DPB!=0 (FPGA synthesis), the DPB-backed branch does not use this
  // array and the synthesis tool should optimize it away.
  reg [7:0] ram [0:4095] /* verilator public_flat_rw */;

generate
  if (USE_DPB != 0) begin : gen_dpb
    // Synthesis-friendly implementation:
    // 4096x8 as 2048x16, implemented with 2 banks of 1024x16 DPB.
    // We store two bytes per word and do byte writes via read-modify-write.
    wire gnd = 1'b0;
    wire vcc = 1'b1;
    wire bank = addr[11];
    wire [9:0] a = addr[10:1];
    wire byte_sel = addr[0];

    wire we0 = we && (bank == 1'b0);
    wire we1 = we && (bank == 1'b1);

    wire [15:0] dob0;
    wire [15:0] dob1;
    wire [15:0] dob_sel = bank ? dob1 : dob0;
    wire [15:0] write_word = byte_sel ? {din, dob_sel[7:0]} : {dob_sel[15:8], din};
    wire [7:0] read_byte = byte_sel ? dob_sel[15:8] : dob_sel[7:0];

    DPB u_dpb0 (
      .DOB(dob0),
      .DIA(write_word),
      .DIB({16{gnd}}),
      // NOTE: For 1024x16 mode, the low bits must be set to 2'b11 (Apicula's
      // DPB16 examples). This makes the INIT mapping and addressing line up.
      .ADA({a, gnd, gnd, vcc, vcc}),
      .ADB({a, gnd, gnd, vcc, vcc}),
      .CLKA(clk),
      .CLKB(clk),
      .OCEA(gnd),
      .OCEB(gnd),
      .CEA(we0),
      .CEB(vcc),
      .WREA(vcc),
      .WREB(gnd),
      .BLKSELA(3'b000),
      .BLKSELB(3'b000),
      .RESETA(gnd),
      .RESETB(gnd)
    );
    defparam u_dpb0.READ_MODE0 = 1'b0;
    defparam u_dpb0.READ_MODE1 = 1'b0;
    defparam u_dpb0.WRITE_MODE0 = 2'b01;
    defparam u_dpb0.WRITE_MODE1 = 2'b01;
    defparam u_dpb0.BIT_WIDTH_0 = 16;
    defparam u_dpb0.BIT_WIDTH_1 = 16;
    defparam u_dpb0.BLK_SEL_0 = 3'b000;
    defparam u_dpb0.BLK_SEL_1 = 3'b000;
    defparam u_dpb0.RESET_MODE = "SYNC";

    DPB u_dpb1 (
      .DOB(dob1),
      .DIA(write_word),
      .DIB({16{gnd}}),
      .ADA({a, gnd, gnd, vcc, vcc}),
      .ADB({a, gnd, gnd, vcc, vcc}),
      .CLKA(clk),
      .CLKB(clk),
      .OCEA(gnd),
      .OCEB(gnd),
      .CEA(we1),
      .CEB(vcc),
      .WREA(vcc),
      .WREB(gnd),
      .BLKSELA(3'b000),
      .BLKSELB(3'b000),
      .RESETA(gnd),
      .RESETB(gnd)
    );
    defparam u_dpb1.READ_MODE0 = 1'b0;
    defparam u_dpb1.READ_MODE1 = 1'b0;
    defparam u_dpb1.WRITE_MODE0 = 2'b01;
    defparam u_dpb1.WRITE_MODE1 = 2'b01;
    defparam u_dpb1.BIT_WIDTH_0 = 16;
    defparam u_dpb1.BIT_WIDTH_1 = 16;
    defparam u_dpb1.BLK_SEL_0 = 3'b000;
    defparam u_dpb1.BLK_SEL_1 = 3'b000;
    defparam u_dpb1.RESET_MODE = "SYNC";

    always @(posedge clk) begin
      dout <= read_byte;
    end
  end else begin : gen_sim
  // ------------------------------------------------------------
  // CHIP-8 fontset
  //
  // The classic CHIP-8 interpreter includes 4x5 pixel sprites for hexadecimal
  // digits 0..F. Each digit is 5 bytes tall; each byte encodes one row of 8
  // pixels, but only the top 4 bits are used for the 4-pixel-wide glyph.
  //
  // Many programs rely on these sprites being present in memory and use the
  // Fx29 opcode to point I at the right glyph.
  //
  // We place the fontset at 0x050, which is a common convention (programs start
  // at 0x200, leaving the lower addresses for interpreter data).
  localparam [11:0] FONT_BASE = 12'h050;
  // Super-CHIP's "big" font sprites (8x10 for digits 0..F).
  // Conventionally placed at 0x0A0.
  localparam [11:0] BIG_FONT_BASE = 12'h0A0;

  function [7:0] expand_4_to_8;
    input [3:0] nib;
    begin
      // Expand 4 bits into 8 bits by duplicating each pixel horizontally.
      // nib[3] becomes the left-most two pixels, nib[0] the right-most two.
      expand_4_to_8 = {{2{nib[3]}}, {2{nib[2]}}, {2{nib[1]}}, {2{nib[0]}}};
    end
  endfunction

  integer i;
  integer d;
  integer r;
  reg [7:0] small_row;
  reg [7:0] wide_row;
  initial begin
    // Start from a known value (avoids X-propagation in simulation).
    // Keep loops <= 2000 iterations (some synth tools have iteration limits).
    for(i = 0; i < 2000; i = i + 1) ram[i] = 8'h00;
    for(i = 2000; i < 4000; i = i + 1) ram[i] = 8'h00;
    for(i = 4000; i < 4096; i = i + 1) ram[i] = 8'h00;

    // 0
    ram[FONT_BASE + 12'd0]  = 8'hF0;
    ram[FONT_BASE + 12'd1]  = 8'h90;
    ram[FONT_BASE + 12'd2]  = 8'h90;
    ram[FONT_BASE + 12'd3]  = 8'h90;
    ram[FONT_BASE + 12'd4]  = 8'hF0;
    // 1
    ram[FONT_BASE + 12'd5]  = 8'h20;
    ram[FONT_BASE + 12'd6]  = 8'h60;
    ram[FONT_BASE + 12'd7]  = 8'h20;
    ram[FONT_BASE + 12'd8]  = 8'h20;
    ram[FONT_BASE + 12'd9]  = 8'h70;
    // 2
    ram[FONT_BASE + 12'd10] = 8'hF0;
    ram[FONT_BASE + 12'd11] = 8'h10;
    ram[FONT_BASE + 12'd12] = 8'hF0;
    ram[FONT_BASE + 12'd13] = 8'h80;
    ram[FONT_BASE + 12'd14] = 8'hF0;
    // 3
    ram[FONT_BASE + 12'd15] = 8'hF0;
    ram[FONT_BASE + 12'd16] = 8'h10;
    ram[FONT_BASE + 12'd17] = 8'hF0;
    ram[FONT_BASE + 12'd18] = 8'h10;
    ram[FONT_BASE + 12'd19] = 8'hF0;
    // 4
    ram[FONT_BASE + 12'd20] = 8'h90;
    ram[FONT_BASE + 12'd21] = 8'h90;
    ram[FONT_BASE + 12'd22] = 8'hF0;
    ram[FONT_BASE + 12'd23] = 8'h10;
    ram[FONT_BASE + 12'd24] = 8'h10;
    // 5
    ram[FONT_BASE + 12'd25] = 8'hF0;
    ram[FONT_BASE + 12'd26] = 8'h80;
    ram[FONT_BASE + 12'd27] = 8'hF0;
    ram[FONT_BASE + 12'd28] = 8'h10;
    ram[FONT_BASE + 12'd29] = 8'hF0;
    // 6
    ram[FONT_BASE + 12'd30] = 8'hF0;
    ram[FONT_BASE + 12'd31] = 8'h80;
    ram[FONT_BASE + 12'd32] = 8'hF0;
    ram[FONT_BASE + 12'd33] = 8'h90;
    ram[FONT_BASE + 12'd34] = 8'hF0;
    // 7
    ram[FONT_BASE + 12'd35] = 8'hF0;
    ram[FONT_BASE + 12'd36] = 8'h10;
    ram[FONT_BASE + 12'd37] = 8'h20;
    ram[FONT_BASE + 12'd38] = 8'h40;
    ram[FONT_BASE + 12'd39] = 8'h40;
    // 8
    ram[FONT_BASE + 12'd40] = 8'hF0;
    ram[FONT_BASE + 12'd41] = 8'h90;
    ram[FONT_BASE + 12'd42] = 8'hF0;
    ram[FONT_BASE + 12'd43] = 8'h90;
    ram[FONT_BASE + 12'd44] = 8'hF0;
    // 9
    ram[FONT_BASE + 12'd45] = 8'hF0;
    ram[FONT_BASE + 12'd46] = 8'h90;
    ram[FONT_BASE + 12'd47] = 8'hF0;
    ram[FONT_BASE + 12'd48] = 8'h10;
    ram[FONT_BASE + 12'd49] = 8'hF0;
    // A
    ram[FONT_BASE + 12'd50] = 8'hF0;
    ram[FONT_BASE + 12'd51] = 8'h90;
    ram[FONT_BASE + 12'd52] = 8'hF0;
    ram[FONT_BASE + 12'd53] = 8'h90;
    ram[FONT_BASE + 12'd54] = 8'h90;
    // B
    ram[FONT_BASE + 12'd55] = 8'hE0;
    ram[FONT_BASE + 12'd56] = 8'h90;
    ram[FONT_BASE + 12'd57] = 8'hE0;
    ram[FONT_BASE + 12'd58] = 8'h90;
    ram[FONT_BASE + 12'd59] = 8'hE0;
    // C
    ram[FONT_BASE + 12'd60] = 8'hF0;
    ram[FONT_BASE + 12'd61] = 8'h80;
    ram[FONT_BASE + 12'd62] = 8'h80;
    ram[FONT_BASE + 12'd63] = 8'h80;
    ram[FONT_BASE + 12'd64] = 8'hF0;
    // D
    ram[FONT_BASE + 12'd65] = 8'hE0;
    ram[FONT_BASE + 12'd66] = 8'h90;
    ram[FONT_BASE + 12'd67] = 8'h90;
    ram[FONT_BASE + 12'd68] = 8'h90;
    ram[FONT_BASE + 12'd69] = 8'hE0;
    // E
    ram[FONT_BASE + 12'd70] = 8'hF0;
    ram[FONT_BASE + 12'd71] = 8'h80;
    ram[FONT_BASE + 12'd72] = 8'hF0;
    ram[FONT_BASE + 12'd73] = 8'h80;
    ram[FONT_BASE + 12'd74] = 8'hF0;
    // F
    ram[FONT_BASE + 12'd75] = 8'hF0;
    ram[FONT_BASE + 12'd76] = 8'h80;
    ram[FONT_BASE + 12'd77] = 8'hF0;
    ram[FONT_BASE + 12'd78] = 8'h80;
    ram[FONT_BASE + 12'd79] = 8'h80;

    // Build the 8x10 Super-CHIP fontset by scaling the classic 4x5 font 2x.
    // Each 4-pixel-wide row becomes 8 pixels wide, and each row is duplicated.
    for (d = 0; d < 16; d = d + 1) begin
      for (r = 0; r < 5; r = r + 1) begin
        small_row = ram[{20'd0, FONT_BASE} + (d * 5) + r];
        wide_row = expand_4_to_8(small_row[7:4]);
        ram[{20'd0, BIG_FONT_BASE} + (d * 10) + (r * 2) + 0] = wide_row;
        ram[{20'd0, BIG_FONT_BASE} + (d * 10) + (r * 2) + 1] = wide_row;
      end
    end
  end

  always @(posedge clk) begin
    dout <= ram[addr];
    if(we)
      ram[addr] <= din;
  end

  end
endgenerate

endmodule
