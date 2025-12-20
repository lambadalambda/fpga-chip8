module ui_tile_ram(
  input clk,
  input resetn,

  input write_en,
  input [11:0] write_addr,
  input [15:0] write_data,

  input [11:0] read_addr,
  output reg [15:0] read_data
);

  localparam [15:0] UI_BLANK = 16'h0020;  // {attr=0, ch=' '}

`ifdef VERILATOR
  // Simulation model (lets the SDL sim peek the tilemap contents).
  reg [15:0] ui_cells [0:4095] /* verilator public_flat_rw */;

  integer i;
  initial begin
    for (i = 0; i < 4096; i = i + 1) begin
      ui_cells[i] = UI_BLANK;
    end
  end

  // One-cycle synchronous read, one write per cycle.
  always @(posedge clk) begin
    if (!resetn) begin
      read_data <= UI_BLANK;
    end else begin
      if (write_en) begin
        ui_cells[write_addr] <= write_data;
      end
      read_data <= ui_cells[read_addr];
    end
  end
`else
  // Synthesis: force the tilemap into block RAM by instantiating Gowin DPB
  // primitives. The 4096x16 tilemap is implemented as 4 banks of 1024x16.

  wire reset = ~resetn;
  wire gnd = 1'b0;
  wire vcc = 1'b1;

  wire [1:0] w_bank = write_addr[11:10];
  wire [9:0] w_addr = write_addr[9:0];
  wire [1:0] r_bank = read_addr[11:10];
  wire [9:0] r_addr = read_addr[9:0];

  wire we0 = write_en && (w_bank == 2'd0);
  wire we1 = write_en && (w_bank == 2'd1);
  wire we2 = write_en && (w_bank == 2'd2);
  wire we3 = write_en && (w_bank == 2'd3);

  wire [15:0] dob0;
  wire [15:0] dob1;
  wire [15:0] dob2;
  wire [15:0] dob3;

  // Port A: write-only (bank-selected), Port B: read-only (always enabled).
  DPB u_dpb0 (
    .DOB(dob0),
    .DIA(write_data),
    .DIB({16{gnd}}),
    .ADA({w_addr, gnd, gnd, vcc, vcc}),
    .ADB({r_addr, gnd, gnd, vcc, vcc}),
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
    .RESETA(reset),
    .RESETB(reset)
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
    .DIA(write_data),
    .DIB({16{gnd}}),
    .ADA({w_addr, gnd, gnd, vcc, vcc}),
    .ADB({r_addr, gnd, gnd, vcc, vcc}),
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
    .RESETA(reset),
    .RESETB(reset)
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

  DPB u_dpb2 (
    .DOB(dob2),
    .DIA(write_data),
    .DIB({16{gnd}}),
    .ADA({w_addr, gnd, gnd, vcc, vcc}),
    .ADB({r_addr, gnd, gnd, vcc, vcc}),
    .CLKA(clk),
    .CLKB(clk),
    .OCEA(gnd),
    .OCEB(gnd),
    .CEA(we2),
    .CEB(vcc),
    .WREA(vcc),
    .WREB(gnd),
    .BLKSELA(3'b000),
    .BLKSELB(3'b000),
    .RESETA(reset),
    .RESETB(reset)
  );
  defparam u_dpb2.READ_MODE0 = 1'b0;
  defparam u_dpb2.READ_MODE1 = 1'b0;
  defparam u_dpb2.WRITE_MODE0 = 2'b01;
  defparam u_dpb2.WRITE_MODE1 = 2'b01;
  defparam u_dpb2.BIT_WIDTH_0 = 16;
  defparam u_dpb2.BIT_WIDTH_1 = 16;
  defparam u_dpb2.BLK_SEL_0 = 3'b000;
  defparam u_dpb2.BLK_SEL_1 = 3'b000;
  defparam u_dpb2.RESET_MODE = "SYNC";

  DPB u_dpb3 (
    .DOB(dob3),
    .DIA(write_data),
    .DIB({16{gnd}}),
    .ADA({w_addr, gnd, gnd, vcc, vcc}),
    .ADB({r_addr, gnd, gnd, vcc, vcc}),
    .CLKA(clk),
    .CLKB(clk),
    .OCEA(gnd),
    .OCEB(gnd),
    .CEA(we3),
    .CEB(vcc),
    .WREA(vcc),
    .WREB(gnd),
    .BLKSELA(3'b000),
    .BLKSELB(3'b000),
    .RESETA(reset),
    .RESETB(reset)
  );
  defparam u_dpb3.READ_MODE0 = 1'b0;
  defparam u_dpb3.READ_MODE1 = 1'b0;
  defparam u_dpb3.WRITE_MODE0 = 2'b01;
  defparam u_dpb3.WRITE_MODE1 = 2'b01;
  defparam u_dpb3.BIT_WIDTH_0 = 16;
  defparam u_dpb3.BIT_WIDTH_1 = 16;
  defparam u_dpb3.BLK_SEL_0 = 3'b000;
  defparam u_dpb3.BLK_SEL_1 = 3'b000;
  defparam u_dpb3.RESET_MODE = "SYNC";

  wire [15:0] read_data_raw =
      (r_bank == 2'd0) ? dob0 :
      (r_bank == 2'd1) ? dob1 :
      (r_bank == 2'd2) ? dob2 :
                         dob3;

  // Make the read port synchronous (one-cycle latency), matching the Verilator
  // model and keeping the HDMI-side pipeline simple.
  always @(posedge clk) begin
    if (!resetn) begin
      read_data <= UI_BLANK;
    end else begin
      read_data <= read_data_raw;
    end
  end
`endif

endmodule
